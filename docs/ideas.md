# Ideas

What this core could change for Escapement, gathered on 2026-12-12 before any is chosen.
None is designed yet; each is to be weighed on the bench (`sim/rp2350`) against the
profile below before it is built.

## Where the cycles go

From an alarm of TIMER0 to the first instruction of `LatencyTask`, Escapement's
v0.2.0-rc1 (e94b33b), hard kernel and EDF, on the bench, `tools/profile.py`, 2026-12-12:

| Stretch | Cycles |
|---|---:|
| the kernel's round, `_OSSoftTimerInterrupt` to `_OSSetTimer` | 268 |
| the context switch to the task | 100 |
| the timer driver: dispatch, `_OSIOHandler`, `Alarm0Handler` | 49 |
| the interrupt's return, its registers restored | 30 |
| the interrupt's entry, its registers saved | 26 |
| the soft interrupt taken, the idle loop | 5 |
| **total** | **478** |

The Cortex-M33 of the same chip takes 371 for the same path (Escapement's
`docs/riscv.md`, 2026-11-06).

## Entering and leaving interrupts

1. **Hardware stacking, as on the Cortex-M.** On entry the core stores ra, t0-t6, a0-a7,
   `mepc` and `mstatus` itself; `mret` restores them. Alone it gains little: some 18
   stores at one word a cycle, against 26 cycles in software now.
2. **Tail-chaining**, with 1. A pending interrupt taken on `mret` skips the restore and
   the store that follows. The profile has this very case: the timer's interrupt
   restores its registers, then the soft interrupt's handler saves them again.
   Some 40 to 50 cycles, a guess. Between external interrupts the port already does
   it: `ExternalDone` takes the next one from `meinext` without leaving, and the
   kernel's soft timer interrupt, an external one, rides on that. The machine software
   interrupt of the context switch is the one taken after an `mret`.
3. **Late arrival**, with 1: an interrupt of higher priority arriving while the frame is
   stored takes the frame over.
4. **Stacking in parallel with the fetch** of the vector and of the handler's first
   instructions: the core has separate instruction and data ports.
5. **A register file per preemption level** (Xh3irq has 16 levels): taking an interrupt
   switches banks and stores nothing. Some 80 to 120 cycles, at the cost of area.
6. **Dirty registers**: a bit per register written since the last save, so a save stores
   only those; or a save engine that drains them to memory in the background, on cycles
   the data port leaves free.
7. **A vector per interrupt, straight to its driver** (as RISC-V's CLIC): no
   `ExternalDispatch` nor `_OSIOHandler` in between. Part of the driver's 49 cycles.
8. **The alarm acknowledged by the hardware** on entry, so the driver writes no APB
   register (each write costs 4 cycles).

## The scheduler in hardware

The kernel's round is the largest stretch, 56 % of the path.

9. **A ready queue in hardware**: a priority queue ordered by deadline, comparing
   deadlines across the wrap of the time (`TIME_MASK`), insertion and removal of the
   head in a few cycles, read and written as a peripheral of the core or as custom
   instructions.
10. **An arrival queue in hardware**: it compares the next arrivals with the time, moves
    arrived tasks into the ready queue itself and arms its own alarm. The round shrinks
    to reading the head of the ready queue.
11. **The preemption decided in hardware**: a comparator of the arriving deadline with
    the running task's raises the context switch directly.
12. **A whole scheduler in hardware** (as the HW-RTOS of Renesas' R-IN32, or nMPRA in the
    literature): at an arrival the hardware chooses the task and, with 5, switches to it.
    The kernel keeps the admission, the API and the configuration. The latency would
    fall to tens of cycles.
13. **A deadline register per running task** and an interrupt on a deadline missed:
    overrun detection for free.

## Time

14. **A local time base of 64 bits**, read in a cycle, in place of TIMER0's TIMERAWL over
    the APB (3 cycles a read) and of the 2^30 wrap that `_OSTimerIsOverflow`,
    `_OSGetActualTime` and `Alarm1Handler` handle.
15. **The alarm's comparator inside the core**, so arming it costs no APB write.
16. **An instruction "wait until time T"**: the idle task sleeps until the next arrival
    with nothing to arm.

## Memory and pipeline

17. **The kernel's data and stacks in another SRAM bank than its code**, so the two ports
    never collide. The contention costs 5 to 8 cycles on this path (the bench without
    it, `--no-contention`). A link script could do part of it on the RP2350 as it is.
18. **The handlers' code in SRAM8 or SRAM9**, whole banks of their own.
19. **The RP2350's extensions in the build** (Zba, Zbb, Zbs, Zbkb, Zcb, Zcmp): Escapement
    builds RV32IMAC. Zcmp's `cm.push`/`cm.pop` store and load ra and s0-s11 in one
    instruction. On the chip as it is.
20. **A data port of 64 bits**: two registers a cycle for every save and restore.
21. **Custom instructions for the kernel's hot operations**: the comparison of two
    deadlines across the wrap, a step of the sorted insertion, a lock-free enqueue.
22. **The interrupt path held in a small local memory or a locked fetch buffer**, so its
    first instructions arrive with no wait.
23. **A branch predictor tuned on the kernel's paths**, or larger.

On 2026-12-12 the bench weighed 17 to 19 on `LatencyPico2` of v0.2.0-rc1 (e94b33b),
the core unchanged, means of 20 instances: 480.9 cycles as built; 476.4 with the
extensions of 19; 475.9 with `.data`, `.bss` and the stack guard in SRAM4-7, the code in
SRAM0-3 (17); 478.2 with the vector table, `Escapement_RISCV_a.o`,
`Escapement_Interrupts.o` and `Escapement_Timer.o` in SRAM8 (18); 471.1 with 19 and 17
together; 473.9 with 17 and 18; 472.1 with all three. Some 10 cycles, 2 %, on the chip
as it is; the Pico 2 has not run these images.

## Lock-free mechanisms

24. **A reservation the kernel can rely on**: what an LR/SC pair guarantees across an
    interrupt said and kept by the core, so the kernel's retries are bounded.
25. **A double-word compare-and-swap**, which would simplify the queues.
26. **The FIFO queues, the 3-slot and the 4-slot buffers in hardware**, as SIO's FIFOs:
    a write or a read in a cycle, between tasks and between cores.
27. **A small hardware transactional memory** for the few critical sections left.

## Energy (the power-aware kernel)

28. **The change of speed in hardware**: a speed per task in its TCB, applied by the core
    at the context switch.
29. **Execution time and slack counted in hardware**, which DRA, DR_OTE and OTE compute
    in software.
30. **A sleep until the next arrival**, its clocks gated and its wake-up exact.

## Observing and protecting

31. **A trace of the scheduler's events** in hardware, timestamped into a ring buffer,
    read without stopping the core.
32. **An execution-time counter per task**, with a budget and an interrupt when it runs
    out: `ChargeRunning` and `EndRunning` in hardware, and the WCET measured for free.
33. **The PMP reloaded at each context switch** from the TCB: a stack guard per task.
34. **The (m,k)-firm counters of the soft kernel** in hardware.

## Further out

35. **One hardware thread per task** (a barrel processor, as XMOS's xCORE): 8 or 16
    contexts, the one with the nearest deadline issuing. No context switch at all.
36. **A kernel core**: a second, small core or a microcoded engine runs the scheduler
    alongside, and the core of the tasks never runs kernel code.
37. **Global EDF over both cores in hardware**, the ready queue shared.
38. **A precision-timed core** (the PRET machines): every path of constant length, the
    latency the same at each instance, its bound computed rather than measured.
39. **A bound proved**: the core and the kernel's path modelled together, and a proof
    that an alarm reaches its task within N cycles.
40. **The task set itself compiled into hardware** by high-level synthesis, for a system
    whose tasks never change.
41. **Clockless logic** for the idle task and the wake-up.
