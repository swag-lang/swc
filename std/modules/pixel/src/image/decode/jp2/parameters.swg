#global #[Swag.StrictSafety]
//! Format: JPEG 2000 coding style, quantization and region-of-interest markers.
//! Role: Resolves the parameters of each component from the main header and the tile headers.
//

#global namespace Jp2

using Core, Core.Errors

internal enum PacketOrder: u8
{
    LRCP
    RLCP
    RPCL
    PCRL
    CPRL
}

internal const PacketOrders: [5] PacketOrder = [.LRCP, .RLCP, .RPCL, .PCRL, .CPRL]

// Code block styles of Part 15. Mixed blocks choose between both coders.
internal const HighThroughput = 0x40_u8
private const MixedBlocks     = 0x80_u8

internal func hasMixedBlocks(style: u8)->bool => (style & MixedBlocks) != 0

internal struct Coding
{
    order:     PacketOrder
    layers:    u32
    multipleComponent, sop, eph, reversible: bool
    levels:    u32
    blockX, blockY, style: u8
    precincts: [33] u8
}

private func readCodingParameters(input: *Cursor, result: *Coding, explicit: bool) fail
{
    let levels  = try input.byte()
    let blockX  = cast(u32, (try input.byte())) + 2
    let blockY  = cast(u32, (try input.byte())) + 2
    let style   = try input.byte()
    let wavelet = try input.byte()
    if levels > 32 or blockX > 10 or blockY > 10 or blockX + blockY > 12 or wavelet > 1
    {
        fail InvalidFormatError{"JPEG 2000 coding style is invalid"}
    }

    // High-throughput blocks replace every other mode except vertically causal contexts.
    if ((style & MixedBlocks) and not (style & HighThroughput)) or
       ((style & HighThroughput) and (style & ~(HighThroughput | MixedBlocks | 8)))
    {
        fail UnsupportedFormatError{"JPEG 2000 coding style needs an unimplemented code block mode"}
    }

    let resolutions = cast(u32, levels) + 1
    if input.remaining() != (explicit ? resolutions : 0_u32)
    {
        fail InvalidFormatError{"JPEG 2000 resolution precinct table has an invalid length"}
    }

    result.reversible = wavelet != 0
    result.levels     = levels
    result.blockX     = cast(u8, blockX)
    result.blockY     = cast(u8, blockY)
    result.style      = style
    for r in resolutions
    {
        let dimensions = explicit ? (try input.byte()) : 0xFF
        if r and (not (dimensions & 15) or not (dimensions >> 4))
        {
            fail InvalidFormatError{"JPEG 2000 high-resolution precinct cannot have a zero exponent"}
        }

        result.precincts[r] = dimensions
    }
}

private func readCoding(bytes: [..] const u8)->Coding fail
{
    var input  = Cursor{bytes}
    let flags  = try input.byte()
    let order  = try input.byte()
    let layers = try input.word()
    let mct    = try input.byte()
    if not layers or order > 4 or mct > 1
    {
        fail InvalidFormatError{"JPEG 2000 coding style is invalid"}
    }

    if flags & 0xF8
    {
        fail UnsupportedFormatError{"JPEG 2000 coding style needs an unimplemented packet mode"}
    }

    var result = Coding{order: PacketOrders[order], layers: layers,
                        multipleComponent: mct != 0, sop: (flags & 2) != 0, eph: (flags & 4) != 0}
    try readCodingParameters(ref input, ref result, (flags & 1) != 0)
    return result
}

// Reads the coding of a component, which can change its code blocks, precincts and wavelet.
private func readComponentCoding(bytes: [..] const u8, common: *const Coding)->Coding fail
{
    var input = Cursor{bytes}
    let flags = try input.byte()
    if flags & 0xFE
    {
        fail UnsupportedFormatError{"JPEG 2000 component coding style needs an unimplemented mode"}
    }

    var result = deref common
    try readCodingParameters(ref input, ref result, (flags & 1) != 0)
    return result
}

// Reads the component of a marker, whose field widens beyond 256 components.
private func readComponentIndex(input: *Cursor, count: u32)->u32 fail
{
    let index = count > 256 ? cast(u32, try input.word()) : cast(u32, try input.byte())
    if index >= count
    {
        fail InvalidFormatError{"JPEG 2000 marker names a missing component"}
    }

    return index
}

// Parameters that a tile header can replace.
internal struct Parameters
{
    coding:           Coding             // Common coding, with the settings that components share.
    codings:          Array!{Coding}     // The common coding with the overrides of each component.
    quantization:     Array!{#type [..] const u8}
    roiShifts:        Array!{u32}
    waveletOverrides: u32     // Components whose wavelet differs from the common one.
}

internal impl Parameters
{
    mtd const isSame(other: *const Parameters)->bool
    {
        for ref coding, index in .codings
        {
            if deref coding != other.codings[index] or
               .roiShifts[index] != other.roiShifts[index] or
               not Slice.equals(.quantization[index], other.quantization[index])
            {
                return false
            }
        }

        return .coding == other.coding
    }

    mtd const minLevels()->u32
    {
        var result = Swag.U32.Max
        for ref coding in .codings
        {
            result = Math.min(result, coding.levels)
        }

        return result
    }

    mtd const maxLevels()->u32
    {
        var result: u32
        for ref coding in .codings
        {
            result = Math.max(result, coding.levels)
        }

        return result
    }
}

private const InheritedShift = Swag.U32.Max

// The parameter markers of one header. Missing ones keep their empty value.
internal struct ParameterMarkers
{
    coding:              Coding     // Has no layers before its marker.
    quantization:        [..] const u8 = ""
    componentCodings:    Array!{#type [..] const u8}
    componentQuantities: Array!{#type [..] const u8}
    roiShifts:           Array!{u32}
}

private impl ParameterMarkers
{
    // Selects the entry of the component that starts a segment, which must be the first one.
    func claim(entries: *Array!{#type [..] const u8}, segment: [..] const u8) fail
    {
        var input = Cursor{segment}
        let which = try readComponentIndex(ref input, cast(u32, entries.count))
        if not input.remaining() or entries[which].count
        {
            fail InvalidFormatError{"JPEG 2000 component marker is empty or duplicated"}
        }

        entries[which] = segment[input.offset to]
    }

    mtd readRegion(segment: [..] const u8) fail
    {
        var input = Cursor{segment}
        let which = try readComponentIndex(ref input, cast(u32, .roiShifts.count))
        let style = try input.byte()
        let shift = try input.byte()
        if input.remaining() or .roiShifts[which] != InheritedShift
        {
            fail InvalidFormatError{"JPEG 2000 region-of-interest marker is invalid or duplicated"}
        }

        if style or shift > 30
        {
            fail UnsupportedFormatError{"JPEG 2000 region-of-interest coding needs a supported maximum shift"}
        }

        .roiShifts[which] = shift
    }
}

internal impl ParameterMarkers
{
    mtd const isEmpty()->bool => .componentCodings.isEmpty()

    // Reads one marker segment. Returns false when the marker holds no parameters.
    mtd read(marker: u16, segment: [..] const u8, components: u32)->bool fail
        where .quantization keeps segment
        where ends .componentCodings
        where ends .componentQuantities
        where ends .roiShifts
        where .componentCodings keeps segment
        where .componentQuantities keeps segment
    {
        if marker != 0xFF52 and
           marker != 0xFF53 and
           marker != 0xFF5C and
           marker != 0xFF5D and
           marker != 0xFF5E
        {
            return false
        }

        if .isEmpty()
        {
            for _ in components
            {
                .componentCodings.add("")
                .componentQuantities.add("")
                .roiShifts.add(InheritedShift)
            }
        }

        switch marker
        {
        case 0xFF52:
            if .coding.layers
            {
                fail InvalidFormatError{"JPEG 2000 coding style is duplicated"}
            }

            .coding = try readCoding(segment)

        case 0xFF53:
            try claim(ref .componentCodings, segment)

        case 0xFF5C:
            if .quantization.count
            {
                fail InvalidFormatError{"JPEG 2000 default quantization is duplicated"}
            }

            .quantization = segment

        case 0xFF5D:
            try claim(ref .componentQuantities, segment)

        default:
            try .readRegion(segment)
        }

        return true
    }

    // Combines the markers with the parameters of the main header, which are null while reading
    // it. A marker of this header wins over the main one, even when it is less specific.
    mtd const resolve(main: maybe *const Parameters, components: u32)->Parameters fail
        where result from me or main
    {
        var result: #returntype
        if not .coding.layers and not main
        {
            fail InvalidFormatError{"JPEG 2000 coding style is missing"}
        }

        result.coding = .coding.layers ? .coding : (unwrap main).coding

        // Some encoders announce a color transform for grayscale, which has nothing to transform.
        if components < 3
        {
            result.coding.multipleComponent = false
        }

        for c in components
        {
            let specific = c < .componentCodings.count ? .componentCodings[c] : ""
            var coding   = result.coding
            if specific.count
            {
                coding = try readComponentCoding(specific, ref result.coding)
            }
            else if not .coding.layers
            {
                coding = (unwrap main).codings[c]
            }

            if coding.reversible != result.coding.reversible and c < 32
            {
                result.waveletOverrides |= 1_u32 << c
            }

            var quantization = c < .componentQuantities.count ? .componentQuantities[c] : ""
            if not quantization.count
            {
                quantization = .quantization
            }

            if not quantization.count and main
            {
                quantization = main.quantization[c]
            }

            if not quantization.count
            {
                fail InvalidFormatError{"JPEG 2000 quantization is missing"}
            }

            var shift = c < .roiShifts.count ? .roiShifts[c] : InheritedShift
            if shift == InheritedShift
            {
                shift = main ? main.roiShifts[c] : 0_u32
            }

            result.codings.add(coding)
            result.quantization.add(quantization)
            result.roiShifts.add(shift)
        }

        return result
    }
}
