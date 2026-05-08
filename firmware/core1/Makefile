# Makefile — UFIS-NA AWG Core 1 bare-metal firmware
#
# Uses the arm-none-eabi-gcc bundled with Vitis 2025.2.
# Run: make  (from this directory)
# Output: awg_core1.elf  (then deployed to /lib/firmware/ on the board)
#
# Author: Nils_Achermann

VITIS_GCC_PATH ?= /home/user/2025.2/Vitis/gnu/aarch32/lin/gcc-arm-none-eabi/bin
CC   := $(VITIS_GCC_PATH)/arm-none-eabi-gcc
AS   := $(VITIS_GCC_PATH)/arm-none-eabi-gcc
LD   := $(VITIS_GCC_PATH)/arm-none-eabi-gcc
OBJCOPY := $(VITIS_GCC_PATH)/arm-none-eabi-objcopy
OBJDUMP := $(VITIS_GCC_PATH)/arm-none-eabi-objdump

TARGET  := awg_core1
ELF     := $(TARGET).elf

SRCS_C  := awg_core1.c
SRCS_S  := startup.S
OBJS    := $(SRCS_C:.c=.o) $(SRCS_S:.S=.o)

CFLAGS  := -mcpu=cortex-a9 -mfpu=vfpv3 -mfloat-abi=hard \
           -O2 -g -Wall -Wextra -ffunction-sections -fdata-sections \
           -ffreestanding -nostdlib -nostartfiles

LDFLAGS := -mcpu=cortex-a9 -mfpu=vfpv3 -mfloat-abi=hard \
           -Wl,-T,lscript.ld -Wl,--gc-sections -Wl,--build-id=none \
           -nostdlib -nostartfiles

.PHONY: all clean size disasm

all: $(ELF)

$(ELF): $(OBJS) lscript.ld
	$(LD) $(LDFLAGS) $(OBJS) -o $@
	@echo "Built: $@"
	@$(VITIS_GCC_PATH)/arm-none-eabi-size $@

%.o: %.c
	$(CC) $(CFLAGS) -c $< -o $@

%.o: %.S
	$(AS) $(CFLAGS) -c $< -o $@

size: $(ELF)
	$(VITIS_GCC_PATH)/arm-none-eabi-size $(ELF)

disasm: $(ELF)
	$(OBJDUMP) -d $(ELF) > $(TARGET).dis
	@echo "Disassembly: $(TARGET).dis"

clean:
	rm -f $(OBJS) $(ELF) $(TARGET).dis
