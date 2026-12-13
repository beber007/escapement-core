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
// time its DIV register sets. With --console the terminal is raw: each key is sent as it
// is typed, Ctrl-C included, and Ctrl-] ends the simulation.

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

namespace {

const uint32_t SRAM_BASE = 0x20000000, SRAM_SIZE = 64 * 1024;

struct Memories {
	// The four byte lanes of each copy, as CXXRTL's debug items give them.
	std::vector<cxxrtl::debug_item> lanes[2][4];

	bool find(cxxrtl::debug_items &items) {
		for (auto &entry : items.table) {
			const std::string &name = entry.first;
			if (entry.second.at(0).type != cxxrtl::debug_item::MEMORY)
				continue;
			int copy = name.find("copy_i") != std::string::npos ? 0 :
				name.find("copy_d") != std::string::npos ? 1 : -1;
			size_t lane = name.find("lane[");
			if (copy < 0 || lane == std::string::npos)
				continue;
			int b = name[lane + 5] - '0';
			if (b >= 0 && b < 4)
				lanes[copy][b] = entry.second;
		}
		for (auto &copy : lanes)
			for (auto &lane : copy)
				if (lane.size() != 1 || lane[0].depth * 4 != SRAM_SIZE)
					return false;
		return true;
	}

	void write_byte(uint32_t off, uint8_t v) {
		for (auto &copy : lanes)
			copy[off & 3][0].curr[off >> 2] = v;
	}

	uint32_t word(uint32_t off) {
		uint32_t v = 0;
		for (int b = 0; b < 4; b++)
			v |= (lanes[1][b][0].curr[off >> 2] & 0xff) << 8 * b;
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

// The far end of the UART's lines: a byte at a time, each bit for the cycles the DIV
// register gives, read from the design each time a byte starts.
struct Serial {
	cxxrtl::debug_item *div = nullptr;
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

	uint32_t bit_cycles() {
		return div ? (div->curr[0] & 0xffff) + 1 : 109;
	}

	// The level to drive on the SoC's rx for this cycle.
	bool rx() {
		if (bit < 0) {
			if (to_soc.empty())
				return true;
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

void restore_terminal() {
	if (raw_terminal)
		tcsetattr(0, TCSANOW, &saved_terminal);
}

bool in_sram(uint32_t a, uint64_t n) {
	return a >= SRAM_BASE && (uint64_t)a - SRAM_BASE + n <= SRAM_SIZE;
}

void usage() {
	fprintf(stderr,
		"usage: soc_sim ELF [--instances N] [--cycles N] [--symbol NAME]... [--dump NAME WORDS]...\n"
		"               [--input FILE] [--console]\n"
		"  Runs an image of sw/edf built for the board (make -C sw/edf fpga) on the SoC.\n"
		"  With an image that has Results, stops once it counts N instances (default 100)\n"
		"  and prints them. --symbol: the word at NAME, printed at the end. --dump NAME\n"
		"  WORDS: as many words from NAME, printed as \"dump NAME INDEX VALUE\".\n"
		"  The UART's output goes to stdout. --input FILE: its bytes are sent to the UART.\n"
		"  --console: the keys typed are, the terminal raw; Ctrl-] ends.\n");
	exit(2);
}

} // namespace

int main(int argc, char **argv) {
	const char *path = nullptr;
	uint64_t max_cycles = 200000000;
	unsigned instances = 100;
	std::vector<std::string> symbols;
	std::vector<std::pair<std::string, uint32_t>> dumps;
	const char *input = nullptr;
	bool console = false;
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
		else if (a == "--input" && i + 1 < argc)
			input = argv[++i];
		else if (a == "--console")
			console = true;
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
	Serial serial;
	auto div = items.table.find("uart div");
	if (div != items.table.end())
		serial.div = &div->second.at(0);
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
			atexit(restore_terminal);
		}
		fcntl(0, F_SETFL, fcntl(0, F_GETFL) | O_NONBLOCK);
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

	uint64_t cycle = 0;
	bool quit = false;
	for (; cycle < max_cycles && !quit; ++cycle) {
		top.p_uart__rx.set<bool>(serial.rx());
		top.p_clk.set<bool>(true);
		top.step();
		top.p_clk.set<bool>(false);
		top.step();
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
		if (latency && (cycle & 0xffff) == 0 && mem.word(results - SRAM_BASE) >= instances)
			break;
	}

	restore_terminal();
	if (console)
		printf("\n");
	printf("%llu cycles\n", (unsigned long long)cycle);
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
