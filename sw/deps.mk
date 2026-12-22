# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# The versions of Escapement and of escapement-forth this core is built and measured
# against, the one place they are set: sw/edf/Makefile and sw/forth/Makefile include
# this. Every figure published comes from these versions (docs/ideas.md, "The three
# projects together"). The build checks that ESCAPEMENT and FORTH, the checkouts it
# reads, hold them with nothing changed in the files git tracks. It warns if not;
# with STRICT=1, as the CI and published figures need, it stops.
#
# ESCAPEMENT_REF: Escapement's main of 2026-12-22, past v0.2.0 for KERNEL=XH3EDF, its
# target for this core. FORTH_REF: escapement-forth's main of 2026-12-18, whose
# src/forth.h lets a platform cut the dictionary and put its names and entries in the
# SDRAM.

ESCAPEMENT_REF ?= 933e71e0f359f678d7105539f12d701e46007c6f
FORTH_REF      ?= d59ca5d954382844f0395b1c3747860c67f81209

# $(call deps_check,name,checkout,ref): empty if the checkout is at ref with nothing
# changed in its tracked files, else what is wrong.
deps_check = $(shell \
  head=$$(git -C "$(2)" rev-parse HEAD 2>/dev/null) || \
    { echo "$(1): $(2) is not a git checkout;"; exit; }; \
  [ "$$head" = "$(3)" ] || \
    echo "$(1): $(2) is at $$(git -C "$(2)" describe --tags --always), not $(3);"; \
  git -C "$(2)" diff --quiet HEAD -- || echo "$(1): $(2) has changes not committed;")

# Each Makefile sets the checkouts it reads before it includes this one.
DEPS_WRONG := \
  $(if $(ESCAPEMENT),$(call deps_check,Escapement,$(ESCAPEMENT),$(ESCAPEMENT_REF))) \
  $(if $(FORTH),$(call deps_check,escapement-forth,$(FORTH),$(FORTH_REF)))
ifneq ($(strip $(DEPS_WRONG)),)
ifeq ($(STRICT),1)
$(error $(strip $(DEPS_WRONG)) (sw/deps.mk, STRICT=1))
else
$(warning $(strip $(DEPS_WRONG)) its figures are not the pinned versions' (sw/deps.mk))
endif
endif
