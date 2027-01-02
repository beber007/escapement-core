# Copyright 2026 Bertrand Hurst. Part of escapement-core, under the Apache License 2.0.
#
# The versions of Escapement and of escapement-forth this core is built and measured
# against, the one place they are set: sw/edf/Makefile and sw/forth/Makefile include
# this. Every figure published comes from these versions (docs/ideas.md, "The three
# projects together"). The build checks that ESCAPEMENT and FORTH, the checkouts it
# reads, hold them with nothing changed in the files git tracks. It warns if not;
# with STRICT=1, as the CI and published figures need, it stops.
#
# ESCAPEMENT_REF: Escapement's main of 2027-01-02, past v0.3.1 for KERNEL=XH3EDF under
# deadline-monotonic priorities and with FIRM=1, which make -C sw/edf firm-checks takes;
# sw/forth takes its BUDGET=1, WINDOWS=1 and UMODE=1.
# FORTH_REF: escapement-forth's v0.3, whose src/forth.h lets a platform cut the dictionary
# and put its names and entries in the SDRAM, and which has the words run on an event.

ESCAPEMENT_REF ?= c75fe12e9e1616528752b7526b05b45a6f5c84bd
FORTH_REF      ?= ac418d7c4e6493510e8f1900c266c3049a691653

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
