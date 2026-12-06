//! Format: VP9 stationary single-reference inter pictures.
//! Role: Verifies the complete coded picture before the decoder reuses its last reference.
//
#global namespace Vp9
#global internal

using Core.Errors, Core.Math

private struct StationaryProbabilities
{
    skip:      [3] u8
    intra:     u8
    last:      [2] u8
    motion:    [3, 3] u8
    partition: [4, 4, 3] u8
}

private func readStationaryProbabilities(bytes: const [..] u8, lossless, highPrecisionMotion: bool)->StationaryProbabilities fail
{
    const Skip = [192_u8, 128, 64]
    const Motion: [3, 3] u8 = [[2, 173, 34], [7, 145, 85], [7, 166, 63]]
    const PartitionDefaults: [4, 4, 3] u8 = [
        [[199, 122, 141], [147, 63, 159], [148, 133, 118], [121, 104, 114]],
        [[174, 73, 87], [92, 41, 83], [82, 99, 50], [53, 39, 39]],
        [[177, 58, 59], [68, 26, 63], [52, 79, 25], [17, 14, 12]],
        [[222, 34, 30], [72, 16, 44], [58, 32, 12], [10, 7, 6]]]

    var reader  = try startRangeReader(bytes)
    let updates = try readInitialProbabilityUpdates(&reader, lossless)
    var result: StationaryProbabilities
    for context in 3_u32
    {
        result.skip[context] = applyProbabilityUpdate(Skip[context], updates.skip[context])
    }

    for context in 7_u32
    {
        for node in 3_u32
        {
            let update = try readProbabilityUpdate(&reader)
            if context < 3
            {
                result.motion[context, node] = applyProbabilityUpdate(Motion[context, node], update)
            }
        }
    }

    // Every accepted neighbor is inter-coded, so the intra/inter context is zero.
    result.intra = applyProbabilityUpdate(9, try readProbabilityUpdate(&reader))
    for 3_u32
    {
        discard try readProbabilityUpdate(&reader)
    }

    // With only single LAST references, the first decision uses context 2 or 4.
    for context in 5_u32
    {
        let update = try readProbabilityUpdate(&reader)
        if context == 2
        {
            result.last[0] = applyProbabilityUpdate(142, update)
        }
        else if context == 4
        {
            result.last[1] = applyProbabilityUpdate(238, update)
        }

        discard try readProbabilityUpdate(&reader)
    }

    // Intra prediction modes are absent in the tile but their probability updates are coded.
    for 4 * 9
    {
        discard try readProbabilityUpdate(&reader)
    }

    for level in 4_u32
    {
        for context in 4_u32
        {
            for node in 3_u32
            {
                let update = try readProbabilityUpdate(&reader)
                result.partition[level, context, node] = applyProbabilityUpdate(PartitionDefaults[level, context, node], update)
            }
        }
    }

    // Motion components use literal updates. Temporal motion and NEWMV are outside this path.
    const MotionComponents = 3 + 2 * (22 + 9)     // Joint, sign, class, integer and fractional components.
    for MotionComponents + (highPrecisionMotion ? 4 : 0)
    {
        if try reader.read(252)
        {
            discard try reader.literal(7)
        }
    }

    return result
}

private const MaxCells   = 512_u32     // 4096 samples at eight samples per cell.
private const ZeroMotion = 0x80_u8
private const SpanMask   = 7_u8

private struct StationaryTile
{
    reader:  RangeReader
    probs:   StationaryProbabilities
    above:   [MaxCells] u8     // Logarithmic block span and whether its final mode was ZEROMV.
    left:    [MaxCells] u8
    columns: u32
    rows:    u32
}

impl StationaryTile
{
    private mtd readBlock(column, row, log2Width, log2Height: u32) fail
    {
        let neighborCount = cast(u32, column != 0) + cast(u32, row != 0)
        if not (try .reader.read(.probs.skip[neighborCount])) or not (try .reader.read(.probs.intra))
        {
            fail UnsupportedFormatError{"VP9 stationary inter decoding needs skipped inter blocks"}
        }

        if try .reader.read(.probs.last[cast(u32, neighborCount != 0)])
        {
            fail UnsupportedFormatError{"VP9 stationary inter decoding needs single LAST references"}
        }

        // The two mode neighbors sit at the edge centers for 32x32 and 64x64 squares.
        let offset    = log2Width == log2Height and log2Width >= 5 ? (1_u32 << (log2Width - 4)) - 1 : 0_u32
        let aboveZero = row != 0 and column + offset < .columns and (.above[column + offset] & ZeroMotion) != 0
        let leftZero  = column != 0 and row + offset < .rows and (.left[row + offset] & ZeroMotion) != 0
        let context   = 2 - cast(u32, aboveZero) - cast(u32, leftZero)
        let subblocks = 1_u32 << (cast(u32, log2Width == 2) + cast(u32, log2Height == 2))
        var zero: u8
        for subblocks
        {
            // NEARESTMV and NEARMV predict zero from already verified stationary neighbors.
            // Error resilience disables co-located prediction from an earlier coded picture.
            zero = try .reader.read(.probs.motion[context, 0]) ? 0_u8 : ZeroMotion
            if not zero and
               try .reader.read(.probs.motion[context, 1]) and
               try .reader.read(.probs.motion[context, 2])
            {
                fail UnsupportedFormatError{"VP9 stationary inter decoding needs predicted or zero motion"}
            }
        }

        let columns = min(.columns - column, 1_u32 << max(0, cast(s32, log2Width) - 3))
        let rows    = min(.rows - row, 1_u32 << max(0, cast(s32, log2Height) - 3))
        for x in column until column + columns
        {
            .above[x] = cast(u8, log2Width) | zero
        }

        for y in row until row + rows
        {
            .left[y] = cast(u8, log2Height) | zero
        }
    }

    mtd readPartition(column, row, log2Size: u32) fail
    {
        if column >= .columns or row >= .rows
        {
            return
        }

        let level         = log2Size - 3
        let half          = (1_u32 << level) / 2
        let right         = column + half < .columns
        let lower         = row + half < .rows
        let above         = row != 0 and (.above[column] & SpanMask) < log2Size
        let left          = column != 0 and (.left[row] & SpanMask) < log2Size
        let context       = cast(u32, above) + 2 * cast(u32, left)
        let probabilities = cast(const [*] u8, &.probs.partition[level, context, 0])
        let partition     = try readBlockPartition(&.reader, probabilities, right, lower)
        if partition == .Split and half
        {
            try .readPartition(column, row, log2Size - 1)
            try .readPartition(column + half, row, log2Size - 1)
            try .readPartition(column, row + half, log2Size - 1)
            try .readPartition(column + half, row + half, log2Size - 1)
            return
        }

        let width  = log2Size - cast(u32, partition == .Vertical or partition == .Split)
        let height = log2Size - cast(u32, partition == .Horizontal or partition == .Split)
        try .readBlock(column, row, width, height)
        if half and partition == .Horizontal and lower
        {
            try .readBlock(column, row + half, width, height)
        }
        else if half and partition == .Vertical and right
        {
            try .readBlock(column + half, row, width, height)
        }
    }
}

func readStationaryPicture(bits: *BitReader, header: const *ParsedFrameHeader, info: const *ReferencePicture) fail
{
    let columns = (info.width + 7) / 8
    let rows    = (info.height + 7) / 8
    if columns > MaxCells or rows > MaxCells
    {
        fail UnsupportedFormatError{"VP9 stationary inter picture exceeds 4096 samples per dimension"}
    }

    let layout = try readInterFrameLayout(bits, header, info.width)
    if layout.tiles.loopFilter.level or
       layout.tiles.segmentation.enabled or
       layout.tiles.tileColumns != 1 or
       layout.tiles.tileRows != 1
    {
        fail UnsupportedFormatError{"VP9 stationary inter decoding needs one tile without loop filtering or segmentation"}
    }

    let end   = layout.tiles.compressedOffset + layout.tiles.compressedSize
    let probs = try readStationaryProbabilities(bits.bytes[layout.tiles.compressedOffset until end], layout.tiles.quantization.lossless, layout.highPrecisionMotion)
    var tile  = StationaryTile{reader: (try startRangeReader(bits.bytes[end until bits.bytes.count])), probs: probs, columns: columns, rows: rows}
    for row in (rows + 7) / 8
    {
        for column in (columns + 7) / 8
        {
            try tile.readPartition(cast(u32, column) * 8, cast(u32, row) * 8, 6)
        }
    }
}
