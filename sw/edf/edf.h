/* Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
**
** What the kernel of Xh3edf and its handler share (edf.c, edf_a.S): the core's
** configuration (sim/rp2350/config_rp2350.vh with ESCAPEMENT_EDF) and its CSRs
** (hazard3/hdl/hazard3_csr_addr.vh).
*/
#ifndef EDF_H
#define EDF_H

#define EDF_SLOTS       8
#define EDF_IRQ_BASE    64
#ifndef EDF_TICK_CYCLES
#define EDF_TICK_CYCLES 150    /* a microsecond at the RP2350's 150 MHz */
#endif
#define EDF_START_LEAD  20     /* ticks from the start to the first arrivals */

#define EDFCTRL 0xbc0
#define EDFTIME 0xbc1
#define EDFSEL  0xbc2
#define EDFARR  0xbc3
#define EDFPER  0xbc4
#define EDFDL   0xbc5
#define EDFABS  0xbc6
#define EDFCFG  0xbc7
#define EDFOVR  0xbc8
#define EDFNEXT 0xbc9
#define EDFDONE 0xbca
#define EDFREL  0xbcb
#define MWINDOWS 0xbcc
#define EDFLEAD 0xbcd
#define EDFPHASE 0xbce
#define EDFSTART 0xbcf
#define EDFBUD  0xbd4
#define EDFUSED 0xbd5
#define EDFMAX  0xbd6
#define EDFRUN  0xbd7
#define MEINEXT    0xbe4
#define MEICONTEXT 0xbe5

#ifndef __ASSEMBLER__
#define EDF_STR(x) #x
#define EDF_XSTR(x) EDF_STR(x)
#define EDF_WRITE(csr, v) __asm volatile ("csrw " EDF_XSTR(csr) ", %0" :: "r"((UINT32)(v)))
#define EDF_READ(csr) __extension__ ({ UINT32 v_; \
           __asm volatile ("csrr %0, " EDF_XSTR(csr) : "=r"(v_)); v_; })

typedef struct {
  void (*Entry)(void *);
  void *Argument;
} EDF_TASK;
#endif

#endif
