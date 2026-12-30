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
        for _ in count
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
        for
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

internal enum BlockCoder: u8
{
    Undecided     // Only empty passes were read so far.
    Arithmetic
    HighThroughput
}

// High-throughput blocks have a pair of segments per set of passes. The first one holds the cleanup
// pass, which codes the block again for one more bit plane, and the second one its refinements.
internal struct CodeBlock
{
    bounds:        Rect
    bitPlanes:     u32     // Includes the shift of the region of interest.
    emptyPlanes:   u32     // Bit planes before the first high-throughput cleanup pass.
    passes:        u32
    numLengthBits: u32 = 3
    coder:         BlockCoder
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
    private hasTrailingData: bool     // The packets end before the data of the tile.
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

private func makeResolution(tile: Rect, precision: u32, parameters: *const Parameters, quantization: *const Quantization, component, number: u32)->PacketResolution fail
{
    let coding = ref parameters.codings[component]
    let shift  = coding.levels - number
    let bounds = resolutionBounds(tile, shift)
    var result = PacketResolution{roiShift: parameters.roiShifts[component]}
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
        band.quantization = try bandQuantization(quantization, index, precision)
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

private func readLengthPrefix(block: *CodeBlock, bits: *PacketBits) fail
{
    while try bits.read()
    {
        block.numLengthBits += 1
        if block.numLengthBits > 32
        {
            fail InvalidFormatError{"JPEG 2000 segment length prefix is too large"}
        }
    }
}

private func floorLog2(value: u32)->u32 => 31 - Swag.leadingZeros(value)

private func readSegmentLength(block: *CodeBlock, bits: *PacketBits, passes: u32)->u32 fail
{
    let count = block.numLengthBits + floorLog2(passes)
    if count > 32
    {
        fail InvalidFormatError{"JPEG 2000 segment length exceeds 32 bits"}
    }

    return try bits.field(count)
}

private func readContributions(block: *CodeBlock, bits: *PacketBits, style: u8, pending: *Array!{Contribution}) fail
{
    var passes = try bits.passCount()
    block.coder  = .Arithmetic
    block.passes += passes
    try readLengthPrefix(block, bits)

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
        let count    = try readSegmentLength(block, bits, part)
        pending.add({block, index, count})
        data.passes += part
        passes      -= part
    }
}

private const PassesPerSet = 3_u32

// Reads the first passes with data of a block that can use high-throughput coding. Groups of three
// empty passes stand for bit planes that the block leaves out. Returns the passes still to read.
private func readFirstHtSegment(block: *CodeBlock, bits: *PacketBits, passes: u32, mixed: bool, pending: *Array!{Contribution})->u32 fail
{
    // The cleanup pass is the last one that starts a set, unless every pass is a refinement.
    let refinements = (block.passes + passes - 1) % PassesPerSet
    let hasCleanup  = passes > refinements
    let part        = hasCleanup ? passes - refinements : passes
    var count       = try readSegmentLength(block, bits, part)

    // In a mixed stream, the encoder keeps the highest bit of a high-throughput length clear.
    let highestBit    = block.numLengthBits + floorLog2(part) - 1
    let startsCleanup = count > 1 and block.numLengthBits > 3 and not (count >> highestBit)
    if hasCleanup and count and (not mixed or startsCleanup)
    {
        block.coder       = .HighThroughput
        block.passes      += part
        block.emptyPlanes = (block.passes - 1) / PassesPerSet
        block.segments.add({})
        block.segments.add({})
        block.segments[0].passes = 1
        pending.add({block, 0, count})
        return passes - part
    }

    // Any other length covers all the passes, as for an arithmetic-coded segment.
    for _ in floorLog2(passes) - floorLog2(part)
    {
        count = (count << 1) | (try bits.read())
    }

    block.passes += passes
    if not count
    {
        return 0
    }

    if not mixed
    {
        fail InvalidFormatError{"JPEG 2000 high-throughput block has refinements without a cleanup pass"}
    }

    block.coder = .Arithmetic
    block.segments.add({passes: block.passes})
    pending.add({block, 0, count})
    return 0
}

private func readHtContributions(block: *CodeBlock, bits: *PacketBits, mixed: bool, pending: *Array!{Contribution}) fail
{
    var passes = try bits.passCount()
    if block.passes + passes > PassesPerSet * block.bitPlanes
    {
        fail InvalidFormatError{"JPEG 2000 high-throughput block has too many coding passes"}
    }

    try readLengthPrefix(block, bits)
    if block.coder == .Undecided
    {
        passes = try readFirstHtSegment(block, bits, passes, mixed, pending)
    }

    // One segment holds a cleanup pass and another both refinement passes.
    while passes
    {
        let position = block.passes % PassesPerSet
        let part     = position ? Math.min(passes, PassesPerSet - position) : 1_u32
        let count    = try readSegmentLength(block, bits, part)
        if not position
        {
            block.segments.add({})
            block.segments.add({})
        }

        let index = block.segments.count - (position ? 1 : 2)
        block.segments[index].passes += part
        block.passes += part
        passes       -= part
        pending.add({block, index, count})
    }
}

// How a code block keeps the width of its length field from one layer to the next.
private enum LengthMode
{
    Cumulative
    PerLayer     // Some encoders start again at three bits, against the standard.
}

// Reads the packets of a tile in the order of its progression. Packed packet headers come from
// their own stream. Otherwise each header precedes its data.
private struct PacketReader
{
    stream:     *const Stream
    parameters: *const Parameters
    tile:       *TilePackets
    body:       Cursor
    headers:    Cursor
    hasHeaders: bool
    reduction:  u32
    lengthMode: LengthMode
    pending:    Array!{Contribution}
    nextLayer:  Array!{#type [33] u32}     // By component and resolution, for progression changes.
}

private impl PacketReader
{
    mtd const isAtEnd()->bool => not (.hasHeaders ? .headers.remaining() : .body.remaining())

    // Offset that progression changes refer to.
    mtd const offset()->u64 => .hasHeaders ? .headers.offset : .body.offset

    mtd skipStartMarker() fail
    {
        let source = ref .body
        if source.remaining() < 2 or
           source.bytes[source.offset] != 0xFF or
           source.bytes[source.offset + 1] != 0x91
        {
            return
        }

        discard try source.word()
        if (try source.word()) != 4
        {
            fail InvalidFormatError{"JPEG 2000 packet start marker length is invalid"}
        }

        discard try source.word()     // Packet sequence number is local to the tile part.
    }

    mtd readBlock(block: *CodeBlock, bits: *PacketBits, style: u8) fail
    {
        if .lengthMode == .PerLayer
        {
            block.numLengthBits = 3
        }

        if style & HighThroughput and block.coder != .Arithmetic
        {
            try readHtContributions(block, bits, hasMixedBlocks(style), ref .pending)
        }
        else
        {
            try readContributions(block, bits, style, ref .pending)
        }
    }

    mtd readBand(band: *PacketBand, precinct, layer, roiShift: u32, style: u8, bits: *PacketBits) fail
    {
        let region = ref band.precincts[precinct]
        for ref block, index in region.blocks
        {
            let leaf     = cast(u32, index)
            let seen     = block.passes != 0
            let included = seen ? (try bits.read()) != 0 : try region.inclusion.below(leaf, layer + 1, bits)
            if not included
            {
                continue
            }

            if not seen
            {
                let maximum = band.quantization.magnitudeBits + roiShift
                var lowest  = 1_u32
                while not (try region.zeroPlanes.below(leaf, lowest, bits))
                {
                    lowest += 1
                    if lowest > maximum
                    {
                        fail InvalidFormatError{"JPEG 2000 code block bit-plane count is invalid"}
                    }
                }

                block.bitPlanes = maximum + 1 - lowest
            }

            try .readBlock(block, bits, style)
        }
    }

    mtd read(component, level, precinct, layer: u32) fail
    {
        // Some encoders leave out the empty packets at the end of a tile.
        if .isAtEnd()
        {
            return
        }

        let coding = ref .parameters.codings[component]
        let layout = ref .tile.components[component].resolutions[level]
        if coding.sop
        {
            try .skipStartMarker()
        }

        .pending.count = 0
        let source = .hasHeaders ? ref .headers : ref .body
        var bits   = PacketBits{source}
        if try bits.read()
        {
            for ref band in layout.bands where band.precincts.count
            {
                try .readBand(band, precinct, layer, layout.roiShift, coding.style, ref bits)
            }
        }

        try bits.finish()
        if coding.eph and (try source.word()) != 0xFF92
        {
            fail InvalidFormatError{"JPEG 2000 packet end-of-header marker is missing"}
        }

        let retained = level + .reduction <= coding.levels
        for ref entry in .pending
        {
            let chunk = try .body.take(entry.bytes)
            if retained
            {
                entry.block.segments[entry.segment].bytes.add(chunk)
            }
        }
    }

    // Reads the packets of one layer and resolution for every component that has it.
    mtd readLayer(level, layer: u32) fail
    {
        for ref component, index in .tile.components where level < component.resolutions.count
        {
            for precinct in component.resolutions[level].precinctCount
            {
                try .read(cast(u32, index), level, precinct, layer)
            }
        }
    }

    // Reads the tile when its progression never changes, up to the given count of resolutions.
    mtd readUniform(levels: u32) fail
    {
        let coding = ref .parameters.coding
        switch coding.order
        {
        case .LRCP:
            for layer in coding.layers
            {
                for level in levels
                {
                    try .readLayer(level, layer)
                }
            }

        case .RLCP:
            for level in levels
            {
                for layer in coding.layers
                {
                    try .readLayer(level, layer)
                }
            }

        case .RPCL where precinctsCoincide(.stream, .parameters):

            // Each precinct index then names the same region in every component.
            for level in levels
            {
                for precinct in .tile.components[0].resolutions[level].precinctCount
                {
                    for component in .stream.geometry.count
                    {
                        for layer in coding.layers
                        {
                            try .read(component, level, precinct, layer)
                        }
                    }
                }
            }

        case .RPCL, .PCRL, .CPRL:
            let progression = Progression{endResolution: levels, endComponent: .stream.geometry.count, order: coding.order}
            for position in .spatialPackets(progression)
            {
                for layer in coding.layers
                {
                    try .read(position.component, position.resolution, position.precinct, layer)
                }
            }
        }
    }
}

private struct PacketPosition
{
    before, after: u32
    coordinate:    u64
    component, resolution, precinct: u32
}

private impl PacketReader
{
    mtd const spatialPackets(progression: Progression)->Array!{PacketPosition}
    {
        let tile     = .tile.bounds
        let geometry = ref .stream.geometry
        var positions: Array!{PacketPosition}
        for component in progression.firstComponent until progression.endComponent
        {
            let coding = ref .parameters.codings[component]
            let bounds = geometry.componentBounds(tile, component)
            let dx     = geometry.samplingX[component]
            let dy     = geometry.samplingY[component]
            for level in progression.firstResolution until Math.min(progression.endResolution, coding.levels + 1)
            {
                if .nextLayer.count and .nextLayer[component][level] >= progression.endLayer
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

    mtd readVolumeLayer(level, layer: u32, bounds: Progression)->bool fail
    {
        for c in bounds.firstComponent until bounds.endComponent
        {
            let component = ref .tile.components[c]
            if layer < .nextLayer[c][level] or level >= component.resolutions.count
            {
                continue
            }

            for precinct in component.resolutions[level].precinctCount
            {
                if .isAtEnd()
                {
                    return false
                }

                try .read(c, level, precinct, layer)
            }
        }

        return true
    }

    mtd const firstLayer(level: u32, bounds: Progression)->u32
    {
        var first = bounds.endLayer
        for component in bounds.firstComponent until bounds.endComponent
        {
            let resolutions = ref .tile.components[component].resolutions
            if level < resolutions.count and resolutions[level].precinctCount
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

        if first >= bounds.endLayer or .isAtEnd()
        {
            return
        }

        if .offset() < headerOffset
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
                    if not try .readVolumeLayer(level, layer, bounds)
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
                    if not try .readVolumeLayer(level, layer, bounds)
                    {
                        return
                    }
                }
            }

        case .RPCL, .PCRL, .CPRL:
            for position in .spatialPackets(bounds)
            {
                for layer in .nextLayer[position.component][position.resolution] until bounds.endLayer
                {
                    if .isAtEnd()
                    {
                        return
                    }

                    try .read(position.component, position.resolution, position.precinct, layer)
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
        while records.remaining() and not .isAtEnd()
        {
            var bounds = try readProgression(ref records)
            bounds.endComponent  = Math.min(bounds.endComponent, .stream.geometry.count)
            bounds.endResolution = Math.min(bounds.endResolution, .parameters.maxLevels() + 1)
            bounds.endLayer      = Math.min(bounds.endLayer, .parameters.coding.layers)
            try .readVolume(bounds, header.offset)
        }
    }
}

// Tells whether the precincts of every component cover the same region of the tile.
private func precinctsCoincide(stream: *const Stream, parameters: *const Parameters)->bool
{
    let geometry = ref stream.geometry
    let first    = ref parameters.codings[0]
    let shared   = first.levels + 1
    for c in geometry.count
    {
        let coding = ref parameters.codings[c]
        if geometry.samplingX[c] != 1 or
           geometry.samplingY[c] != 1 or
           coding.levels != first.levels or
           not Slice.equals(coding.precincts[until shared], first.precincts[until shared])
        {
            return false
        }
    }

    return true
}

private func readTilePackets(stream: *const Stream, index: u32, data: *const TileData, reduction: u32, lengthMode: LengthMode)->TilePackets fail
{
    let parameters = data.parametersOf(stream)

    // LRCP puts higher-resolution packets between quality layers. Their headers establish
    // lengths for later layers even when their compressed samples will never be decoded.
    let order       = parameters.coding.order
    let changing    = data.progression.count or stream.progression.count
    let interleaved = changing or order == .LRCP or order == .PCRL or order == .CPRL
    let levels      = 1 + parameters.maxLevels() - (interleaved ? 0_u32 : reduction)
    var result      = TilePackets{bounds: stream.geometry.tileBounds(index)}
    result.components.resize(stream.geometry.count)
    for ref component, at in result.components
    {
        let c            = cast(u32, at)
        let quantization = try readQuantization(parameters.quantization[c])
        let bounds       = stream.geometry.componentBounds(result.bounds, c)
        let precision    = stream.geometry.precisions[c]
        for r in Math.min(levels, parameters.codings[c].levels + 1)
        {
            var resolution = try makeResolution(bounds, precision, parameters, ref quantization, c, r)
            component.resolutions.add(#move resolution)
        }
    }

    var reader = PacketReader{
        stream: stream, parameters: parameters, tile: ref result, body: {data.payload()},
        headers: {data.packetHeaders.toSlice()}, hasHeaders: data.hasPacketHeaders, reduction: reduction, lengthMode: lengthMode}
    if changing
    {
        reader.nextLayer.resize(stream.geometry.count)
        if data.progression.count
        {
            for header in data.progression
            {
                try reader.readHeaders(header)
            }
        }
        else
        {
            try reader.readHeaders({0, stream.progression})
        }
    }
    else
    {
        try reader.readUniform(levels)
    }

    result.hasTrailingData = (interleaved or not reduction) and (reader.body.remaining() != 0 or not reader.isAtEnd())
    return result
}

// Gathers the code blocks of a tile. `reduction` leaves out the highest resolutions of every component.
internal func readTilePackets(stream: *const Stream, index: u32, data: *const TileData, reduction: u32)->TilePackets fail
{
    let parameters = data.parametersOf(stream)
    if reduction > parameters.minLevels()
    {
        fail UnsupportedFormatError{"JPEG 2000 tile has fewer resolutions than the preview needs"}
    }

    var error: Swag.Error
    var tile = #move catch readTilePackets(stream, index, data, reduction, .Cumulative) into error orelse TilePackets{}
    if error.isEmpty() and not tile.hasTrailingData
    {
        return #move tile
    }

    // Packets that do not fill the tile can come from an encoder with the other length mode.
    if parameters.coding.layers > 1
    {
        var other = #move catch readTilePackets(stream, index, data, reduction, .PerLayer) orelse TilePackets{hasTrailingData: true}
        if not other.hasTrailingData
        {
            return #move other
        }
    }

    // Some writers pad the tile after its last packet.
    try error.raise()
    return #move tile
}
