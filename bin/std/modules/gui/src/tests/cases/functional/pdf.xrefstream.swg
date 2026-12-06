#global if #command == Swag.CompilerCommand.Test

using Core, Pdf

private func appendXrefField(bytes: *Array!{u8}, value: u64, width: u64)
{
    for i in reversed(width)
    {
        bytes.add(cast(u8, (value >> (i * 8)) & 255))
    }
}

// A wide binary reference table can reserve its rows and still supplies defaults for absent fields.
#test
{
    const Rows = 70_u64
    for widths in [[0_u64, 3, 0], [1_u64, 4, 2], [2_u64, 5, 3]]
    {
        let fields = widths[0] + widths[1] + widths[2]
        let header = Format.toString("100 0 obj\n<< /Type /XRef /Size 101 /W [% % %] /Index [5 %] /Length % >>\nstream\n",
                                     widths[0],
                                     widths[1],
                                     widths[2],
                                     Rows,
                                     Rows * fields)
        var bytes: Array!{u8}
        bytes.add(cast([..] const u8, header.toString()))
        let generation = widths[2] == 3 ? 65536_u64 : 255_u64
        for i in Rows
        {
            appendXrefField(ref bytes, 1, widths[0])
            appendXrefField(ref bytes, 0x0102FE + i, widths[1])
            appendXrefField(ref bytes, generation, widths[2])
        }

        bytes.add(cast([..] const u8, "\nendstream\nendobj\n"))
        var parser  = PdfParser{bytes: bytes.toSlice()}
        let section = parser.readXrefStreamSection(0)
        Swag.require(section.ok and parser.xref.count == Rows)
        let last = unwrap parser.xref.tryFind(cast(u32, 5 + Rows - 1))
        Swag.require(last.value.kind == .Offset and last.value.offset == 0x0102FE + Rows - 1)
        Swag.require(last.value.generation == (widths[2] == 2 ? 255 : 0))
    }
}
