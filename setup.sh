#!/bin/bash
# setup.sh — Bootstrap a bare-metal STM32F401CCU6 project on Arch Linux.
#
# What this script does:
#   1. Optionally installs the ARM cross-toolchain and OpenOCD via pacman/yay
#   2. Verifies all required tools are present
#   3. Generates every project file in-place:
#        startup_stm32f401xc.s  — Cortex-M4 reset handler + vector table
#        STM32F401CCU6.ld       — linker script (256K Flash, 64K RAM)
#        Makefile               — build / flash / debug targets
#        openocd.cfg            — ST-Link v2 + SWD configuration
#        debug.sh               — launches OpenOCD then GDB in tmux
#        debug/debug.gdb        — GDB init commands
#        SOURCE/main.c          — LED blink example (created only if absent)
#
# Run from the project root:   bash setup.sh
# Re-running is safe — main.c is never overwritten.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

die() {
    echo "ERROR: $*" >&2
    exit 1
}

# ─── 1. PACKAGE INSTALLATION ────────────────────────────────────────────────

if [[ -t 0 ]]; then
    read -rp "Install necessary packages? [y/N] " ans
else
    echo ">> Non-interactive mode: skipping package install. Re-run interactively to install."
    ans="N"
fi

if [[ "$ans" == "y" || "$ans" == "Y" ]]; then
    echo ">> Syncing package database..."
    sudo pacman -Sy || die "Failed to sync package database"

    echo ">> Installing ARM cross-toolchain..."
    sudo pacman -S --needed \
        arm-none-eabi-gcc \
        arm-none-eabi-binutils \
        arm-none-eabi-newlib \
        arm-none-eabi-gdb || die "Failed to install packages"

    if command -v yay &>/dev/null; then
        yay -S --needed openocd-git || die "Failed to install openocd-git"
    else
        echo ">> WARNING: 'yay' not found. Install openocd-git manually or install yay first."
    fi
fi

# ─── 2. TOOL CHECK ──────────────────────────────────────────────────────────

for tool in arm-none-eabi-gcc arm-none-eabi-objcopy openocd; do
    command -v "$tool" &>/dev/null || die "'$tool' not found. Re-run and choose to install packages."
done

echo ">> Generating project files..."

# ─── 3. STARTUP FILE ────────────────────────────────────────────────────────
# startup_stm32f401xc.s
#
# The startup file runs before main(). It must:
#   a) Set the initial stack pointer (loaded from vector table entry 0 by hardware)
#   b) Call SystemInit() — clocks, FPU, etc. — before touching RAM
#   c) Copy initialised variables (.data) from Flash to RAM
#   d) Zero uninitialised variables (.bss)
#   e) Call __libc_init_array() for C++ static constructors and newlib hooks
#   f) Jump to main()
#
# Note on .fpu softvfp: this is a GAS assembler directive that controls what
# the assembler itself emits. The hard-float ABI is selected via compiler flags
# (-mfloat-abi=hard), not here. Using fpv4-sp-d16 in this directive would make
# GAS emit VFP instructions unconditionally in the startup code, which is wrong.
cat > startup_stm32f401xc.s << 'EOF'
.syntax unified
.cpu cortex-m4
.fpu softvfp
.thumb

.global g_pfnVectors
.global Default_Handler

/* ── RESET HANDLER ──────────────────────────────────────────────────────── */
.section .text.Reset_Handler
.weak  Reset_Handler
.type  Reset_Handler, %function
Reset_Handler:
    ldr   sp, =_estack

    /* SystemInit must run before .data/.bss are ready — it must not use
       any global variables. It configures clocks and enables the FPU CPACR. */
    bl    SystemInit

    /* Copy .data from Flash (LMA = _sidata) to RAM (VMA = _sdata.._edata). */
    ldr   r0, =_sdata
    ldr   r1, =_edata
    ldr   r2, =_sidata
    movs  r3, #0
    b     LoopCopyDataInit

CopyDataInit:
    ldr   r4, [r2, r3]
    str   r4, [r0, r3]
    adds  r3, r3, #4

LoopCopyDataInit:
    adds  r4, r0, r3
    cmp   r4, r1
    bcc   CopyDataInit

    /* Zero .bss */
    ldr   r2, =_sbss
    ldr   r4, =_ebss
    movs  r3, #0
    b     LoopFillZerobss

FillZerobss:
    str   r3, [r2]
    adds  r2, r2, #4

LoopFillZerobss:
    cmp   r2, r4
    bcc   FillZerobss

    bl    __libc_init_array
    bl    main
    bx    lr

.size Reset_Handler, .-Reset_Handler

/* ── DEFAULT HANDLER ────────────────────────────────────────────────────── */
.section .text.Default_Handler,"ax",%progbits
.thumb_func
Default_Handler:
Infinite_Loop:
    b Infinite_Loop
.size Default_Handler, .-Default_Handler

/* ── VECTOR TABLE ───────────────────────────────────────────────────────── */
/* Must be at 0x08000000 (Flash origin). Entry 0 = initial SP, entry 1 = Reset_Handler.
   Source: RM0368 Rev6 Table 38 — STM32F401xB/C/D/E (85 external IRQs). */
.section .isr_vector,"a",%progbits
.type g_pfnVectors, %object

g_pfnVectors:
    .word _estack
    .word Reset_Handler
    .word NMI_Handler
    .word HardFault_Handler
    .word MemManage_Handler
    .word BusFault_Handler
    .word UsageFault_Handler
    .word 0
    .word 0
    .word 0
    .word 0
    .word SVC_Handler
    .word DebugMon_Handler
    .word 0
    .word PendSV_Handler
    .word SysTick_Handler

    /* External IRQs — IRQ0..IRQ84 */
    .word WWDG_IRQHandler                   /*  0 */
    .word PVD_IRQHandler                    /*  1 */
    .word TAMP_STAMP_IRQHandler             /*  2 */
    .word RTC_WKUP_IRQHandler               /*  3 */
    .word FLASH_IRQHandler                  /*  4 */
    .word RCC_IRQHandler                    /*  5 */
    .word EXTI0_IRQHandler                  /*  6 */
    .word EXTI1_IRQHandler                  /*  7 */
    .word EXTI2_IRQHandler                  /*  8 */
    .word EXTI3_IRQHandler                  /*  9 */
    .word EXTI4_IRQHandler                  /* 10 */
    .word DMA1_Stream0_IRQHandler           /* 11 */
    .word DMA1_Stream1_IRQHandler           /* 12 */
    .word DMA1_Stream2_IRQHandler           /* 13 */
    .word DMA1_Stream3_IRQHandler           /* 14 */
    .word DMA1_Stream4_IRQHandler           /* 15 */
    .word DMA1_Stream5_IRQHandler           /* 16 */
    .word DMA1_Stream6_IRQHandler           /* 17 */
    .word ADC_IRQHandler                    /* 18 */
    .word 0                                 /* 19 */
    .word 0                                 /* 20 */
    .word 0                                 /* 21 */
    .word 0                                 /* 22 */
    .word EXTI9_5_IRQHandler                /* 23 */
    .word TIM1_BRK_TIM9_IRQHandler          /* 24 */
    .word TIM1_UP_TIM10_IRQHandler          /* 25 */
    .word TIM1_TRG_COM_TIM11_IRQHandler     /* 26 */
    .word TIM1_CC_IRQHandler                /* 27 */
    .word TIM2_IRQHandler                   /* 28 */
    .word TIM3_IRQHandler                   /* 29 */
    .word TIM4_IRQHandler                   /* 30 */
    .word I2C1_EV_IRQHandler                /* 31 */
    .word I2C1_ER_IRQHandler                /* 32 */
    .word I2C2_EV_IRQHandler                /* 33 */
    .word I2C2_ER_IRQHandler                /* 34 */
    .word SPI1_IRQHandler                   /* 35 */
    .word SPI2_IRQHandler                   /* 36 */
    .word USART1_IRQHandler                 /* 37 */
    .word USART2_IRQHandler                 /* 38 */
    .word 0                                 /* 39 */
    .word EXTI15_10_IRQHandler              /* 40 */
    .word RTC_Alarm_IRQHandler              /* 41 */
    .word OTG_FS_WKUP_IRQHandler            /* 42 */
    .word 0                                 /* 43 */
    .word 0                                 /* 44 */
    .word 0                                 /* 45 */
    .word 0                                 /* 46 */
    .word DMA1_Stream7_IRQHandler           /* 47 */
    .word 0                                 /* 48 */
    .word SDIO_IRQHandler                   /* 49 */
    .word TIM5_IRQHandler                   /* 50 */
    .word SPI3_IRQHandler                   /* 51 */
    .word 0                                 /* 52 */
    .word 0                                 /* 53 */
    .word 0                                 /* 54 */
    .word 0                                 /* 55 */
    .word DMA2_Stream0_IRQHandler           /* 56 */
    .word DMA2_Stream1_IRQHandler           /* 57 */
    .word DMA2_Stream2_IRQHandler           /* 58 */
    .word DMA2_Stream3_IRQHandler           /* 59 */
    .word DMA2_Stream4_IRQHandler           /* 60 */
    .word 0                                 /* 61 */
    .word 0                                 /* 62 */
    .word 0                                 /* 63 */
    .word 0                                 /* 64 */
    .word 0                                 /* 65 */
    .word 0                                 /* 66 */
    .word OTG_FS_IRQHandler                 /* 67 */
    .word DMA2_Stream5_IRQHandler           /* 68 */
    .word DMA2_Stream6_IRQHandler           /* 69 */
    .word DMA2_Stream7_IRQHandler           /* 70 */
    .word USART6_IRQHandler                 /* 71 */
    .word I2C3_EV_IRQHandler                /* 72 */
    .word I2C3_ER_IRQHandler                /* 73 */
    .word 0                                 /* 74 */
    .word 0                                 /* 75 */
    .word 0                                 /* 76 */
    .word 0                                 /* 77 */
    .word 0                                 /* 78 */
    .word 0                                 /* 79 */
    .word 0                                 /* 80 */
    .word FPU_IRQHandler                    /* 81 */
    .word 0                                 /* 82 */
    .word 0                                 /* 83 */
    .word SPI4_IRQHandler                   /* 84 */

.size g_pfnVectors, .-g_pfnVectors

/* ── WEAK ALIASES ───────────────────────────────────────────────────────── */
.weak NMI_Handler
.thumb_set NMI_Handler, Default_Handler
.weak HardFault_Handler
.thumb_set HardFault_Handler, Default_Handler
.weak MemManage_Handler
.thumb_set MemManage_Handler, Default_Handler
.weak BusFault_Handler
.thumb_set BusFault_Handler, Default_Handler
.weak UsageFault_Handler
.thumb_set UsageFault_Handler, Default_Handler
.weak SVC_Handler
.thumb_set SVC_Handler, Default_Handler
.weak DebugMon_Handler
.thumb_set DebugMon_Handler, Default_Handler
.weak PendSV_Handler
.thumb_set PendSV_Handler, Default_Handler
.weak SysTick_Handler
.thumb_set SysTick_Handler, Default_Handler

.weak WWDG_IRQHandler
.thumb_set WWDG_IRQHandler, Default_Handler
.weak PVD_IRQHandler
.thumb_set PVD_IRQHandler, Default_Handler
.weak TAMP_STAMP_IRQHandler
.thumb_set TAMP_STAMP_IRQHandler, Default_Handler
.weak RTC_WKUP_IRQHandler
.thumb_set RTC_WKUP_IRQHandler, Default_Handler
.weak FLASH_IRQHandler
.thumb_set FLASH_IRQHandler, Default_Handler
.weak RCC_IRQHandler
.thumb_set RCC_IRQHandler, Default_Handler
.weak EXTI0_IRQHandler
.thumb_set EXTI0_IRQHandler, Default_Handler
.weak EXTI1_IRQHandler
.thumb_set EXTI1_IRQHandler, Default_Handler
.weak EXTI2_IRQHandler
.thumb_set EXTI2_IRQHandler, Default_Handler
.weak EXTI3_IRQHandler
.thumb_set EXTI3_IRQHandler, Default_Handler
.weak EXTI4_IRQHandler
.thumb_set EXTI4_IRQHandler, Default_Handler
.weak DMA1_Stream0_IRQHandler
.thumb_set DMA1_Stream0_IRQHandler, Default_Handler
.weak DMA1_Stream1_IRQHandler
.thumb_set DMA1_Stream1_IRQHandler, Default_Handler
.weak DMA1_Stream2_IRQHandler
.thumb_set DMA1_Stream2_IRQHandler, Default_Handler
.weak DMA1_Stream3_IRQHandler
.thumb_set DMA1_Stream3_IRQHandler, Default_Handler
.weak DMA1_Stream4_IRQHandler
.thumb_set DMA1_Stream4_IRQHandler, Default_Handler
.weak DMA1_Stream5_IRQHandler
.thumb_set DMA1_Stream5_IRQHandler, Default_Handler
.weak DMA1_Stream6_IRQHandler
.thumb_set DMA1_Stream6_IRQHandler, Default_Handler
.weak ADC_IRQHandler
.thumb_set ADC_IRQHandler, Default_Handler
.weak EXTI9_5_IRQHandler
.thumb_set EXTI9_5_IRQHandler, Default_Handler
.weak TIM1_BRK_TIM9_IRQHandler
.thumb_set TIM1_BRK_TIM9_IRQHandler, Default_Handler
.weak TIM1_UP_TIM10_IRQHandler
.thumb_set TIM1_UP_TIM10_IRQHandler, Default_Handler
.weak TIM1_TRG_COM_TIM11_IRQHandler
.thumb_set TIM1_TRG_COM_TIM11_IRQHandler, Default_Handler
.weak TIM1_CC_IRQHandler
.thumb_set TIM1_CC_IRQHandler, Default_Handler
.weak TIM2_IRQHandler
.thumb_set TIM2_IRQHandler, Default_Handler
.weak TIM3_IRQHandler
.thumb_set TIM3_IRQHandler, Default_Handler
.weak TIM4_IRQHandler
.thumb_set TIM4_IRQHandler, Default_Handler
.weak I2C1_EV_IRQHandler
.thumb_set I2C1_EV_IRQHandler, Default_Handler
.weak I2C1_ER_IRQHandler
.thumb_set I2C1_ER_IRQHandler, Default_Handler
.weak I2C2_EV_IRQHandler
.thumb_set I2C2_EV_IRQHandler, Default_Handler
.weak I2C2_ER_IRQHandler
.thumb_set I2C2_ER_IRQHandler, Default_Handler
.weak SPI1_IRQHandler
.thumb_set SPI1_IRQHandler, Default_Handler
.weak SPI2_IRQHandler
.thumb_set SPI2_IRQHandler, Default_Handler
.weak USART1_IRQHandler
.thumb_set USART1_IRQHandler, Default_Handler
.weak USART2_IRQHandler
.thumb_set USART2_IRQHandler, Default_Handler
.weak EXTI15_10_IRQHandler
.thumb_set EXTI15_10_IRQHandler, Default_Handler
.weak RTC_Alarm_IRQHandler
.thumb_set RTC_Alarm_IRQHandler, Default_Handler
.weak OTG_FS_WKUP_IRQHandler
.thumb_set OTG_FS_WKUP_IRQHandler, Default_Handler
.weak DMA1_Stream7_IRQHandler
.thumb_set DMA1_Stream7_IRQHandler, Default_Handler
.weak SDIO_IRQHandler
.thumb_set SDIO_IRQHandler, Default_Handler
.weak TIM5_IRQHandler
.thumb_set TIM5_IRQHandler, Default_Handler
.weak SPI3_IRQHandler
.thumb_set SPI3_IRQHandler, Default_Handler
.weak DMA2_Stream0_IRQHandler
.thumb_set DMA2_Stream0_IRQHandler, Default_Handler
.weak DMA2_Stream1_IRQHandler
.thumb_set DMA2_Stream1_IRQHandler, Default_Handler
.weak DMA2_Stream2_IRQHandler
.thumb_set DMA2_Stream2_IRQHandler, Default_Handler
.weak DMA2_Stream3_IRQHandler
.thumb_set DMA2_Stream3_IRQHandler, Default_Handler
.weak DMA2_Stream4_IRQHandler
.thumb_set DMA2_Stream4_IRQHandler, Default_Handler
.weak OTG_FS_IRQHandler
.thumb_set OTG_FS_IRQHandler, Default_Handler
.weak DMA2_Stream5_IRQHandler
.thumb_set DMA2_Stream5_IRQHandler, Default_Handler
.weak DMA2_Stream6_IRQHandler
.thumb_set DMA2_Stream6_IRQHandler, Default_Handler
.weak DMA2_Stream7_IRQHandler
.thumb_set DMA2_Stream7_IRQHandler, Default_Handler
.weak USART6_IRQHandler
.thumb_set USART6_IRQHandler, Default_Handler
.weak I2C3_EV_IRQHandler
.thumb_set I2C3_EV_IRQHandler, Default_Handler
.weak I2C3_ER_IRQHandler
.thumb_set I2C3_ER_IRQHandler, Default_Handler
.weak FPU_IRQHandler
.thumb_set FPU_IRQHandler, Default_Handler
.weak SPI4_IRQHandler
.thumb_set SPI4_IRQHandler, Default_Handler
EOF

# ─── 4. LINKER SCRIPT ───────────────────────────────────────────────────────
# STM32F401CCU6.ld
#
# STM32F401CCU6 memory (RM0368 Tables 1 & 2):
#   Flash: 256 KB at 0x08000000
#   RAM:    64 KB at 0x20000000
cat > STM32F401CCU6.ld << 'EOF'
ENTRY(Reset_Handler)

_Min_Heap_Size  = 0x200;
_Min_Stack_Size = 0x400;

MEMORY
{
    FLASH (rx)  : ORIGIN = 0x08000000, LENGTH = 256K
    RAM   (rwx) : ORIGIN = 0x20000000, LENGTH = 64K
}

PROVIDE(_estack = ORIGIN(RAM) + LENGTH(RAM));

SECTIONS
{
    .text :
    {
        . = ALIGN(4);
        KEEP(*(.isr_vector))
        . = ALIGN(4);
        *(.text)
        *(.text*)
        KEEP(*(.init))
        KEEP(*(.fini))
        *(.rodata)
        *(.rodata*)

        . = ALIGN(4);
        _preinit_array_start = .;
        KEEP(*(.preinit_array*))
        _preinit_array_end = .;

        . = ALIGN(4);
        _init_array_start = .;
        KEEP(*(SORT(.init_array.*)))
        KEEP(*(.init_array*))
        _init_array_end = .;

        . = ALIGN(4);
        _fini_array_start = .;
        KEEP(*(SORT(.fini_array.*)))
        KEEP(*(.fini_array*))
        _fini_array_end = .;

        . = ALIGN(4);
        _etext = .;
    } > FLASH

    _sidata = LOADADDR(.data);

    .data :
    {
        . = ALIGN(4);
        _sdata = .;
        *(.data)
        *(.data*)
        *(.RamFunc)
        *(.RamFunc*)
        . = ALIGN(4);
        _edata = .;
    } > RAM AT > FLASH

    .bss (NOLOAD) :
    {
        . = ALIGN(4);
        _sbss = .;
        __bss_start__ = _sbss;
        *(.bss)
        *(.bss*)
        *(COMMON)
        . = ALIGN(4);
        _ebss = .;
        __bss_end__ = _ebss;
    } > RAM

    ._user_heap_stack (NOLOAD) :
    {
        . = ALIGN(8);
        PROVIDE(end  = .);
        PROVIDE(_end = .);
        . = . + _Min_Heap_Size;
        . = ALIGN(8);
        . = . + _Min_Stack_Size;
        . = ALIGN(8);
    } > RAM

    ASSERT(. <= ORIGIN(RAM) + LENGTH(RAM), "RAM overflow!")

    /DISCARD/ :
    {
        *(.ARM.exidx*)
        *(.ARM.extab*)
        *(.note.gnu.build-id)
        *(.comment*)
    }
}
EOF

# ─── 5. MAKEFILE ────────────────────────────────────────────────────────────
cat > Makefile << 'EOF'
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
EOF

# ─── 6. OPENOCD CONFIG ──────────────────────────────────────────────────────
cat > openocd.cfg << 'EOF'
source [find interface/stlink.cfg]

transport select swd

# 2 MHz is safe for most boards; raise to 4000 if wiring is short and clean.
adapter speed 2000

# reset_config none — don't drive NRST. Safe for clones where NRST is unconnected.
# If NRST is wired use: reset_config srst_only srst_nogate
reset_config none

source [find target/stm32f4x.cfg]

gdb_memory_map enable
gdb_flash_program enable
EOF

# ─── 7. DEBUG SCRIPTS ───────────────────────────────────────────────────────
mkdir -p debug

# Download gdb-dashboard (optional — gracefully skipped if offline)
if command -v curl &>/dev/null; then
    curl -fsSL https://raw.githubusercontent.com/cyrus-and/gdb-dashboard/master/.gdbinit \
        -o debug/gdb-dashboard.gdb \
        || { echo ">> WARNING: Could not download gdb-dashboard."; : > debug/gdb-dashboard.gdb; }
elif command -v wget &>/dev/null; then
    wget -q https://raw.githubusercontent.com/cyrus-and/gdb-dashboard/master/.gdbinit \
        -O debug/gdb-dashboard.gdb \
        || { echo ">> WARNING: Could not download gdb-dashboard."; : > debug/gdb-dashboard.gdb; }
else
    echo ">> WARNING: Neither curl nor wget found. Skipping gdb-dashboard download."
    : > debug/gdb-dashboard.gdb
fi

# GDB connection + load commands (sourced at end of the generated init file)
cat > debug/debug.gdb << 'EOF'
set mem inaccessible-by-default off
set print pretty on

target remote localhost:3333

monitor reset halt
load

break main
continue
EOF

# ─── 8. DEBUG.SH ────────────────────────────────────────────────────────────
# debug.sh — Start OpenOCD + GDB in a tmux session.
#
# Layout (left 42% | right 58%):
#
#   ┌──────────────────────────┬───────────────────────────────┐
#   │                          │   assembly  (~30% of right)   │
#   │   GDB prompt / source    ├───────────────────────────────┤
#   │        (~65% tall)       │   registers (~20% of right)   │
#   │                          ├───────────────────────────────┤
#   ├──────────────────────────┤   locals    (~25% of right)   │
#   │   stack  (~35% tall)     ├───────────────────────────────┤
#   │                          │   watch     (~25% of right)   │
#   └──────────────────────────┴───────────────────────────────┘
#
# Quitting GDB (q / Ctrl-D) tears everything down cleanly:
#   OpenOCD killed, tmux session killed, temp files removed, terminal restored.
#
# Falls back to a plain single-window GDB session if tmux is not installed.
cat > debug.sh << 'EOF'
#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

ELF="$SCRIPT_DIR/build/main.elf"
OCD_CFG="$SCRIPT_DIR/openocd.cfg"
OCD_LOG="$SCRIPT_DIR/openocd.log"
GDB_DASHBOARD="$SCRIPT_DIR/debug/gdb-dashboard.gdb"
GDB_INIT="$SCRIPT_DIR/debug/debug.gdb"
SESSION="stm32dbg"

OCD_PID=""
TMPGDB=""
SENTINEL=""
SENTINEL_PID=""

# ── Cleanup ───────────────────────────────────────────────────────────────────
# Single authoritative cleanup — runs on EXIT, INT, TERM.
# Every command is idempotent; safe to call more than once.
cleanup() {
    # Remove temp files first so no second trigger fires
    [[ -n "$SENTINEL" ]] && rm -f "$SENTINEL"
    [[ -n "$TMPGDB"   ]] && rm -f "$TMPGDB"

    # Stop the sentinel poller background job
    if [[ -n "$SENTINEL_PID" ]]; then
        kill "$SENTINEL_PID" 2>/dev/null || true
        wait "$SENTINEL_PID" 2>/dev/null || true
    fi

    # Kill OpenOCD and remove its log
    if [[ -n "$OCD_PID" ]]; then
        kill "$OCD_PID" 2>/dev/null || true
        wait "$OCD_PID" 2>/dev/null || true
    fi
    rm -f "$OCD_LOG"

    # Kill the tmux session — takes every pane's child process with it
    tmux kill-session -t "$SESSION" 2>/dev/null || true

    # Restore terminal: show cursor, reset all attributes.
    # Do NOT clear the screen — leave the last GDB output visible.
    tput cnorm 2>/dev/null || true
    tput sgr0  2>/dev/null || true
    echo  # ensure the shell prompt lands on a fresh line
}
trap cleanup EXIT INT TERM

# ── Sanity checks ─────────────────────────────────────────────────────────────
[[ -f "$ELF"     ]] || { echo "ERROR: $ELF not found — run 'make' first." >&2; exit 1; }
[[ -f "$OCD_CFG" ]] || { echo "ERROR: $OCD_CFG not found." >&2; exit 1; }

# ── Start OpenOCD ─────────────────────────────────────────────────────────────
echo ">> Starting OpenOCD..."
openocd -f "$OCD_CFG" > "$OCD_LOG" 2>&1 &
OCD_PID=$!

echo ">> Waiting for OpenOCD (up to 5 s)..."
READY=0
for _i in $(seq 1 50); do
    if ! kill -0 "$OCD_PID" 2>/dev/null; then
        echo "ERROR: OpenOCD exited unexpectedly. Log:" >&2
        cat "$OCD_LOG" >&2
        exit 1
    fi
    if grep -q "Listening on port 3333" "$OCD_LOG" 2>/dev/null; then
        READY=1
        break
    fi
    sleep 0.1
done

if [[ "$READY" -eq 0 ]]; then
    echo "ERROR: OpenOCD did not become ready within 5 s. Log:" >&2
    cat "$OCD_LOG" >&2
    exit 1
fi
echo ">> OpenOCD ready (pid $OCD_PID)"

# ── Fallback: no tmux ─────────────────────────────────────────────────────────
if ! command -v tmux &>/dev/null; then
    echo ">> WARNING: tmux not found — falling back to plain GDB."
    EXTRA_INIT=()
    [[ -s "$GDB_DASHBOARD" ]] && EXTRA_INIT=(-x "$GDB_DASHBOARD")
    arm-none-eabi-gdb "$ELF" -q \
        -ex "set auto-load safe-path $SCRIPT_DIR" \
        "${EXTRA_INIT[@]}" \
        -x "$GDB_INIT"
    exit 0
fi

# ── Sentinel file ─────────────────────────────────────────────────────────────
# GDB's hook-quit touches this file so the outer script knows GDB has finished
# cleanly. We poll for it in a background subshell and detach tmux when it
# appears. This avoids the race where hook-quit kills the session while GDB is
# still alive inside the hook.
SENTINEL=$(mktemp /tmp/stm32-quit-XXXXXX)
rm -f "$SENTINEL"   # start absent — GDB creates it on quit

# ── Temp GDB init file ────────────────────────────────────────────────────────
TMPGDB=$(mktemp /tmp/stm32-gdb-XXXXXX.gdb)

# ── Build tmux layout ─────────────────────────────────────────────────────────
tmux kill-session -t "$SESSION" 2>/dev/null || true

# Create detached session with explicit dimensions.
# 220×50 is a safe bootstrap size; tmux resizes to the real terminal on attach.
tmux new-session -d -s "$SESSION" -x 220 -y 50
sleep 0.2   # let the event loop initialise the session

# ─── Pane creation ────────────────────────────────────────────────────────────
#
# All pane IDs (#{pane_id} = %N) are stable — they never renumber after splits.
# We use -l N% (tmux ≥3.1) for predictable absolute percentages.
#
# Split sequence:
#   1.  Full window                → P_GDB  (left-top:  GDB prompt + source)
#   2.  Split P_GDB right  58%    → P_ASM  (right col, top: assembly)
#   3.  Split P_GDB bottom 35%    → P_STACK (left-bottom: call stack)
#   4.  Split P_ASM  bottom 70%   → P_REGS (right; P_ASM keeps top ~30%)
#   5.  Split P_REGS bottom 71%   → P_LOC  (right; P_REGS keeps top ~29%)
#   6.  Split P_LOC  bottom 50%   → P_WATCH (right; P_LOC keeps top 50%)
#
# Final proportions (approximate, right column):
#   assembly   ~30%   registers ~20%   locals ~25%   watch ~25%

P_GDB=$(tmux display-message -p -t "${SESSION}:0" '#{pane_id}')

# Right column — 58% of total width
P_ASM=$(tmux split-window -h -t "$P_GDB"  -l '58%' -P -F '#{pane_id}')

# Left-bottom — call stack, 35% of left column height
P_STACK=$(tmux split-window -v -t "$P_GDB" -l '35%' -P -F '#{pane_id}')

# Right column subdivisions (top-down)
P_REGS=$( tmux split-window -v -t "$P_ASM"  -l '70%' -P -F '#{pane_id}')
P_LOC=$(  tmux split-window -v -t "$P_REGS" -l '71%' -P -F '#{pane_id}')
P_WATCH=$(tmux split-window -v -t "$P_LOC"  -l '50%' -P -F '#{pane_id}')

tmux select-pane -t "$P_GDB"

# ── Grab TTY paths ────────────────────────────────────────────────────────────
tty_of() { tmux display-message -p -t "$1" '#{pane_tty}'; }

TTY_ASM=$(  tty_of "$P_ASM")
TTY_REGS=$( tty_of "$P_REGS")
TTY_LOC=$(  tty_of "$P_LOC")
TTY_WATCH=$(tty_of "$P_WATCH")
TTY_STACK=$(tty_of "$P_STACK")

# ── Start listeners in secondary panes ────────────────────────────────────────
# Each pane hides its cursor then loops cat on its own TTY path.
# gdb-dashboard writes rendered panel output directly to these TTY paths.
# The while loop is purely defensive — cat on a character-device TTY does not
# return on its own under normal use.
start_listener() {
    local pane=$1 tty=$2
    tmux send-keys -t "$pane" \
        "tput civis; while :; do cat '$tty' 2>/dev/null; done" \
        Enter
}

start_listener "$P_ASM"   "$TTY_ASM"
start_listener "$P_REGS"  "$TTY_REGS"
start_listener "$P_LOC"   "$TTY_LOC"
start_listener "$P_WATCH" "$TTY_WATCH"
start_listener "$P_STACK" "$TTY_STACK"

# Let listener shells reach the cat call before GDB starts writing
sleep 0.6

# ── Write temp GDB init ───────────────────────────────────────────────────────
{
    if [[ -s "$GDB_DASHBOARD" ]]; then
        echo "source $GDB_DASHBOARD"
        echo ""

        # Enable exactly the modules we have panes for.
        # 'source' renders inline in the GDB pane — no -output redirect for it.
        echo "dashboard -layout source assembly registers variables expressions stack"
        echo ""

        # Route each module to its dedicated pane TTY.
        echo "dashboard assembly    -output $TTY_ASM"
        echo "dashboard registers   -output $TTY_REGS"
        echo "dashboard variables   -output $TTY_LOC"
        echo "dashboard expressions -output $TTY_WATCH"
        echo "dashboard stack       -output $TTY_STACK"
        echo ""

        # Style
        echo "dashboard assembly -style context 20"
        echo "dashboard -style divider-fill-char ─"
        echo ""
    fi

    # hook-quit: write the sentinel file only — do NOT kill the tmux session
    # here. GDB is still alive inside the hook at this point; killing the
    # session now races with GDB's own cleanup and leaves the terminal broken.
    # The outer script's sentinel poller detaches tmux after GDB has returned,
    # letting the EXIT trap run cleanup exactly once.
    cat <<HOOK
define hook-quit
  shell touch '$SENTINEL'
end
HOOK
    echo ""

    # Connect to OpenOCD, load the firmware, break at main
    echo "source $GDB_INIT"

} > "$TMPGDB"

# ── Launch GDB in the primary pane ───────────────────────────────────────────
# printf %q safely shell-quotes each path for the bash command tmux will send.
GDB_CMD=$(printf \
    "arm-none-eabi-gdb %q -q -ex 'set auto-load safe-path %q' -x %q" \
    "$ELF" "$SCRIPT_DIR" "$TMPGDB")

tmux send-keys -t "$P_GDB" "$GDB_CMD" Enter

# ── Sentinel poller ───────────────────────────────────────────────────────────
# Runs in the background. When hook-quit writes the sentinel file we detach
# the tmux client so attach-session returns in the parent, which triggers the
# EXIT trap and runs cleanup exactly once.
(
    while [[ ! -f "$SENTINEL" ]]; do
        sleep 0.25
    done
    tmux detach-client -s "$SESSION" 2>/dev/null || true
) &
SENTINEL_PID=$!

# ── Attach ────────────────────────────────────────────────────────────────────
# Blocks until the session is detached (sentinel fired) or destroyed (terminal
# closed / external kill). Either way the EXIT trap fires on return.
tmux attach-session -t "$SESSION" 2>/dev/null || true

# EXIT trap → cleanup() runs here
EOF

chmod +x debug.sh

# ─── 9. PROJECT SKELETON ────────────────────────────────────────────────────
mkdir -p SOURCE INCLUDE

if [[ ! -f SOURCE/main.c ]]; then
cat > SOURCE/main.c << 'EOF'
/**
 * main.c — STM32F401CCU6 LED blink, bare-metal (no HAL)
 *
 * Target board : WeAct / BlackPill STM32F401CCU6
 * LED          : PC13, active-low (LED on when pin is driven LOW)
 * Clock        : 16 MHz HSI (reset default — no PLL configured)
 *
 * Register references: RM0368 (STM32F401 reference manual)
 *   RCC base  0x40023800  §6
 *   GPIO base 0x40020800  §8
 */

#define RCC_BASE    0x40023800UL
#define GPIOC_BASE  0x40020800UL

#define RCC_AHB1ENR          (*(volatile unsigned long *)(RCC_BASE  + 0x30UL))
#define RCC_AHB1ENR_GPIOCEN  (1UL << 2)

#define GPIOC_MODER     (*(volatile unsigned long *)(GPIOC_BASE + 0x00UL))
#define GPIOC_OTYPER    (*(volatile unsigned long *)(GPIOC_BASE + 0x04UL))
#define GPIOC_OSPEEDR   (*(volatile unsigned long *)(GPIOC_BASE + 0x08UL))
#define GPIOC_PUPDR     (*(volatile unsigned long *)(GPIOC_BASE + 0x0CUL))
#define GPIOC_BSRR      (*(volatile unsigned long *)(GPIOC_BASE + 0x18UL))

#define PIN13           13U
#define MODER_OUTPUT    0x1UL

/* Calibrated for 16 MHz HSI: ~3 cycles/iteration → ~500 ms per call.
   Adjust if you configure the PLL to a higher speed. */
#define DELAY_TICKS     2666666UL

/**
 * SystemInit — called by startup before .data/.bss are initialised.
 *
 * Marked weak so ST's system_stm32f4xx.c overrides it if present.
 * Enables the FPU (CP10+CP11) — required for -mfloat-abi=hard.
 */
__attribute__((weak)) void SystemInit(void)
{
    *((volatile unsigned long *)0xE000ED88UL) |= (0xFUL << 20);
    __asm volatile ("dsb");
    __asm volatile ("isb");
}

static void delay(volatile unsigned long ticks)
{
    while (ticks--) {}
}

int main(void)
{
    /* Enable GPIOC clock. Dummy read ensures clock is up before first access. */
    RCC_AHB1ENR |= RCC_AHB1ENR_GPIOCEN;
    (void)RCC_AHB1ENR;

    /* Configure PC13 as push-pull output, low speed, no pull. */
    GPIOC_MODER  &= ~(0x3UL  << (PIN13 * 2));
    GPIOC_MODER  |=  (MODER_OUTPUT << (PIN13 * 2));
    GPIOC_OTYPER  &= ~(1UL   << PIN13);
    GPIOC_OSPEEDR &= ~(0x3UL << (PIN13 * 2));
    GPIOC_PUPDR   &= ~(0x3UL << (PIN13 * 2));

    /* Blink. BSRR is atomic: upper 16 bits reset, lower 16 bits set.
       PC13 is active-low: HIGH = LED off, LOW = LED on. */
    while (1)
    {
        GPIOC_BSRR = (1UL << PIN13);           /* HIGH → LED off */
        delay(DELAY_TICKS);
        GPIOC_BSRR = (1UL << (PIN13 + 16));    /* LOW  → LED on  */
        delay(DELAY_TICKS);
    }
}
EOF
fi

# ─── DONE ────────────────────────────────────────────────────────────────────
echo ""
echo ">> Done. Project layout:"
echo "   SOURCE/main.c          (not overwritten on re-run)"
echo "   INCLUDE/"
echo "   startup_stm32f401xc.s"
echo "   STM32F401CCU6.ld"
echo "   Makefile"
echo "   openocd.cfg"
echo "   debug.sh"
echo "   debug/debug.gdb"
echo "   debug/gdb-dashboard.gdb"
echo ""
echo ">> Build"
echo "   make                   build"
echo "   make VERBOSE=1         show every compiler invocation"
echo "   make SEMIHOST=1        route printf through ST-Link (no UART needed)"
echo ""
echo ">> Inspect"
echo "   make size              raw section sizes"
echo "   make meminfo           colour-coded Flash / RAM usage"
echo "   make stackreport       per-function stack usage (needs -fstack-usage)"
echo "   make disasm            interleaved C + disassembly in less"
echo "   make symbols           symbol table sorted by size"
echo ""
echo ">> Hardware"
echo "   make flash             build + flash via ST-Link"
echo "   make reset             pulse reset without reflashing"
echo "   make erase             erase all Flash"
echo "   make debug             build + GDB in tmux (falls back to plain GDB if tmux absent)"
