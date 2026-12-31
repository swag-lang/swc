#global #[Swag.StrictSafety]
#global internal

using Core, Core.Math

// Returns the offset of each line of a text, by the rule of [[Compiler.SourceFile.locationOf]].
func indexLines(file: *const SourceFile)->Array!{u32}
{
    const VectorSize = #sizeof(Simd.U8x16)

    var result: #returntype
    let bytes = file.bytes.toSlice()
    let count = file.count()
    result.reserve(count / 32 + 1)
    result.add(0)

    // The text is followed by at least as many zeros as a vector has bytes.
    var offset = 0_u64
    while offset < count
    {
        let values = Slice.loadAt!{Simd.U8x16}(bytes, offset)
        var mask   = Simd.bitmask(values == Simd.splat('\n'_u8)) | Simd.bitmask(values == Simd.splat('\r'_u8))
        while mask
        {
            let at = offset + Math.trailingZeros(mask)
            if bytes[at] == '\n' or bytes[at + 1] != '\n'
            {
                result.add(cast(u32, at + 1))
            }

            mask &= mask - 1
        }

        offset += VectorSize
    }

    return result
}
