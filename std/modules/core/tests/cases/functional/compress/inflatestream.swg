#global #[Swag.StrictSafety]
#global private

using Swag

// Short callbacks cross the input buffer boundary. The decoder also rolls its output history
// over many times while preserving enough of the previous chunk for backward references.
#test
{
    var original: Array!{u8}
    original.resize(600 * 1024)
    var seed = 0x116A_F3B9_u32
    for index in original.count
    {
        if index < 16384
        {
            seed = seed * #wrap 1664525 + #wrap 1013904223
            original[index] = cast(u8, seed >> 24)
        }
        else
        {
            original[index] = original[index - 16384]
        }
    }

    for level in [Compress.Deflate.CompressionLevel.NoCompression, .BestSpeed]
    {
        var encoder: Compress.Deflate
        encoder.init(level, flags: .Zero)
        var packed: Array!{u8}
        expect encoder.compress(ref packed, original.toSlice())
        let encodedSize = packed.count
        packed.add([1_u8, 2, 3])
        var cursor: u64
        let input = func|packed = ref packed, cursor = ref cursor|(bytes: [..] u8)->u64 fail
        {
            let count = Math.min(97_u64, Math.min(bytes.count, packed.count - deref cursor))
            if count
            {
                Slice.copy(bytes[until count], packed[deref cursor until deref cursor + count])
            }

            deref cursor += count
            return count
        }

        var decoded: Array!{u8}
        let output   = func|decoded = ref decoded|(bytes: [..] const u8) fail { decoded.add(bytes) }
        let consumed = expect Compress.Inflate.decompressStream(input, output, original.count)
        Swag.require(consumed == encodedSize)
        Swag.require(Slice.equals(decoded.toSlice(), original.toSlice()))
    }
}
