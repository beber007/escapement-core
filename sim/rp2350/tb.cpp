// Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
//
// The bus and the peripherals of the RP2350 around one Hazard3 core (tb.v), as much of
// them as an Escapement image started in SRAM touches: SRAM, SIO, and on the APB bridge
// XOSC, CLOCKS, RESETS, PLL_SYS, TICKS and TIMER0. Every other peripheral register is
// plain storage, and each address of it is reported once.
//
// Facts from the RP2350 datasheet (release 9, built 2026-11-19, f6dffdf503a8):
// - SRAM and SIO take zero wait states (2.1, 2.2.6); an APB access takes at least three
//   cycles to read and four to write (2.1.4): the wait states are options, to calibrate.
// - Each APB register has aliases: +0x1000 XOR, +0x2000 set, +0x3000 clear (2.1.3).
// - TIMER0 counts the ticks of TICKS' TIMER0 generator, which divides clk_ref (8.5,
//   12.8); its alarms 0 to 3 raise TIMER0_IRQ_0 to 3, the IRQs 0 to 3 (3.2).
//
// The simulated clock is clk_sys. Before the image moves clk_sys onto PLL_SYS it runs on
// clk_ref, the 12 MHz crystal; after, at 150 MHz: clk_ref advances 12 cycles per 150.

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <map>
#include <set>
#include <string>
#include <vector>

#include "dut.cpp"

namespace {

const uint32_t SRAM_BASE = 0x20000000, SRAM_SIZE = 520 * 1024;
uint32_t last_fetch = 0;   // for the reports of unmodelled registers
unsigned long long now = 0;

struct Options {
	const char *elf = nullptr;
	uint64_t max_cycles = 200000000;
	unsigned instances = 100;
	int apb_read_waits = 2, apb_write_waits = 3;
	uint64_t trace = 0, trace_from = 0;   // the cycles whose transfers are printed
	std::vector<std::string> symbols;     // words of SRAM printed at the end
	std::vector<std::pair<std::string, uint32_t>> dumps;   // --dump: arrays printed at the end
	bool contention = true;               // the I and D ports share the SRAM banks
	const char *profile_until = nullptr;  // --profile: the symbol that closes a window
	unsigned profile_window = 11;         // the window printed, counted from 1
};

struct Request {
	bool valid = false, write = false, excl = false;
	uint32_t addr = 0;
	unsigned size = 0;
};

struct Port {
	Request dph;      // the transfer in its data phase
	int waits = 0;    // wait states it has left
};

struct Soc {
	std::vector<uint8_t> sram = std::vector<uint8_t>(SRAM_SIZE);
	// CLK_SYS_CTRL out of reset: SRC 1, the auxiliary mux, on AUXSRC 2, the ring
	// oscillator (datasheet, CLK_SYS_CTRL), which the image clears with a read-modify-write.
	std::map<uint32_t, uint32_t> regs = {{0x4001003c, 0x41}};
	std::set<uint32_t> reported;
	bool reservation = false;
	uint32_t reservation_addr = 0;

	// TIMER0
	uint64_t us = 0;
	uint32_t alarm[4] = {0, 0, 0, 0}, armed = 0, intr = 0, inte = 0, intf = 0;
	uint32_t timehr_latch = 0;
	uint32_t softirq = 0;   // SIO RISCV_SOFTIRQ: bit 0 core 0's MIP.MSIP, bit 1 core 1's
	// clk_ref against clk_sys, in 150ths of a clk_sys cycle at 150 MHz.
	unsigned ref_phase = 0, tick_phase = 0;

	uint32_t reg(uint32_t a) { auto it = regs.find(a); return it == regs.end() ? 0 : it->second; }

	bool sys_on_pll() { return (reg(0x4001003c) & 1) && ((reg(0x4001003c) >> 5 & 7) == 0); }

	void clock() {
		// clk_ref ticks 12 times per 150 clk_sys cycles on the PLL, once per cycle on clk_ref.
		ref_phase += sys_on_pll() ? 12 : 150;
		while (ref_phase >= 150) {
			ref_phase -= 150;
			uint32_t ctrl = reg(0x40108018), cycles = reg(0x4010801c) & 0x1ff;
			if ((ctrl & 1) && cycles && ++tick_phase >= cycles) {
				tick_phase = 0;
				++us;
				for (int n = 0; n < 4; ++n)
					if ((armed >> n & 1) && alarm[n] == (uint32_t)us) {
						armed &= ~(1u << n);
						intr |= 1u << n;
					}
			}
		}
	}

	uint32_t timer_irqs() { return (intr | intf) & inte & 0xf; }

	// The datasheet defines the aliases for writes (2.1.3); a read of one is taken here as
	// a read of the register.
	uint32_t apb_read(uint32_t a) {
		a &= ~0x3000u;
		switch (a) {
		case 0x40048004: {                                               // XOSC STATUS
			uint32_t ctrl = reg(0x40048000);
			// CTRL is stored as written, an invalid code included, where the chip keeps
			// the previous one: Escapement writes valid codes.
			bool on = (ctrl >> 12 & 0xfff) == 0xfab;                     // CTRL.ENABLE
			return (on ? 1u << 31 | 1u << 12 : 0) | (ctrl & 3);          // STABLE, ENABLED
		}
		case 0x40010038: return 1u << (reg(0x40010030) & 3);             // CLK_REF_SELECTED
		case 0x40010044: return 1u << (reg(0x4001003c) & 1);             // CLK_SYS_SELECTED
		case 0x40020008: return ~reg(0x40020000) & 0x1fffffff;           // RESET_DONE
		case 0x40050000: return 1u << 31 | (reg(a) & 0x13f);             // PLL CS: LOCK
		case 0x400b0008: return timehr_latch;                            // TIMEHR
		case 0x400b000c: timehr_latch = us >> 32; return (uint32_t)us;   // TIMELR
		case 0x400b0010: case 0x400b0014: case 0x400b0018: case 0x400b001c:
			return alarm[(a - 0x400b0010) / 4];
		case 0x400b0020: return armed;
		case 0x400b0024: return us >> 32;                                // TIMERAWH
		case 0x400b0028: return (uint32_t)us;                            // TIMERAWL
		case 0x400b003c: return intr;
		case 0x400b0040: return inte;
		case 0x400b0044: return intf;
		case 0x400b0048: return timer_irqs();
		}
		if (!regs.count(a))
			report(a, "read");
		return reg(a);
	}

	void apb_write(uint32_t a, uint32_t v) {
		uint32_t base = a & ~0x3000u;
		unsigned op = a >> 12 & 3;
		uint32_t old = apb_peek(base);
		uint32_t nv = op == 0 ? v : op == 1 ? old ^ v : op == 2 ? old | v : old & ~v;
		switch (base) {
		case 0x400b0010: case 0x400b0014: case 0x400b0018: case 0x400b001c: {
			int n = (base - 0x400b0010) / 4;
			alarm[n] = nv;
			armed |= 1u << n;
			return;
		}
		case 0x400b0020: armed &= ~v; return;                            // ARMED: write 1 to disarm
		case 0x400b003c: intr &= ~v; return;                             // INTR: write 1 to clear
		case 0x400b0040: inte = nv & 0xf; return;
		case 0x400b0044: intf = nv & 0xf; return;
		case 0x400b0000: case 0x400b0004: return;                        // TIMEHW, TIMELW: unused
		}
		if (!regs.count(base) && !known(base))
			report(base, "write");
		regs[base] = nv;
	}

	// The value an alias operates on: what the register holds, timer state included.
	uint32_t apb_peek(uint32_t a) {
		switch (a) {
		case 0x400b0010: case 0x400b0014: case 0x400b0018: case 0x400b001c:
			return alarm[(a - 0x400b0010) / 4];
		case 0x400b0040: return inte;
		case 0x400b0044: return intf;
		}
		return reg(a);
	}

	// The blocks modelled as storage that the models above read: XOSC, CLOCKS, RESETS,
	// PLL_SYS and TICKS, each at its base (datasheet, 2.2). WATCHDOG too, which an image
	// only disarms, and which the bench never arms.
	static bool known(uint32_t a) {
		uint32_t block = a & ~0x7fffu;
		return block == 0x40048000 || block == 0x40010000 || block == 0x40020000
			|| block == 0x40050000 || block == 0x40108000 || block == 0x400d8000;
	}

	void report(uint32_t a, const char *what) {
		if (reported.insert(a).second)
			fprintf(stderr, "tb: %s of an unmodelled register, 0x%08x (cycle %llu, fetching 0x%08x)\n",
				what, a, now, last_fetch);
	}

	int waits(const Request &r, const Options &o) {
		if ((r.addr >> 28) == 4)
			return r.write ? o.apb_write_waits : o.apb_read_waits;
		return 0;
	}

	// One transfer, at the end of its data phase. Returns the read data.
	//
	// The global exclusive monitor, for its one PE here (datasheet, 2.1.6): a granule of
	// 16 bytes, one reservation, set only by an exclusive read on SRAM. Any exclusive
	// write clears it, as does an exclusive read elsewhere; a plain write by the same PE
	// does not. Outside SRAM every exclusive access fails, and its write is not
	// suppressed; in SRAM a failing exclusive write is. The sizes of the read and the
	// write are not compared, as 2.1.6 asks: Hazard3 makes only word exclusives.
	uint32_t access(const Request &r, uint32_t wdata, bool &exokay) {
		unsigned n = 1u << r.size;
		bool in_sram = r.addr >= SRAM_BASE && r.addr - SRAM_BASE <= SRAM_SIZE - n;
		uint32_t granule = r.addr & ~15u;
		exokay = false;
		if (r.excl && !r.write) {
			exokay = in_sram;
			reservation = in_sram;
			reservation_addr = granule;
		}
		else if (r.excl) {
			exokay = in_sram && reservation && reservation_addr == granule;
			reservation = false;
			if (in_sram && !exokay)
				return 0;
		}
		if (r.addr >= SRAM_BASE && r.addr - SRAM_BASE <= SRAM_SIZE - n) {
			uint32_t off = r.addr - SRAM_BASE, lane = r.addr & 3;
			if (r.write) {
				for (unsigned i = 0; i < n; ++i)
					sram[off + i] = wdata >> (8 * (lane + i)) & 0xff;
				return 0;
			}
			uint32_t word = 0, w = off & ~3u;
			for (unsigned i = 0; i < 4; ++i)
				word |= (uint32_t)sram[w + i] << (8 * i);
			return word;
		}
		if ((r.addr >> 28) == 4) {
			if (r.size != 2)
				report(r.addr, "narrow access");
			if (r.write)
				apb_write(r.addr, wdata);
			else
				return apb_read(r.addr);
			return 0;
		}
		if ((r.addr >> 28) == 0xd) {
			if (r.addr == 0xd0000000 && !r.write)
				return 0;                                                // CPUID: core 0
			if (r.addr == 0xd00001a0) {                                  // RISCV_SOFTIRQ (3.1.11)
				if (!r.write)
					return softirq | softirq << 8;
				softirq = (softirq & ~(wdata >> 8 & 3)) | (wdata & 3);   // a set wins
				return 0;
			}
			if (r.write)
				regs[r.addr] = wdata;
			else if (!regs.count(r.addr))
				report(r.addr, "read");
			return reg(r.addr);
		}
		report(r.addr, r.write ? "write" : "read");
		return 0;
	}
};

struct Elf {
	std::vector<uint8_t> bytes;
	std::map<std::string, uint32_t> symbols;

	static bool fail(const char *path, const char *why) {
		fprintf(stderr, "tb: %s: %s\n", path, why);
		return false;
	}

	bool load(const char *path, Soc &soc) {
		std::ifstream f(path, std::ios::binary);
		bytes.assign(std::istreambuf_iterator<char>(f), {});
		if (bytes.size() < 52 || memcmp(bytes.data(), "\177ELF\1\1", 6))
			return fail(path, "not a 32-bit little-endian ELF");
		auto fits = [&](uint64_t o, uint64_t n) { return o + n <= bytes.size(); };
		auto u16 = [&](uint64_t o) { uint16_t v = 0; if (fits(o, 2)) memcpy(&v, &bytes[o], 2); return v; };
		auto u32 = [&](uint64_t o) { uint32_t v = 0; if (fits(o, 4)) memcpy(&v, &bytes[o], 4); return v; };
		// The core starts at its RESET_VECTOR, not at the ELF's entry: refuse any other
		// entry, and an image for the Arm cores, which builds by default.
		if (u16(18) != 243)                                              // EM_RISCV
			return fail(path, "not a RISC-V image (build it with ARCH=riscv)");
		if (u32(24) != SRAM_BASE)
			return fail(path, "its entry is not 0x20000000, where the bench starts the core");
		uint32_t phoff = u32(28), shoff = u32(32);
		unsigned phnum = u16(44), shnum = u16(48);
		for (unsigned i = 0; i < phnum; ++i) {
			uint64_t p = phoff + 32ull * i;
			if (!fits(p, 32))
				return fail(path, "a program header lies past its end");
			if (u32(p) != 1)
				continue;
			uint32_t off = u32(p + 4), paddr = u32(p + 12), filesz = u32(p + 16);
			if (filesz == 0)
				continue;
			if (!fits(off, filesz))
				return fail(path, "a segment lies past its end");
			if (paddr < SRAM_BASE || (uint64_t)paddr - SRAM_BASE + filesz > SRAM_SIZE) {
				fprintf(stderr, "tb: segment at 0x%08x is not in SRAM\n", paddr);
				return false;
			}
			memcpy(&soc.sram[paddr - SRAM_BASE], &bytes[off], filesz);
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

// The SRAM bank of an address, 0 to 9, or -1 outside SRAM.
int sram_bank(uint32_t a) {
	if (a < SRAM_BASE || a - SRAM_BASE >= SRAM_SIZE)
		return -1;
	uint32_t off = a - SRAM_BASE;
	if (off >= 0x80000)
		return 8 + (off - 0x80000) / 0x1000;
	return (off >> 18) * 4 + (off >> 2 & 3);
}

uint32_t sram_word(Soc &soc, uint32_t addr) {
	uint32_t v;
	memcpy(&v, &soc.sram[addr - SRAM_BASE], 4);
	return v;
}

void usage() {
	fprintf(stderr,
		"usage: tb ELF [--instances N] [--cycles N] [--apb-waits READ WRITE]\n"
		"          [--trace-from CYCLE] [--trace CYCLES] [--symbol NAME]... [--dump NAME WORDS]...\n"
		"          [--no-contention]\n"
		"  Runs an Escapement image built for the Hazard3 cores of the RP2350 (ARCH=riscv),\n"
		"  started at its entry in SRAM. With an image that has Results, as LatencyPico2 and\n"
		"  SuspendPico2, stops once it counts N instances (default 100) and prints it. --apb-waits: the wait states of an APB\n"
		"  read and write (default 2 3). --trace: the transfers of those cycles. --symbol:\n"
		"  the word at NAME, a symbol in SRAM, printed at the end. --dump NAME WORDS: as many\n"
		"  words from NAME, printed as \"dump NAME INDEX VALUE\". --no-contention: the core's\n"
		"  instruction and data ports never wait for each other on an SRAM bank.\n"
		"  --profile SYMBOL N: the PC in decode at each cycle of the Nth window from an\n"
		"  alarm of TIMER0 to the decode of SYMBOL, printed as \"profile CYCLE PC\".\n");
	exit(2);
}

} // namespace

int main(int argc, char **argv) {
	Options o;
	for (int i = 1; i < argc; ++i) {
		std::string a = argv[i];
		if (a == "--instances" && i + 1 < argc)
			o.instances = strtoul(argv[++i], nullptr, 0);
		else if (a == "--profile" && i + 2 < argc) {
			o.profile_until = argv[++i];
			o.profile_window = strtoul(argv[++i], nullptr, 0);
		}
		else if (a == "--no-contention")
			o.contention = false;
		else if (a == "--symbol" && i + 1 < argc)
			o.symbols.push_back(argv[++i]);
		else if (a == "--dump" && i + 2 < argc) {
			std::string name = argv[++i];
			o.dumps.emplace_back(name, strtoul(argv[++i], nullptr, 0));
		}
		else if (a == "--trace-from" && i + 1 < argc)
			o.trace_from = strtoull(argv[++i], nullptr, 0);
		else if (a == "--trace" && i + 1 < argc)
			o.trace = strtoull(argv[++i], nullptr, 0);
		else if (a == "--cycles" && i + 1 < argc)
			o.max_cycles = strtoull(argv[++i], nullptr, 0);
		else if (a == "--apb-waits" && i + 2 < argc) {
			o.apb_read_waits = atoi(argv[++i]);
			o.apb_write_waits = atoi(argv[++i]);
		}
		else if (a[0] != '-' && !o.elf)
			o.elf = argv[i];
		else
			usage();
	}
	if (!o.elf)
		usage();

	Soc soc;
	Elf elf;
	if (!elf.load(o.elf, soc)) {
		fprintf(stderr, "tb: cannot load %s\n", o.elf);
		return 2;
	}
	bool latency = elf.symbols.count("Results");
	uint32_t results = latency ? elf.symbols["Results"] : 0;
	if (latency && (results < SRAM_BASE || results - SRAM_BASE > SRAM_SIZE - 20)) {
		fprintf(stderr, "tb: Results, at 0x%08x, is not in SRAM\n", results);
		return 2;
	}

	cxxrtl_design::p_tb top;
	Port pi, pd;
	top.p_i__hready.set<bool>(true);
	top.p_d__hready.set<bool>(true);
	// A falling edge of rst_n, which the core's asynchronous resets need: from its
	// initial 0 there is none, and every register keeps the zero it starts with.
	top.p_rst__n.set<bool>(true);
	top.step();
	top.p_rst__n.set<bool>(false);
	top.step();
	top.p_clk.set<bool>(true);
	top.step();
	top.p_clk.set<bool>(false);
	top.step();
	top.p_rst__n.set<bool>(true);
	top.step();

	// The AHB5 timing of a port. A transfer's address phase is sampled at the rising
	// edge where HREADY is high, and its data phase ends at the first rising edge after
	// with HREADY high, where the core takes HRDATA. The address phase is read just
	// before that edge, once the inputs set after the previous one have settled: the
	// core's next address depends on them through combinational paths, the IRQs above
	// all (IRQ_INPUT_BYPASS), and read right after the edge it misses a trap's target.
	auto address_phase = [&](bool data) {
		Request r;
		if (data) {
			r.valid = top.p_d__htrans.get<uint8_t>() >> 1;
			r.write = top.p_d__hwrite.get<bool>();
			r.size = top.p_d__hsize.get<uint8_t>();
			r.addr = top.p_d__haddr.get<uint32_t>();
			r.excl = top.p_d__hexcl.get<bool>();
		}
		else {
			r.valid = top.p_i__htrans.get<uint8_t>() >> 1;
			r.write = top.p_i__hwrite.get<bool>();
			r.size = top.p_i__hsize.get<uint8_t>();
			r.addr = top.p_i__haddr.get<uint32_t>();
		}
		return r;
	};
	// After the rising edge: the transfer accepted there enters its data phase, and the
	// one in its data phase ends now or waits.
	auto data_phase = [&](Port &p, bool data, bool accepted, const Request &next, int stall) {
		if (accepted) {
			p.dph = next;
			p.waits = next.valid ? soc.waits(next, o) + stall : 0;
		}
		bool ready = true;
		if (p.dph.valid && p.waits > 0) {
			--p.waits;
			ready = false;
		}
		else if (p.dph.valid) {
			bool exokay;
			uint32_t wdata = data ? top.p_d__hwdata.get<uint32_t>() : 0;
			uint32_t rdata = soc.access(p.dph, wdata, exokay);
			if (data) {
				top.p_d__hrdata.set<uint32_t>(rdata);
				top.p_d__hexokay.set<bool>(exokay);
			}
			else
				top.p_i__hrdata.set<uint32_t>(rdata);
			p.dph.valid = false;
		}
		if (data)
			top.p_d__hready.set<bool>(ready);
		else
			top.p_i__hready.set<bool>(ready);
	};

	bool rr_data_last[10] = {};   // per bank: did the data port win last time?
	uint32_t profile_end = 0;
	if (o.profile_until) {
		auto it = elf.symbols.find(o.profile_until);
		if (it == elf.symbols.end()) {
			fprintf(stderr, "tb: no symbol %s\n", o.profile_until);
			return 2;
		}
		profile_end = it->second;
	}
	unsigned windows = 0;
	bool in_window = false, alarm_prev = false;
	uint64_t window_start = 0;
	auto tracing = [&](uint64_t c) { return o.trace && c >= o.trace_from && c < o.trace_from + o.trace; };

	uint64_t cycle;
	for (cycle = 0; cycle < o.max_cycles; ++cycle) {
		now = cycle;
		top.p_clk.set<bool>(false);
		top.step();
		bool accept_i = top.p_i__hready.get<bool>(), accept_d = top.p_d__hready.get<bool>();
		Request next_i = address_phase(false), next_d = address_phase(true);
		if (accept_i && next_i.valid)
			last_fetch = next_i.addr;
		if (tracing(cycle)) {
			if (accept_i && next_i.valid)
				fprintf(stderr, "tb: %llu fetch 0x%08x\n", (unsigned long long)cycle, next_i.addr);
			if (accept_d && next_d.valid)
				fprintf(stderr, "tb: %llu %s 0x%08x\n", (unsigned long long)cycle,
					next_d.write ? "store" : "load", next_d.addr);
		}
		top.p_clk.set<bool>(true);
		top.step();
		top.step();   // as upstream's bench: github.com/YosysHQ/yosys/issues/2780

		soc.clock();
		// Unless --no-contention, the two ports of the core reaching one SRAM bank at the same
		// edge: one waits a cycle, in turn (datasheet, 2.1.1, round robin between managers
		// of one priority; 2.2.3, SRAM0-3 and SRAM4-7 striped on bits 3:2, SRAM8 and 9
		// whole).
		int stall_i = 0, stall_d = 0;
		if (o.contention && accept_i && accept_d && next_i.valid && next_d.valid) {
			int bi = sram_bank(next_i.addr), bd = sram_bank(next_d.addr);
			if (bi >= 0 && bi == bd) {
				if (rr_data_last[bi])
					stall_d = 1;
				else
					stall_i = 1;
				rr_data_last[bi] = !rr_data_last[bi];
			}
		}
		data_phase(pd, true, accept_d, next_d, stall_d);
		data_phase(pi, false, accept_i, next_i, stall_i);
		if (o.profile_until) {
			bool alarm = soc.timer_irqs() & 1;
			if (alarm && !alarm_prev && !in_window) {
				in_window = true;
				window_start = cycle;
				++windows;
			}
			alarm_prev = alarm;
			if (in_window) {
				uint32_t pc = top.p_cpu_2e_core_2e_decode__u_2e_pc.curr.get<uint32_t>();
				if (windows == o.profile_window)
					printf("profile %llu 0x%08x\n", (unsigned long long)(cycle - window_start), pc);
				if (pc == profile_end)
					in_window = false;
			}
		}
		top.p_irq.set<uint64_t>(soc.timer_irqs());
		top.p_soft__irq.set<bool>(soc.softirq & 1);

		if (latency && (cycle & 0xffff) == 0 && sram_word(soc, results) >= o.instances)
			break;
	}

	printf("%llu cycles of clk_sys, %llu us of TIMER0\n", (unsigned long long)cycle,
		(unsigned long long)soc.us);
	for (auto &name : o.symbols) {
		auto it = elf.symbols.find(name);
		if (it == elf.symbols.end() || it->second < SRAM_BASE || it->second - SRAM_BASE > SRAM_SIZE - 4)
			printf("%s: not a symbol in SRAM\n", name.c_str());
		else
			printf("%s: %u\n", name.c_str(), sram_word(soc, it->second));
	}
	for (auto &d : o.dumps) {
		auto it = elf.symbols.find(d.first);
		if (it == elf.symbols.end() || it->second < SRAM_BASE
				|| (uint64_t)it->second - SRAM_BASE + 4ull * d.second > SRAM_SIZE) {
			printf("%s: not an array of %u words in SRAM\n", d.first.c_str(), d.second);
			continue;
		}
		for (uint32_t k = 0; k < d.second; k++)
			printf("dump %s %u 0x%08x\n", d.first.c_str(), k, sram_word(soc, it->second + 4 * k));
	}
	if (latency) {
		uint32_t count = sram_word(soc, results), sum = sram_word(soc, results + 4);
		uint32_t min = sram_word(soc, results + 8), max = sram_word(soc, results + 12);
		uint32_t last = sram_word(soc, results + 16);
		printf("Results: Count %u, Sum %u, Min %u, Max %u, Last %u", count, sum, min,
			max, last);
		if (count > 10)
			printf(", mean %.1f over the %u after the first ten", (double)sum / (count - 10),
				count - 10);
		printf("\n");
		return count >= o.instances ? 0 : 1;
	}
	return 0;
}
