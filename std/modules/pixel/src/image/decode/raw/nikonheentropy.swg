//! Role: Expands Nikon HE significance, code group, coefficient and sign sub-packets.

#global #[Swag.StrictSafety]
#global namespace Raw

using Swag, Core, Core.Errors

private struct NikonHeBits
{
    #[Swag.View]
    source: [..] const u8 = []

    position: u64
}

private impl NikonHeBits
{
    #[Swag.Inline]
    mtd const window()->u64
    {
        let at     = .position >> 3
        let offset = .position & 7
        if .source.count - at >= 8
        {
            return Math.readBigEndian!{u64}(.source, at) << #wrap offset
        }

        var word: u64
        for index in .source.count - at
        {
            word |= cast(u64, .source[at + index]) << ((7 - index) * 8)
        }

        return word << #wrap offset
    }

    #[Swag.Inline]
    mtd read(count: u32)->u64 fail
    {
        // Coefficient code groups read at most 60 bits on a nibble boundary.
        if count > .source.count * 8 - .position or count + (.position & 7) > 64
        {
            fail InvalidFormatError{"Nikon HE sub-packet is truncated"}
        }

        let value = .window() >> (64 - count)
        .position += count
        return value
    }

    #[Swag.Inline]
    mtd bit()->bool fail
    {
        let at = .position
        if at == .source.count * 8
        {
            fail InvalidFormatError{"Nikon HE sub-packet is truncated"}
        }

        .position += 1
        return (.source[at >> 3] & (0x80_u8 >> (at & 7))) != 0
    }

    #[Swag.Inline]
    mtd unary()->s32 fail
    {
        let count = cast(u32, Math.leadingZeros(~.window()))
        if count >= 64 or count + 1 > .source.count * 8 - .position
        {
            fail InvalidFormatError{"Nikon HE unary code has no terminating zero"}
        }

        .position += count + 1
        return cast(s32, count)
    }

    #[Swag.Inline]
    mtd readSigns(count: u32)->u32 fail
    {
        let at = .position
        if count > .source.count * 8 - at
        {
            fail InvalidFormatError{"Nikon HE sign sub-packet is truncated"}
        }

        let offset = cast(u32, at & 7)
        let index  = at >> 3
        var word   = cast(u32, .source[index]) << 8
        if offset + count > 8
        {
            word |= .source[index + 1]
        }

        .position += count
        return word << offset
    }
}

private struct NikonHePrecinct
{
    modes:    [NikonHeBands] u8
    levels:   [NikonHeBands] s32
    previous: [NikonHeBands] s32
    row:      u32
}

private func readNikonHeNibbles(codes: *NikonHeBits, groups: [..] u8, count: u32) fail
{
    using Math.Simd

    let size  = cast(u64, count) * 4
    let start = codes.position
    if size > codes.source.count * 8 - start
    {
        fail InvalidFormatError{"Nikon HE code group sub-packet is truncated"}
    }

    let source = codes.source[start >> 3 to]
    var at: u64

    // A previous band can consume a high nibble in the first source byte.
    var written: u64
    if count and start & 4
    {
        groups[0] = source[0] & 15
        at        = 1
        written   = 1
    }

    let mask = splat(15_u8)
    while count - written >= 16
    {
        let word  = Slice.loadAt!{u64}(source, at)
        let bytes = cast #bit(U8x16, cast(U64x2, [word, 0_u64]))
        let high  = cast #bit(U8x16, cast #bit(U16x8, bytes) >> 4) & mask
        Slice.storeAt(groups, written, interleaveLow(high, bytes & mask))
        at      += 8
        written += 16
    }

    while count - written >= 2
    {
        let packed = source[at]
        groups[written]     = packed >> 4
        groups[written + 1] = packed & 15
        at                  += 1
        written             += 2
    }

    if written < count
    {
        groups[written] = source[at] >> 4
    }

    codes.position += size
}

private func readNikonHeGroups(flags, codes: *NikonHeBits, groups: [..] u8, count: u32, mode: u8, level, aboveLevel: s32, hasAbove, raw: bool, layout: *const NikonHeLayout) fail
{
    if raw and count >= 32 and layout.rawBits == 4 and layout.maxGroup >= 15
    {
        try readNikonHeNibbles(codes, groups, count)
        return
    }

    let vertical     = hasAbove and (mode & 1) != 0
    let significance = (mode & 2) != 0
    let floor        = Math.max(level, aboveLevel)
    var insignificant: bool
    for group in count
    {
        var value: s32
        if raw
        {
            value = cast(s32, try codes.read(layout.rawBits))
        }
        else
        {
            if significance and (group & 7) == 0
            {
                insignificant = try flags.bit()
            }

            let prediction = vertical ? Math.max(floor, cast(s32, groups[group])) : level
            if insignificant
            {
                value = layout.runMode ? level : prediction
            }
            else
            {
                let code      = try codes.unary()
                let threshold = prediction - level
                let delta     = code > threshold * 2 ? code - threshold :
                                (code & 1) != 0 ? -(code + 1) / 2 : code / 2
                value = prediction + delta
            }
        }

        if value > layout.maxGroup or value - level > 15
        {
            fail InvalidFormatError{"Nikon HE coefficient group exceeds its precision"}
        }

        groups[group] = cast(u8, value)
    }
}

#[Swag.Inline]
private func heSwapBitPairs!{Shift: u64, Mask: u64}(word: u64)->u64
{
    let difference = ((word >> Shift) ^ word) & Mask
    return word ^ difference ^ (difference << Shift)
}

#[Swag.Inline]
private func heSeparateCoefficients(word: u64)->u64
{
    // Transpose sixteen four-bit planes into four sixteen-bit coefficients.
    let first  = heSwapBitPairs!{3, 0x0A0A_0A0A_0A0A_0A0A_u64}(word)
    let second = heSwapBitPairs!{6, 0x00CC_00CC_00CC_00CC_u64}(first)
    let third  = heSwapBitPairs!{12, 0x0000_F0F0_0000_F0F0_u64}(second)
    return heSwapBitPairs!{24, 0x0000_0000_FF00_FF00_u64}(third)
}

private struct HeReplicatedBits
{
    multiplier: u64
    highest:    s32
}

private func heBuildReplications()->[16] HeReplicatedBits
{
    var result: #returntype
    for planes in 1_u32 to 15
    {
        let period = planes + 1
        let copies = 32 / period
        var multiplier: u64
        for i in copies + 1
        {
            multiplier |= 1_u64 << (i * period)
        }

        result[planes] = {multiplier, cast(s32, copies * period)}
    }

    return result
}

private const HeReplications = #run heBuildReplications()

private func readNikonHeCoefficients!{Uniform: bool}(content, signs: *NikonHeBits, target: [..] s32, groups: [..] const u8, band: *const NikonHeBand, level: s32, layout: *const NikonHeLayout) fail
{
    for group in band.groups
    {
        let width  = Math.min(4_u32, band.width - group * 4)
        let output = target[group * 4 until group * 4 + width]
        let planes = cast(s32, groups[group]) - level
        if planes <= 0
        {
            if width == 4
            {
                Slice.storeAt(target, group * 4, Math.Simd.splat(0_s32))
            }
            else
            {
                Slice.clear(output)
            }

            continue
        }

        let word = heSeparateCoefficients(try content.read(cast(u32, planes * 4)))
        #static if Uniform
        {
            // Every copy is separated by a zero, so multiplication cannot carry into its neighbour.
            let copies = HeReplications[planes]
            let scale  = copies.highest - level
        }
        else
        {
            let bias = level ? 1_s32 << (level - 1) : 0_s32
        }

        // Each nonzero coefficient consumes one sign, including padding in the last group.
        const LowBits = 0x7FFF_7FFF_7FFF_7FFF_u64
        let occupied = (((word & LowBits) + LowBits) | word) & ~LowBits
        var signBits = word ? try signs.readSigns(cast(u32, Swag.countOnes(occupied))) : 0_u32
        for coefficient in width
        {
            let base = (word >> ((3 - coefficient) * 16)) & 0xFFFF_u64
            #static if Uniform
            {
                let value = cast(s32, (base * copies.multiplier) >> scale)
            }
            else
            {
                let value = base ? (cast(s32, base) << level) | bias : 0_s32
            }

            let magnitude = value << layout.fracBits
            output[coefficient] = signBits & 0x8000 ? -magnitude : magnitude
            signBits <<= cast(u32, base != 0)
        }
    }
}

private func unpackNikonHePacket(input: [..] const u8, layout: *const NikonHeLayout, state: *NikonHePrecinct, packetIndex: u32, planes: Swag.Tile!{s32}, groups: [..] u8, hasPrevious: bool)->u64 fail
{
    if input.count < 7
    {
        fail InvalidFormatError{"Nikon HE packet header is truncated"}
    }

    let header = (cast(u64, Tiff.rd32(input.buffer, false)) << 24) |
                 (cast(u64, Tiff.rd16(input.buffer + 4, false)) << 8) | input[6]
    let raw       = header >> 55 != 0
    let dataBytes = (header >> 35) & 0xF_FFFF_u64
    let codeBytes = (header >> 15) & 0xF_FFFF_u64
    let signBytes = header & 0x7FFF_u64
    let packet    = ref layout.packets[packetIndex]
    let first     = packet.first
    let last      = first + packet.count
    var flagBits: u32
    if not raw
    {
        for band in first until last
        {
            if state.modes[band] & 2
            {
                flagBits += (layout.bands[band].groups + 7) / 8
            }
        }
    }

    let codeStart = 7 + (flagBits + 7) / 8
    let dataStart = cast(u64, codeStart) + codeBytes
    let signStart = dataStart + dataBytes
    let end       = signStart + signBytes
    if end > input.count
    {
        fail InvalidFormatError{"Nikon HE packet exceeds its precinct"}
    }

    var flags     = NikonHeBits{source: input[7 until codeStart]}
    var codes     = NikonHeBits{source: input[codeStart until dataStart]}
    var content   = NikonHeBits{source: input[dataStart until signStart]}
    var signs     = NikonHeBits{source: input[signStart until end]}
    let component = packetIndex & 3
    let second    = packetIndex >= 4
    let hasAbove  = hasPrevious or (second and component == 2)
    let start     = cast(u64, state.row + (packetIndex >> 2)) * layout.width
    let row       = planes[component][start until start + layout.width]
    for index in first until last
    {
        let band       = ref layout.bands[index]
        let level      = state.levels[index]
        let codeGroups = groups[band.groupOffset until band.groupOffset + band.groups]
        let target     = row[band.column until band.column + band.width]
        try readNikonHeGroups(ref flags, ref codes, codeGroups, band.groups, state.modes[index], level, state.previous[index], hasAbove, raw, layout)
        state.previous[index] = level
        if layout.uniform
        {
            try readNikonHeCoefficients!{true}(ref content, ref signs, target, codeGroups, band, level, layout)
        }
        else
        {
            try readNikonHeCoefficients!{false}(ref content, ref signs, target, codeGroups, band, level, layout)
        }
    }

    return end
}

// Expands the slice whose first precinct is `firstRow` of the picture. `planes` holds a run of rows for each component, from the
// precinct `runRow`.
internal func unpackNikonHeSlice(bytes: [..] const u8, layout: *const NikonHeLayout, firstRow, runRow: u32, planes: Swag.Tile!{s32}) fail
{
    var storage: Array!{u8}
    storage.resizeUninitialized(layout.groups)
    var state:  NikonHePrecinct
    let count = Math.min(layout.sliceRows, layout.height / 2 - firstRow)
    var offset: u64
    for row in count
    {
        if Swag.isCancelled()
        {
            fail NikonDecodeCancelledError{"Nikon HE decoding was cancelled"}
        }

        // Frame validation has already bounded this precinct and its declared body.
        let data   = bytes[offset to]
        let size   = (cast(u64, data[0]) << 16) | (cast(u64, data[1]) << 8) | data[2]
        let quant  = cast(s32, data[3])
        let refine = cast(s32, data[4])
        state.row = (firstRow - runRow + row) * 2
        for index in NikonHeBands
        {
            let band  = ref layout.bands[index]
            let shift = (3 - (index & 3)) * 2
            let gain  = band.gain + (band.priority < refine ? 1 : 0)
            state.modes[index]  = (data[5 + index / 4] >> shift) & 3
            state.levels[index] = Math.clamp(quant - gain, 0, 15)
        }

        let end = offset + NikonHePrecinctHeader + size
        offset += NikonHePrecinctHeader
        for packetIndex in 8_u32
        {
            offset += try unpackNikonHePacket(bytes[offset until end], layout, ref state, packetIndex, planes, storage.toSlice(), row != 0)
        }

        offset = end
    }
}
