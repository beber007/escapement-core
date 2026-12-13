// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The SoC of the board (soc.v), simulated whole by CXXRTL: an image of sw/edf, built
// for the board's SRAM (make -C sw/edf fpga), is written into both copies of its SRAM,
// the core started at 0x20000000, and the results printed as sim/rp2350's tb prints
// them, so that tools/check_edf.py reads them. The debug module is in, idle. Every cycle
// counted here should be the board's, and sim/rp2350's tb-edfw --no-contention's.

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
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

bool in_sram(uint32_t a, uint64_t n) {
	return a >= SRAM_BASE && (uint64_t)a - SRAM_BASE + n <= SRAM_SIZE;
}

void usage() {
	fprintf(stderr,
		"usage: soc_sim ELF [--instances N] [--cycles N] [--symbol NAME]... [--dump NAME WORDS]...\n"
		"  Runs an image of sw/edf built for the board (make -C sw/edf fpga) on the SoC.\n"
		"  With an image that has Results, stops once it counts N instances (default 100)\n"
		"  and prints them. --symbol: the word at NAME, printed at the end. --dump NAME\n"
		"  WORDS: as many words from NAME, printed as \"dump NAME INDEX VALUE\".\n");
	exit(2);
}

} // namespace

int main(int argc, char **argv) {
	const char *path = nullptr;
	uint64_t max_cycles = 200000000;
	unsigned instances = 100;
	std::vector<std::string> symbols;
	std::vector<std::pair<std::string, uint32_t>> dumps;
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
	for (; cycle < max_cycles; ++cycle) {
		top.p_clk.set<bool>(true);
		top.step();
		top.p_clk.set<bool>(false);
		top.step();
		if (latency && (cycle & 0xffff) == 0 && mem.word(results - SRAM_BASE) >= instances)
			break;
	}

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
