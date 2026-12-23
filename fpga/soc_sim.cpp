// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The SoC of the board (soc.v), simulated whole by CXXRTL: an image of sw/edf, built
// for the board's SRAM (make -C sw/edf fpga), is written into both copies of its SRAM,
// the core started at 0x20000000, and the results printed as sim/rp2350's tb prints
// them, so that tools/check_edf.py reads them. The debug module is in, idle. Every cycle
// counted here should be the board's, and sim/rp2350's tb-edfw --no-contention's.
//
// The UART's lines (soc_uart.v) are those of a terminal: what the SoC sends is printed,
// and what --input gives, or with --console what is typed, is sent to it, at the bit
// time its IBRD and FBRD set. With --console the terminal is raw: each key is sent as it
// is typed, Ctrl-C included, and Ctrl-] ends the simulation.
//
// On each of the two I2C buses (soc_i2c.v) are the three devices of Escapement Forth's
// bench, as its web page models them (web/chip_web.c): a SHT4x at $44, an ADXL345 at $53
// and a display at $3C. They answer at the level of the lines, as a slave does: what
// the controller puts on the bus is what they see. --i2c-log prints each byte on the bus
// to stderr.
//
// The board's SPI flash (soc_qmi.v) and SDRAM (soc_sdram.v) are models at the level of
// their pins, as fpga/test's for Icarus but written apart, so that each checks the
// other's reading of the datasheets: the flash an IS25LP128, erased unless --flash gives
// the image core 0 boots (tools/mkflash.py), at 0x400000; the SDRAM 32 MiB, CAS latency
// 2, which counts any command it should not take. Without --flash the ROM finds no image
// and starts the one loaded into the SRAM, as before the flash.
//
// On SPI0's lines (soc_spi.v) is a serial flash of the 25 series, as much of it as its
// identification: selected, it takes a command byte on the clock's rising edges, and
// after $9F gives its three bytes, $EF $40 $18, changing its line on the falling ones,
// which suits modes 0 and 3. With --spi-loop the lines are instead the board's jumper,
// the data out wired to the data in. --spi-log prints each byte to stderr.

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <fcntl.h>
#include <fstream>
#include <termios.h>
#include <unistd.h>
#include <map>
#include <string>
#include <vector>

#include "dut.h"

// The SoC's clock, in kHz, from fpga/clock.mk: the I2C devices' time in microseconds.
#ifndef SOC_KHZ
#define SOC_KHZ 18750
#endif

namespace {

const uint32_t SRAM_BASE = 0x20000000, SRAM_SIZE = 64 * 1024;

struct Memories {
	// The four byte lanes of the four copies of each of the four stripes (soc_sram.v),
	// as CXXRTL's debug items give them: [stripe][copy][lane].
	std::vector<cxxrtl::debug_item> lanes[4][4][4];

	static int index_after(const std::string &name, const char *what) {
		size_t at = name.find(what);
		if (at == std::string::npos)
			return -1;
		int n = name[at + strlen(what)] - '0';
		return n >= 0 && n < 4 ? n : -1;
	}

	bool find(cxxrtl::debug_items &items) {
		for (auto &entry : items.table) {
			const std::string &name = entry.first;
			if (entry.second.at(0).type != cxxrtl::debug_item::MEMORY)
				continue;
			int t = index_after(name, "stripe["), p = index_after(name, "copy["),
			    b = index_after(name, "lane[");
			if (t >= 0 && p >= 0 && b >= 0)
				lanes[t][p][b] = entry.second;
		}
		for (auto &stripe : lanes)
			for (auto &copy : stripe)
				for (auto &lane : copy)
					if (lane.size() != 1 || lane[0].depth * 16 != SRAM_SIZE)
						return false;
		return true;
	}

	// The word at off >> 2 is in stripe (off >> 2) & 3, at row off >> 4 of it.
	void write_byte(uint32_t off, uint8_t v) {
		for (auto &copy : lanes[off >> 2 & 3])
			copy[off & 3][0].curr[off >> 4] = v;
	}

	// As core 0's data port reads it, copy 1.
	uint32_t word(uint32_t off) {
		uint32_t v = 0;
		for (int b = 0; b < 4; b++)
			v |= (lanes[off >> 2 & 3][1][b][0].curr[off >> 4] & 0xff) << 8 * b;
		return v;
	}
};

struct Elf {
	std::vector<uint8_t> bytes;
	std::map<std::string, uint32_t> symbols, sizes;
	std::map<uint32_t, std::string> code;   // functions and labels, by address

	static bool fail(const char *path, const char *why) {
		fprintf(stderr, "soc_sim: %s: %s\n", path, why);
		return false;
	}

	bool load(const char *path, Memories &mem) {
		std::ifstream f(path, std::ios::binary);
		bytes.assign(std::istreambuf_iterator<char>(f), {});
		if (bytes.size() < 52 || memcmp(bytes.data(), "\177ELF\1\1", 6))
			return fail(path, "not a 32-bit little-endian ELF");
		auto fits = [&](uint64_t o, uint64_t n) { return o + n <= bytes.size(); };
		auto u16 = [&](uint64_t o) { uint16_t v = 0; if (fits(o, 2)) memcpy(&v, &bytes[o], 2); return v; };
		auto u32 = [&](uint64_t o) { uint32_t v = 0; if (fits(o, 4)) memcpy(&v, &bytes[o], 4); return v; };
		if (u16(18) != 243)
			return fail(path, "not a RISC-V image");
		if (u32(24) != SRAM_BASE)
			return fail(path, "its entry is not 0x20000000, where the core starts");
		uint32_t phoff = u32(28), shoff = u32(32);
		unsigned phnum = u16(44), shnum = u16(48);
		for (unsigned i = 0; i < phnum; ++i) {
			uint64_t p = phoff + 32ull * i;
			if (!fits(p, 32))
				return fail(path, "a program header lies past its end");
			if (u32(p) != 1)
				continue;
			uint32_t off = u32(p + 4), paddr = u32(p + 12), filesz = u32(p + 16);
			uint32_t memsz = u32(p + 20);
			if (memsz == 0 || filesz == 0 && paddr >> 24 == 0x11)
				continue;   // nothing, or the SDRAM's, which the image fills in itself
			if (!fits(off, filesz))
				return fail(path, "a segment lies past its end");
			if (paddr < SRAM_BASE || (uint64_t)paddr - SRAM_BASE + memsz > SRAM_SIZE) {
				fprintf(stderr, "soc_sim: segment at 0x%08x is not in the SoC's %u KiB "
					"(build it with make -C sw/edf fpga)\n", paddr, SRAM_SIZE / 1024);
				return false;
			}
			for (uint32_t k = 0; k < filesz; k++)
				mem.write_byte(paddr - SRAM_BASE + k, bytes[off + k]);
		}
		for (unsigned i = 0; i < shnum; ++i) {
			uint64_t s = shoff + 40ull * i;
			if (!fits(s, 40) || u32(s + 4) != 2)                         // SHT_SYMTAB
				continue;
			uint64_t strtab = u32(shoff + 40ull * u32(s + 24) + 16);
			for (uint64_t e = u32(s + 16); e + 16 <= (uint64_t)u32(s + 16) + u32(s + 20) && fits(e, 16); e += 16) {
				uint64_t name = strtab + u32(e);
				if (fits(name, 1) && memchr(&bytes[name], 0, bytes.size() - name))
				{
					const char *n = (const char *)&bytes[name];
					symbols[n] = u32(e + 4);
					sizes[n] = u32(e + 8);
					unsigned type = bytes[e + 12] & 0xf;
					if ((type == 0 || type == 2) && u16(e + 14) != 0 && *n && *n != '$' &&
					    strncmp(n, ".L", 2) && !code.count(u32(e + 4)))
						code[u32(e + 4)] = n;
				}
			}
		}
		return true;
	}
};

// ----------------------------------------------------------------------------
// The I2C devices: whether one answers its address, for a read or a write; whether it
// takes a byte written; the byte it gives to a read; the stop. us is the time.

struct Device {
	uint8_t address;
	explicit Device(uint8_t a) : address(a) {}
	virtual ~Device() {}
	virtual bool begin(bool read, double us) = 0;
	virtual bool put(uint8_t byte, double us) = 0;
	virtual uint8_t get(double us) = 0;
	virtual void end(double) {}
};

uint8_t crc8(const uint8_t *b, int n) {
	uint8_t crc = 0xff;
	for (int i = 0; i < n; i++) {
		crc ^= b[i];
		for (int k = 0; k < 8; k++)
			crc = crc & 0x80 ? (uint8_t)(crc << 1 ^ 0x31) : (uint8_t)(crc << 1);
	}
	return crc;
}

// A SHT4x: $FD starts a measure of high precision, 8.3 ms, during which a read is not
// acknowledged; then six bytes, the temperature and the humidity, each with its CRC.
// 21.50 C and 45.00 %, the humidity a little higher at each measure.
struct Sht4x : Device {
	double ready = -1;
	uint8_t out[6] = {0};
	int at = 6, measures = 0;
	Sht4x() : Device(0x44) {}
	bool begin(bool read, double us) override {
		if (!read)
			return true;
		if (ready < 0 || us < ready)
			return false;
		at = 0;
		return true;
	}
	bool put(uint8_t byte, double us) override {
		if (byte == 0xfd) {
			uint16_t t = (uint16_t)((21.50 + 45) * 65535 / 175 + 0.5);
			uint16_t h = (uint16_t)((45.00 + 0.01 * measures + 6) * 65535 / 125 + 0.5);
			out[0] = t >> 8; out[1] = t & 0xff; out[2] = crc8(out, 2);
			out[3] = h >> 8; out[4] = h & 0xff; out[5] = crc8(out + 3, 2);
			ready = us + 8300;
			measures++;
		}
		return true;
	}
	uint8_t get(double) override {
		uint8_t b = at < 6 ? out[at] : 0xff;
		at++;
		if (at == 6)
			ready = -1;   // read once
		return b;
	}
};

// An ADXL345: a write sets its register pointer, then writes registers; a read reads
// from the pointer on. Its id at $00, and still, flat: 0, 0, 1 g at full resolution.
struct Adxl345 : Device {
	uint8_t reg[64] = {0};
	uint8_t pointer = 0;
	bool pointed = false;
	Adxl345() : Device(0x53) {
		reg[0x00] = 0xe5;
		reg[0x2c] = 0x0a;
		reg[0x36] = 0x00; reg[0x37] = 0x01;   // Z: 256, 1 g at 3.9 mg a count
	}
	bool begin(bool read, double) override {
		if (!read)
			pointed = false;
		return true;
	}
	bool put(uint8_t byte, double) override {
		if (!pointed) {
			pointer = byte & 0x3f;
			pointed = true;
		} else {
			if (pointer < 0x32 || pointer > 0x37)
				reg[pointer] = byte;
			pointer = (pointer + 1) & 0x3f;
		}
		return true;
	}
	uint8_t get(double) override {
		uint8_t b = reg[pointer];
		pointer = (pointer + 1) & 0x3f;
		return b;
	}
};

// A display: takes every byte, and counts them.
struct Display : Device {
	uint64_t bytes = 0;
	Display() : Device(0x3c) {}
	bool begin(bool, double) override { return true; }
	bool put(uint8_t, double) override { bytes++; return true; }
	uint8_t get(double) override { return 0; }
};

// A bus, its lines the wired AND of the controller's and the devices'; the devices
// see a start, a stop, and each bit at SCL's rising edge, and change SDA at its falling
// edge, as a slave does.
struct Bus {
	int port;
	std::vector<Device *> devices;
	Device *target = nullptr;
	enum { IDLE, ADDR, WRITE, READ } state = IDLE;
	int n = 0;            // bits of the byte seen
	uint8_t shift = 0;
	bool acked = false, master_ack = false, reading = false;
	bool sda_low = false; // what the device drives
	bool last_scl = true, last_sda = true;
	bool log = false;

	explicit Bus(int p) : port(p) {
		devices = {new Sht4x(), new Adxl345(), new Display()};
	}

	void drive_bit(uint8_t byte, int bit) { sda_low = !(byte >> bit & 1); }

	// One cycle: the controller's lines in, SDA's level out.
	void step(bool scl, bool sda, double us) {
		if (scl && last_scl && last_sda && !sda) {          // a start, or a restart
			state = ADDR;
			n = 0;
			shift = 0;
			sda_low = false;
		} else if (scl && last_scl && !last_sda && sda) {   // a stop
			if (target)
				target->end(us);
			if (log && state != IDLE)
				fprintf(stderr, "i2c%d stop\n", port);
			target = nullptr;
			state = IDLE;
			sda_low = false;
		} else if (scl && !last_scl) {                      // rising: a bit
			if ((state == ADDR || state == WRITE) && n < 8)
				shift = (uint8_t)(shift << 1 | sda);
			if (state == READ && n == 8)
				master_ack = !sda;
			if (state != IDLE)
				n++;
		} else if (!scl && last_scl && state != IDLE) {     // falling: the next bit
			if (n == 8) {
				if (state == ADDR) {
					reading = shift & 1;
					target = nullptr;
					for (auto d : devices)
						if (d->address == shift >> 1)
							target = d;
					acked = target && target->begin(reading, us);
					if (log)
						fprintf(stderr, "i2c%d start %02x %s %s\n", port, shift >> 1,
						        reading ? "read" : "write", acked ? "ack" : "nack");
					sda_low = acked;
				} else if (state == WRITE) {
					acked = target->put(shift, us);
					if (log)
						fprintf(stderr, "i2c%d   %02x %s\n", port, shift, acked ? "ack" : "nack");
					sda_low = acked;
				} else {
					sda_low = false;
				}
			} else if (n == 9) {
				n = 0;
				shift = 0;
				sda_low = false;
				if (state == ADDR) {
					state = !acked ? IDLE : reading ? READ : WRITE;
					if (!acked)
						target = nullptr;
				} else if (state == WRITE && !acked) {
					state = IDLE;
				} else if (state == READ && !master_ack) {
					state = IDLE;
				}
				if (state == READ) {
					shift = target->get(us);
					if (log)
						fprintf(stderr, "i2c%d   %02x read\n", port, shift);
					drive_bit(shift, 7);
				}
			} else if (state == READ && n > 0) {
				drive_bit(shift, 7 - n);
			}
		}
		last_scl = scl;
		last_sda = sda;
	}
};

// The flash on SPI0, as much as its identification: a byte each way every eight rising edges of the clock while it is
// selected, the first its command.
struct SpiId {
	bool last_sck = false, last_csn = true, miso = true, log = false;
	int bits = 0, bytes = 0;
	uint8_t in = 0, out = 0xff, sent = 0xff, next = 0xff, command = 0;

	void step(bool sck, bool csn, bool mosi) {
		static const uint8_t id[3] = {0xef, 0x40, 0x18};
		if (csn) {
			if (!last_csn && log)
				fprintf(stderr, "spi0 let go%s\n", bits ? ", a byte cut short" : "");
			miso = true;
		} else {
			if (last_csn) {
				bits = bytes = 0;
				out = sent = next = 0xff;
			}
			if (sck && !last_sck) {
				in = (uint8_t)(in << 1 | mosi);
				if (++bits == 8) {
					if (bytes == 0)
						command = in;
					if (log)
						fprintf(stderr, "spi0 %02x in, %02x out\n", in, sent);
					bits = 0;
					next = command == 0x9f && bytes < 3 ? id[bytes] : 0xff;
					bytes++;
				}
			}
			if (!sck && last_sck) {
				if (bits == 0)
					out = sent = next;
				miso = out >> 7;
				out = (uint8_t)(out << 1 | 1);
			}
		}
		last_sck = sck;
		last_csn = csn;
	}
};

// The far end of the UART's lines: a byte at a time, each bit for the cycles IBRD and
// FBRD give, 16 times IBRD + FBRD / 64 rounded, read from the design each time a byte
// starts.
struct Serial {
	cxxrtl::debug_item *ibrd = nullptr, *fbrd = nullptr;
	std::deque<uint8_t> to_soc;
	// Sending: the frame of the byte under way, its bit, and the cycles left in it.
	uint16_t frame = 0;
	int bit = -1;
	uint32_t left = 0;
	// Receiving: the bit to sample and the cycles until it.
	int rbit = -1;
	uint32_t rleft = 0;
	uint8_t rbyte = 0;
	bool last_tx = true;
	// --paced: after a CR, nothing more is sent until the SoC ends a line, as a tool that
	// sends a file to a console waits for its answer; else the console's echo and "ok",
	// longer than what it is sent, fill its buffers over a long file.
	bool paced = false, wait_line = false;
	bool answer = false;   // within an answer to the web page, 0x1E to 0x1F, with LFs of its own
	int event = 0;   // bytes left of an event of the Forth's trace, 0x1C and 3: one may be a LF

	uint32_t bit_cycles() {
		if (!ibrd || !fbrd)
			return 109;
		uint32_t d = (ibrd->curr[0] & 0xffff) * 64 + (fbrd->curr[0] & 0x3f);
		return (d + 2) / 4;
	}

	// The level to drive on the SoC's rx for this cycle.
	bool rx() {
		if (bit < 0) {
			if (to_soc.empty() || wait_line)
				return true;
			if (paced && to_soc.front() == '\r')
				wait_line = true;
			frame = 0x200 | to_soc.front() << 1;   // start 0, the byte, stop 1
			to_soc.pop_front();
			bit = 0;
			left = bit_cycles();
		}
		bool level = bit < 10 ? frame >> bit & 1 : true;   // bit 10: a bit of idle line
		if (--left == 0) {
			left = bit_cycles();
			if (++bit == 11)
				bit = -1;
		}
		return level;
	}

	// The SoC's tx this cycle; a byte when one is complete, else -1.
	int tx(bool level) {
		int out = -1;
		if (rbit < 0) {
			if (last_tx && !level) {
				rbit = 0;
				rleft = bit_cycles() / 2;
			}
		} else if (rleft-- == 0) {
			rleft = bit_cycles() - 1;
			if (rbit == 0 && level)
				rbit = -1;
			else if (rbit >= 1 && rbit <= 8)
				rbyte = rbyte >> 1 | level << 7;
			if (rbit == 9) {
				out = level ? rbyte : -1;
				if (event > 0)
					event--;
				else if (out == 0x1c)
					event = 3;
				else if (out == 0x1e || out == 0x1f)
					answer = out == 0x1e;
				else if (out == '\n' && !answer)
					wait_line = false;
				rbit = -1;
			} else if (rbit >= 0) {
				rbit++;
			}
		}
		last_tx = level;
		return out;
	}
};

struct termios saved_terminal;
// ----------------------------------------------------------------------------
// The SPI flash, mode 0, single width: READ, JEDEC ID, RDSR, WREN, WRDI, PAGE PROGRAM,
// SECTOR ERASE and BLOCK ERASE, as fpga/test/spi_flash.v. step() takes the pins after
// each clock edge; miso is what the flash drives, changed after SCK falls.
struct Flash {
	std::vector<uint8_t> mem = std::vector<uint8_t>(1 << 24, 0xff);
	bool csn = true, sck = false, miso = true;
	int bitn = 0, outbit = -1;
	uint8_t cmd = 0, in = 0, out = 0, status = 0;
	uint32_t addr = 0;
	uint64_t busy_until = 0;
	unsigned errors = 0;

	void error(const char *what, uint64_t cycle) {
		if (errors++ < 10)
			fprintf(stderr, "flash: %s, cycle %llu\n", what, (unsigned long long)cycle);
	}

	void step(bool new_csn, bool new_sck, bool mosi, uint64_t cycle) {
		if (status & 1 && cycle >= busy_until)
			status &= ~1;
		if (new_csn != csn && new_sck)
			error("SCK high as CS changes", cycle);
		if (!csn && new_csn) {   // CS rises: a program or erase starts
			if (bitn >= 32 && (cmd == 0x20 || cmd == 0xd8)) {
				if (!(status & 2))
					error("erase without WREN", cycle);
				else {
					uint32_t size = cmd == 0x20 ? 4096 : 65536;
					std::fill_n(mem.begin() + (addr & ~(size - 1) & 0xffffff), size, 0xff);
					status = 1;
					busy_until = cycle + 2000;
				}
			} else if (bitn >= 40 && cmd == 0x02) {
				status = 1;
				busy_until = cycle + 2000;
			}
			miso = true;
		}
		if (csn && !new_csn) {
			bitn = 0;
			cmd = 0;
			outbit = -1;
		}
		csn = new_csn;
		if (!csn && new_sck && !sck) {   // SCK rises: MOSI taken
			in = in << 1 | mosi;
			bitn++;
			if (bitn == 8) {
				cmd = in;
				if (status & 1 && cmd != 0x05)
					error("a command while busy", cycle);
				if (cmd == 0x06)
					status |= 2;
				else if (cmd == 0x04)
					status &= ~2;
				else if (cmd == 0x02 && !(status & 2))
					error("program without WREN", cycle);
			} else if (bitn == 16 || bitn == 24 || bitn == 32) {
				addr = (addr << 8 | in) & 0xffffff;
			} else if (bitn > 32 && bitn % 8 == 0 && cmd == 0x02 && status & 2) {
				mem[addr] &= in;
				addr = (addr & ~0xffu) | ((addr + 1) & 0xff);
			}
		}
		if (!csn && !new_sck && sck) {   // SCK falls: MISO's next bit
			if (bitn % 8 == 0) {
				if (cmd == 0x03 && bitn >= 32)
					out = mem[addr++ & 0xffffff];
				else if (cmd == 0x9f)
					out = bitn == 8 ? 0x9d : bitn == 16 ? 0x60 : 0x18;
				else if (cmd == 0x05)
					out = status;
				outbit = 7;
			}
			bool driving = (cmd == 0x03 && bitn >= 32) || ((cmd == 0x9f || cmd == 0x05) && bitn >= 8);
			miso = driving && outbit >= 0 ? out >> outbit-- & 1 : true;
		}
		sck = new_sck;
	}
};

// ----------------------------------------------------------------------------
// The SDRAM, 4 banks of 8192 rows of 512 columns of 16 bits, in soc_sdram's mode: CAS
// latency 2, read bursts of 8 that wrap within their 8 columns, single location writes.
// step() takes the command the SoC registered at a clock edge, on the pins in the cycle
// after it; dq() gives what the SDRAM drives in a cycle, a READ's first beat in the
// cycle after it, then the burst's others.
struct Sdram {
	std::vector<uint16_t> mem = std::vector<uint16_t>(1 << 24, 0);
	bool open[4] = {}, mode_set = false, pre_all = false;
	uint16_t row[4] = {};
	uint64_t act_at[4] = {}, free_at[4] = {}, ref_at = 0, last_ref = 0;
	unsigned refs = 0, errors = 0;
	std::map<uint64_t, uint16_t> reads;   // cycle -> data
	uint64_t max_ref_gap = 0;

	void error(const char *what, uint64_t cycle) {
		if (errors++ < 10)
			fprintf(stderr, "sdram: %s, cycle %llu\n", what, (unsigned long long)cycle);
	}

	void put(unsigned bank, uint16_t r, uint32_t col, uint16_t data, unsigned dqm) {
		uint16_t &w = mem[bank << 22 | r << 9 | (col & 511)];
		if (!(dqm & 1)) w = (w & 0xff00) | (data & 0xff);
		if (!(dqm & 2)) w = (w & 0x00ff) | (data & 0xff00);
	}

	// The command on the pins in cycle c, with DQ and DQM as the SoC drives them.
	void step(uint64_t c, bool cke, unsigned cmd, unsigned ba, unsigned a, unsigned dqm,
	          uint16_t dq) {
		reads.erase(reads.begin(), reads.lower_bound(c));
		if (cmd == 0x7 || cmd >= 0x8)   // NOP, or CS# high
			return;
		if (!cke)
			error("a command with CKE low", c);
		if (c < ref_at)
			error("a command within tRFC", c);
		switch (cmd) {
		case 0x3:   // ACTIVE
			if (!mode_set) error("ACTIVE before the init's end", c);
			if (open[ba]) error("ACTIVE to an open bank", c);
			if (c < free_at[ba]) error("ACTIVE within tRP or tWR+tRP", c);
			if (c - act_at[ba] < 2 && act_at[ba]) error("ACTIVE within tRC", c);
			open[ba] = true; row[ba] = a; act_at[ba] = c;
			break;
		case 0x5: case 0x4: {   // READ, WRITE
			if (!open[ba]) { error("READ or WRITE to a closed bank", c); break; }
			uint32_t col = a & 511;
			if (cmd == 0x5) {
				// CL 2 on the SDRAM's clock, half a cycle late: each beat is out
				// for the SoC's edge a cycle earlier than CL counts (soc_sdram.v).
				if (!reads.empty() && reads.rbegin()->first >= c)
					error("READ during a read burst", c);
				for (uint32_t k = 0; k < 8; k++)
					reads[c + 1 + k] = mem[ba << 22 | row[ba] << 9 | (col & ~7u) | ((col + k) & 7)];
				if (a & 0x400) { open[ba] = false; free_at[ba] = c + 9; }
			} else {
				if (!reads.empty() && reads.rbegin()->first >= c)
					error("WRITE during a read burst", c);
				put(ba, row[ba], col, dq, dqm);
				// tWR, 2 clocks, then tRP, 1
				if (a & 0x400) { open[ba] = false; free_at[ba] = c + 2 + 1; }
			}
			break;
		}
		case 0x2:   // PRECHARGE
			for (int b = 0; b < 4; b++)
				if (a & 0x400 || (unsigned)b == ba) { open[b] = false; free_at[b] = c + 1; }
			if (a & 0x400) pre_all = true;
			break;
		case 0x1:   // AUTO REFRESH
			for (int b = 0; b < 4; b++)
				if (open[b] || c < free_at[b]) error("AUTO REFRESH with a bank not idle", c);
			if (!pre_all) error("AUTO REFRESH before PRECHARGE ALL", c);
			if (mode_set && last_ref && c - last_ref > max_ref_gap) max_ref_gap = c - last_ref;
			last_ref = c;
			ref_at = c + 2;   // 66 ns
			refs++;
			break;
		case 0x0:   // LOAD MODE REGISTER
			if (refs < 2) error("LOAD MODE before two AUTO REFRESH", c);
			if (a != 0x223 || ba) error("a mode other than 0x223", c);
			mode_set = true;
			ref_at = c + 2;
			break;
		}
	}

	uint16_t dq(uint64_t c) {
		auto it = reads.find(c);
		return it == reads.end() ? 0xdead : it->second;
	}
};

// ----------------------------------------------------------------------------
// --masking: for each core, the sections where mstatus.MIE is 0, outside debug mode,
// each by where it began: the PC in decode as MIE falls, a few instructions after the
// csrc or csrrc that clears it, or a trap's entry: mepc or mcause change at the fall,
// or that PC is the trap's vector, as where one interrupt comes twice at the same
// place, such as an idle loop; mtvec is 0 until it is written, as the PC at reset is.
// Within them, the cycles an interrupt is pending and enabled, mip & mie, that MIE
// alone holds back: the time masking adds to an interrupt's latency (docs/ideas.md,
// "Masking less"). Apart from them, the sections where a source once enabled in mie is
// off there, each source by itself, as escapement-forth's ForthMask holds the external
// interrupts back, and the cycles it is pending. Debug mode ends every section. mip is
// a wire CXXRTL keeps outlined; it is evaluated only in the cycles a core masks either
// way.
struct Masking {
	struct Site {
		uint64_t sections = 0, masked = 0, longest = 0, blocked = 0, waits = 0,
		         longest_wait = 0;
	};
	struct Section {
		bool open = false, waiting = false;
		uint64_t key = 0, start = 0, wait_start = 0, masked = 0, blocked = 0;
	};
	struct Core {
		cxxrtl::debug_item *mstatus_mie, *mie, *mip, *debug_mode, *d_pc, *mepc,
		                   *mcause_irq, *mcause_code, *mtvec;
		Section all, source[32];   // by mstatus.MIE, by each bit of mie
		uint32_t last_mepc = 0, last_cause = 0, enabled = 0, open_sources = 0;
		uint64_t off = 0, off_pending = 0;   // cycles with any source off, with it pending
	};
	std::vector<Core> cores;
	std::map<std::pair<unsigned, uint64_t>, Site> sites;
	cxxrtl::debug_outline *outline = nullptr;
	static const uint64_t TRAP = 1ull << 32, SOURCE = 1ull << 33;   // its bit from 34 on

	bool find(cxxrtl::debug_items &items) {
		for (int c = 0; c < 2; c++) {
			std::string core = "cpu" + std::to_string(c) + " core ";
			Core k;
			cxxrtl::debug_item **wanted[] = {&k.mstatus_mie, &k.mie, &k.mip,
				&k.debug_mode, &k.d_pc, &k.mepc, &k.mcause_irq, &k.mcause_code,
				&k.mtvec};
			const char *names[] = {"csr_u mstatus_mie", "csr_u mie", "csr_u mip",
				"csr_u debug_mode", "d_pc", "csr_u mepc", "csr_u mcause_irq",
				"csr_u mcause_code", "csr_u mtvec_reg"};
			for (int i = 0; i < 9; i++) {
				auto it = items.table.find(core + names[i]);
				if (it == items.table.end()) {
					fprintf(stderr, "soc_sim: %s%s: no such signal\n", core.c_str(), names[i]);
					return false;
				}
				*wanted[i] = &it->second.at(0);
				if (it->second.at(0).outline)
					outline = it->second.at(0).outline;
			}
			cores.push_back(k);
		}
		return true;
	}

	static uint32_t cause(Core &k) {
		return k.mcause_irq->curr[0] << 31 | k.mcause_code->curr[0];
	}

	// Where the core goes for the trap of its mcause (hazard3_csr.v, trap_addr).
	static uint32_t vector(Core &k) {
		uint32_t mtvec = k.mtvec->curr[0];
		return (mtvec & ~3u) + (mtvec & 1 && k.mcause_irq->curr[0] ? 4 * k.mcause_code->curr[0] : 0);
	}

	void end_wait(Section &k, Site &s, uint64_t cycle) {
		if (!k.waiting)
			return;
		uint64_t n = cycle - k.wait_start;
		s.blocked += n;
		s.waits++;
		s.longest_wait = std::max(s.longest_wait, n);
		k.blocked += n;
		k.waiting = false;
	}

	void end_section(unsigned c, Section &k, uint64_t cycle) {
		if (!k.open)
			return;
		Site &s = sites[{c, k.key}];
		end_wait(k, s, cycle);
		uint64_t n = cycle - k.start;
		s.masked += n;
		s.longest = std::max(s.longest, n);
		k.masked += n;
		k.open = false;
	}

	void in_section(unsigned c, Section &k, uint64_t key, bool pending, uint64_t cycle) {
		if (!k.open) {
			k.key = key;
			k.open = true;
			k.start = cycle;
			sites[{c, key}].sections++;
		}
		if (pending && !k.waiting) {
			k.waiting = true;
			k.wait_start = cycle;
		} else if (!pending) {
			end_wait(k, sites[{c, k.key}], cycle);
		}
	}

	// After each cycle's rising edge.
	void step(uint64_t cycle) {
		bool evaluated = false;
		for (unsigned c = 0; c < cores.size(); c++) {
			Core &k = cores[c];
			uint32_t mie = k.mie->curr[0], off = k.enabled & ~mie;
			bool debug = k.debug_mode->curr[0], all = !debug && !k.mstatus_mie->curr[0];
			k.enabled |= mie;
			if (debug)
				off = 0;
			if ((all || off) && !evaluated && outline) {
				outline->eval();
				evaluated = true;
			}
			uint32_t mip = k.mip->curr[0];
			for (uint32_t b = 0, left = off | k.open_sources; b < 32 && left >> b; b++) {
				if (off >> b & 1)
					in_section(c, k.source[b], SOURCE | (uint64_t)b << 34 | k.d_pc->curr[0],
					           mip >> b & 1, cycle);
				else
					end_section(c, k.source[b], cycle);
			}
			k.open_sources = off;
			k.off += off != 0;
			k.off_pending += (mip & off) != 0;
			if (all) {
				bool trap = k.mepc->curr[0] != k.last_mepc || cause(k) != k.last_cause ||
				            (k.mtvec->curr[0] && k.d_pc->curr[0] == vector(k));
				in_section(c, k.all, trap ? TRAP | cause(k) : k.d_pc->curr[0], mip & mie,
				           cycle);
			} else {
				end_section(c, k.all, cycle);
				k.last_mepc = k.mepc->curr[0];
				k.last_cause = cause(k);
			}
		}
	}

	void print(uint64_t cycle, const Elf &elf) {
		for (unsigned c = 0; c < cores.size(); c++) {
			end_section(c, cores[c].all, cycle);
			for (Section &s : cores[c].source)
				end_section(c, s, cycle);
		}
		for (unsigned c = 0; c < cores.size(); c++) {
			const Section &all = cores[c].all;
			printf("masking core %u: %llu cycles masked, %llu of them with an interrupt "
			       "held back\n", c, (unsigned long long)all.masked,
			       (unsigned long long)all.blocked);
			if (cores[c].off)
				printf("masking core %u: %llu cycles with a source off in mie, %llu of "
				       "them with it pending\n", c, (unsigned long long)cores[c].off,
				       (unsigned long long)cores[c].off_pending);
		}
		std::vector<std::pair<std::pair<unsigned, uint64_t>, Site>> rows(sites.begin(), sites.end());
		std::sort(rows.begin(), rows.end(), [](const auto &a, const auto &b) {
			return a.second.blocked != b.second.blocked ? a.second.blocked > b.second.blocked
			                                             : a.second.masked > b.second.masked;
		});
		printf("masking core site sections masked longest held waits longest-wait\n");
		for (auto &r : rows) {
			char site[160];
			uint64_t key = r.first.second;
			std::string source =
				key & SOURCE ? "mie" + std::to_string(key >> 34) + ":" : "";
			key &= SOURCE - 1;
			if (key & TRAP) {
				uint32_t cause = (uint32_t)key;
				snprintf(site, sizeof site, "trap:%s%u", cause >> 31 ? "irq" : "exception",
				         cause & 0x7fffffff);
			} else {
				auto it = elf.code.upper_bound((uint32_t)key);
				if (it == elf.code.begin())
					snprintf(site, sizeof site, "%s0x%08x", source.c_str(), (uint32_t)key);
				else {
					--it;
					snprintf(site, sizeof site, "%s0x%08x:%s+%u", source.c_str(), (uint32_t)key,
					         it->second.c_str(), (unsigned)(key - it->first));
				}
			}
			const Site &s = r.second;
			printf("masking %u %s %llu %llu %llu %llu %llu %llu\n", r.first.first, site,
			       (unsigned long long)s.sections, (unsigned long long)s.masked,
			       (unsigned long long)s.longest, (unsigned long long)s.blocked,
			       (unsigned long long)s.waits, (unsigned long long)s.longest_wait);
		}
	}
};

bool raw_terminal = false;
int saved_flags = -1;   // stdin's, which the shell shares: O_NONBLOCK taken off again

void restore_terminal() {
	if (raw_terminal)
		tcsetattr(0, TCSANOW, &saved_terminal);
	if (saved_flags >= 0)
		fcntl(0, F_SETFL, saved_flags);
}

bool in_sram(uint32_t a, uint64_t n) {
	return a >= SRAM_BASE && (uint64_t)a - SRAM_BASE + n <= SRAM_SIZE;
}

void usage() {
	fprintf(stderr,
		"usage: soc_sim ELF [--instances N] [--cycles N] [--no-stop] [--symbol NAME]...\n"
		"               [--dump NAME WORDS]...\n"
		"               [--set NAME VALUE]... [--gpio-log FILE]\n"
		"               [--input FILE [--paced] [--input-after N]]\n"
		"               [--console] [--i2c-log] [--peek NAME]... [--peek-every N]\n"
		"               [--tick-cycles N] [--pins VALUE] [--pins-at CYCLE VALUE]...\n"
		"               [--spi-loop] [--spi-log] [--flash FILE] [--flash-busy CYCLE]\n"
		"               [--masking]\n"
		"  Runs an image of sw/edf built for the board (make -C sw/edf fpga) on the SoC.\n"
		"  With a latency image's Results, of 5 words, stops once it counts N instances\n"
		"  (default 100) and prints them; with a check's, once its marker is written.\n"
		"  --no-stop: runs to --cycles whatever Results holds, for an image whose\n"
		"  Results is no marker, as Escapement's examples (issue #2). --symbol: the\n"
		"  word at NAME, printed at the end. --dump NAME WORDS: as many words from\n"
		"  NAME, printed as \"dump NAME INDEX VALUE\". --set NAME\n"
		"  VALUE: the word at NAME written before the core starts. --gpio-log FILE: each\n"
		"  change of the GPIO, as \"CYCLE VALUE\", VALUE in hex (tools/check_gpio.py).\n"
		"  The UART's output goes to stdout. --input FILE: its bytes are sent to the UART.\n"
		"  --paced: after each CR, waits for the SoC to end a line before sending more.\n"
		"  --input-after N: nothing sent before cycle N, while the image sets the UART up.\n"
		"  --console: the keys typed are, the terminal raw; Ctrl-] ends.\n"
		"  --peek NAME: a signal, by CXXRTL's name (\"cpu1 core d_pc\"), printed\n"
		"  at the end as \"peek CYCLE NAME VALUE\", and every N cycles with\n"
		"  --peek-every N. --tick-cycles N: the timers' microsecond N cycles,\n"
		"  whatever the image sets; 150 as a Pico 2's. --pins VALUE: the levels\n"
		"  brought to the pins, which GPIO_IN reads; 0 unless given. --pins-at CYCLE\n"
		"  VALUE: the levels from that cycle on, a button pressed or let go.\n"
		"  --spi-loop: SPI0's data out wired to its data in, in place of the flash that\n"
		"  answers $9F there. --spi-log: each byte on SPI0, to stderr. --flash FILE: the\n"
		"  image core 0 boots, at 0x400000 in the flash (tools/mkflash.py); the SRAM\n"
		"  then starts at 0, the ELF giving only the symbols, and --set is refused.\n"
		"  --flash-busy CYCLE: the flash busy from the start until that cycle, as after\n"
		"  an erase a reset cut short; the ROM waits 2^20 reads of its status at most.\n"
		"  --masking: for each core, where mstatus.MIE was cleared, how long it stayed\n"
		"  so, and the cycles an enabled interrupt was pending meanwhile, as \"masking\n"
		"  CORE SITE SECTIONS MASKED LONGEST HELD WAITS LONGEST-WAIT\", by HELD; and the\n"
		"  same where a source was taken out of mie, SITE beginning with mie and its bit.\n");
	exit(2);
}

} // namespace

int main(int argc, char **argv) {
	const char *path = nullptr;
	uint64_t max_cycles = 200000000;
	unsigned instances = 100;
	std::vector<std::string> symbols;
	std::vector<std::pair<std::string, uint32_t>> dumps, sets;
	const char *input = nullptr;
	const char *gpio_log = nullptr;
	bool console = false;
	bool i2c_log = false;
	bool paced = false;
	uint64_t input_after = 0;
	std::vector<std::string> peeks;
	uint64_t peek_every = 0;
	uint32_t tick_cycles = 0;
	uint32_t pins = 0;
	const char *flash_image = nullptr;
	uint64_t flash_busy = 0;
	std::vector<std::pair<uint64_t, uint32_t>> pins_at;
	bool spi_loop = false, spi_log = false;
	bool no_stop = false, masking = false;
	for (int i = 1; i < argc; ++i) {
		std::string a = argv[i];
		if (a == "--instances" && i + 1 < argc)
			instances = strtoul(argv[++i], nullptr, 0);
		else if (a == "--cycles" && i + 1 < argc)
			max_cycles = strtoull(argv[++i], nullptr, 0);
		else if (a == "--symbol" && i + 1 < argc)
			symbols.push_back(argv[++i]);
		else if (a == "--dump" && i + 2 < argc) {
			std::string name = argv[++i];
			dumps.emplace_back(name, strtoul(argv[++i], nullptr, 0));
		}
		else if (a == "--set" && i + 2 < argc) {
			std::string name = argv[++i];
			sets.emplace_back(name, strtoul(argv[++i], nullptr, 0));
		}
		else if (a == "--gpio-log" && i + 1 < argc)
			gpio_log = argv[++i];
		else if (a == "--input" && i + 1 < argc)
			input = argv[++i];
		else if (a == "--console")
			console = true;
		else if (a == "--i2c-log")
			i2c_log = true;
		else if (a == "--paced")
			paced = true;
		else if (a == "--input-after" && i + 1 < argc)
			input_after = strtoull(argv[++i], nullptr, 0);
		else if (a == "--peek" && i + 1 < argc)
			peeks.push_back(argv[++i]);
		else if (a == "--peek-every" && i + 1 < argc)
			peek_every = strtoull(argv[++i], nullptr, 0);
		else if (a == "--tick-cycles" && i + 1 < argc)
			tick_cycles = strtoul(argv[++i], nullptr, 0);
		else if (a == "--pins" && i + 1 < argc)
			pins = strtoul(argv[++i], nullptr, 0);
		else if (a == "--flash" && i + 1 < argc)
			flash_image = argv[++i];
		else if (a == "--flash-busy" && i + 1 < argc)
			flash_busy = strtoull(argv[++i], nullptr, 0);
		else if (a == "--pins-at" && i + 2 < argc) {
			uint64_t at = strtoull(argv[++i], nullptr, 0);
			pins_at.emplace_back(at, strtoul(argv[++i], nullptr, 0));
		}
		else if (a == "--spi-loop")
			spi_loop = true;
		else if (a == "--no-stop")
			no_stop = true;
		else if (a == "--masking")
			masking = true;
		else if (a == "--spi-log")
			spi_log = true;
		else if (a[0] != '-' && !path)
			path = argv[i];
		else
			usage();
	}
	if (!path)
		usage();

	cxxrtl_design::p_soc top;
	cxxrtl::debug_items items;
	top.debug_info(&items, nullptr, "");
	Memories mem;
	if (!mem.find(items)) {
		fprintf(stderr, "soc_sim: the SRAM's memories are not where expected\n");
		return 2;
	}
	Elf elf;
	if (!elf.load(path, mem))
		return 2;
	if (flash_image) {
		if (!sets.empty())
			usage();
		for (uint32_t k = 0; k < SRAM_SIZE; k++)
			mem.write_byte(k, 0);
	}
	for (auto &s : sets) {
		auto it = elf.symbols.find(s.first);
		if (it == elf.symbols.end() || !in_sram(it->second, 4)) {
			fprintf(stderr, "soc_sim: %s: not a symbol in SRAM\n", s.first.c_str());
			return 2;
		}
		for (int k = 0; k < 4; k++)
			mem.write_byte(it->second - SRAM_BASE + k, s.second >> 8 * k);
	}
	Serial serial;
	serial.paced = paced;
	auto ibrd = items.table.find("uart ibrd"), fbrd = items.table.find("uart fbrd");
	if (ibrd != items.table.end() && fbrd != items.table.end()) {
		serial.ibrd = &ibrd->second.at(0);
		serial.fbrd = &fbrd->second.at(0);
	}
	if (input) {
		std::ifstream f(input, std::ios::binary);
		if (!f) {
			fprintf(stderr, "soc_sim: %s: cannot read it\n", input);
			return 2;
		}
		serial.to_soc.assign(std::istreambuf_iterator<char>(f), {});
	}
	if (console) {
		if (isatty(0) && tcgetattr(0, &saved_terminal) == 0) {
			struct termios raw = saved_terminal;
			raw.c_lflag &= ~(ICANON | ECHO | ISIG | IEXTEN);
			raw.c_iflag &= ~(IXON | ICRNL);
			raw.c_cc[VMIN] = 0;
			raw.c_cc[VTIME] = 0;
			tcsetattr(0, TCSANOW, &raw);
			raw_terminal = true;
		}
		saved_flags = fcntl(0, F_GETFL);
		fcntl(0, F_SETFL, saved_flags | O_NONBLOCK);
		atexit(restore_terminal);
	}
	setvbuf(stdout, nullptr, _IONBF, 0);
	// Results of 5 words: a latency image's (Escapement's LatencyPico2). Any other size:
	// a check's, its first word a marker written last, at which the run stops. With
	// --no-stop, neither stops the run: Escapement's examples count in Results from
	// their first instances, its first word no marker (issue #2).
	bool has_results = elf.symbols.count("Results");
	bool latency = has_results && elf.sizes["Results"] == 20;
	bool marked = has_results && !latency && !no_stop;
	uint32_t results = has_results ? elf.symbols["Results"] : 0;
	if (has_results && !in_sram(results, latency ? 20 : 4)) {
		fprintf(stderr, "soc_sim: Results is not in the SRAM\n");
		return 2;
	}

	// A falling edge of rst_n for the asynchronous resets, then a few cycles for the
	// synchronisers before the core leaves its reset.
	top.p_pins.set<uint32_t>(pins);
	top.p_rst__n.set<bool>(true);
	top.step();
	top.p_rst__n.set<bool>(false);
	top.step();
	for (int k = 0; k < 2; k++) {
		top.p_clk.set<bool>(true);
		top.step();
		top.p_clk.set<bool>(false);
		top.step();
	}
	top.p_rst__n.set<bool>(true);
	top.step();

	FILE *gpio_file = nullptr;
	if (gpio_log && !(gpio_file = fopen(gpio_log, "w"))) {
		fprintf(stderr, "soc_sim: %s: cannot write it\n", gpio_log);
		return 2;
	}
	uint32_t gpio = 0;

	// --peek NAME: a signal of the design, by CXXRTL's name for it ("cpu1 core d_pc"),
	// printed at the end, and every --peek-every cycles if given.
	std::vector<std::pair<std::string, cxxrtl::debug_item *>> peeked;
	for (auto &name : peeks) {
		auto it = items.table.find(name);
		if (it == items.table.end()) {
			fprintf(stderr, "soc_sim: %s: no such signal\n", name.c_str());
			return 2;
		}
		peeked.emplace_back(name, &it->second.at(0));
	}
	auto print_peeks = [&](uint64_t at) {
		for (auto &pk : peeked) {
			printf("peek %llu %s", (unsigned long long)at, pk.first.c_str());
			for (size_t c = (pk.second->width + 31) / 32; c-- > 0;)
				printf(" %08x", pk.second->curr[c]);
			printf("\n");
		}
	};

	// --tick-cycles N: the microsecond of TIMER0 and of the watchdog N cycles, whatever
	// the image writes in their TICKS generators: 150, the cycles of a Pico 2's
	// microsecond, gives an image the time its code has there.
	std::vector<cxxrtl::debug_item *> ticks;
	if (tick_cycles) {
		if (tick_cycles > 511) {
			fprintf(stderr, "soc_sim: --tick-cycles: 511 at most\n");
			return 2;
		}
		for (const char *name : {"timer0 cycles", "wd cycles"}) {
			auto it = items.table.find(name);
			if (it == items.table.end() || !it->second.at(0).next) {
				fprintf(stderr, "soc_sim: %s: not a register of the design\n", name);
				return 2;
			}
			ticks.push_back(&it->second.at(0));
		}
	}

	Flash flash;
	if (flash_image) {
		std::ifstream f(flash_image, std::ios::binary);
		std::vector<char> bytes((std::istreambuf_iterator<char>(f)), {});
		if (!f.good() && !f.eof()) {
			fprintf(stderr, "soc_sim: %s: cannot read it\n", flash_image);
			return 2;
		}
		if (bytes.empty() || bytes.size() > (1u << 24) - 0x400000) {
			fprintf(stderr, "soc_sim: %s: empty, or past the flash's end\n", flash_image);
			return 2;
		}
		std::copy(bytes.begin(), bytes.end(), flash.mem.begin() + 0x400000);
	}
	if (flash_busy) {
		flash.status = 1;
		flash.busy_until = flash_busy;
	}
	Sdram sdram;
	Masking mask;
	if (masking && !mask.find(items))
		return 2;

	Bus buses[2] = {Bus(0), Bus(1)};
	buses[0].log = buses[1].log = i2c_log;
	SpiId spi_id;
	spi_id.log = spi_log;
	uint64_t cycle = 0;
	bool quit = false;
	for (; cycle < max_cycles && !quit; ++cycle) {
		top.p_uart__rx.set<bool>(cycle < input_after || serial.rx());
		{
			uint32_t scl_low = top.p_i2c__scl__low.get<uint32_t>();
			uint32_t sda_low = top.p_i2c__sda__low.get<uint32_t>();
			uint32_t scl_in = 0, sda_in = 0;
			double us = cycle * 1000.0 / SOC_KHZ;
			for (int b = 0; b < 2; b++) {
				bool scl = !(scl_low >> b & 1);
				bool sda = !(sda_low >> b & 1) && !buses[b].sda_low;
				buses[b].step(scl, sda, us);
				sda = !(sda_low >> b & 1) && !buses[b].sda_low;
				scl_in |= (uint32_t)scl << b;
				sda_in |= (uint32_t)sda << b;
			}
			top.p_i2c__scl__in.set<uint32_t>(scl_in);
			top.p_i2c__sda__in.set<uint32_t>(sda_in);
		}
		top.p_flash__miso.set<bool>(flash.miso);
		top.p_sdram__dq__i.set<uint16_t>(sdram.dq(cycle));
		for (auto &change : pins_at)
			if (change.first == cycle)
				top.p_pins.set<uint32_t>(change.second);
		{
			bool mosi = top.p_spi__tx.get<bool>(), csn = top.p_spi__csn.get<bool>();
			spi_id.step(top.p_spi__sck.get<bool>(), csn, mosi);
			top.p_spi__rx.set<bool>(spi_loop ? mosi : csn || spi_id.miso);
		}
		top.p_clk.set<bool>(true);
		top.step();
		top.p_clk.set<bool>(false);
		top.step();
		flash.step(top.p_flash__csn.get<bool>(), top.p_flash__sck.get<bool>(),
		           top.p_flash__mosi.get<bool>(), cycle);
		sdram.step(cycle + 1, top.p_sdram__cke.get<bool>(),
		           (top.p_sdram__csn.get<bool>() << 3) | (top.p_sdram__rasn.get<bool>() << 2) |
		           (top.p_sdram__casn.get<bool>() << 1) | top.p_sdram__wen.get<bool>(),
		           top.p_sdram__ba.get<uint32_t>(), top.p_sdram__a.get<uint32_t>(),
		           top.p_sdram__dqm.get<uint32_t>(),
		           top.p_sdram__dq__oe.get<bool>() ? top.p_sdram__dq__o.get<uint16_t>() : 0xbeef);
		if (masking)
			mask.step(cycle);
		if (gpio_file && top.p_gpio.get<uint32_t>() != gpio) {
			gpio = top.p_gpio.get<uint32_t>();
			fprintf(gpio_file, "%llu %08x\n", (unsigned long long)cycle, gpio);
		}
		int byte = serial.tx(top.p_uart__tx.get<bool>());
		if (byte >= 0)
			putchar(byte);
		if (console && (cycle & 0x3ff) == 0) {
			uint8_t keys[64];
			ssize_t n = read(0, keys, sizeof keys);
			for (ssize_t k = 0; k < n; k++) {
				if (keys[k] == 0x1d)               // Ctrl-]
					quit = true;
				else
					serial.to_soc.push_back(keys[k]);
			}
		}
		for (auto *t : ticks)
			if (t->curr[0] != 0 && t->curr[0] != tick_cycles)
				t->curr[0] = t->next[0] = tick_cycles;
		if (peek_every && cycle % peek_every == 0)
			print_peeks(cycle);
		if (latency && !no_stop && (cycle & 0xffff) == 0 &&
		    mem.word(results - SRAM_BASE) >= instances)
			break;
		if (marked && (cycle & 0xffff) == 0 && mem.word(results - SRAM_BASE) != 0)
			break;
	}

	restore_terminal();
	if (gpio_file)
		fclose(gpio_file);
	if (sdram.max_ref_gap > (uint64_t)SOC_KHZ * 78 / 10000)
		sdram.error("refreshes further apart than 7.8 us", cycle);
	if (flash.errors || sdram.errors)
		fprintf(stderr, "soc_sim: the flash's model counted %u errors, the SDRAM's %u\n",
			flash.errors, sdram.errors);
	if (console)
		printf("\n");
	printf("%llu cycles\n", (unsigned long long)cycle);
	print_peeks(cycle);
	if (masking)
		mask.print(cycle, elf);
	for (auto &name : symbols) {
		auto it = elf.symbols.find(name);
		if (it == elf.symbols.end() || !in_sram(it->second, 4))
			printf("%s: not a symbol in SRAM\n", name.c_str());
		else
			printf("%s: %u\n", name.c_str(), mem.word(it->second - SRAM_BASE));
	}
	for (auto &d : dumps) {
		auto it = elf.symbols.find(d.first);
		if (it == elf.symbols.end() || !in_sram(it->second, 4ull * d.second)) {
			printf("%s: not an array of %u words in SRAM\n", d.first.c_str(), d.second);
			continue;
		}
		for (uint32_t k = 0; k < d.second; k++)
			printf("dump %s %u 0x%08x\n", d.first.c_str(), k,
				mem.word(it->second - SRAM_BASE + 4 * k));
	}
	if (flash.errors || sdram.errors)
		return 3;
	if (latency) {
		uint32_t r = results - SRAM_BASE;
		uint32_t count = mem.word(r), sum = mem.word(r + 4), min = mem.word(r + 8);
		uint32_t max = mem.word(r + 12), last = mem.word(r + 16);
		printf("Results: Count %u, Sum %u, Min %u, Max %u, Last %u", count, sum, min, max,
			last);
		if (count > 10)
			printf(", mean %.1f over the %u after the first ten", (double)sum / (count - 10),
				count - 10);
		printf("\n");
		return count >= instances ? 0 : 1;
	}
	return 0;
}
