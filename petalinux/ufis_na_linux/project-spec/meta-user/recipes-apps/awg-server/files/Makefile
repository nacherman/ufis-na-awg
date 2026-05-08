# Makefile for awg_server (Phase 24 — UFIS-NA AWG Server)
# Author: Nils_Achermann
#
# Build targets:
#   make              — build without LZ4 (portable)
#   make HAVE_LZ4=1   — build with LZ4 support (requires liblz4-dev)
#   make clean        — remove build artifacts
#
# Cross-compilation (PetaLinux):
#   make CC=arm-linux-gnueabihf-gcc CFLAGS="-march=armv7-a -mfpu=neon-fp16"

CC      ?= gcc
CFLAGS  ?= -Wall -Wextra -O2 -std=c99
LDFLAGS ?=
TARGET   = awg-server

# Optional LZ4 support
ifeq ($(HAVE_LZ4), 1)
  CFLAGS  += -DHAVE_LZ4
  LDFLAGS += -llz4
endif

.PHONY: all clean

all: $(TARGET)

$(TARGET): awg_server.c
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS)
	@echo "Built: $@"

clean:
	rm -f $(TARGET) awg_server.o
