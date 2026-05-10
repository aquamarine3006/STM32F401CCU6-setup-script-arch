TARGET    = main
CC        = arm-none-eabi-gcc
OBJCOPY   = arm-none-eabi-objcopy
OBJDUMP   = arm-none-eabi-objdump
NM        = arm-none-eabi-nm
SIZE      = arm-none-eabi-size

PROJ_DIR  := $(dir $(abspath $(lastword $(MAKEFILE_LIST))))
BUILD_DIR := $(PROJ_DIR)build

SRCS_C    := $(wildcard $(PROJ_DIR)SOURCE/*.c)
SRCS_S    := $(wildcard $(PROJ_DIR)SOURCE/*.s)
STARTUP_S := $(PROJ_DIR)startup_stm32f401xc.s

OBJS_C    := $(patsubst $(PROJ_DIR)%.c, $(BUILD_DIR)/%.o, $(SRCS_C))
OBJS_S    := $(patsubst $(PROJ_DIR)%.s, $(BUILD_DIR)/%.o, $(SRCS_S))
OBJS_ST   := $(BUILD_DIR)/startup_stm32f401xc.o
OBJS      := $(OBJS_C) $(OBJS_S) $(OBJS_ST)

LDSCRIPT  := $(PROJ_DIR)STM32F401CCU6.ld

FLASH_SIZE := 262144
RAM_SIZE   := 65536

# Cortex-M4F, hard-float ABI. Must be identical for compile, assemble, and link.
CPU_FLAGS := -mcpu=cortex-m4 -mthumb -mfpu=fpv4-sp-d16 -mfloat-abi=hard

ifeq ($(VERBOSE),1)
  Q =
else
  Q = @
endif

# SEMIHOST=1 — routes printf through OpenOCD/GDB (no UART needed).
# Run 'monitor arm semihosting enable' in GDB before 'continue'.
ifeq ($(SEMIHOST),1)
  SEMIHOST_SPECS = --specs=rdimon.specs -lrdimon
else
  SEMIHOST_SPECS = --specs=nosys.specs
endif

CFLAGS  := $(CPU_FLAGS) \
           -Og -g3 \
           -Wall -Wextra \
           -ffunction-sections -fdata-sections \
           -MMD -MP \
           -I$(PROJ_DIR)INCLUDE

ASFLAGS := $(CPU_FLAGS) -g3

LDFLAGS := -T$(LDSCRIPT) \
           $(CPU_FLAGS) \
           --specs=nano.specs \
           $(SEMIHOST_SPECS) \
           -Wl,--gc-sections \
           -Wl,-Map=$(BUILD_DIR)/$(TARGET).map

# ── Build ─────────────────────────────────────────────────────────────────────

all: $(BUILD_DIR)/$(TARGET).elf $(BUILD_DIR)/$(TARGET).bin $(BUILD_DIR)/$(TARGET).hex
	$(Q)$(CC) --version | head -1
	$(Q)$(MAKE) --no-print-directory meminfo

$(BUILD_DIR)/$(TARGET).elf: $(OBJS)
	$(Q)$(CC) $(LDFLAGS) -o $@ $^

$(BUILD_DIR)/$(TARGET).bin: $(BUILD_DIR)/$(TARGET).elf
	$(Q)$(OBJCOPY) -O binary $< $@

$(BUILD_DIR)/$(TARGET).hex: $(BUILD_DIR)/$(TARGET).elf
	$(Q)$(OBJCOPY) -O ihex $< $@

$(BUILD_DIR)/%.o: $(PROJ_DIR)%.c | $(BUILD_DIR)
	$(Q)mkdir -p $(dir $@)
	$(Q)$(CC) $(CFLAGS) -c -o $@ $<

$(BUILD_DIR)/%.o: $(PROJ_DIR)%.s | $(BUILD_DIR)
	$(Q)mkdir -p $(dir $@)
	$(Q)$(CC) $(ASFLAGS) -c -o $@ $<

$(OBJS_ST): $(STARTUP_S) | $(BUILD_DIR)
	$(Q)$(CC) $(ASFLAGS) -c -o $@ $<

$(BUILD_DIR):
	$(Q)mkdir -p $(BUILD_DIR)

-include $(OBJS_C:.o=.d)

# ── Memory usage ──────────────────────────────────────────────────────────────
# Parses arm-none-eabi-size output via awk. No Python required.
# Colours: green < 75%, yellow 75–90%, red > 90%.
meminfo: $(BUILD_DIR)/$(TARGET).elf
	$(Q)$(SIZE) --format=sysv $< | awk \
	  -v flash_total=$(FLASH_SIZE) \
	  -v ram_total=$(RAM_SIZE) \
	  'BEGIN { GRN="\033[32m"; YLW="\033[33m"; RED="\033[31m"; RST="\033[0m" } \
	   /\.text/ { text=$$2 } /\.data/ { data=$$2 } /\.bss/ { bss=$$2 } \
	   END { \
	     flash=text+data; ram=data+bss; \
	     fp=flash/flash_total*100; rp=ram/ram_total*100; \
	     fc=(fp>=90)?RED:(fp>=75)?YLW:GRN; rc=(rp>=90)?RED:(rp>=75)?YLW:GRN; \
	     printf "  Flash  %s%6d / %-6d  %4.1f%%%s\n", fc, flash, flash_total, fp, RST; \
	     printf "  RAM    %s%6d / %-6d  %4.1f%%%s\n", rc, ram,   ram_total,   rp, RST; \
	   }'

# ── Stack usage ───────────────────────────────────────────────────────────────
stackreport:
	$(Q)find $(BUILD_DIR) -name "*.su" | xargs cat 2>/dev/null \
	    | sort -t$$'\t' -k2 -rn \
	    | awk -F'\t' '{printf "  %6d bytes  %s\n", $$2, $$1}'

# ── Disassembly ───────────────────────────────────────────────────────────────
disasm: $(BUILD_DIR)/$(TARGET).elf
	$(OBJDUMP) -d -S $< | less

# ── Symbol table ──────────────────────────────────────────────────────────────
symbols: $(BUILD_DIR)/$(TARGET).elf
	$(NM) --size-sort --print-size --radix=d $< \
	    | grep -v " [aUw] " \
	    | sort -k2 -rn \
	    | awk '{printf "  %7s bytes  %s  %s\n", $$2, $$3, $$4}'

# ── Flash ─────────────────────────────────────────────────────────────────────

flash: $(BUILD_DIR)/$(TARGET).bin
	@openocd -f "$(PROJ_DIR)openocd.cfg" \
	        -c "init" \
	        -c "reset halt" \
	        -c "program \"$<\" 0x08000000 verify" \
	        -c "reset run" \
	        -c "exit" 2>&1 | awk ' \
	          /Erasing/    { print "  Erasing...";     fflush() } \
	          /Programming/ { print "  Programming..."; fflush() } \
	          /Verifying/  { print "  Verifying...";   fflush() } \
	          /shutdown/   { print "  Done." }'

reset:
	openocd -f "$(PROJ_DIR)openocd.cfg" \
	        -c "init" \
	        -c "reset run" \
	        -c "exit"

erase:
	openocd -f "$(PROJ_DIR)openocd.cfg" \
	        -c "init" \
	        -c "reset halt" \
	        -c "flash erase_sector 0 0 last" \
	        -c "exit"

debug: $(BUILD_DIR)/$(TARGET).elf
	bash "$(PROJ_DIR)debug.sh"

# ── Misc ──────────────────────────────────────────────────────────────────────

size: $(BUILD_DIR)/$(TARGET).elf
	$(SIZE) $<

clean:
	rm -rf $(BUILD_DIR)

.PHONY: all flash reset erase debug size meminfo stackreport disasm symbols clean
