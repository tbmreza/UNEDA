# UNEDA build (Linux / gcc or clang)
#
# Builds all core layers (TCL, DTL, SML, CAR) into one shared library and one
# static library, as described in Docs/config.md. Files that are #include-d
# by another translation unit are intentionally NOT compiled on their own:
#   TCL: TCLevalp.c TCLwarp.c   DTL/SML: DTLautoscale.c DTLdominance.c SMLlayer.c
#   CAR: CARrank.c
#
# Targets:
#   make            -> build/libuneda.so and build/libuneda.a
#   make smoke      -> build and run the smoke test (tests/smoke.c)
#   make clean

CC      ?= gcc
BUILD   := build
INC     := -ITCL_source -IDTL_source -ISML_source -ICAR_source
# _GNU_SOURCE: feenableexcept/fedisableexcept (DTLmisc.c), mkdir prototype.
CFLAGS  ?= -O2
# Required flags kept separate so `make CFLAGS=...` cannot drop them.
UFLAGS  := -std=gnu99 -fPIC -D_GNU_SOURCE $(INC)
# DTL_init() enables hardware FP traps (div-by-zero, invalid, overflow) and the
# code relies on guarded divisions not being speculated. gcc honours this by
# default (-ftrapping-math); clang must be told, or it evaluates both branches
# of e.g. TCLmoments.c calc_nemo_tree and dies with SIGFPE.
ifneq ($(findstring clang,$(shell $(CC) --version 2>/dev/null)),)
UFLAGS  += -ffp-exception-behavior=strict
endif
LDLIBS  := -lm

INCLUDED_ONLY := TCL_source/TCLevalp.c TCL_source/TCLwarp.c \
                 DTL_source/DTLautoscale.c DTL_source/DTLdominance.c \
                 CAR_source/CARrank.c
SRCS := $(filter-out $(INCLUDED_ONLY), \
          $(wildcard TCL_source/*.c) $(wildcard DTL_source/*.c) $(wildcard CAR_source/*.c))
OBJS := $(patsubst %.c,$(BUILD)/%.o,$(notdir $(SRCS)))
HDRS := $(wildcard */*.h) $(INCLUDED_ONLY) SML_source/SMLlayer.c

vpath %.c TCL_source DTL_source CAR_source

.PHONY: all smoke clean
all: $(BUILD)/libuneda.so $(BUILD)/libuneda.a

$(BUILD):
	mkdir -p $@

$(BUILD)/%.o: %.c $(HDRS) | $(BUILD)
	$(CC) $(UFLAGS) $(CFLAGS) -c $< -o $@

$(BUILD)/libuneda.so: $(OBJS)
	$(CC) $(CFLAGS) -shared -Wl,--no-undefined -o $@ $^ $(LDLIBS)

$(BUILD)/libuneda.a: $(OBJS)
	ar rcs $@ $^

$(BUILD)/smoke: tests/smoke.c $(BUILD)/libuneda.a
	$(CC) $(UFLAGS) $(CFLAGS) $< -o $@ $(BUILD)/libuneda.a $(LDLIBS)

smoke: $(BUILD)/smoke
	./$(BUILD)/smoke

clean:
	rm -rf $(BUILD)
