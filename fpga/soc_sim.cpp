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

#include "dut.cpp"

// The SoC's clock, in kHz, from fpga/clock.mk: the I2C devices' time in microseconds.
#ifndef SOC_KHZ
#define SOC_KHZ 12500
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
	std::map<std::string, uint32_t> symbols;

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
			if (memsz == 0)
				continue;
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
					symbols[(const char *)&bytes[name]] = u32(e + 4);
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
				if (out == '\n')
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
		"usage: soc_sim ELF [--instances N] [--cycles N] [--symbol NAME]... [--dump NAME WORDS]...\n"
		"               [--set NAME VALUE]... [--gpio-log FILE]\n"
		"               [--input FILE [--paced] [--input-after N]]\n"
		"               [--console] [--i2c-log] [--peek NAME]... [--peek-every N]\n"
		"               [--tick-cycles N] [--pins VALUE]\n"
		"  Runs an image of sw/edf built for the board (make -C sw/edf fpga) on the SoC.\n"
		"  With an image that has Results, stops once it counts N instances (default 100)\n"
		"  and prints them. --symbol: the word at NAME, printed at the end. --dump NAME\n"
		"  WORDS: as many words from NAME, printed as \"dump NAME INDEX VALUE\". --set NAME\n"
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
		"  brought to the pins, which GPIO_IN reads; 0 unless given.\n");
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
	bool latency = elf.symbols.count("Results");
	uint32_t results = latency ? elf.symbols["Results"] : 0;
	if (latency && !in_sram(results, 20)) {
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

	Bus buses[2] = {Bus(0), Bus(1)};
	buses[0].log = buses[1].log = i2c_log;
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
		top.p_clk.set<bool>(true);
		top.step();
		top.p_clk.set<bool>(false);
		top.step();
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
		if (latency && (cycle & 0xffff) == 0 && mem.word(results - SRAM_BASE) >= instances)
			break;
	}

	restore_terminal();
	if (gpio_file)
		fclose(gpio_file);
	if (console)
		printf("\n");
	printf("%llu cycles\n", (unsigned long long)cycle);
	print_peeks(cycle);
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
