//! Format: VP9 Profile 0.
//! Role: Decodes frames in coded order and owns the surfaces and the state they hand to each other.
//
#global namespace Vp9
#global internal

using Core, Core.Errors, Core.Math, Pixel

struct DecodedPicture
{
    info:    ReferencePicture
    surface: maybe *const PlanarFrame
}

impl DecodedPicture
{
    mtd const frame()->*const PlanarFrame => unwrap .surface
}

// What the frame before the current one leaves behind, apart from its samples.
private struct PrecedingFrame
{
    width:     u32
    height:    u32
    kind:      FrameKind
    shown:     bool
}

struct Decoder
{
    private
    {
        references:   ReferenceSlots
        contexts:     [4] ProbabilityContext
        inherited:    InheritedLayout
        preceding:    PrecedingFrame
        grids:        [2] BlockGrid     // The preceding frame and the one being decoded, by `current`.
        segmentMaps:  [2] Array!{u8}     // The map in force and the one being decoded, by `currentMap`.
        current:      u32
        currentMap:   u32
        frames:       [9] PlanarFrame     // Eight references plus one slot for publication.
        presentation: DecodedPicture
        nextIndex:    u64
        matrix:       YuvMatrix = .Bt601
        studioRange:  bool      = true
    }
}

impl Decoder
{
    // Releases the references and decoded surfaces before starting at a new entry point.
    mtd reset()
    {
        .references = ReferenceSlots{}
        .inherited  = InheritedLayout{}
        .preceding  = PrecedingFrame{}
        .nextIndex  = 0
        for ref context in .contexts
        {
            deref context = ProbabilityContext{}
        }

        for ref frame in .frames
        {
            deref frame = PlanarFrame{}
        }
    }

    // Decodes one coded frame and returns its presentation, if any.
    //
    // Use [[Vp9.indexPacket]] to split the packet and submit its coded frames in order. Each submission
    // publishes its refresh after decoding succeeds, including within a superframe. A failed
    // submission leaves the previous references and entropy contexts available.
    //
    // The picture borrows decoder storage until the next submission or reset. Keep the
    // decoder in place while using the presentation.
    mtd decodeFrame(bytes: [..] const u8)->maybe *const DecodedPicture fail
    {
        const MaxSamples = 8192_u64 * 8192
        var bits   = BitReader{bytes: bytes}
        let header = try readFrameHeader(ref bits)
        if header.profile != 0
        {
            fail UnsupportedFormatError{"VP9 decoding only supports profile 0, 8-bit 4:2:0"}
        }

        var info = try .references.resolve(ref header, .nextIndex)
        if header.kind == .ShowExisting
        {
            return .present(ref info)
        }

        if cast(u64, info.width) * info.height > MaxSamples
        {
            fail UnsupportedFormatError{"VP9 decoding supports up to 67108864 luma samples per frame"}
        }

        if header.kind != .Inter and (header.colorSpace == 4 or header.colorSpace == 6)
        {
            fail UnsupportedFormatError{"VP9 decoding does not support this color space"}
        }

        // Frames that decode on their own start from the state a reset leaves.
        let independent = header.kind != .Inter or header.errorResilient
        let initial     = InheritedLayout{}
        let inherited   = independent ? ref initial : ref .inherited
        let layout      = header.kind == .Inter ? (try readInterFrameLayout(ref bits, ref header, info.width, inherited)) :
                          (try readIntraFrameLayout(ref bits, ref header, inherited))
        info.surface = .freeSurface()
        let frame = ref .frames[info.surface]
        if header.kind == .Inter
        {
            frame.matrix      = .matrix
            frame.studioRange = .studioRange
        }
        else
        {
            frame.matrix      = header.colorSpace == 2 ? .Bt709 : (header.colorSpace == 5 ? .Bt2020 : .Bt601)
            frame.studioRange = not header.fullRange
        }

        // Blocks may reach beyond the frame, up to the end of their superblock.
        frame.resize(cast(s32, (info.width + 63) / 64 * 64), cast(s32, (info.height + 63) / 64 * 64))
        frame.width  = cast(s32, info.width)
        frame.height = cast(s32, info.height)

        let resetAll  = header.kind == .Key or header.errorResilient or header.resetFrameContext == 3
        let resetOne  = header.kind == .IntraOnly and header.resetFrameContext == 2
        let slot      = independent ? 0_u32 : cast(u32, layout.frameContextIndex)
        let defaults  = independent and (resetAll or (resetOne and not layout.frameContextIndex))
        let columns   = (info.width + 7) / 8
        let rows      = (info.height + 7) / 8
        let grid      = ref .grids[1 - .current]
        let segments  = ref .segmentMaps[1 - .currentMap]
        grid.resize(columns, rows)
        segments.resize(cast(u64, columns) * rows)
        var state = FrameState{
            layout: ref layout,
            frame: frame,
            grid: grid,
            segments: segments.storage(),
            context: defaults ? ProbabilityContext{} : .contexts[slot],
            columns: columns,
            rows: rows,
            intraOnly: header.kind != .Inter,
            counting: not header.errorResilient and not layout.frameParallel}
        let before = state.context
        try .decodeState(ref state, bytes, ref info, independent)
        if state.counting
        {
            // Coefficients adapt faster in the frame after a key picture.
            let factor = header.kind == .Inter and .preceding.kind == .Key and .preceding.width ? 128_u32 : 112_u32
            adaptCoefficients(ref state.context, ref before, ref state.counts, factor)
            if header.kind == .Inter
            {
                adaptModes(ref state.context, ref before, ref state.counts, ref layout, state.compressed.transformMode)
                adaptMotion(ref state.context, ref before, ref state.counts, layout.highPrecisionMotion)
            }
        }

        // The frame is complete. Publish everything it changes.
        for index in 4_u32 where independent and (resetAll or (resetOne and index == layout.frameContextIndex))
        {
            .contexts[index] = ProbabilityContext{}
        }

        if layout.refreshFrameContext
        {
            .contexts[slot] = state.context
        }

        .inherited   = {loopFilter: layout.loopFilter, segmentation: layout.segmentation}
        .preceding   = {width: info.width, height: info.height, kind: header.kind, shown: header.showFrame}
        .current     = 1 - .current
        .matrix      = frame.matrix
        .studioRange = frame.studioRange
        .references.refresh(header.refreshFrameFlags, ref info)
        .nextIndex += 1
        return header.showFrame ? .present(ref info) : null
    }

    // Reconstructs a frame into its surface and leaves the counts of its symbols in `state`.
    private mtd decodeState(state: *FrameState, bytes: [..] const u8, info: *const ReferencePicture, independent: bool) fail
    {
        let layout        = state.layout
        let header        = ref layout.header
        let compressedEnd = layout.compressedOffset + layout.compressedSize
        state.compressed  = try readCompressedHeader(bytes[layout.compressedOffset until compressedEnd], layout, ref state.context)

        let previous = ref .grids[.current]
        let sameSize = info.width == .preceding.width and info.height == .preceding.height
        if sameSize and not header.errorResilient and .preceding.shown and .preceding.kind == .Inter
        {
            state.previousGrid = previous
        }

        // The segment map survives frames without segmentation, but neither a reset nor another size.
        let cells   = cast(u64, state.columns) * state.rows
        let map     = ref .segmentMaps[.currentMap]
        let keepMap = not independent and map.count == cells and previous.columns == state.columns
        state.previousSegments = keepMap ? map.storage() : null
        if header.kind == .Inter
        {
            for slot, index in [header.lastReference, header.goldenReference, header.altReference]
            {
                let picture = .references.pictures[slot]
                state.references[index + 1] = frameReference(ref .frames[picture.surface], info.width, info.height)
            }

            state.signBias = [false, header.lastSignBias, header.goldenSignBias, header.altSignBias]
        }

        state.prepare()
        try decodeTiles(state, bytes)
        if layout.loopFilter.level
        {
            const MinParallelCells = 1024
            filterFrame(state.frame, state.grid, layout.loopFilter.sharpness, cells < MinParallelCells ? 1 : Swag.workerCount())
        }

        if layout.segmentation.enabled
        {
            .currentMap = 1 - .currentMap
        }
        else if not keepMap
        {
            map.clear()
        }
    }

    private mtd present(info: *const ReferencePicture)->*const DecodedPicture
    {
        .presentation.info    = deref info
        .presentation.surface = ref .frames[info.surface]
        return ref .presentation
    }

    private mtd const freeSurface()->u8
    {
        for index in .frames.count where not .references.retainsSurface(cast(u8, index))
        {
            return cast(u8, index)
        }

        unreachable
    }
}

// Decodes every tile. Tile columns are independent, and each worker takes whole columns.
private func decodeTiles(state: *FrameState, bytes: [..] const u8) fail
{
    // Tile lengths are stored in row-major order. Resolve every span before sharing the packet.
    let layout = state.layout
    var cursor = layout.tileCursor()
    var spans: Array!{TileSpan}
    spans.resize(cast(u64, layout.tileColumns) * layout.tileRows)
    for ref span in spans
    {
        deref span = try cursor.next(bytes)
    }

    let workers = min(layout.tileColumns, Swag.workerCount())
    let tiles   = cast([*] Tile, Memory.alloc(cast(u64, workers) * #sizeof(Tile), alignment: #alignof(Tile)))
    for worker in workers
    {
        tiles[worker] = #nodrop Tile{
            state: state,
            reader: RangeReader{bytes: bytes},
            search: MotionSearch{grid: state.grid, previous: state.previousGrid, signBias: state.signBias}}
    }

    defer Memory.delete!{Tile}(tiles, workers)

    #[Swag.Inline]
    func decodeColumns(tile: *Tile, bytes: [..] const u8, spans: [..] const TileSpan, nextColumn: *u32) fail
    {
        let state             = tile.state
        let layout            = state.layout
        let superblockRows    = (state.rows + 7) / 8
        let superblockColumns = (state.columns + 7) / 8
        while true
        {
            let column = Atomic.add(nextColumn, 1)
            if column >= layout.tileColumns
            {
                return
            }

            let columns = tileSuperblockRange(column, layout.tileColumns, superblockColumns)
            for row in layout.tileRows
            {
                let rows = tileSuperblockRange(row, layout.tileRows, superblockRows)
                let span = spans[row * layout.tileColumns + column]
                try tile.decode(bytes[span.offset until span.offset + span.size], columns.first, columns.end, rows.first, rows.end)
            }
        }
    }

    let tileSpans: [..] const TileSpan = spans.toSlice()
    var column:    u32
    let nextColumn = ref column
    var jobs: Swag.TaskGroup
    defer jobs.wait()
    for worker in 1_u32 until workers
    {
        let tile = ref tiles[worker]
        jobs.spawn(func|tile, bytes, tileSpans, nextColumn|() fail
        {
            try decodeColumns(tile, bytes, tileSpans, nextColumn)
        })
    }

    try decodeColumns(ref tiles[0], bytes, tileSpans, nextColumn)
    try jobs.join()
    if state.counting
    {
        for worker in workers
        {
            state.counts.add(ref tiles[worker].counts)
        }
    }
}
