//! Format: AV1 temporal units.
//! Supported: Profiles 0 through 2, every frame kind, scalable streams at their first operating point.
//! Not supported: Tile lists of large-scale tile streams.
//! Role: Decodes the units of a packet in order and owns the pictures and the state they hand to each other.
//
#global namespace Av1
#global internal

using Core, Core.Errors, Core.Math

const SequenceHeaderUnit    = 1_u32
const TemporalDelimiterUnit = 2_u32
const FrameHeaderUnit       = 3_u32
const TileGroupUnit         = 4_u32
const MetadataUnit          = 5_u32
const FrameUnit             = 6_u32
const RepeatedHeaderUnit    = 7_u32
const TileListUnit          = 8_u32

struct Unit
{
    kind:    u32
    layers:  LayerIds
    layered: bool     // Whether the unit names its layers.
    payload: [..] const u8
}

// Reads the unit at `position` and moves past it.
func readUnit(bytes: [..] const u8, position: *u64)->Unit fail
    where result from bytes
{
    let left = bytes[deref position until bytes.count]
    var bits = BitReader{bytes: left}
    var unit = Unit{payload: left}
    if try bits.flag()
    {
        fail InvalidFormatError{"AV1 unit header is invalid"}
    }

    unit.kind    = try bits.read(4)
    unit.layered = try bits.flag()
    let sized = try bits.flag()
    discard try bits.read(1)
    if unit.layered
    {
        unit.layers.temporal = try bits.read(3)
        unit.layers.spatial  = try bits.read(2)
        discard try bits.read(3)
    }

    let coded = sized ? try bits.size() : 0
    let start = bits.position / 8
    let size  = sized ? coded : left.count - start
    if size > left.count - start
    {
        fail InvalidFormatError{"AV1 unit is truncated"}
    }

    unit.payload   = left[start until start + size]
    deref position += start + size
    return unit
}

// Eight references, the picture being decoded and the one shown last.
private const PictureCount = 10_u32

struct Decoder
{
    private
    {
        sequence:    SequenceHeader
        hasSequence: bool
        layers:      u32     // Those of the operating point, or zero for all.
        slots:       [8] ReferenceSlot
        pictures:    [PictureCount] Picture
        state:       FrameState
        filters:     FrameFilters

        // The frame whose tiles are still incoming.
        pending:      bool
        pendingSlots: [8] ReferenceSlot
        target:       u32
        tiles:        Array!{[..] const u8}

        // The picture shown last.
        surface:      Surface
        shown:        u32 = PictureCount
        messages:     ColorMessageState
        grained:      [3] Array!{u8}
        grainScratch: GrainScratch
    }
}

impl Decoder
{
    // Forgets the references before starting at another entry point.
    mtd reset()
    {
        .hasSequence = false
        .pending     = false
        .shown       = PictureCount
        .messages    = {}
        .forgetReferences()
    }

    // Keeps the metadata decoded so far for every sequence, once the units a container states are decoded.
    mtd endSetup() { .messages.setup = .messages.current; }

    private mtd forgetReferences()
    {
        for ref slot in .slots
        {
            deref slot = ReferenceSlot{}
        }
    }

    // Decodes the units of a packet and returns the last picture they show, if any.
    //
    // Each frame publishes its references after decoding succeeds, so a failed packet leaves those of the
    // frames before. The picture borrows decoder storage until another one is shown or the decoder is reset.
    // Keep the decoder in place while using it.
    mtd decodePacket(bytes: [..] const u8)->maybe *const Surface fail
        where ends .state.motionField
        where ends .tiles
    {
        var shows:    bool
        var position: u64
        .pending = false
        defer .pending = false
        while position < bytes.count
        {
            let unit = try readUnit(bytes, ref position)
            if unit.kind > TemporalDelimiterUnit and .layers and unit.layered
            {
                if not ((.layers >> unit.layers.temporal) & (.layers >> (unit.layers.spatial + 8)) & 1)
                {
                    continue
                }
            }

            switch unit.kind
            {
            case SequenceHeaderUnit:
                try .startSequence(unit.payload)

            case TemporalDelimiterUnit:
                .pending = false

            case FrameHeaderUnit, RepeatedHeaderUnit:

                // A frame can repeat its header between its tiles.
                if not .pending
                {
                    var bits = BitReader{bytes: unit.payload}
                    if try .startFrame(ref bits, unit.layers)
                    {
                        shows = true
                    }
                }

            case TileGroupUnit:
                if try .addTiles(unit.payload)
                {
                    shows = true
                }

            case FrameUnit:
                if try .decodeWhole(ref unit)
                {
                    shows = true
                }

            case MetadataUnit:
                .messages.current.readUnitOfAv1(unit.payload)

            case TileListUnit:
                fail UnsupportedFormatError{"AV1 decoding does not support tile lists"}
            }
        }

        if .pending
        {
            fail InvalidFormatError{"AV1 frame misses tiles"}
        }

        return shows ? ref .surface : null
    }

    private mtd startSequence(bytes: [..] const u8) fail
    {
        if .pending
        {
            fail InvalidFormatError{"AV1 sequence changes within a frame"}
        }

        var bits   = BitReader{bytes: bytes}
        let header = try readSequenceHeader(ref bits)
        let old    = ref .sequence
        let same   = old.profile == header.profile and
                     old.bitDepth == header.bitDepth and
                     old.monochrome == header.monochrome and
                     old.shiftX == header.shiftX and
                     old.shiftY == header.shiftY and
                     old.largeSuperblocks == header.largeSuperblocks and
                     old.orderHint == header.orderHint and
                     old.orderHintBits == header.orderHintBits and
                     old.hasFrameIds == header.hasFrameIds and
                     old.frameIdBits == header.frameIdBits
        if not .hasSequence or not same
        {
            .forgetReferences()
        }

        // The metadata of a sequence follows its header.
        .messages.current = .messages.setup
        .sequence         = header
        .hasSequence      = true
        .layers           = header.operatingPoints[0].layers
    }

    // Decodes a unit that holds a header with all or the first of its tiles.
    private mtd decodeWhole(unit: *const Unit)->bool fail
    {
        if .pending
        {
            fail InvalidFormatError{"AV1 frame starts before the last one ends"}
        }

        var bits = BitReader{bytes: unit.payload}
        if try .startFrame(ref bits, unit.layers)
        {
            fail InvalidFormatError{"AV1 frame with tiles shows an existing one"}
        }

        bits.alignByte()
        return try .addTiles(unit.payload[bits.position / 8 until unit.payload.count])
    }

    // Reads the header of a frame and returns whether it shows an existing picture.
    private mtd startFrame(bits: *BitReader, layers: LayerIds)->bool fail
    {
        if not .hasSequence
        {
            fail InvalidFormatError{"AV1 frame comes before its sequence"}
        }

        let state = ref .state
        .pendingSlots  = .slots
        state.sequence = .sequence
        state.header   = try readFrameHeader(bits, ref .sequence, ref .pendingSlots[0], layers)
        let header = ref state.header
        if header.showExisting
        {
            let slot = .slots[header.existingSlot]
            if header.refreshFlags
            {
                for ref target in .slots
                {
                    deref target = slot
                }
            }

            .show(slot.picture, header)
            return true
        }

        try .prepareReferences()
        .target = .freePicture()
        let picture = ref .pictures[.target]
        picture.resize(header.upscaledWidth, header.height, ref .sequence)
        picture.header = deref header
        picture.segments.resize(cast(u64, header.columns) * header.rows)
        picture.segments.fill(0)
        state.picture = picture
        state.prepare()
        if header.motionFields
        {
            state.projectMotionFields()
        }

        .tiles.clear()
        .pending = true
        return false
    }

    // Finds what the frame takes from the pictures it refers to.
    private mtd prepareReferences() fail
    {
        let state    = ref .state
        let header   = ref state.header
        let sequence = ref .sequence
        for index in 8_u32
        {
            state.references[index] = null
        }

        if not header.isIntra()
        {
            for slot, index in header.references
            {
                let source = ref .pictures[.pendingSlots[slot].picture]
                if source.bitDepth != sequence.bitDepth or
                   source.shiftX != sequence.shiftX or
                   source.shiftY != sequence.shiftY or
                   source.planeCount != state.planeCount()
                {
                    fail InvalidFormatError{"AV1 frame refers to a picture with other chroma sampling or depth"}
                }

                state.references[index + 1] = source
            }
        }

        state.primarySegments = null
        if header.primaryReference == NoPrimaryReference
        {
            state.tileSymbols = defaultSymbolTables(header.quantization.baseIndex)
            return
        }

        let source = unwrap state.references[header.primaryReference + 1]
        state.tileSymbols = source.symbols
        if header.segmentation.enabled and
           source.header.columns == header.columns and
           source.header.rows == header.rows
        {
            state.primarySegments = source.segments.storage()
        }
    }

    // Collects the tiles of a group, and decodes the frame with its last one.
    private mtd addTiles(bytes: [..] const u8)->bool fail
    {
        if not .pending
        {
            fail InvalidFormatError{"AV1 tiles come without their frame"}
        }

        let layout = ref .state.header.tiles
        let count  = layout.columnCount * layout.rowCount
        var bits   = BitReader{bytes: bytes}
        var first: u32
        var last   = count - 1
        if count > 1 and try bits.flag()
        {
            first = try bits.read(layout.columnBits + layout.rowBits)
            last  = try bits.read(layout.columnBits + layout.rowBits)
        }

        if first != .tiles.count or last < first or last >= count
        {
            fail InvalidFormatError{"AV1 tiles are out of order"}
        }

        bits.alignByte()
        var position = min(bits.position / 8, bytes.count)
        for tile in first until last + 1
        {
            var size = bytes.count - position
            if tile != last
            {
                let prefix = cast(u64, layout.sizeBytes)
                if size < prefix
                {
                    fail InvalidFormatError{"AV1 tile is truncated"}
                }

                var coded = 1_u64
                for index in prefix
                {
                    coded += cast(u64, bytes[position + index]) << (index * 8)
                }

                position += prefix
                if coded > size - prefix
                {
                    fail InvalidFormatError{"AV1 tile is truncated"}
                }

                size = coded
            }

            if not size
            {
                fail InvalidFormatError{"AV1 tile is empty"}
            }

            .tiles.add(bytes[position until position + size])
            position += size
        }

        if last + 1 < count
        {
            return false
        }

        .pending = false
        return try .finishFrame()
    }

    private mtd finishFrame()->bool fail
    {
        let state   = ref .state
        let header  = ref state.header
        let picture = unwrap state.picture
        picture.symbols = state.tileSymbols
        try decodeTiles(state, .tiles.toSlice())
        picture.symbols.resetCounters()
        if .sequence.bitDepth == 8
        {
            .filters.filter!{u8}(state)
        }
        else
        {
            .filters.filter!{u16}(state)
        }

        state.saveMotion()
        let segments = state.primarySegments
        if segments and not header.segmentation.updateMap
        {
            Memory.copy(picture.segments.storage(), segments, picture.segments.count)
        }

        // The frame is complete. Publish everything it changes.
        .slots = .pendingSlots
        for index in 8_u32 where (header.refreshFlags >> index) & 1
        {
            .slots[index] = {
                valid: true,
                orderHint: header.orderHint,
                frameId: header.frameId,
                header: ref picture.header,
                picture: cast(u8, .target)}
        }

        if header.show
        {
            .show(.target, header)
        }

        return header.show
    }

    private mtd const freePicture()->u32
    {
        for index in PictureCount where index != .shown
        {
            var used: bool
            for slot in .slots
            {
                used = used or (slot.header != null and slot.picture == index)
            }

            if not used
            {
                return index
            }
        }

        unreachable
    }

    // Shows a picture with the film grain that `header` asks for.
    private mtd show(index: u32, header: *const FrameHeader)
    {
        let picture = ref .pictures[index]
        .shown   = index
        .surface = {
            strides: picture.strides,
            planeCount: picture.planeCount,
            width: picture.header.upscaledWidth,
            height: picture.header.height,
            bitDepth: picture.bitDepth,
            shiftX: picture.shiftX,
            shiftY: picture.shiftY,
            matrix: .sequence.matrix,
            fullRange: .sequence.fullRange,
            color: .sequence.color()}
        .messages.current.apply(ref .surface.color)
        for plane in picture.planeCount
        {
            .surface.planes[plane] = picture.planes[plane].storage()
        }

        if not .sequence.filmGrain or not header.addsGrain
        {
            return
        }

        var target = GrainPicture{
            strides: picture.strides,
            width: .surface.width,
            height: .surface.height,
            subsamplingX: picture.shiftX,
            subsamplingY: picture.shiftY,
            bitDepth: picture.bitDepth}
        for plane in picture.planeCount
        {
            let samples = ref .grained[plane]
            samples.resize(picture.planes[plane].count)
            Memory.copy(samples.storage(), picture.planes[plane].storage(), samples.count)
            target.planes[plane]   = samples.storage()
            .surface.planes[plane] = samples.storage()
        }

        if picture.bitDepth == 8
        {
            applyFilmGrain!{u8}(ref target, ref header.grain, ref .grainScratch)
        }
        else
        {
            applyFilmGrain!{u16}(ref target, ref header.grain, ref .grainScratch)
        }
    }
}

// Decodes every tile. Tiles are independent, and each worker takes the next one left. The calling
// thread is one of them, and the only one when the pool has no thread.
private func decodeTiles(state: *FrameState, spans: [..] [..] const u8) fail
{
    let workers = max(min(cast(u32, spans.count), Swag.workerCount()), 1)
    let tiles   = cast([*] Tile, Memory.alloc(cast(u64, workers) * #sizeof(Tile), alignment: #alignof(Tile)))
    for worker in workers
    {
        tiles[worker] = #nodrop Tile{state: state, reader: startSymbolReader(spans[0], false), search: MotionSearch{state: state}, block: BlockState{info: state.grid.blocks.storage()}}
        tiles[worker].prepare(state)
    }

    defer Memory.delete!{Tile}(tiles, workers)

    #[Swag.Inline]
    func decodeSome(tile: *Tile, spans: [..] [..] const u8, nextTile: *u32) fail
    {
        let state  = tile.state
        let layout = ref state.header.tiles
        while true
        {
            let index = Atomic.add(nextTile, 1)
            if index >= spans.count
            {
                return
            }

            try tile.decode(spans[index], index % layout.columnCount, index / layout.columnCount)
            if state.header.keepsTileSymbols and index == layout.symbolTile
            {
                let picture = unwrap state.picture
                picture.symbols = tile.symbols
            }
        }
    }

    var next: u32
    let nextTile = ref next
    var jobs: Swag.TaskGroup
    defer jobs.wait()
    for worker in 1_u32 until workers
    {
        let tile = ref tiles[worker]
        jobs.spawn(func|tile, spans, nextTile|() fail
        {
            try decodeSome(tile, spans, nextTile)
        })
    }

    try decodeSome(ref tiles[0], spans, nextTile)
    try jobs.join()
}
