/* Everything lives in the 16 KB RAM at address 0 (see docs/spec.md). */
OUTPUT_ARCH(riscv)
ENTRY(_start)
MEMORY { RAM (rwx) : ORIGIN = 0x00000000, LENGTH = 16K }
STACK_SIZE = 2K;

SECTIONS
{
  .text : { *(.text.init) *(.text .text.*) } > RAM
  .rodata : ALIGN(4) { *(.rodata .rodata.* .srodata .srodata.*) } > RAM
  .data : ALIGN(4) {
    *(.data .data.*)
    __global_pointer$ = . + 0x800;
    *(.sdata .sdata.*)
  } > RAM
  .bss (NOLOAD) : ALIGN(4) {
    __bss_start = .;
    *(.sbss .sbss.* .bss .bss.* COMMON)
    . = ALIGN(4);
    __bss_end = .;
  } > RAM
  __stack_top = ORIGIN(RAM) + LENGTH(RAM);
  ASSERT(__bss_end + STACK_SIZE <= __stack_top, "program too big for 16 KB RAM")
  /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) }
}
