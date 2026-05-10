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
