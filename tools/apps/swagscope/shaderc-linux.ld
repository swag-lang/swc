/* Collect the surviving compiler fragments after section garbage collection.
   Use the default layout for constructors, unwind records, and TLS. */
SECTIONS
{
    .text.shaderc 0 : { *(.text .text.*) }
    .rodata.shaderc 0 : { *(.rodata .rodata.*) }
    .gcc_except_table.shaderc 0 : { *(.gcc_except_table .gcc_except_table.*) }
    .data.rel.ro.shaderc 0 : { *(.data.rel.ro .data.rel.ro.*) }
    .data.shaderc 0 : { *(.data .data.*) }
    .bss.shaderc 0 : { *(.bss .bss.*) }
}
INSERT BEFORE .text;
