#global #[Swag.StrictSafety]
#global namespace TextureBlocks

using Core.Math.Simd

struct BlockWordBits
{
    words: U32x4
    cursor: u32
}

internal impl BlockWordBits
{
    mtd const indexStream()->BlockWordBits => {.words, .cursor}

    mtd read(count: u32)->u32
    {
        let word = .cursor / 32
        let shift = .cursor % 32
        let mask = (1_u32 << count) - 1
        var value = .words[word] >> shift
        if shift + count > 32
        {
            value |= .words[word + 1] << (32 - shift)
        }

        .cursor += count
        return value & mask
    }
}
