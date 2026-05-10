#!/bin/bash

set -euo pipefail

die() {
    echo "ERROR: $*" >&2
    exit 1
}

read -rp "Install necessary packages? [y/N] " ans
if [[ "$ans" == "y" || "$ans" == "Y" ]]; then
    echo ">> syncing package database..."
    sudo pacman -Syy || die "Failed to sync package database"

    echo ">> installing packages..."
    sudo pacman -S --needed \
        arm-none-eabi-gcc \
        arm-none-eabi-newlib \
        arm-none-eabi-gdb || die "Failed to install packages"

    if command -v yay &>/dev/null; then
        yay -S --needed openocd-git || die "Failed to install openocd-git"
    else
        echo ">> WARNING: 'yay' not found. Install openocd-git manually or install yay first."
    fi
fi

for tool in arm-none-eabi-gcc arm-none-eabi-objcopy openocd; do
    command -v "$tool" &>/dev/null || die "'$tool' not found. Re-run and choose to install packages."
done

echo ">> generating project files..."

# --------------------------------------------------------------------------
# startup_stm32f401xc.s
#
# Matches ST's official cmsis-device-f4 GCC startup exactly:
#   https://github.com/STMicroelectronics/cmsis-device-f4/blob/master/
#         Source/Templates/gcc/startup_stm32f401xe.s
# (xe and xc share identical vector tables for the F401; xc = 256K flash)
#
# Key points vs the previous version:
#  - .fpu softvfp  (GCC startup directive; hard-float ABI is a compiler flag,
#    not a startup directive.  Using fpv4-sp-d16 here causes gas to emit
#    VFP instructions unconditionally, which is wrong for a startup file.)
#  - SystemInit is called BEFORE .data copy / .bss zero, matching ST's
#    official order (SystemInit must not rely on .data/.bss being ready).
#  - Data copy uses index register r3 (ST's style), not post-increment.
#  - NO manual FPU CPACR enable here — that is done inside SystemInit()
#    (see system_stm32f4xx.c from ST). If you use a stub SystemInit,
#    add the CPACR write there, not in the startup.
#  - .thumb_func on Default_Handler (required so Thumb bit is set in alias).
#  - g_pfnVectors .size closes correctly after all vectors.
#  - 85 external interrupt vectors per RM0368 Rev6 Table 38 (STM32F401xC/xE).
# --------------------------------------------------------------------------
cat > startup_stm32f401xc.s << 'EOF'
/**
 * @file    startup_stm32f401xc.s
 * @brief   STM32F401xC GCC startup — matches ST cmsis-device-f4 official file.
 *          Target: STM32F401CCU6 (256 KB Flash, 64 KB RAM, Cortex-M4F)
 */

.syntax unified
.cpu cortex-m4
.fpu softvfp
.thumb

.global g_pfnVectors
.global Default_Handler

/* ========== RESET HANDLER ========== */
.section .text.Reset_Handler
.weak  Reset_Handler
.type  Reset_Handler, %function
Reset_Handler:
    ldr   sp, =_estack          /* set stack pointer */

    /* Call SystemInit FIRST (clock, FPU CPACR, etc.) */
    bl    SystemInit

    /* Copy .data from Flash to RAM
       r0 = dest (_sdata), r1 = limit (_edata), r2 = src (_sidata), r3 = index */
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

    /* C++ static constructors + newlib init */
    bl    __libc_init_array

    /* Jump to application */
    bl    main
    bx    lr

.size Reset_Handler, .-Reset_Handler

/* ========== DEFAULT HANDLER ========== */
.section .text.Default_Handler,"ax",%progbits
.thumb_func
Default_Handler:
Infinite_Loop:
    b Infinite_Loop
.size Default_Handler, .-Default_Handler

/* ========== VECTOR TABLE ========== */
/* Per RM0368 Rev6 Table 38 — STM32F401xB/C/D/E */
.section .isr_vector,"a",%progbits
.type g_pfnVectors, %object

g_pfnVectors:
    /* Cortex-M4 core exceptions */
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

    /* External interrupts — position 0..84 */
    .word WWDG_IRQHandler                   /* 0:  Window WatchDog */
    .word PVD_IRQHandler                    /* 1:  PVD via EXTI */
    .word TAMP_STAMP_IRQHandler             /* 2:  Tamper/Timestamp via EXTI */
    .word RTC_WKUP_IRQHandler               /* 3:  RTC Wakeup via EXTI */
    .word FLASH_IRQHandler                  /* 4:  Flash */
    .word RCC_IRQHandler                    /* 5:  RCC */
    .word EXTI0_IRQHandler                  /* 6:  EXTI Line 0 */
    .word EXTI1_IRQHandler                  /* 7:  EXTI Line 1 */
    .word EXTI2_IRQHandler                  /* 8:  EXTI Line 2 */
    .word EXTI3_IRQHandler                  /* 9:  EXTI Line 3 */
    .word EXTI4_IRQHandler                  /* 10: EXTI Line 4 */
    .word DMA1_Stream0_IRQHandler           /* 11: DMA1 Stream 0 */
    .word DMA1_Stream1_IRQHandler           /* 12: DMA1 Stream 1 */
    .word DMA1_Stream2_IRQHandler           /* 13: DMA1 Stream 2 */
    .word DMA1_Stream3_IRQHandler           /* 14: DMA1 Stream 3 */
    .word DMA1_Stream4_IRQHandler           /* 15: DMA1 Stream 4 */
    .word DMA1_Stream5_IRQHandler           /* 16: DMA1 Stream 5 */
    .word DMA1_Stream6_IRQHandler           /* 17: DMA1 Stream 6 */
    .word ADC_IRQHandler                    /* 18: ADC1 */
    .word 0                                 /* 19: Reserved */
    .word 0                                 /* 20: Reserved */
    .word 0                                 /* 21: Reserved */
    .word 0                                 /* 22: Reserved */
    .word EXTI9_5_IRQHandler                /* 23: EXTI Lines [9:5] */
    .word TIM1_BRK_TIM9_IRQHandler          /* 24: TIM1 Break + TIM9 */
    .word TIM1_UP_TIM10_IRQHandler          /* 25: TIM1 Update + TIM10 */
    .word TIM1_TRG_COM_TIM11_IRQHandler     /* 26: TIM1 Trig/Com + TIM11 */
    .word TIM1_CC_IRQHandler                /* 27: TIM1 Capture Compare */
    .word TIM2_IRQHandler                   /* 28: TIM2 */
    .word TIM3_IRQHandler                   /* 29: TIM3 */
    .word TIM4_IRQHandler                   /* 30: TIM4 */
    .word I2C1_EV_IRQHandler                /* 31: I2C1 Event */
    .word I2C1_ER_IRQHandler                /* 32: I2C1 Error */
    .word I2C2_EV_IRQHandler                /* 33: I2C2 Event */
    .word I2C2_ER_IRQHandler                /* 34: I2C2 Error */
    .word SPI1_IRQHandler                   /* 35: SPI1 */
    .word SPI2_IRQHandler                   /* 36: SPI2 */
    .word USART1_IRQHandler                 /* 37: USART1 */
    .word USART2_IRQHandler                 /* 38: USART2 */
    .word 0                                 /* 39: Reserved */
    .word EXTI15_10_IRQHandler              /* 40: EXTI Lines [15:10] */
    .word RTC_Alarm_IRQHandler              /* 41: RTC Alarm (A+B) via EXTI */
    .word OTG_FS_WKUP_IRQHandler            /* 42: USB OTG FS Wakeup via EXTI */
    .word 0                                 /* 43: Reserved */
    .word 0                                 /* 44: Reserved */
    .word 0                                 /* 45: Reserved */
    .word 0                                 /* 46: Reserved */
    .word DMA1_Stream7_IRQHandler           /* 47: DMA1 Stream 7 */
    .word 0                                 /* 48: Reserved */
    .word SDIO_IRQHandler                   /* 49: SDIO */
    .word TIM5_IRQHandler                   /* 50: TIM5 */
    .word SPI3_IRQHandler                   /* 51: SPI3 */
    .word 0                                 /* 52: Reserved */
    .word 0                                 /* 53: Reserved */
    .word 0                                 /* 54: Reserved */
    .word 0                                 /* 55: Reserved */
    .word DMA2_Stream0_IRQHandler           /* 56: DMA2 Stream 0 */
    .word DMA2_Stream1_IRQHandler           /* 57: DMA2 Stream 1 */
    .word DMA2_Stream2_IRQHandler           /* 58: DMA2 Stream 2 */
    .word DMA2_Stream3_IRQHandler           /* 59: DMA2 Stream 3 */
    .word DMA2_Stream4_IRQHandler           /* 60: DMA2 Stream 4 */
    .word 0                                 /* 61: Reserved */
    .word 0                                 /* 62: Reserved */
    .word 0                                 /* 63: Reserved */
    .word 0                                 /* 64: Reserved */
    .word 0                                 /* 65: Reserved */
    .word 0                                 /* 66: Reserved */
    .word OTG_FS_IRQHandler                 /* 67: USB OTG FS */
    .word DMA2_Stream5_IRQHandler           /* 68: DMA2 Stream 5 */
    .word DMA2_Stream6_IRQHandler           /* 69: DMA2 Stream 6 */
    .word DMA2_Stream7_IRQHandler           /* 70: DMA2 Stream 7 */
    .word USART6_IRQHandler                 /* 71: USART6 */
    .word I2C3_EV_IRQHandler                /* 72: I2C3 Event */
    .word I2C3_ER_IRQHandler                /* 73: I2C3 Error */
    .word 0                                 /* 74: Reserved */
    .word 0                                 /* 75: Reserved */
    .word 0                                 /* 76: Reserved */
    .word 0                                 /* 77: Reserved */
    .word 0                                 /* 78: Reserved */
    .word 0                                 /* 79: Reserved */
    .word 0                                 /* 80: Reserved */
    .word FPU_IRQHandler                    /* 81: FPU */
    .word 0                                 /* 82: Reserved */
    .word 0                                 /* 83: Reserved */
    .word SPI4_IRQHandler                   /* 84: SPI4 */

.size g_pfnVectors, .-g_pfnVectors

/* ========== WEAK ALIASES ========== */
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

# --------------------------------------------------------------------------
# STM32F401CCU6.ld
#
# STM32F401CCU6: 256 KB Flash, 64 KB RAM (RM0368 Table 1)
# Flash origin 0x08000000, RAM origin 0x20000000 (RM0368 Table 2)
#
# Matches CubeMX-generated linker script structure for STM32F401xC GCC.
# Key correctness points:
#  - _estack at top of RAM (used by vector table word 0 and startup ldr sp)
#  - _sidata = LOADADDR(.data) — must be inside SECTIONS block
#  - Heap grows up from _end; stack grows down from _estack
#  - ASSERT catches heap+stack overflow at link time
#  - .ARM.exidx kept (M4 has unwind tables unlike M0+) then discarded
# --------------------------------------------------------------------------
cat > STM32F401CCU6.ld << 'EOF'
ENTRY(Reset_Handler)

_Min_Heap_Size  = 0x200;   /* 512 B */
_Min_Stack_Size = 0x400;   /* 1 KB  */

MEMORY
{
    FLASH (rx)  : ORIGIN = 0x08000000, LENGTH = 256K
    RAM   (rwx) : ORIGIN = 0x20000000, LENGTH = 64K
}

PROVIDE(_estack = ORIGIN(RAM) + LENGTH(RAM));

SECTIONS
{
    /* ---- Read-only sections in Flash ---- */
    .text :
    {
        . = ALIGN(4);
        KEEP(*(.isr_vector))        /* Vector table must be first */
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

    /* LMA of the .data load image (must follow .text in SECTIONS) */
    _sidata = LOADADDR(.data);

    /* ---- Initialised data: loaded from Flash, runs in RAM ---- */
    .data :
    {
        . = ALIGN(4);
        _sdata = .;
        *(.data)
        *(.data*)
        *(.RamFunc)     /* Functions that must execute from RAM */
        *(.RamFunc*)
        . = ALIGN(4);
        _edata = .;
    } > RAM AT > FLASH

    /* ---- Zero-initialised data ---- */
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

    /* ---- Heap then stack — overflow caught at link time ---- */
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

# --------------------------------------------------------------------------
# Makefile
#
# CPU_FLAGS centralises all M4+FPU flags so they are identical for compile,
# assemble, and link — a mismatch here is the #1 cause of hard faults on
# startup with hard-float code.
#
# -mfloat-abi=hard: arm-none-eabi-gcc ships a hard-float multilib for M4F;
# --specs=nano.specs selects the matching nano libc variant automatically.
#
# Startup file is startup_stm32f401xc.s (at project root, not in SOURCE/).
# --------------------------------------------------------------------------
cat > Makefile << 'EOF'
TARGET    = main
CC        = arm-none-eabi-gcc
OBJCOPY   = arm-none-eabi-objcopy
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

# All three flags must be identical everywhere (compile / assemble / link)
CPU_FLAGS := -mcpu=cortex-m4 -mthumb -mfpu=fpv4-sp-d16 -mfloat-abi=hard

CFLAGS  := $(CPU_FLAGS) \
           -Og -g3 \
           -Wall -Wextra \
           -ffunction-sections -fdata-sections \
           -MMD -MP \
           -I$(PROJ_DIR)INCLUDE

# Plain .s files: assembled with same CPU flags, no C preprocessor
ASFLAGS := $(CPU_FLAGS) -g3

LDFLAGS := -T$(LDSCRIPT) \
           $(CPU_FLAGS) \
           --specs=nano.specs \
           --specs=nosys.specs \
           -Wl,--gc-sections \
           -Wl,-Map=$(BUILD_DIR)/$(TARGET).map

all: $(BUILD_DIR)/$(TARGET).elf $(BUILD_DIR)/$(TARGET).bin
	@$(SIZE) $<

$(BUILD_DIR)/$(TARGET).elf: $(OBJS)
	$(CC) $(LDFLAGS) -o $@ $^

$(BUILD_DIR)/$(TARGET).bin: $(BUILD_DIR)/$(TARGET).elf
	$(OBJCOPY) -O binary $< $@

$(BUILD_DIR)/%.o: $(PROJ_DIR)%.c | $(BUILD_DIR)
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -c -o $@ $<

$(BUILD_DIR)/%.o: $(PROJ_DIR)%.s | $(BUILD_DIR)
	@mkdir -p $(dir $@)
	$(CC) $(ASFLAGS) -c -o $@ $<

$(OBJS_ST): $(STARTUP_S) | $(BUILD_DIR)
	$(CC) $(ASFLAGS) -c -o $@ $<

$(BUILD_DIR):
	mkdir -p $(BUILD_DIR)

-include $(OBJS_C:.o=.d)

flash: $(BUILD_DIR)/$(TARGET).bin
	openocd -f "$(PROJ_DIR)openocd.cfg" \
	        -c "init" \
	        -c "reset halt" \
	        -c "program \"$<\" 0x08000000 verify" \
	        -c "reset run" \
	        -c "exit"

debug: $(BUILD_DIR)/$(TARGET).elf
	bash "$(PROJ_DIR)debug.sh"

size: $(BUILD_DIR)/$(TARGET).elf
	$(SIZE) $<

clean:
	rm -rf $(BUILD_DIR)

.PHONY: all flash debug size clean
EOF

# --------------------------------------------------------------------------
# openocd.cfg — stm32f4x target, ST-Link v2
# --------------------------------------------------------------------------
cat > openocd.cfg << 'EOF'
source [find interface/stlink.cfg]

transport select swd

adapter speed 2000

# none: works with cheap ST-Link V2 clones where NRST is unconnected.
# If your board has NRST wired, replace with: reset_config srst_only srst_nogate
reset_config none

source [find target/stm32f4x.cfg]

gdb memory_map enable
gdb flash_program enable
EOF

# --------------------------------------------------------------------------
# debug/debug.gdb
# --------------------------------------------------------------------------
mkdir -p debug

if command -v curl &>/dev/null; then
    curl -fsSL https://raw.githubusercontent.com/cyrus-and/gdb-dashboard/master/.gdbinit \
        -o debug/gdb-dashboard.gdb \
        || { echo ">> WARNING: Could not download gdb-dashboard. Continuing without it."; : > debug/gdb-dashboard.gdb; }
elif command -v wget &>/dev/null; then
    wget -q https://raw.githubusercontent.com/cyrus-and/gdb-dashboard/master/.gdbinit \
        -O debug/gdb-dashboard.gdb \
        || { echo ">> WARNING: Could not download gdb-dashboard. Continuing without it."; : > debug/gdb-dashboard.gdb; }
else
    echo ">> WARNING: Neither curl nor wget found. Skipping gdb-dashboard download."
    : > debug/gdb-dashboard.gdb
fi

cat > debug/debug.gdb << 'EOF'
set mem inaccessible-by-default off
set print pretty on

target remote localhost:3333

monitor reset halt

load

break main

continue
EOF

# --------------------------------------------------------------------------
# debug.sh
# --------------------------------------------------------------------------
cat > debug.sh << 'EOF'
#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo ">> Starting OpenOCD..."

openocd -f openocd.cfg > openocd.log 2>&1 &
OCD_PID=$!

cleanup() {
    echo ">> Stopping OpenOCD (pid $OCD_PID)..."
    kill "${OCD_PID}" 2>/dev/null || true
}
trap cleanup EXIT

echo ">> Waiting for OpenOCD to be ready (5 s timeout)..."

READY=0
for _i in $(seq 1 50); do
    if ! kill -0 "${OCD_PID}" 2>/dev/null; then
        echo "ERROR: OpenOCD exited unexpectedly. Log:"
        cat openocd.log >&2
        exit 1
    fi
    if grep -q "Listening on port 3333" openocd.log 2>/dev/null; then
        READY=1
        echo ">> OpenOCD ready"
        break
    fi
    sleep 0.1
done

if [[ "$READY" -eq 0 ]]; then
    echo "ERROR: OpenOCD did not become ready within 5 s. Log:"
    cat openocd.log >&2
    exit 1
fi

echo ">> Starting GDB..."

GDB_DASHBOARD_ARG=()
if [[ -s "$SCRIPT_DIR/debug/gdb-dashboard.gdb" ]]; then
    GDB_DASHBOARD_ARG=(-x "$SCRIPT_DIR/debug/gdb-dashboard.gdb")
fi

arm-none-eabi-gdb "$SCRIPT_DIR/build/main.elf" -q \
    -ex "set auto-load safe-path $SCRIPT_DIR" \
    "${GDB_DASHBOARD_ARG[@]}" \
    -x "$SCRIPT_DIR/debug/debug.gdb"
EOF

chmod +x debug.sh

# --------------------------------------------------------------------------
# Project skeleton
# --------------------------------------------------------------------------
mkdir -p SOURCE INCLUDE

if [[ ! -f SOURCE/main.c ]]; then
cat > SOURCE/main.c << 'EOF'
/**
 * main.c — STM32F401CCU6 LED blink (bare register, no HAL)
 *
 * Onboard LED: PC13 (active-low on WeAct/BlackPill boards)
 *
 * Peripheral base addresses (RM0368):
 *   RCC   0x40023800
 *   GPIOC 0x40020800
 *
 * After reset the CPU runs on the 16 MHz HSI.
 * The delay loop is calibrated for 16 MHz — adjust DELAY_TICKS if
 * you later configure the PLL.
 */

/* ---- Register map (only what we need) ---- */
#define RCC_BASE    0x40023800UL
#define GPIOC_BASE  0x40020800UL

/* RCC AHB1 peripheral clock enable (RM0368 §6.3.9) */
#define RCC_AHB1ENR   (*(volatile unsigned long *)(RCC_BASE  + 0x30UL))

/* GPIOC registers (RM0368 §8.4) */
#define GPIOC_MODER   (*(volatile unsigned long *)(GPIOC_BASE + 0x00UL))
#define GPIOC_OTYPER  (*(volatile unsigned long *)(GPIOC_BASE + 0x04UL))
#define GPIOC_OSPEEDR (*(volatile unsigned long *)(GPIOC_BASE + 0x08UL))
#define GPIOC_PUPDR   (*(volatile unsigned long *)(GPIOC_BASE + 0x0CUL))
#define GPIOC_BSRR    (*(volatile unsigned long *)(GPIOC_BASE + 0x18UL))

/* Bit positions */
#define RCC_AHB1ENR_GPIOCEN   (1UL << 2)   /* GPIOC clock enable */
#define PIN13                 13U
#define MODER_OUTPUT          0x1UL         /* 01 = general-purpose output */

/* ~500 ms at 16 MHz HSI (3 cycles per loop iteration) */
#define DELAY_TICKS  2666666UL

/**
 * SystemInit — called by startup before .data/.bss init.
 * Weak so ST's system_stm32f4xx.c overrides it when added to SOURCE/.
 * Enables FPU CPACR — required for hard-float ABI (-mfloat-abi=hard).
 */
__attribute__((weak)) void SystemInit(void)
{
    /* CPACR at 0xE000ED88: CP10+CP11 full access (bits 20-23) */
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
    /* 1. Enable GPIOC clock */
    RCC_AHB1ENR |= RCC_AHB1ENR_GPIOCEN;
    (void)RCC_AHB1ENR; /* dummy read — ensures clock is on before we touch GPIO */

    /* 2. Configure PC13 as output
     *    MODER bits [27:26] = 01 (output); clear first, then set */
    GPIOC_MODER &= ~(0x3UL << (PIN13 * 2));
    GPIOC_MODER |=  (MODER_OUTPUT << (PIN13 * 2));

    /* Push-pull (OTYPER bit 13 = 0, default) */
    GPIOC_OTYPER &= ~(1UL << PIN13);

    /* Low speed (OSPEEDR bits [27:26] = 00, default) */
    GPIOC_OSPEEDR &= ~(0x3UL << (PIN13 * 2));

    /* No pull-up/pull-down (PUPDR bits [27:26] = 00, default) */
    GPIOC_PUPDR &= ~(0x3UL << (PIN13 * 2));

    /* 3. Blink — PC13 is active-low on WeAct BlackPill boards */
    while (1)
    {
        GPIOC_BSRR = (1UL << PIN13);           /* set   PC13 → LED off  */
        delay(DELAY_TICKS);
        GPIOC_BSRR = (1UL << (PIN13 + 16));    /* reset PC13 → LED on   */
        delay(DELAY_TICKS);
    }
}
EOF
fi

echo ""
echo ">> Done. Project structure:"
echo "   INCLUDE/               <- drop .h headers here"
echo "   SOURCE/                <- all .c / .s source files"
echo "   SOURCE/main.c"
echo "   startup_stm32f401xc.s  <- ST official GCC startup (STM32F401xC)"
echo "   STM32F401CCU6.ld       <- 256K Flash / 64K RAM"
echo "   Makefile"
echo "   openocd.cfg"
echo "   debug.sh"
echo "   debug/debug.gdb"
echo "   debug/gdb-dashboard.gdb"
echo ""
echo ">> Run:   make"
echo ">> Flash: make flash"
echo ">> Debug: make debug"
echo ">> Sizes: make size"
