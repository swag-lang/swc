//! Format: AV1 sequence headers.
//! Role: Parses the choices that hold for a whole coded sequence.
//
#global #[Swag.StrictSafety]
#global namespace Av1
#global internal

using Core, Core.Errors

struct OperatingPoint
{
    layers: u32     // The temporal layers in bits 0 to 7 and the spatial layers in bits 8 to 11, or zero for all.
    hasDecoderModel: bool
}

struct SequenceHeader
{
    profile:               u32
    level:                 u32     // Of the first operating point, as its tier.
    tier:                  u32
    stillPicture:          bool
    reducedStill:          bool
    hasDecoderModel:       bool
    equalPictureInterval:  bool
    clockUnits:            u32     // Units of the clock in one tick, or zero without a clock.
    clockRate:             u32     // Units of the clock in one second.
    pictureTicks:          u64     // Ticks each picture lasts when all of them last as long.
    removalTimeBits:       u32
    presentationTimeBits:  u32
    operatingPointCount:   u32
    operatingPoints:       [32] OperatingPoint
    widthBits:             u32
    heightBits:            u32
    width:                 u32     // The largest frame.
    height:                u32
    hasFrameIds:           bool
    deltaFrameIdBits:      u32
    frameIdBits:           u32
    largeSuperblocks:      bool     // Superblocks of 128x128 samples rather than 64x64.
    filterIntra:           bool
    intraEdgeFilter:       bool
    interIntra:            bool
    maskedCompound:        bool
    warpedMotion:          bool
    dualFilter:            bool
    orderHint:             bool
    distanceCompound:      bool
    referenceMotionFields: bool
    screenContentTools:    u32     // Zero or one, or two when each frame chooses.
    integerMotion:         u32
    orderHintBits:         u32
    superres:              bool
    directionalFilter:     bool     // The constrained directional enhancement filter.
    restoration:           bool
    bitDepth:              u32
    monochrome:            bool
    hasColorDescription:   bool
    primaries:             u32 = 2
    transfer:              u32 = 2
    matrix:                u32 = 2
    fullRange:             bool
    shiftX:                u32     // How the chroma planes divide the luma sides.
    shiftY:                u32
    chromaPosition:        u32
    separateChromaDeltas:  bool
    filmGrain:             bool
}

const ChosenPerFrame = 2_u32

impl SequenceHeader
{
    // Returns the colors the sequence declares.
    mtd const color()->FrameColor
    {
        return {range: .fullRange ? .Full : .Limited,
                primaries: colorCode(.primaries),
                transfer: colorCode(.transfer),
                matrix: matrixCode(.matrix),
                chromaLocation: .chromaPosition == 1 ? .Left : .chromaPosition == 2 ? .TopLeft : .Unspecified}
    }

    // Returns how far `first` lies after `second` in presentation order, negative when it lies before.
    #[Swag.Inline]
    mtd const distance(first, second: u32)->s32
    {
        if not .orderHint
        {
            return 0
        }

        let difference = cast(s32, first) - cast(s32, second)
        let sign       = 1_s32 << (.orderHintBits - 1)
        return (difference & (sign - 1)) - (difference & sign)
    }

    private mtd readTiming(bits: *BitReader)->u32 fail
    {
        .clockUnits = try bits.read(32)
        .clockRate  = try bits.read(32)
        .equalPictureInterval = try bits.flag()
        if .equalPictureInterval
        {
            .pictureTicks = cast(u64, try bits.exponential()) + 1
        }

        .hasDecoderModel = try bits.flag()
        if not .hasDecoderModel
        {
            return 0
        }

        let delayBits = try bits.read(5) + 1
        discard try bits.read(32)
        .removalTimeBits      = try bits.read(5) + 1
        .presentationTimeBits = try bits.read(5) + 1
        return delayBits
    }

    private mtd readOperatingPoints(bits: *BitReader) fail
    {
        var delayBits: u32
        if try bits.flag()
        {
            delayBits = try .readTiming(bits)
        }

        let hasDisplayDelay = try bits.flag()
        .operatingPointCount = try bits.read(5) + 1
        for index in .operatingPointCount
        {
            let point = ref .operatingPoints[index]
            point.layers = try bits.read(12)
            let level = try bits.read(5)
            let tier  = level > 7 ? try bits.read(1) : 0
            if not index
            {
                .level = level
                .tier  = tier
            }

            if .hasDecoderModel
            {
                point.hasDecoderModel = try bits.flag()
                if point.hasDecoderModel
                {
                    discard try bits.read(delayBits)
                    discard try bits.read(delayBits)
                    discard try bits.read(1)
                }
            }

            if hasDisplayDelay and try bits.flag()
            {
                discard try bits.read(4)
            }
        }
    }

    private mtd readTools(bits: *BitReader) fail
    {
        .screenContentTools = ChosenPerFrame
        .integerMotion      = ChosenPerFrame
        if .reducedStill
        {
            return
        }

        .interIntra     = try bits.flag()
        .maskedCompound = try bits.flag()
        .warpedMotion   = try bits.flag()
        .dualFilter     = try bits.flag()
        .orderHint      = try bits.flag()
        if .orderHint
        {
            .distanceCompound      = try bits.flag()
            .referenceMotionFields = try bits.flag()
        }

        if not try bits.flag()
        {
            .screenContentTools = try bits.read(1)
        }

        if .screenContentTools and not try bits.flag()
        {
            .integerMotion = try bits.read(1)
        }

        if .orderHint
        {
            .orderHintBits = try bits.read(3) + 1
        }
    }

    private mtd readColor(bits: *BitReader) fail
    {
        let high = try bits.flag()
        .bitDepth = high ? 10 : 8
        if .profile == 2 and high and try bits.flag()
        {
            .bitDepth = 12
        }

        .monochrome = .profile != 1 and try bits.flag()
        .hasColorDescription = try bits.flag()
        if .hasColorDescription
        {
            .primaries = try bits.read(8)
            .transfer  = try bits.read(8)
            .matrix    = try bits.read(8)
        }

        if .monochrome
        {
            .fullRange = try bits.flag()
            .shiftX    = 1
            .shiftY    = 1
            return
        }

        if .primaries == 1 and .transfer == 13 and not .matrix
        {
            // Red, green and blue planes.
            .fullRange = true
            if .profile != 1 and not (.profile == 2 and .bitDepth == 12)
            {
                fail InvalidFormatError{"AV1 profile does not allow RGB samples"}
            }
        }
        else
        {
            .fullRange = try bits.flag()
            switch .profile
            {
            case 0:
                .shiftX = 1
                .shiftY = 1

            case 1:
                break

            default:
                .shiftX = .bitDepth == 12 ? try bits.read(1) : 1
                .shiftY = .bitDepth == 12 and .shiftX ? try bits.read(1) : 0
            }

            if not .matrix and (.shiftX or .shiftY)
            {
                fail InvalidFormatError{"AV1 identity matrix needs 4:4:4 samples"}
            }

            if .shiftX and .shiftY
            {
                .chromaPosition = try bits.read(2)
            }
        }

        .separateChromaDeltas = try bits.flag()
    }
}

func readSequenceHeader(bits: *BitReader)->SequenceHeader fail
{
    var header: SequenceHeader
    header.profile = try bits.read(3)
    if header.profile > 2
    {
        fail UnsupportedFormatError{"AV1 decoding supports profiles 0 through 2"}
    }

    header.stillPicture = try bits.flag()
    header.reducedStill = try bits.flag()
    if header.reducedStill
    {
        if not header.stillPicture
        {
            fail InvalidFormatError{"AV1 reduced header does not hold a still picture"}
        }

        header.operatingPointCount = 1
        header.level = try bits.read(5)
    }
    else
    {
        try header.readOperatingPoints(bits)
    }

    header.widthBits  = try bits.read(4) + 1
    header.heightBits = try bits.read(4) + 1
    header.width      = try bits.read(header.widthBits) + 1
    header.height     = try bits.read(header.heightBits) + 1
    if not header.reducedStill and try bits.flag()
    {
        header.hasFrameIds      = true
        header.deltaFrameIdBits = try bits.read(4) + 2
        header.frameIdBits      = try bits.read(3) + header.deltaFrameIdBits + 1
        if header.frameIdBits > 16
        {
            fail InvalidFormatError{"AV1 frame identifiers take more than 16 bits"}
        }
    }

    header.largeSuperblocks = try bits.flag()
    header.filterIntra      = try bits.flag()
    header.intraEdgeFilter  = try bits.flag()
    try header.readTools(bits)
    header.superres          = try bits.flag()
    header.directionalFilter = try bits.flag()
    header.restoration       = try bits.flag()
    try header.readColor(bits)
    header.filmGrain = try bits.flag()
    return header
}
