// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// For the benches: a SPI NOR flash of 16 MiB in mode 0, as the board's ISSI IS25LP128
// answers single width: 0x03 READ, 0x9F JEDEC ID (9D 60 18), 0x05 RDSR (bit 0 WIP, bit
// 1 WEL), 0x06 WREN, 0x04 WRDI, 0x02 PAGE PROGRAM (within its 256-byte page, wrapping;
// bits only cleared), 0x20 SECTOR ERASE (4 KiB), 0xD8 BLOCK ERASE (64 KiB). Program and
// erase need WEL, clear it, and keep WIP set for busy_ns. It samples MOSI on SCK's
// rising edge and drives MISO after the falling one, tv_ns late; it counts as an error
// SCK high when CS falls or rises, a command while WIP is set (but RDSR), and a
// program or erase without WEL. Its contents start erased, or from +flash=FILE (hex
// bytes, $readmemh, at 0).

`timescale 1ns/1ps

module spi_flash #(
	parameter busy_ns = 2000,
	parameter tv_ns = 7
) (
	input  wire csn,
	input  wire sck,
	input  wire mosi,
	output reg  miso
);

reg [7:0]  mem [0:(1<<24)-1];
reg [7:0]  status;        // bit 0 WIP, bit 1 WEL
integer    errors;
integer    bitn;          // bits received since CS fell
reg [7:0]  cmd, inbyte;
reg [23:0] addr;
reg [7:0]  outbyte;
integer    outbit, i;
reg [8*256-1:0] file;

initial begin
	errors = 0;
	status = 8'h00;
	miso = 1'bz;
	for (i = 0; i < (1<<24); i = i + 1)
		mem[i] = 8'hff;
	if ($value$plusargs("flash=%s", file))
		$readmemh(file, mem);
end

always @ (negedge csn) begin
	if (sck) begin
		$display("flash: SCK high as CS falls, at %0t", $time);
		errors = errors + 1;
	end
	bitn = 0;
	cmd = 8'h00;
	outbit = -1;
end

always @ (posedge csn) begin
	if (sck) begin
		$display("flash: SCK high as CS rises, at %0t", $time);
		errors = errors + 1;
	end
	miso <= 1'bz;
	// A program or erase starts as CS rises after its last byte.
	if (bitn >= 32 && (cmd == 8'h20 || cmd == 8'hd8)) begin
		if (!status[1]) begin
			$display("flash: erase without WEL at %0t", $time);
			errors = errors + 1;
		end else begin
			for (i = 0; i < (cmd == 8'h20 ? 4096 : 65536); i = i + 1)
				mem[(addr & (cmd == 8'h20 ? 24'hfff000 : 24'hff0000)) + i] = 8'hff;
			busy;
		end
	end else if (bitn >= 40 && cmd == 8'h02) begin
		busy;
	end
end

task busy;
begin
	status[0] = 1'b1;
	status[1] = 1'b0;
end
endtask

always @ (posedge status[0])
	#(busy_ns) status[0] = 1'b0;

always @ (posedge sck) if (!csn) begin
	inbyte = {inbyte[6:0], mosi};
	bitn = bitn + 1;
	if (bitn == 8) begin
		cmd = inbyte;
		if (status[0] && cmd != 8'h05) begin
			$display("flash: command %h while busy, at %0t", cmd, $time);
			errors = errors + 1;
		end
		case (cmd)
			8'h06: status[1] = 1'b1;
			8'h04: status[1] = 1'b0;
			8'h02: if (!status[1]) begin
				$display("flash: program without WEL at %0t", $time);
				errors = errors + 1;
			end
			default: ;
		endcase
	end else if (bitn == 32 && (cmd == 8'h03 || cmd == 8'h02 || cmd == 8'h20 || cmd == 8'hd8)) begin
		addr = {addr[15:0], inbyte};
	end else if (bitn == 16 || bitn == 24) begin
		addr = {addr[15:0], inbyte};
	end else if (bitn > 32 && bitn % 8 == 0 && cmd == 8'h02 && status[1]) begin
		mem[addr] = mem[addr] & inbyte;
		addr = {addr[23:8], addr[7:0] + 8'd1};
	end
end

// What MISO gives: the next byte's bits, from the falling edge after a command's or
// address's last bit.
always @ (negedge sck) if (!csn) begin
	if (bitn % 8 == 0) begin
		case (cmd)
			8'h03: if (bitn >= 32) begin
				outbyte = mem[addr];
				addr = addr + 24'd1;
			end
			8'h9f: outbyte = bitn == 8 ? 8'h9d : bitn == 16 ? 8'h60 : 8'h18;
			8'h05: outbyte = status;
			default: outbyte = 8'hff;
		endcase
		outbit = 7;
	end
	if (outbit >= 0 && ((cmd == 8'h03 && bitn >= 32) || (cmd == 8'h9f && bitn >= 8) ||
	                    (cmd == 8'h05 && bitn >= 8))) begin
		miso <= #(tv_ns) outbyte[outbit];
		outbit = outbit - 1;
	end else
		miso <= #(tv_ns) 1'bz;
end

endmodule
