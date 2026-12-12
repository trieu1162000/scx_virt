# SPDX-License-Identifier: GPL-2.0-only
#
# Build for the host-side vCPU feasibility prototype.
#
# Requirements: clang, bpftool, libbpf, pkg-config, and kernel BTF
# (/sys/kernel/btf/vmlinux). Run as a normal user; loading the scheduler
# requires root.

CLANG   ?= clang
CC      ?= cc
BPFTOOL ?= bpftool

ARCH := $(shell uname -m)
ifeq ($(ARCH),x86_64)
  BPF_ARCH := x86
  MULTIARCH := x86_64-linux-gnu
else ifeq ($(ARCH),aarch64)
  BPF_ARCH := arm64
  MULTIARCH := aarch64-linux-gnu
else
  $(error unsupported arch $(ARCH))
endif

LIBBPF_CFLAGS := $(shell pkg-config --cflags libbpf 2>/dev/null)
LIBBPF_LIBS   := $(shell pkg-config --libs libbpf 2>/dev/null) -lelf -lz

BPF_CFLAGS := -g -O2 -target bpf -D__TARGET_ARCH_$(BPF_ARCH) -mcpu=v3 \
	      -Wall -Wno-unused-function -Isrc/include -Ibuild \
	      -I/usr/include/$(MULTIARCH)
CFLAGS := -g -O2 -Wall -Wextra -Ibuild $(LIBBPF_CFLAGS)

# The generated BTF header determines whether the 6.12 kfunc shim is
# required. Evaluate this when the recipe runs, after build/vmlinux.h exists.
LEGACY ?= auto
LEGACY_FLAG = $(shell \
	if [ "$(LEGACY)" = "1" ]; then echo -DSCX_LEGACY_612; \
	elif [ "$(LEGACY)" = "0" ]; then :; \
	elif [ -f build/vmlinux.h ] && \
	     ! grep -q 'scx_bpf_dsq_insert' build/vmlinux.h; then \
		echo -DSCX_LEGACY_612; \
	fi)

BINS := build/scx_virt build/host-hog

.PHONY: all clean distclean check check-public install-hooks figures exp-smoke exp-main exp-trace exp-overcommit exp-all

all: $(BINS)

build:
	mkdir -p build

build/vmlinux.h:
	@mkdir -p build
	./src/scripts/gen-vmlinux.sh $@

build/%.bpf.o: src/bpf/%.bpf.c src/include/scx_min.h build/vmlinux.h | build
	$(CLANG) $(BPF_CFLAGS) $(LEGACY_FLAG) -c $< -o $@

build/%.skel.h: build/%.bpf.o
	$(BPFTOOL) gen skeleton $< > $@

build/scx_virt: src/loader/scx_virt.c build/scx_virt.skel.h
	$(CC) $(CFLAGS) $< -o $@ $(LIBBPF_LIBS)

build/host-hog: experiments/host-hog.c
	$(CC) -O2 -Wall -Wextra $< -o $@

# Static checks that do not require root or a running sched_ext policy.
check:
	@if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck experiments/*.sh experiments/guest/*.sh \
			figures/*.sh tests/*.sh src/scripts/*.sh .githooks/commit-msg; \
	else \
		echo "shellcheck not installed; skipping shell lint"; \
	fi
	@python3 -m py_compile experiments/*.py experiments/guest/*.py tests/*.py
	@bash -n experiments/*.sh experiments/guest/*.sh figures/*.sh tests/*.sh .githooks/commit-msg
	@python3 tests/check-links.py
	@python3 tests/check-public.py
	@echo "static checks passed"

check-public:
	@python3 tests/check-public.py

install-hooks:
	git config core.hooksPath .githooks
	chmod +x .githooks/commit-msg
	@echo "installed .githooks/commit-msg"

figures:
	@test -f figures/fig_problem.tex || { \
		echo "figure sources are local-only; rendered SVGs are in docs/figures" >&2; \
		exit 1; \
	}
	./figures/render.sh

# These targets need root, sched_ext, and KVM. The scripts check privileges.
exp-smoke:
	./experiments/reproduce.sh smoke

exp-main:
	./experiments/reproduce.sh main

exp-trace:
	./experiments/reproduce.sh trace

exp-overcommit:
	./experiments/reproduce.sh overcommit

exp-all:
	./experiments/reproduce.sh all

clean:
	rm -f build/*.bpf.o build/*.skel.h $(BINS)

distclean: clean
	rm -f build/vmlinux.h
