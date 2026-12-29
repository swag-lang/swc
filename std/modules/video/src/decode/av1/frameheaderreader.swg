#global #[Swag.StrictSafety]
//! Format: AV1 frame headers.
//! Supported: Every frame kind, scaled references, super-resolution and film grain.
//! Role: Parses the choices of one frame and resolves the ones it takes from its references.
//
#global namespace Av1
#global internal

using Core, Core.Errors, Core.Math

private struct FrameHeaderReader
{
    #[Swag.View]
    bits:         *BitReader
    #[Swag.View]
    sequence:     *const SequenceHeader
    slots:        [..] ReferenceSlot
    #[Swag.View]
    header:       *FrameHeader
    sizeOverride: bool
}

impl FrameHeaderReader
{
    mtd readFrame(layers: LayerIds) fail
    {
        let bits     = .bits
        let sequence = .sequence
        let header   = .header
        if sequence.reducedStill
        {
            header.kind = .Key
            header.show = true
            header.errorResilient = true
        }
        else
        {
            header.showExisting = try bits.flag()
            if header.showExisting
            {
                try .readExisting()
                return
            }

            const Kinds = [FrameKind.Key, .Inter, .IntraOnly, .Switch]
            header.kind = Kinds[try bits.read(2)]
            header.show = try bits.flag()
            if header.show and sequence.hasDecoderModel and not sequence.equalPictureInterval
            {
                discard try bits.read(sequence.presentationTimeBits)
            }

            header.showable       = header.show ? header.kind != .Key : try bits.flag()
            header.errorResilient = header.kind == .Switch or (header.kind == .Key and header.show) or try bits.flag()
        }

        let isIntra = header.isIntra()
        let resets  = header.kind == .Key and header.show
        if resets
        {
            for index in 8_u32
            {
                let slot = ref .slots[index]
                slot.valid     = false
                slot.orderHint = 0
            }
        }

        header.freezesSymbols     = try bits.flag()
        header.screenContentTools = (sequence.screenContentTools == ChosenPerFrame ? try bits.read(1) : sequence.screenContentTools) != 0
        if header.screenContentTools
        {
            header.integerMotion = (sequence.integerMotion == ChosenPerFrame ? try bits.read(1) : sequence.integerMotion) != 0
        }

        header.integerMotion = header.integerMotion or isIntra
        if sequence.hasFrameIds
        {
            header.frameId = try bits.read(sequence.frameIdBits)
            .retireFrameIds()
        }

        .sizeOverride           = header.kind == .Switch or (not sequence.reducedStill and try bits.flag())
        header.orderHint        = try bits.read(sequence.orderHintBits)
        header.primaryReference = isIntra or header.errorResilient ? NoPrimaryReference : try bits.read(3)
        if sequence.hasDecoderModel and try bits.flag()
        {
            try .skipRemovalTimes(layers)
        }

        header.refreshFlags = header.kind == .Switch or resets ? 0xFF : try bits.read(8)
        if header.kind == .IntraOnly and header.refreshFlags == 0xFF
        {
            fail InvalidFormatError{"AV1 intra-only frame replaces every reference"}
        }

        if (not isIntra or header.refreshFlags != 0xFF) and
           header.errorResilient and
           sequence.orderHint
        {
            for index in 8_u32
            {
                let slot = ref .slots[index]

                // A reference that does not match got lost. Frames that need it fail.
                let hint = try bits.read(sequence.orderHintBits)
                if hint != slot.orderHint
                {
                    slot.valid     = false
                    slot.orderHint = hint
                }
            }
        }

        if isIntra
        {
            try .readFrameSize()
            try .readRenderSize()
            header.intraCopy = header.screenContentTools and header.upscaledWidth == header.width and try bits.flag()
        }
        else
        {
            try .readReferences()
        }

        header.keepsTileSymbols = not sequence.reducedStill and not header.freezesSymbols and not (try bits.flag())
        .inheritSettings()
        try .readTiles()
        try .readQuantization()
        try .readSegmentation()
        try .readDeltas()
        .findLossless()
        try .readDeblock()
        try .readDirectionalFilter()
        try .readRestoration()
        header.choosesTransformSize = not header.allSegmentsLossless and try bits.flag()
        header.choosesCompound      = not isIntra and try bits.flag()
        try .readSkipMode()
        header.warpedMotion      = not isIntra and not header.errorResilient and sequence.warpedMotion and try bits.flag()
        header.reducedTransforms = try bits.flag()
        try .readGlobalMotion()
        try .readFilmGrain()
    }

    private mtd readExisting() fail
    {
        let sequence = .sequence
        let header   = .header
        header.existingSlot = try .bits.read(3)
        if sequence.hasDecoderModel and not sequence.equalPictureInterval
        {
            discard try .bits.read(sequence.presentationTimeBits)
        }

        if sequence.hasFrameIds
        {
            header.frameId = try .bits.read(sequence.frameIdBits)
        }

        let slot = ref .slots[header.existingSlot]
        if not slot.valid or
           not slot.header or
           (sequence.hasFrameIds and slot.frameId != header.frameId)
        {
            fail InvalidFormatError{"AV1 frame shows a reference that is not available"}
        }

        let shown = slot.header
        header.kind         = shown.kind
        header.show         = true
        header.refreshFlags = shown.kind == .Key ? 0xFF : 0
        header.addsGrain    = shown.addsGrain
        header.grain        = shown.grain
    }

    private mtd skipRemovalTimes(layers: LayerIds) fail
    {
        for index in .sequence.operatingPointCount
        {
            let point    = .sequence.operatingPoints[index]
            let temporal = (point.layers >> layers.temporal) & 1
            let spatial  = (point.layers >> (layers.spatial + 8)) & 1
            if point.hasDecoderModel and (not point.layers or (temporal and spatial))
            {
                discard try .bits.read(.sequence.removalTimeBits)
            }
        }
    }

    // Invalidates the references whose identifier is too far from the current one.
    private mtd retireFrameIds()
    {
        let current = .header.frameId
        let reach   = 1_u32 << .sequence.deltaFrameIdBits
        let range   = 1_u32 << .sequence.frameIdBits
        for index in 8_u32
        {
            let slot = ref .slots[index]
            let id   = slot.frameId
            let near = current > reach ? id <= current and id >= current - reach : id <= current or id >= range + current - reach
            slot.valid = slot.valid and near
        }
    }

    private mtd applySize(width, height: u32) fail
    {
        const MaxSamples = 8192_u64 * 8192
        let header = .header
        if cast(u64, width) * height > MaxSamples
        {
            fail UnsupportedFormatError{"AV1 decoding supports up to 67108864 luma samples per frame"}
        }

        header.upscaledWidth = width
        header.width         = width
        header.height        = height
        if .sequence.superres and try .bits.flag()
        {
            let denominator = try .bits.read(3) + 9
            header.superresDenominator = denominator
            header.width = max((width * 8 + denominator / 2) / denominator, min(width, 16_u32))
        }

        header.columns = 2 * ((header.width + 7) >> 3)
        header.rows    = 2 * ((header.height + 7) >> 3)
    }

    private mtd readFrameSize() fail
    {
        var width  = .sequence.width
        var height = .sequence.height
        if .sizeOverride
        {
            width  = try .bits.read(.sequence.widthBits) + 1
            height = try .bits.read(.sequence.heightBits) + 1
        }

        try .applySize(width, height)
    }

    private mtd readRenderSize() fail
    {
        let header = .header
        header.renderWidth  = header.upscaledWidth
        header.renderHeight = header.height
        if try .bits.flag()
        {
            header.renderWidth  = try .bits.read(16) + 1
            header.renderHeight = try .bits.read(16) + 1
        }
    }

    private mtd readReferences() fail
    {
        let bits     = .bits
        let sequence = .sequence
        let header   = .header
        let derived  = sequence.orderHint and try bits.flag()
        if derived
        {
            let last   = try bits.read(3)
            let golden = try bits.read(3)
            .deriveReferences(last, golden)
        }

        for index in 7_u32
        {
            if not derived
            {
                header.references[index] = try bits.read(3)
            }

            let slot = ref .slots[header.references[index]]
            if sequence.hasFrameIds
            {
                let range    = 1_u32 << sequence.frameIdBits
                let distance = try bits.read(sequence.deltaFrameIdBits) + 1
                if slot.frameId != (header.frameId + range - distance) % range
                {
                    fail InvalidFormatError{"AV1 frame expects another reference"}
                }
            }

            if not slot.valid or not slot.header
            {
                fail InvalidFormatError{"AV1 frame refers to a frame that is not available"}
            }
        }

        try .readInterSize()
        header.highPrecisionMotion = not header.integerMotion and try bits.flag()
        header.interpolation       = try bits.flag() ? SwitchableInterpolation : try bits.read(2)
        header.switchesMotionKind  = try bits.flag()
        header.motionFields        = not header.errorResilient and sequence.referenceMotionFields and try bits.flag()
        for index in 7_u32
        {
            let slot   = ref .slots[header.references[index]]
            let source = unwrap slot.header
            header.orderHints[index + 1]       = slot.orderHint
            header.referencesFollow[index + 1] = sequence.distance(slot.orderHint, header.orderHint) > 0
            let scales = 2 * header.width >= source.upscaledWidth and
                         2 * header.height >= source.height and
                         header.width <= 16 * source.upscaledWidth and
                         header.height <= 16 * source.height
            if not scales
            {
                fail InvalidFormatError{"AV1 reference has a size the frame cannot scale from"}
            }
        }
    }

    private mtd readInterSize() fail
    {
        let header = .header
        if .sizeOverride and not header.errorResilient
        {
            for slot in header.references
            {
                if try .bits.flag()
                {
                    let source = unwrap .slots[slot].header
                    header.renderWidth  = source.renderWidth
                    header.renderHeight = source.renderHeight
                    try .applySize(source.upscaledWidth, source.height)
                    return
                }
            }
        }

        try .readFrameSize()
        try .readRenderSize()
    }

    // Derives every reference from the presentation order of the slots and the two that are coded.
    private mtd deriveReferences(last, golden: u32)
    {
        const Unset = 8_u32
        let header = .header
        var used:  [8] bool
        var hints: [8] s32
        for index in 8_u32
        {
            hints[index] = .sequence.distance(.slots[index].orderHint, header.orderHint)
        }

        header.references = [last, Unset, Unset, golden, Unset, Unset, Unset]
        used[last]        = true
        used[golden]      = true

        // The last frame in order, then the two closest ones after the current frame.
        for reference in [6_u32, 4, 5]
        {
            var found = Unset
            for index in 8_u32 where not used[index] and hints[index] >= 0
            {
                if found == Unset or (reference == 6 ? hints[index] >= hints[found] : hints[index] < hints[found])
                {
                    found = index
                }
            }

            if found != Unset
            {
                header.references[reference] = found
                used[found] = true
            }
        }

        // What remains takes the closest frames before the current one.
        for reference in [1_u32, 2, 4, 5, 6] where header.references[reference] == Unset
        {
            var found = Unset
            for index in 8_u32 where not used[index] and hints[index] < 0
            {
                if found == Unset or hints[index] >= hints[found]
                {
                    found = index
                }
            }

            if found != Unset
            {
                header.references[reference] = found
                used[found] = true
            }
        }

        var earliest: u32
        for index in 1_u32 until 8 where hints[index] < hints[earliest]
        {
            earliest = index
        }

        for ref reference in header.references where deref reference == Unset
        {
            deref reference = earliest
        }
    }

    // Takes over the settings that the frame may then change.
    private mtd inheritSettings()
    {
        let header = .header
        if header.primaryReference != NoPrimaryReference
        {
            let source = unwrap .slots[header.references[header.primaryReference]].header
            header.segmentation.segments   = source.segmentation.segments
            header.deblock.referenceDeltas = source.deblock.referenceDeltas
            header.deblock.modeDeltas      = source.deblock.modeDeltas
            header.globalMotion            = source.globalMotion
        }
    }

    private mtd readTiles() fail
    {
        const MaxWidth = 4096_u32
        const MaxArea  = 4096_u32 * 2304
        let bits          = .bits
        let header        = .header
        let tiles         = ref header.tiles
        let shift         = .sequence.largeSuperblocks ? 5_u32 : 4_u32
        let columns       = (header.columns + (1 << shift) - 1) >> shift
        let rows          = (header.rows + (1 << shift) - 1) >> shift
        let widest        = MaxWidth >> (shift + 2)
        let minColumnBits = ceilingLog2(widest, columns)
        let maxColumnBits = ceilingLog2(1, min(columns, 64_u32))
        let maxRowBits    = ceilingLog2(1, min(rows, 64_u32))
        let minBits       = max(minColumnBits, ceilingLog2(MaxArea >> (2 * shift + 4), rows * columns))
        if try bits.flag()
        {
            tiles.columnBits = minColumnBits
            while tiles.columnBits < maxColumnBits and try bits.flag()
            {
                tiles.columnBits += 1
            }

            tiles.columnCount = splitEvenly(tiles.columns, columns, tiles.columnBits, shift)
            tiles.rowBits     = minBits > tiles.columnBits ? minBits - tiles.columnBits : 0
            while tiles.rowBits < maxRowBits and try bits.flag()
            {
                tiles.rowBits += 1
            }

            tiles.rowCount = splitEvenly(tiles.rows, rows, tiles.rowBits, shift)
        }
        else
        {
            var largest: u32
            tiles.columnCount = try .readTileStarts(tiles.columns, columns, widest, shift, ref largest)
            tiles.columnBits  = ceilingLog2(1, tiles.columnCount)
            let area = minBits ? (rows * columns) >> (minBits + 1) : rows * columns
            tiles.rowCount = try .readTileStarts(tiles.rows, rows, max(area / largest, 1_u32), shift, ref largest)
            tiles.rowBits  = ceilingLog2(1, tiles.rowCount)
        }

        tiles.columns[tiles.columnCount] = header.columns
        tiles.rows[tiles.rowCount]       = header.rows
        if tiles.columnBits + tiles.rowBits
        {
            tiles.symbolTile = try bits.read(tiles.columnBits + tiles.rowBits)
            tiles.sizeBytes  = try bits.read(2) + 1
            if tiles.symbolTile >= tiles.columnCount * tiles.rowCount
            {
                fail InvalidFormatError{"AV1 frame keeps the symbols of a tile it does not have"}
            }
        }
    }

    // Reads the sides of tiles along one direction and returns their count.
    private mtd readTileStarts(starts: [..] u32, total, limit, shift: u32, largest: *u32)->u32 fail
    {
        var count:    u32
        var position: u32
        while position < total
        {
            if count == 64
            {
                fail InvalidFormatError{"AV1 frame has more than 64 tiles along one side"}
            }

            let size = try .bits.bounded(min(total - position, limit)) + 1
            starts[count] = position << shift
            deref largest = max(deref largest, size)
            position      += size
            count         += 1
        }

        return count
    }

    private mtd readDelta()->s32 fail
    {
        return try .bits.flag() ? try .bits.signed(7) : 0
    }

    private mtd readQuantization() fail
    {
        let bits         = .bits
        let sequence     = .sequence
        let quantization = ref .header.quantization
        quantization.baseIndex = try bits.read(8)
        quantization.lumaDc    = try .readDelta()
        if not sequence.monochrome
        {
            let separate = sequence.separateChromaDeltas and try bits.flag()
            quantization.chromaDc[0] = try .readDelta()
            quantization.chromaAc[0] = try .readDelta()
            quantization.chromaDc[1] = separate ? try .readDelta() : quantization.chromaDc[0]
            quantization.chromaAc[1] = separate ? try .readDelta() : quantization.chromaAc[0]
        }

        quantization.usesMatrices = try bits.flag()
        if quantization.usesMatrices
        {
            quantization.matrixLevels[0] = try bits.read(4)
            quantization.matrixLevels[1] = try bits.read(4)
            quantization.matrixLevels[2] = sequence.separateChromaDeltas ? try bits.read(4) : quantization.matrixLevels[1]
        }
    }

    private mtd readSegmentation() fail
    {
        let bits         = .bits
        let segmentation = ref .header.segmentation
        segmentation.enabled = try bits.flag()
        if not segmentation.enabled
        {
            for ref segment in segmentation.segments
            {
                deref segment = Segment{}
            }

            return
        }

        var updateValues = true
        segmentation.updateMap = true
        if .header.primaryReference != NoPrimaryReference
        {
            segmentation.updateMap      = try bits.flag()
            segmentation.temporalUpdate = segmentation.updateMap and try bits.flag()
            updateValues = try bits.flag()
        }

        if updateValues
        {
            const Widths = [8_u32, 6, 6, 6, 6, 3, 0, 0]
            const Limits = [255_s32, 63, 63, 63, 63, 7, 0, 0]
            for ref segment in segmentation.segments
            {
                for index in 8_u32
                {
                    segment.enabled[index] = try bits.flag()
                    segment.values[index]  = 0
                    if segment.enabled[index]
                    {
                        let width = Widths[index]
                        let value = index < 5 ? try bits.signed(width + 1) : cast(s32, try bits.read(width))
                        segment.values[index] = clamp(value, -Limits[index], Limits[index])
                    }
                }
            }
        }

        for segment in 8_u32
        {
            for index in 8_u32 where segmentation.segments[segment].enabled[index]
            {
                segmentation.lastActive   = segment
                segmentation.precedesSkip = segmentation.precedesSkip or index >= cast(u32, SegmentFeature.Reference)
            }
        }
    }

    private mtd readDeltas() fail
    {
        let bits   = .bits
        let header = .header
        header.quantizerDeltas = header.quantization.baseIndex > 0 and try bits.flag()
        if not header.quantizerDeltas
        {
            return
        }

        header.quantizerDeltaShift = try bits.read(2)
        header.filterDeltas        = not header.intraCopy and try bits.flag()
        if header.filterDeltas
        {
            header.filterDeltaShift    = try bits.read(2)
            header.filterDeltasPerEdge = try bits.flag()
        }
    }

    private mtd findLossless()
    {
        let header       = .header
        let quantization = ref header.quantization
        let offsets      = quantization.lumaDc |
                           quantization.chromaDc[0] |
                           quantization.chromaDc[1] |
                           quantization.chromaAc[0] |
                           quantization.chromaAc[1]
        header.allSegmentsLossless = true
        for segment in 8_u32
        {
            header.lossless[segment]   = not offsets and not header.quantizerIndex(segment, quantization.baseIndex)
            header.allSegmentsLossless = header.allSegmentsLossless and header.lossless[segment]
        }
    }

    private mtd readDeblock() fail
    {
        let bits    = .bits
        let deblock = ref .header.deblock
        if .header.allSegmentsLossless or .header.intraCopy
        {
            deref deblock = DeblockSettings{}
            return
        }

        deblock.levels[0] = try bits.read(6)
        deblock.levels[1] = try bits.read(6)
        if not .sequence.monochrome and (deblock.levels[0] or deblock.levels[1])
        {
            deblock.levels[2] = try bits.read(6)
            deblock.levels[3] = try bits.read(6)
        }

        deblock.sharpness  = try bits.read(3)
        deblock.usesDeltas = try bits.flag()
        if deblock.usesDeltas and try bits.flag()
        {
            for ref delta in deblock.referenceDeltas
            {
                if try bits.flag()
                {
                    deref delta = try bits.signed(7)
                }
            }

            for ref delta in deblock.modeDeltas
            {
                if try bits.flag()
                {
                    deref delta = try bits.signed(7)
                }
            }
        }
    }

    private mtd readDirectionalFilter() fail
    {
        let bits   = .bits
        let header = .header
        let filter = ref header.directional
        if header.allSegmentsLossless or header.intraCopy or not .sequence.directionalFilter
        {
            return
        }

        filter.enabled   = true
        filter.damping   = try bits.read(2) + 3
        filter.indexBits = try bits.read(2)
        for index in 1_u32 << filter.indexBits
        {
            filter.lumaPrimary[index]   = try bits.read(4)
            filter.lumaSecondary[index] = try .readSecondaryStrength()
            if not .sequence.monochrome
            {
                filter.chromaPrimary[index]   = try bits.read(4)
                filter.chromaSecondary[index] = try .readSecondaryStrength()
            }
        }
    }

    private mtd readSecondaryStrength()->u32 fail
    {
        let strength = try .bits.read(2)
        return strength == 3 ? 4 : strength
    }

    private mtd readRestoration() fail
    {
        const Kinds = [RestorationKind.None, .Switchable, .Wiener, .SelfGuided]
        let bits        = .bits
        let header      = .header
        let sequence    = .sequence
        let restoration = ref header.restoration
        let lossless    = header.allSegmentsLossless and header.width == header.upscaledWidth
        if lossless or header.intraCopy or not sequence.restoration
        {
            return
        }

        var chroma: bool
        for plane in sequence.monochrome ? 1_u32 : 3_u32
        {
            restoration.kinds[plane] = Kinds[try bits.read(2)]
            if restoration.kinds[plane] != .None
            {
                restoration.enabled = true
                chroma = chroma or plane != 0
            }
        }

        if not restoration.enabled
        {
            return
        }

        var shift = try bits.read(1)
        if sequence.largeSuperblocks
        {
            shift += 1
        }
        else if shift
        {
            shift += try bits.read(1)
        }

        let chromaShift = sequence.shiftX and sequence.shiftY and chroma ? try bits.read(1) : 0
        restoration.unitSizeLog2 = [6 + shift, 6 + shift - chromaShift, 6 + shift - chromaShift]
    }

    private mtd readSkipMode() fail
    {
        const Unset = 8_u32
        let header   = .header
        let sequence = .sequence
        if not header.choosesCompound or not sequence.orderHint
        {
            return
        }

        // The closest reference on each side of the frame, or the two closest before it.
        var forward  = Unset
        var backward = Unset
        for index in 1_u32 until 8
        {
            let hint     = header.orderHints[index]
            let distance = sequence.distance(hint, header.orderHint)
            if distance < 0 and (forward == Unset or sequence.distance(hint, header.orderHints[forward]) > 0)
            {
                forward = index
            }
            else if distance > 0 and (backward == Unset or sequence.distance(hint, header.orderHints[backward]) < 0)
            {
                backward = index
            }
        }

        if forward == Unset
        {
            return
        }

        var second = backward
        if second == Unset
        {
            for index in 1_u32 until 8 where sequence.distance(header.orderHints[index], header.orderHints[forward]) < 0
            {
                if second == Unset or sequence.distance(header.orderHints[index], header.orderHints[second]) > 0
                {
                    second = index
                }
            }
        }

        if second != Unset
        {
            header.skipModeReferences = [cast(s8, min(forward, second)), cast(s8, max(forward, second))]
            header.skipMode = try .bits.flag()
        }
    }

    private mtd readGlobalMotion() fail
    {
        let bits     = .bits
        let header   = .header
        let previous = header.globalMotion
        for ref motion in header.globalMotion
        {
            deref motion = GlobalMotion{}
        }

        if header.isIntra()
        {
            return
        }

        for reference in 1_u32 until 8
        {
            if not try bits.flag()
            {
                continue
            }

            let motion = ref header.globalMotion[reference]
            let before = previous[reference].parameters
            motion.kind = try bits.flag() ? .RotationZoom : (try bits.flag() ? .Translation : .Affine)
            if motion.kind != .Translation
            {
                motion.parameters[2] = try .readGlobalParameter(motion.kind, before[2], 2)
                motion.parameters[3] = try .readGlobalParameter(motion.kind, before[3], 3)
                motion.parameters[4] = motion.kind == .Affine ? try .readGlobalParameter(motion.kind, before[4], 4) : -motion.parameters[3]
                motion.parameters[5] = motion.kind == .Affine ? try .readGlobalParameter(motion.kind, before[5], 5) : motion.parameters[2]
            }

            motion.parameters[0] = try .readGlobalParameter(motion.kind, before[0], 0)
            motion.parameters[1] = try .readGlobalParameter(motion.kind, before[1], 1)
        }
    }

    private mtd readGlobalParameter(kind: GlobalMotionKind, previous: s32, index: u32)->s32 fail
    {
        var magnitudeBits = 12_u32
        var precision     = 15_u32
        if index < 2
        {
            let coarse = cast(u32, not .header.highPrecisionMotion)
            magnitudeBits = kind == .Translation ? 9 - coarse : 12
            precision     = kind == .Translation ? 3 - coarse : 6
        }

        let shift  = 16 - precision
        let one    = index == 2 or index == 5 ? 1_s32 << precision : 0
        let limit  = 1_s32 << magnitudeBits
        let before = clamp((previous >> shift) - one, -limit, limit)
        let value  = try .readRecentered(cast(u32, 2 * limit + 1), cast(u32, before + limit))
        return (cast(s32, value) - limit + one) * (1_s32 << shift)
    }

    // Reads a value below `range` that is likely to be close to `center`.
    private mtd readRecentered(range, center: u32)->u32 fail
    {
        let value = try .readExponential(range)
        if center * 2 <= range
        {
            return recenter(center, value)
        }

        return range - 1 - recenter(range - 1 - center, value)
    }

    private mtd readExponential(range: u32)->u32 fail
    {
        var base: u32
        var width = 3_u32
        while range > base + (3_u32 << width)
        {
            if not try .bits.flag()
            {
                return base + try .bits.read(width)
            }

            // The first two steps have the same width.
            let step = 1_u32 << width
            width += cast(u32, base != 0)
            base  += step
        }

        return base + try .bits.bounded(range - base)
    }

    private mtd readFilmGrain() fail
    {
        let bits     = .bits
        let sequence = .sequence
        let header   = .header
        let grain    = ref header.grain
        if not sequence.filmGrain or not (header.show or header.showable) or not try bits.flag()
        {
            return
        }

        let seed = cast(u16, try bits.read(16))
        if header.kind == .Inter and not try bits.flag()
        {
            try .takeFilmGrain(try bits.read(3))
            grain.seed = seed
            return
        }

        header.addsGrain     = true
        grain.seed           = seed
        grain.identityMatrix = not sequence.matrix
        grain.lumaPointCount = try .readGrainPoints(grain.lumaPoints, 14)
        grain.chromaFromLuma = not sequence.monochrome and try bits.flag()
        let noChroma = sequence.monochrome or
                       grain.chromaFromLuma or
                       (sequence.shiftX and sequence.shiftY and not grain.lumaPointCount)
        if not noChroma
        {
            for ref plane in grain.chroma
            {
                plane.pointCount = try .readGrainPoints(plane.points, 10)
            }

            if sequence.shiftX and
               sequence.shiftY and
               (grain.chroma[0].pointCount != 0) != (grain.chroma[1].pointCount != 0)
            {
                fail InvalidFormatError{"AV1 film grain covers one of the two chroma planes"}
            }
        }

        grain.scalingShift = try bits.read(2) + 8
        grain.lag = try bits.read(2)
        let positions = 2 * grain.lag * (grain.lag + 1)
        if grain.lumaPointCount
        {
            for index in positions
            {
                grain.lumaCoefficients[index] = cast(s8, cast(s32, try bits.read(8)) - 128)
            }
        }

        for ref plane in grain.chroma where grain.chromaFromLuma or plane.pointCount
        {
            for index in positions + cast(u32, grain.lumaPointCount != 0)
            {
                plane.coefficients[index] = cast(s8, cast(s32, try bits.read(8)) - 128)
            }
        }

        grain.coefficientShift = try bits.read(2) + 6
        grain.grainShift       = try bits.read(2)
        for ref plane in grain.chroma where plane.pointCount
        {
            plane.multiplier     = cast(s32, try bits.read(8)) - 128
            plane.lumaMultiplier = cast(s32, try bits.read(8)) - 128
            plane.offset         = cast(s32, try bits.read(9)) - 256
        }

        grain.overlap         = try bits.flag()
        grain.restrictedRange = try bits.flag()
    }

    // Takes over the grain of a reference.
    private mtd takeFilmGrain(slot: u32) fail
    {
        for reference in .header.references where reference == slot
        {
            let source = unwrap .slots[slot].header
            .header.addsGrain = source.addsGrain
            .header.grain     = source.grain
            return
        }

        fail InvalidFormatError{"AV1 film grain continues from a frame that is not a reference"}
    }

    private mtd readGrainPoints(points: [..] GrainPoint, limit: u32)->u32 fail
    {
        let count = try .bits.read(4)
        if count > limit
        {
            fail InvalidFormatError{"AV1 film grain curve has too many points"}
        }

        for index in count
        {
            points[index].value   = cast(u8, try .bits.read(8))
            points[index].scaling = cast(u8, try .bits.read(8))
            if index and points[index].value <= points[index - 1].value
            {
                fail InvalidFormatError{"AV1 film grain curve does not increase"}
            }
        }

        return count
    }
}

#[Swag.Inline]
func recenter(center, value: u32)->u32
{
    if value > 2 * center
    {
        return value
    }

    return value & 1 ? center - ((value + 1) >> 1) : center + (value >> 1)
}

// Returns the smallest shift that brings `value` to `target`.
private func ceilingLog2(value, target: u32)->u32
{
    var shift: u32
    while (value << shift) < target
    {
        shift += 1
    }

    return shift
}

private func splitEvenly(starts: [..] u32, total, countLog2, shift: u32)->u32
{
    let size = (total + (1_u32 << countLog2) - 1) >> countLog2
    var count:    u32
    var position: u32
    while position < total
    {
        starts[count] = position << shift
        position      += size
        count         += 1
    }

    return count
}

// Parses a frame header. It may invalidate `slots`, which the caller publishes once the frame decodes.
func readFrameHeader(bits: *BitReader, sequence: *const SequenceHeader, slots: [..] ReferenceSlot, layers: LayerIds)->FrameHeader fail
{
    var header: FrameHeader
    var reader = FrameHeaderReader{bits: bits, sequence: sequence, slots: slots, header: ref header}
    try reader.readFrame(layers)
    return header
}
