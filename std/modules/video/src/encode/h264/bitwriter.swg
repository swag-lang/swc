//! Format: H.264/AVC bitstream writing.
//! Supported: Exp-Golomb codes, CAVLC residual blocks, and length-prefixed escaped NAL units.
//! Not supported: CABAC.
//! Role: This file is the bit-level writer the encoder paths share.
//
#global #[Swag.StrictSafety]
#global namespace H264
#global internal

using Core, Core.Math

struct EncoderBits
{
    bytes:   Array!{u8}
    current: u8
    used:    u32
}

// A position in an EncoderBits, to measure what follows or to take it back.
struct EncoderBitsMark
{
    count:   u64
    current: u8
    used:    u32
}

impl EncoderBits
{
    mtd const mark()->EncoderBitsMark => {.bytes.count, .current, .used}
    mtd const bitCountSince(mark: EncoderBitsMark)->u64 => (.bytes.count - mark.count) * 8 + .used - mark.used

    // Drops everything written since `mark`.
    mtd rewind(mark: EncoderBitsMark)
        where ends .bytes
    {
        .bytes.resize(mark.count)
        .current = mark.current
        .used    = mark.used
    }

    mtd bit(value: u32)
        where ends .bytes
    {
        .current = cast(u8, (cast(u32, .current) << 1) | (value & 1))
        .used    += 1
        if .used == 8
        {
            .bytes.add(.current)
            .current = 0
            .used    = 0
        }
    }

    mtd bits(value: u32, count: u32)
        where ends .bytes
    {
        var remaining = count
        while remaining
        {
            let take = Math.min(remaining, 8 - .used)
            let part = (value >> (remaining - take)) & ((1_u32 << take) - 1)
            .current  = cast(u8, (cast(u32, .current) << take) | part)
            .used     += take
            remaining -= take
            if .used == 8
            {
                .bytes.add(.current)
                .current = 0
                .used    = 0
            }
        }
    }

    mtd unsigned(value: u32)
        where ends .bytes
    {
        let code = value + 1
        var size = 0_u32
        var copy = code
        while copy
        {
            size += 1
            copy >>= 1
        }

        .bits(0, size - 1)
        .bits(code, size)
    }

    mtd signed(value: s32)
        where ends .bytes
    {
        .unsigned(cast(u32, value > 0 ? value * 2 - 1 : -value * 2))
    }

    mtd alignZero()
        where ends .bytes
    {
        while .used
        {
            .bit(0)
        }
    }

    mtd trailing()
        where ends .bytes
    {
        .bit(1)
        .alignZero()
    }

    mtd byte(value: u8)
        where ends .bytes
    {
        Swag.assert(not .used)
        .bytes.add(value)
    }

    mtd alignedBytes(values: [..] const u8)
        where ends .bytes
    {
        Swag.assert(not .used)
        .bytes.add(values)
    }

    // Returns the scan positions of a 4x4 block from `first` on that hold a level, one bit each.
    #[Swag.Inline]
    func levelMask(levels: [..] const s16, first: u32)->u32
    {
        let zero = Simd.splat(0_s16)
        let low  = Swag.vecMask(Core.Slice.loadAt!{Simd.S16x8}(levels) != zero)
        let high = Swag.vecMask(Core.Slice.loadAt!{Simd.S16x8}(levels, 8) != zero)
        return (cast(u32, low) | (cast(u32, high) << 8)) >> first << first
    }

    // Returns the bits [[residual]] would take for the levels of a 4x4 block from scan position
    // `first` on, without writing them.
    func residualBitCount(levels: [..] const s16, first, nC: u32)->u32
    {
        var set   = levelMask(levels, first)
        let table = nC < 2 ? 0_u64 : (nC < 4 ? 1_u64 : (nC < 8 ? 2_u64 : 3_u64))
        if not set
        {
            return CoeffTokenLen[table * 68]
        }

        let total = cast(u32, Swag.countOnes(set))
        var scan  = 31 - cast(u32, Swag.leadingZeros(set))
        var zeros = scan - first + 1 - total
        var bits  = 0_u32
        if total < 16 - first
        {
            bits = TotalZerosLen[cast(u64, (total - 1) * 16 + zeros)]
        }

        // Levels are coded from the last one down to the first.
        var trailing     = 0_u32
        var suffixLength = 0_u32
        var open         = true     // Still among the trailing ones.
        while set
        {
            let level     = cast(s32, levels[scan])
            let magnitude = cast(u32, Math.abs(level))
            set ^= 1_u32 << scan

            // The run of zeros down to the next level to code.
            if set
            {
                let next = 31 - cast(u32, Swag.leadingZeros(set))
                if zeros
                {
                    let run = scan - next - 1
                    bits  += RunBeforeLen[cast(u64, Math.min(zeros - 1, 6) * 16 + run)]
                    zeros -= run
                }

                scan = next
            }

            if open and magnitude == 1 and trailing < 3
            {
                trailing += 1
                bits     += 1
                continue
            }

            var code = magnitude * 2 - (level > 0 ? 2_u32 : 1_u32)
            if open
            {
                open         = false
                suffixLength = total > 10 and trailing < 3 ? 1_u32 : 0_u32
                if trailing < 3
                {
                    code -= 2
                }
            }

            // Without a suffix the prefix alone reaches 13, then an escape of four bits covers
            // sixteen more codes. Beyond, the escape is twelve bits long.
            if code < (suffixLength ? 15_u32 << suffixLength : 14_u32)
            {
                bits += (code >> suffixLength) + 1 + suffixLength
            }
            else
            {
                bits += not suffixLength and code < 30 ? 19 : 28
            }

            suffixLength = Math.max(suffixLength, 1)

            if magnitude > (3_u32 << (suffixLength - 1)) and suffixLength < 6
            {
                suffixLength += 1
            }
        }

        return bits + CoeffTokenLen[table * 68 + total * 4 + trailing]
    }

    // CAVLC for a 4x4 block with zero or one DC coefficient. The one-coefficient
    // case has no leading zeros in scan order and therefore no run_before syntax.
    mtd singleDc(level: s32, nC: u32)
        where ends .bytes
    {
        let table    = nC < 2 ? 0_u64 : (nC < 4 ? 1_u64 : (nC < 8 ? 2_u64 : 3_u64))
        let trailing = level == 1 or level == -1
        let token    = level == 0 ? 0_u64 : (trailing ? 5_u64 : 4_u64)
        let offset   = table * 68 + token
        .bits(CoeffTokenBits[offset], CoeffTokenLen[offset])
        if not level
        {
            return
        }

        if trailing
        {
            .bit(level < 0 ? 1 : 0)
        }
        else
        {
            let code   = level > 0 ? level * 2 - 2 : -level * 2 - 1
            let value  = cast(u32, code - 2)
            let prefix = value < 14 ? value : (value < 30 ? 14_u32 : 15_u32)
            .bits(0, prefix)
            .bit(1)
            if prefix == 14
            {
                .bits(value - 14, 4)
            }
            else if prefix == 15
            {
                .bits(value - 30, 12)
            }
        }

        .bit(1)     // total_zeros = 0 for totalCoeff = 1.
    }

    // CAVLC for a quantized 4x4 block in zigzag order. Returns false only when
    // a level exceeds the bounded level-prefix form this encoder emits.
    mtd residual4(levels: [..] const s16, nC: u32)->bool
        where ends .bytes
        where .bytes apart from levels
            => .residual(levels, nC, 16, false)

    mtd residual15(levels: [..] const s16, nC: u32)->bool
        where ends .bytes
        where .bytes apart from levels
            => .residual(levels, nC, 15, false)

    // Chroma DC uses four coefficients and its own token/zero tables.
    mtd chromaDc(levels: [..] const s16)->bool
        where ends .bytes
        where .bytes apart from levels
            => .residual(levels, 0, 4, true)

    mtd residual(levels: [..] const s16, nC, maxCoeffs: u32, chromaDc: bool)->bool
        where ends .bytes
        where .bytes apart from levels
    {
        var positions: [16] u32
        var total = 0_u32
        for scan in maxCoeffs where levels[scan] != 0
        {
            positions[total] = scan
            total += 1
        }

        var trailing = 0_u32
        while trailing < total and
              trailing < 3 and
              Math.abs(cast(s32, levels[positions[total - trailing - 1]])) == 1
        {
            trailing += 1
        }

        let table       = nC < 2 ? 0_u64 : (nC < 4 ? 1_u64 : (nC < 8 ? 2_u64 : 3_u64))
        let token       = cast(u64, total * 4 + trailing)
        let tokenOffset = table * 68 + token
        let tokenLength = chromaDc ? ChromaDcCoeffTokenLen[token] : CoeffTokenLen[tokenOffset]
        if not tokenLength
        {
            return false
        }

        .bits(chromaDc ? ChromaDcCoeffTokenBits[token] : CoeffTokenBits[tokenOffset], tokenLength)
        if not total
        {
            return true
        }

        for index in trailing
        {
            let level = levels[positions[total - index - 1]]
            .bit(level < 0 ? 1 : 0)
        }

        var suffixLength = total > 10 and trailing < 3 ? 1_u32 : 0_u32
        for index in trailing until total
        {
            let level = cast(s32, levels[positions[total - index - 1]])
            var code  = level > 0 ? level * 2 - 2 : -level * 2 - 1
            if index == trailing and trailing < 3
            {
                code -= 2
            }

            if code < 0
            {
                return false
            }

            let value      = cast(u32, code)
            var prefix     = 15_u32
            var suffixSize = 12_u32
            var suffixBase = (15_u32 << suffixLength) + (suffixLength == 0 ? 15_u32 : 0_u32)
            if value < (14_u32 << suffixLength)
            {
                prefix     = value >> suffixLength
                suffixSize = suffixLength
                suffixBase = prefix << suffixLength
            }
            else if suffixLength == 0 and value < 30
            {
                prefix     = 14
                suffixSize = 4
                suffixBase = 14
            }
            else if suffixLength != 0 and value < (15_u32 << suffixLength)
            {
                prefix     = 14
                suffixSize = suffixLength
                suffixBase = 14_u32 << suffixLength
            }

            if value < suffixBase or value - suffixBase >= (1_u32 << suffixSize)
            {
                return false
            }

            .bits(0, prefix)
            .bit(1)
            .bits(value - suffixBase, suffixSize)
            if suffixLength == 0
            {
                suffixLength = 1
            }

            if Math.abs(level) > (3_s32 << (suffixLength - 1)) and suffixLength < 6
            {
                suffixLength += 1
            }
        }

        let totalZeros = positions[total - 1] + 1 - total
        if total < maxCoeffs
        {
            let stride = chromaDc ? 4_u32 : 16_u32
            let offset = cast(u64, (total - 1) * stride + totalZeros)
            if chromaDc
            {
                .bits(ChromaDcTotalZerosBits[offset], ChromaDcTotalZerosLen[offset])
            }
            else
            {
                .bits(TotalZerosBits[offset], TotalZerosLen[offset])
            }
        }

        var zerosLeft = totalZeros
        for index in total - 1
        {
            if not zerosLeft
            {
                break
            }

            let run    = positions[total - index - 1] - positions[total - index - 2] - 1
            let offset = cast(u64, Math.min(zerosLeft - 1, 6) * 16 + run)
            .bits(RunBeforeBits[offset], RunBeforeLen[offset])
            zerosLeft -= run
        }

        return true
    }
}

// Writes an escaped NAL with MP4's four-byte length prefix.
func appendEncoderNal(packet: *Array!{u8}, header: u8, payload: [..] const u8)
    where ends packet.buffer
    where packet.buffer apart from payload
{
    let start = packet.count
    for _ in 4
    {
        packet.add(0_u8)
    }

    packet.add(header)
    var zeros = 0_u32
    for value in payload
    {
        if zeros == 2 and value <= 3
        {
            packet.add(3_u8)
            zeros = 0
        }

        packet.add(value)
        zeros = value == 0 ? zeros + 1 : 0
        if zeros > 2
        {
            zeros = 2
        }
    }

    let length = cast(u32, packet.count - start - 4)
    Math.writeBigEndian(packet.toSlice(), start, length)
}

#[Swag.Inline]
private func appendEscapedBytes(packet: *Array!{u8}, bytes: [..] const u8, precedingZeros: u32)->u32
    where ends packet.buffer
    where packet.buffer apart from bytes
{
    var zeros = precedingZeros
    for value in bytes
    {
        if zeros == 2 and value <= 3
        {
            packet.add(3_u8)
            zeros = 0
        }

        packet.add(value)
        zeros = value == 0 ? zeros + 1 : 0
    }

    return zeros
}

private func appendEscapedPayload(packet: *Array!{u8}, payload: [..] const u8)
    where ends packet.buffer
    where packet.buffer apart from payload
{
    using Core.Math.Simd
    let zero      = splat(0_u8)
    let small     = splat(3_u8)
    let groups    = payload.count / 16
    var zeros     = 0_u32
    var spanStart = 0_u64
    for group in groups
    {
        let at      = group * 16
        let samples = Core.Slice.loadAt!{U8x16}(payload, at)
        let mask    = bitmask(samples == zero)

        // Prepend the last two byte positions so pairs spanning a group are checked too.
        let preceding = zeros == 2 ? 3_u32 : zeros * 2
        let allZeros  = (mask << 2) | preceding
        let pairs     = (allZeros << 1) & (allZeros << 2) & 0x3FFFC
        if pairs and (pairs & (bitmask(samples <= small) << 2))
        {
            packet.add(payload[spanStart until at])
            zeros     = appendEscapedBytes(packet, payload[at until at + 16], zeros)
            spanStart = at + 16
        }
        else
        {
            let tail = mask >> 14
            zeros = tail == 3 ? 2_u32 : tail >> 1
        }
    }

    let end = groups * 16
    packet.add(payload[spanStart until end])
    discard appendEscapedBytes(packet, payload[end until payload.count], zeros)
}

// Copies the unescaped spans of a long lossless slice between emulation-prevention triplets.
func appendLosslessEncoderNal(packet: *Array!{u8}, header: u8, payload: [..] const u8)
    where ends packet.buffer
    where packet.buffer apart from payload
{
    if payload.count < 128
    {
        appendEncoderNal(packet, header, payload)
        return
    }

    let start = packet.count
    let prefix: [5] u8 = [0, 0, 0, 0, header]
    packet.add(prefix)
    appendEscapedPayload(packet, payload)
    let length = cast(u32, packet.count - start - 4)
    Math.writeBigEndian(packet.toSlice(), start, length)
}
