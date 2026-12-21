ENTRY(head)
SECTIONS {
	. = 0x08000000;
	.text : { KEEP(*(.head)) *(.text*) *(.rodata*) }
	.bss 0x03000000 (NOLOAD) : { *(.bss*) *(COMMON) }
	/DISCARD/ : { *(.data*) *(.ARM*) *(.comment*) *(.note*) }
}
