//! Format: JPEG 2000 Part 1 packet headers and code block contributions.
//! Role: Builds the tile's precinct grid and gathers each code block's coding segments.
//

#global namespace Jp2

using Core, Core.Errors

private struct PacketBits
{
    source: *Cursor
    value:  u8
    unread: u32
}

private impl PacketBits
{
    mtd read()->u32 fail
    {
        if not .unread
        {
            .unread = .value == 0xFF ? 7 : 8
            .value  = try .source.byte()
            if .unread == 7 and (.value & 0x80)
            {
                fail InvalidFormatError{"JPEG 2000 packet header has an invalid stuffed bit"}
            }
        }

        .unread -= 1
        return (.value >> .unread) & 1
    }

    mtd field(count: u32)->u32 fail
    {
        var result: u32
        for count
        {
            result = (result << 1) | (try .read())
        }

        return result
    }

    mtd finish() fail
    {
        // A final 0xFF is followed by a byte containing the zero stuffed bit.
        if .value == 0xFF and ((try .source.byte()) & 0x80)
        {
            fail InvalidFormatError{"JPEG 2000 packet header alignment is invalid"}
        }
    }

    mtd passCount()->u32 fail
    {
        if not (try .read())
        {
            return 1
        }

        if not (try .read())
        {
            return 2
        }

        let short = try .field(2)
        if short < 3
        {
            return 3 + short
        }

        let medium = try .field(5)
        if medium < 31
        {
            return 6 + medium
        }

        return 37 + (try .field(7))
    }
}

private struct TagNode
{
    low:   u32
    value: u32 = Swag.U32.Max
}

private struct TagTree
{
    width:         u32
    depth:         u32
    start, stride: [16] u32
    nodes:         Array!{TagNode}
}

private impl TagTree
{
    mtd init(width, height: u32)
    {
        .width = width
        var w = width
        var h = height
        var size: u32
        while true
        {
            .start[.depth]  = size
            .stride[.depth] = w
            .depth          += 1
            size            += w * h
            if w == 1 and h == 1
            {
                break
            }

            w = (w + 1) >> 1
            h = (h + 1) >> 1
        }

        .nodes.resize(size)
    }

    mtd below(leaf, limit: u32, bits: *PacketBits)->bool fail
    {
        let x     = leaf % .width
        let y     = leaf / .width
        var low:   u32
        var level = .depth
        var index: u32
        while level
        {
            level -= 1
            index = .start[level] + (y >> level) * .stride[level] + (x >> level)
            let node = ref .nodes[index]
            low = Math.max(low, node.low)
            while low < limit and low < node.value
            {
                if try bits.read()
                {
                    node.value = low
                }
                else
                {
                    low += 1
                }
            }

            node.low = low
        }

        return .nodes[index].value < limit
    }
}

internal struct SegmentData
{
    bytes:  Array!{u8}
    passes: u32
}

internal struct CodeBlock
{
    bounds:        Rect
    bitPlanes:     u32
    passes:        u32
    numLengthBits: u32 = 3
    segments:      Array!{SegmentData}
}

internal struct Precinct
{
    blocks: Array!{CodeBlock}
    private inclusion, zeroPlanes: TagTree
}

internal struct PacketBand
{
    orientation:      u32
    bounds:           Rect
    offsetX, offsetY: u32
    quantization:     BandQuantization
    precincts:        Array!{Precinct}
}

internal struct PacketResolution
{
    precinctCount: u32
    roiShift:      u32
    bands:         Array!{PacketBand}
}

internal struct PacketComponent
{
    resolutions: Array!{PacketResolution}
}

internal struct TilePackets
{
    bounds:     Rect
    components: Array!{PacketComponent}
}

private func ceilPowerOfTwo(value: s64, exponent: u32)->u32
{
    return cast(u32, (value + (1_s64 << exponent) - 1) >> exponent)
}

internal func resolutionBounds(tile: Rect, shift: u32)->Rect
{
    return {ceilPowerOfTwo(tile.x0, shift), ceilPowerOfTwo(tile.y0, shift),
            ceilPowerOfTwo(tile.x1, shift), ceilPowerOfTwo(tile.y1, shift)}
}

private func bandBounds(tile: Rect, shift, orientation: u32)->Rect
{
    let x = cast(s64, orientation & 1) << shift
    let y = cast(s64, orientation >> 1) << shift
    return {ceilPowerOfTwo(cast(s64, tile.x0) - x, shift + 1),
            ceilPowerOfTwo(cast(s64, tile.y0) - y, shift + 1),
            ceilPowerOfTwo(cast(s64, tile.x1) - x, shift + 1),
            ceilPowerOfTwo(cast(s64, tile.y1) - y, shift + 1)}
}

private func intersect(a, b: Rect)->Rect
{
    return {Math.max(a.x0, b.x0), Math.max(a.y0, b.y0), Math.min(a.x1, b.x1), Math.min(a.y1, b.y1)}
}

private func makePrecinct(bounds: Rect, expX, expY: u32)->Precinct
{
    var result: Precinct
    if bounds.x0 >= bounds.x1 or bounds.y0 >= bounds.y1
    {
        return result
    }

    let x0   = bounds.x0 >> expX
    let y0   = bounds.y0 >> expY
    let cols = ceilPowerOfTwo(bounds.x1, expX) - x0
    let rows = ceilPowerOfTwo(bounds.y1, expY) - y0
    result.blocks.resize(cols * rows)
    result.inclusion.init(cols, rows)
    result.zeroPlanes.init(cols, rows)
    for y in rows
    {
        for x in cols
        {
            let code = Rect{(x0 + x) << expX, (y0 + y) << expY,
                            (x0 + x + 1) << expX, (y0 + y + 1) << expY}
            result.blocks[y * cols + x].bounds = intersect(code, bounds)
        }
    }

    return result
}

private func makeResolution(tile: Rect, stream: *const Stream, quantization: *const Quantization, component, number: u32)->PacketResolution fail
{
    let coding = ref stream.codings[component]
    let shift  = coding.levels - number
    let bounds = resolutionBounds(tile, shift)
    var result = PacketResolution{roiShift: stream.roiShifts[component]}
    if not bounds.width() or not bounds.height()
    {
        return result
    }

    let expX = cast(u32, coding.precincts[number] & 15)
    let expY = cast(u32, coding.precincts[number] >> 4)
    let x0   = bounds.x0 >> expX
    let y0   = bounds.y0 >> expY
    let cols = ceilPowerOfTwo(bounds.x1, expX) - x0
    let rows = ceilPowerOfTwo(bounds.y1, expY) - y0
    if cast(u64, cols) * rows > 262144
    {
        fail UnsupportedFormatError{"JPEG 2000 tile has too many precincts"}
    }

    let subbandShift = number != 0 ? 1_u32 : 0_u32
    let precinctX    = expX - subbandShift
    let precinctY    = expY - subbandShift
    let blockX       = Math.min(coding.blockX, precinctX)
    let blockY       = Math.min(coding.blockY, precinctY)
    let lower        = resolutionBounds(tile, shift + 1)
    result.precinctCount = cols * rows
    for b in number ? 3_u32 : 1_u32
    {
        let orientation = number ? b + 1 : 0
        let index       = number ? 1 + (number - 1) * 3 + b : 0
        var band        = PacketBand{orientation: orientation}
        band.bounds       = number ? bandBounds(tile, shift, orientation) : bounds
        band.offsetX      = (orientation & 1) ? lower.width() : 0
        band.offsetY      = (orientation & 2) ? lower.height() : 0
        band.quantization = try bandQuantization(quantization, index, stream.geometry.precisions[component])
        if band.bounds.width() and band.bounds.height()
        {
            band.precincts.reserve(result.precinctCount)
            for y in rows
            {
                for x in cols
                {
                    let region = Rect{(x0 + x) << precinctX, (y0 + y) << precinctY,
                                      (x0 + x + 1) << precinctX, (y0 + y + 1) << precinctY}
                    var precinct = makePrecinct(intersect(region, band.bounds), blockX, blockY)
                    band.precincts.add(#move precinct)
                }
            }
        }

        result.bands.add(#move band)
    }

    return result
}

private struct Contribution
{
    block:   *CodeBlock
    segment: u64
    bytes:   u32
}

private func passesInSegment(style: u8, segment: u64)->u32
{
    if style & 4
    {
        return 1
    }

    if not (style & 1)
    {
        return 109
    }

    if not segment
    {
        return 10
    }

    return (segment & 1) ? 2 : 1
}

private func readContributions(block: *CodeBlock, bits: *PacketBits, style: u8, roiShift: u32, pending: *Array!{Contribution}) fail
{
    var passes = try bits.passCount()
    let planes = block.bitPlanes + roiShift
    if not planes or planes > 30 or passes + block.passes > 3 * planes - 2
    {
        fail InvalidFormatError{"JPEG 2000 code block has too many coding passes"}
    }

    block.passes += passes
    while try bits.read()
    {
        block.numLengthBits += 1
        if block.numLengthBits > 32
        {
            fail InvalidFormatError{"JPEG 2000 segment length prefix is too large"}
        }
    }

    while passes
    {
        if not block.segments.count or
           block.segments[block.segments.count - 1].passes == passesInSegment(style, block.segments.count - 1)
        {
            block.segments.add({})
        }

        let index    = block.segments.count - 1
        let data     = ref block.segments[index]
        let capacity = passesInSegment(style, index) - data.passes
        let part     = Math.min(passes, capacity)
        let bitCount = block.numLengthBits + 31 - Swag.leadingZeros(part)
        if bitCount > 32
        {
            fail InvalidFormatError{"JPEG 2000 segment length exceeds 32 bits"}
        }

        let count = try bits.field(bitCount)
        pending.add({block, index, count})
        data.passes += part
        passes      -= part
    }
}

// High-throughput blocks have one cleanup segment and one segment for both refinement passes.
// Each group of three passes before the last cleanup stands for a bit plane without data.
private func readHtContributions(block: *CodeBlock, bits: *PacketBits, pending: *Array!{Contribution}) fail
{
    var passes = try bits.passCount()
    var empty: u32
    if not block.passes
    {
        empty = (passes - 1) / 3
        if empty >= block.bitPlanes
        {
            fail InvalidFormatError{"JPEG 2000 high-throughput block has too many coding passes"}
        }

        block.bitPlanes -= empty
        passes -= empty * 3
        block.segments.resize(2)
    }
    else if block.passes + passes > 3
    {
        fail UnsupportedFormatError{"JPEG 2000 high-throughput block has more than one cleanup pass"}
    }

    while try bits.read()
    {
        block.numLengthBits += 1
        if block.numLengthBits > 24
        {
            fail InvalidFormatError{"JPEG 2000 segment length prefix is too large"}
        }
    }

    while passes
    {
        let refinement = block.passes != 0
        let part       = refinement ? passes : 1
        let coded      = refinement ? part : empty * 3 + 1
        let count      = try bits.field(block.numLengthBits + 31 - Swag.leadingZeros(coded))
        pending.add({block, refinement ? 1 : 0, count})
        block.passes += part
        passes       -= part
    }
}

private func readPacket(source: *Cursor, layout: *PacketResolution, precinct, layer: u32, coding: *const Coding, pending: *Array!{Contribution}, retain: bool) fail
{
    if coding.sop and
       source.remaining() >= 2 and
       source.bytes[source.offset] == 0xFF and
       source.bytes[source.offset + 1] == 0x91
    {
        discard try source.word()
        if (try source.word()) != 4
        {
            fail InvalidFormatError{"JPEG 2000 packet start marker length is invalid"}
        }

        discard try source.word()     // Packet sequence number is local to the tile part.
    }

    pending.count = 0
    var bits = PacketBits{source}
    if try bits.read()
    {
        for ref band in layout.bands where band.precincts.count
        {
            let region = ref band.precincts[precinct]
            for ref block, index in region.blocks
            {
                let leaf     = cast(u32, index)
                let seen     = block.passes != 0
                let included = seen ? (try bits.read()) != 0 : try region.inclusion.below(leaf, layer + 1, ref bits)
                if included
                {
                    if not seen
                    {
                        let maximum = band.quantization.magnitudeBits
                        var lowest  = 1_u32
                        while not (try region.zeroPlanes.below(leaf, lowest, ref bits))
                        {
                            lowest += 1
                            if lowest > maximum + cast(u32, layout.roiShift != 0)
                            {
                                fail InvalidFormatError{"JPEG 2000 code block bit-plane count is invalid"}
                            }
                        }

                        block.bitPlanes = maximum + 1 - lowest
                    }

                    if coding.style & HighThroughput
                    {
                        try readHtContributions(block, ref bits, pending)
                    }
                    else
                    {
                        try readContributions(block, ref bits, coding.style, layout.roiShift, pending)
                    }
                }
            }
        }
    }

    try bits.finish()
    if coding.eph and (try source.word()) != 0xFF92
    {
        fail InvalidFormatError{"JPEG 2000 packet end-of-header marker is missing"}
    }

    for ref entry in deref pending
    {
        let chunk = try source.take(entry.bytes)
        if retain
        {
            entry.block.segments[entry.segment].bytes.add(chunk)
        }
    }
}

private func readLayer(source: *Cursor, tile: *TilePackets, stream: *const Stream, level, layer: u32, pending: *Array!{Contribution}, retain: bool) fail
{
    for c in stream.geometry.count
    {
        let layout = ref tile.components[c].resolutions[level]
        for precinct in layout.precinctCount
        {
            try readPacket(source, layout, precinct, layer, ref stream.codings[c], pending, retain)
        }
    }
}

private struct PacketPosition
{
    before, after: u32
    coordinate:    u64
    component, resolution, precinct: u32
}

private func spatialPackets(tile: Rect, stream: *const Stream, progression: Progression, nextLayers: [..] const ([33] u32) = [])->Array!{PacketPosition}
{
    var positions: Array!{PacketPosition}
    for component in progression.firstComponent until progression.endComponent
    {
        let coding = ref stream.codings[component]
        let bounds = stream.geometry.componentBounds(tile, component)
        let dx     = stream.geometry.samplingX[component]
        let dy     = stream.geometry.samplingY[component]
        for level in progression.firstResolution until progression.endResolution
        {
            if nextLayers.count and nextLayers[component][level] >= progression.endLayer
            {
                continue
            }

            let scale = coding.levels - level
            let image = resolutionBounds(bounds, scale)
            if not image.width() or not image.height()
            {
                continue
            }

            let ex   = cast(u32, coding.precincts[level] & 15)
            let ey   = cast(u32, coding.precincts[level] >> 4)
            let x0   = image.x0 >> ex
            let y0   = image.y0 >> ey
            let cols = ceilPowerOfTwo(image.x1, ex) - x0
            let rows = ceilPowerOfTwo(image.y1, ey) - y0
            var before, after: u32
            switch progression.order
            {
            case .RPCL:
                before = level
                after  = component

            case .CPRL:
                before = component
                after  = level

            case .PCRL:
                after = (component << 8) | level

            case .LRCP, .RLCP:
                unreachable
            }

            for y in rows
            {
                for x in cols
                {
                    // Initial precincts can intersect a tile on an unaligned edge.
                    // All other positions use the precinct origin on the reference grid.
                    let px = Math.max(cast(u64, tile.x0), (cast(u64, x0 + x) << (ex + scale)) * dx)
                    let py = Math.max(cast(u64, tile.y0), (cast(u64, y0 + y) << (ey + scale)) * dy)
                    positions.add({before, after, (py << 32) | px, component, level, y * cols + x})
                }
            }
        }
    }

    positions.sort(func(a, b)
    {
        if a.before != b.before
        {
            return a.before <=> b.before
        }

        if a.coordinate != b.coordinate
        {
            return a.coordinate <=> b.coordinate
        }

        return a.after <=> b.after
    })
    return #move positions
}

private func readSpatialPackets(source: *Cursor, tile: *TilePackets, stream: *const Stream, levels, lastResolution: u32, pending: *Array!{Contribution}) fail
{
    let progression = Progression{endResolution: levels, endComponent: stream.geometry.count, order: stream.coding.order}
    let positions   = spatialPackets(tile.bounds, stream, progression)
    for position in positions
    {
        let layout = ref tile.components[position.component].resolutions[position.resolution]
        for layer in stream.coding.layers
        {
            try readPacket(source, layout, position.precinct, layer, ref stream.codings[position.component], pending, position.resolution <= lastResolution)
        }
    }
}

private struct PocPackets
{
    source:         *Cursor
    tile:           *TilePackets
    stream:         *const Stream
    pending:        *Array!{Contribution}
    lastResolution: u32
    nextLayer:      Array!{[33] u32}     // By component and resolution.
}

private impl PocPackets
{
    mtd readLayer(level, layer: u32, bounds: Progression)->bool fail
    {
        for c in bounds.firstComponent until bounds.endComponent
        {
            if layer < .nextLayer[c][level]
            {
                continue
            }

            let layout = ref .tile.components[c].resolutions[level]
            for precinct in layout.precinctCount
            {
                if not .source.remaining()
                {
                    return false
                }

                try readPacket(.source, layout, precinct, layer, ref .stream.codings[c], .pending, level <= .lastResolution)
            }
        }

        return true
    }

    mtd const firstLayer(level: u32, bounds: Progression)->u32
    {
        var first = bounds.endLayer
        for component in bounds.firstComponent until bounds.endComponent
        {
            if .tile.components[component].resolutions[level].precinctCount
            {
                first = Math.min(first, .nextLayer[component][level])
            }
        }

        return first
    }

    mtd readVolume(bounds: Progression, headerOffset: u64) fail
    {
        var first = bounds.endLayer
        for level in bounds.firstResolution until bounds.endResolution
        {
            first = Math.min(first, .firstLayer(level, bounds))
        }

        if first >= bounds.endLayer or not .source.remaining()
        {
            return
        }

        if .source.offset < headerOffset
        {
            fail InvalidFormatError{"JPEG 2000 progression was declared after its first packet"}
        }

        switch bounds.order
        {
        case .LRCP:
            for layer in first until bounds.endLayer
            {
                for level in bounds.firstResolution until bounds.endResolution
                {
                    if not try .readLayer(level, layer, bounds)
                    {
                        return
                    }
                }
            }

        case .RLCP:
            for level in bounds.firstResolution until bounds.endResolution
            {
                for layer in .firstLayer(level, bounds) until bounds.endLayer
                {
                    if not try .readLayer(level, layer, bounds)
                    {
                        return
                    }
                }
            }

        case .RPCL, .PCRL, .CPRL:
            let positions = spatialPackets(.tile.bounds, .stream, bounds, .nextLayer.toSlice())
            for position in positions
            {
                let layout = ref .tile.components[position.component].resolutions[position.resolution]
                for layer in .nextLayer[position.component][position.resolution] until bounds.endLayer
                {
                    if not .source.remaining()
                    {
                        return
                    }

                    try readPacket(.source,
                                   layout,
                                   position.precinct,
                                   layer,
                                   ref .stream.codings[position.component],
                                   .pending,
                                   position.resolution <= .lastResolution)
                }
            }
        }

        // A complete volume advances every precinct in its component-resolution rectangle
        // equally. An incomplete final volume never needs to publish these layer counters.
        for component in bounds.firstComponent until bounds.endComponent
        {
            for level in bounds.firstResolution until bounds.endResolution
            {
                .nextLayer[component][level] = Math.max(.nextLayer[component][level], bounds.endLayer)
            }
        }
    }

    mtd readHeaders(header: PocHeader) fail
    {
        var records = Cursor{header.records}
        while records.remaining() and .source.remaining()
        {
            var bounds = try readProgression(ref records)
            bounds.endComponent  = Math.min(bounds.endComponent, .stream.geometry.count)
            bounds.endResolution = Math.min(bounds.endResolution, .stream.coding.levels + 1)
            bounds.endLayer      = Math.min(bounds.endLayer, .stream.coding.layers)
            try .readVolume(bounds, header.offset)
        }
    }
}

// Tells whether the precincts of every component cover the same region of the tile.
private func precinctsCoincide(stream: *const Stream)->bool
{
    let geometry = ref stream.geometry
    let shared   = stream.coding.levels + 1
    for c in geometry.count
    {
        if geometry.samplingX[c] != 1 or
           geometry.samplingY[c] != 1 or
           not Slice.equals(stream.codings[c].precincts[until shared], stream.codings[0].precincts[until shared])
        {
            return false
        }
    }

    return true
}

internal func readTilePackets(stream: *const Stream, index: u32, bytes: [..] const u8, lastResolution: u32, progression: [..] const PocHeader = [])->TilePackets fail
{
    // LRCP puts higher-resolution packets between quality layers. Their headers establish
    // lengths for later layers even when their compressed samples will never be decoded.
    let order       = stream.coding.order
    let changing    = progression.count or stream.progression.count
    let interleaved = changing or order == .LRCP or order == .PCRL or order == .CPRL
    let spatial     = order == .PCRL or order == .CPRL or (order == .RPCL and not precinctsCoincide(stream))
    let levels      = 1 + (interleaved ? stream.coding.levels : lastResolution)
    var result      = TilePackets{bounds: stream.geometry.tileBounds(index)}
    result.components.resize(stream.geometry.count)
    for c in stream.geometry.count
    {
        let quantization = try readQuantization(stream.quantization[c])
        let component    = stream.geometry.componentBounds(result.bounds, c)
        for r in levels
        {
            var resolution = try makeResolution(component, stream, ref quantization, c, r)
            result.components[c].resolutions.add(#move resolution)
        }
    }

    var source = Cursor{bytes}
    var pending: Array!{Contribution}
    let layers = stream.coding.layers
    if changing
    {
        var packets = PocPackets{source: ref source, tile: ref result, stream: stream, pending: ref pending, lastResolution: lastResolution}
        packets.nextLayer.resize(stream.geometry.count)
        if progression.count
        {
            for header in progression
            {
                try packets.readHeaders(header)
            }
        }
        else
        {
            try packets.readHeaders({0, stream.progression})
        }
    }
    else if order == .LRCP
    {
        for layer in layers
        {
            for level in levels
            {
                try readLayer(ref source, ref result, stream, level, layer, ref pending, level <= lastResolution)
            }
        }
    }
    else if order == .RLCP
    {
        for level in levels
        {
            for layer in layers
            {
                try readLayer(ref source, ref result, stream, level, layer, ref pending, level <= lastResolution)
            }
        }
    }
    else if spatial
    {
        try readSpatialPackets(ref source, ref result, stream, levels, lastResolution, ref pending)
    }
    else
    {
        for level in levels
        {
            // The component grids coincide because Part 1 sampling and resolution overrides
            // are checked in the main header. RPCL then visits each grid in raster order.
            for precinct in result.components[0].resolutions[level].precinctCount
            {
                for c in stream.geometry.count
                {
                    let layout = ref result.components[c].resolutions[level]
                    for layer in layers
                    {
                        try readPacket(ref source, layout, precinct, layer, ref stream.codings[c], ref pending, true)
                    }
                }
            }
        }
    }

    if (interleaved or lastResolution == stream.coding.levels) and source.remaining()
    {
        fail InvalidFormatError{"JPEG 2000 tile part has trailing packet data"}
    }

    return result
}
