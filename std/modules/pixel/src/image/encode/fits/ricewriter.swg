//! Format: FITS RICE_1 tile packets.
//! Role: Encodes modular differences in MSB-first Rice blocks.

#global #[Swag.StrictSafety]
#global namespace Fits
#global private

using Swag, Core

internal const RiceWriteBlock = 32_u64

internal struct TileBitWriter
{
    #[Swag.View]
    target:  [..] u8
    offset:  u64
    word:    u64
    pending: u32
}

internal impl TileBitWriter
{
    #[Swag.Inline]
    mtd write(count, bits: u32)
    {
        .word    = (.word << count) | bits
        .pending += count
        if .pending >= 32
        {
            .pending -= 32
            let ready = cast #wrap(u32, .word >> .pending)
            Math.writeBigEndian(.target, .offset, ready)
            .offset += 4
        }
    }

    mtd finish()
    {
        while .pending >= 8
        {
            .pending         -= 8
            .target[.offset] = cast #wrap(u8, .word >> .pending)
            .offset          += 1
        }

        if .pending
        {
            .target[.offset] = cast #wrap(u8, .word << (8 - .pending))
            .offset          += 1
            .pending         = 0
        }
    }
}

#[Swag.Inline]
func sample!{Bits: u32, NativeWords: bool}(input: [..] const u8, index: u64)->u32
{
    #static if Bits == 8
    {
        return input[index]
    }
    else if NativeWords
    {
        return Slice.loadAt!{u16}(input, index * 2)
    }
    else
    {
        return Math.readBigEndian!{u16}(input, index * 2)
    }
}

func writeRice!{Bits: u32, NativeWords: bool}(output: *Array!{u8}, input: [..] const u8)
{
    const Bytes        = Bits / 8
    const Mask         = (1_u32 << Bits) - 1
    const Sign         = 1_u32 << (Bits - 1)
    const SelectorBits = Bits == 8 ? 3_u32 : 4_u32
    const Direct       = (1_u32 << SelectorBits) - 1
    let count  = input.count / Bytes
    let blocks = 1 + (count - 1) / RiceWriteBlock

    // The chosen split makes the normal form at most one byte longer per
    // block than the fixed-width differences, plus the selector for that block.
    output.clear()
    var target: [..] u8 = []
    #[Swag.Trusted("The writer counts the bytes that it writes, and the others leave the array at the end")]
    {
        target = output.emplaceSlice(Bytes + input.count + (blocks * (SelectorBits + 8) + 7) / 8)
    }

    var writer   = TileBitWriter{target}
    var previous = sample!{Bits, NativeWords}(input, 0)

    // The FITS unsigned offset rotates the samples modulo 65536. Only the
    // first sample needs that offset since modular differences are invariant.
    writer.write(Bits, NativeWords ? previous ^ Sign : previous)

    for block in blocks
    {
        let start = block * RiceWriteBlock
        let span  = Math.min(count - start, RiceWriteBlock)
        var mapped: [RiceWriteBlock] u32
        var sum:    u32
        for index in span
        {
            let value = sample!{Bits, NativeWords}(input, start + index)
            let delta = (value + Mask + 1 - previous) & Mask
            let code  = ((delta << 1) ^ (delta & Sign ? Mask : 0_u32)) & Mask
            mapped[index] = code
            sum           += code
            previous      = value
        }

        if not sum
        {
            writer.write(SelectorBits, 0)
            continue
        }

        let bias  = cast(u32, span / 2) + 1
        let mean  = sum > bias ? (sum - bias) / cast(u32, span) : 0_u32
        let split = 32 - Math.leadingZeros(mean >> 1)
        if split >= Direct - 1
        {
            writer.write(SelectorBits, Direct)
            for index in span
            {
                writer.write(Bits, mapped[index])
            }

            continue
        }

        writer.write(SelectorBits, split + 1)
        let one        = 1_u32 << split
        let suffixMask = one - 1
        for index in span
        {
            let code     = mapped[index]
            var zeroBits = code >> split
            while zeroBits + split + 1 > 32
            {
                let ready = Math.min(zeroBits, 32_u32)
                writer.write(ready, 0)
                zeroBits -= ready
            }

            writer.write(zeroBits + split + 1, one | (code & suffixMask))
        }
    }

    writer.finish()
    output.truncate(writer.offset)
}

internal func encodeRice(output: *Array!{u8}, input: [..] const u8, bits: s32, nativeWords = false)
    where ends output.buffer
{
    if bits == 8
    {
        writeRice!{8, false}(output, input)
    }
    else if nativeWords
    {
        writeRice!{16, true}(output, input)
    }
    else
    {
        writeRice!{16, false}(output, input)
    }
}
