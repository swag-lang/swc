#global #[Swag.StrictSafety]
//! Format: AV1 frame headers.
//! Role: Holds the choices of one frame and what later frames take over from it.
//
#global namespace Av1
#global internal

using Core.Math

enum FrameKind: u32
{
    Key
    Inter
    IntraOnly
    Switch
}

// How a block refers to frames: none, the current one, or one of the seven references of its frame.
const NoReference         = -1_s8
const IntraReference      = 0_s8
const LastReference       = 1_s8
const Last2Reference      = 2_s8
const Last3Reference      = 3_s8
const GoldenReference     = 4_s8
const BackwardReference   = 5_s8
const Alternate2Reference = 6_s8
const AlternateReference  = 7_s8

const NoPrimaryReference      = 7_u32
const SwitchableInterpolation = 4_u32

enum GlobalMotionKind: u8
{
    Identity
    Translation
    RotationZoom
    Affine
}

struct GlobalMotion
{
    kind:       GlobalMotionKind
    parameters: [6] s32 = [0, 0, 65536, 0, 0, 65536]
}

struct TileLayout
{
    columnCount: u32
    rowCount:    u32
    columnBits:  u32
    rowBits:     u32
    columns:     [65] u32     // The first 4x4 column of each tile column, then the end of the frame.
    rows:        [65] u32
    symbolTile:  u32     // The tile whose symbol tables the frame leaves behind.
    sizeBytes:   u32
}

struct Quantization
{
    baseIndex:    u32
    lumaDc:       s32     // Offsets of the base index.
    chromaDc:     [2] s32
    chromaAc:     [2] s32
    usesMatrices: bool
    matrixLevels: [3] u32     // By plane. Fifteen stands for no matrix.
}

// The features of a segment, by index into its values.
enum SegmentFeature: u32
{
    Quantizer
    VerticalLumaFilter
    HorizontalLumaFilter
    ChromaBFilter
    ChromaRFilter
    Reference
    Skip
    GlobalMotion
}

struct Segment
{
    enabled: [8] bool
    values:  [8] s32
}

struct Segmentation
{
    enabled:        bool
    updateMap:      bool
    temporalUpdate: bool
    precedesSkip:   bool     // The segment of a block comes before its skip flag.
    lastActive:     u32
    segments:       [8] Segment
}

struct DeblockSettings
{
    levels:          [4] u32     // Vertical and horizontal luma edges, then the two chroma planes.
    sharpness:       u32
    usesDeltas:      bool
    referenceDeltas: [8] s32 = [1, 0, 0, 0, -1, 0, -1, -1]
    modeDeltas:      [2] s32
}

struct DirectionalFilterSettings
{
    enabled:         bool
    damping:         u32 = 3
    indexBits:       u32
    lumaPrimary:     [8] u32
    lumaSecondary:   [8] u32
    chromaPrimary:   [8] u32
    chromaSecondary: [8] u32
}

enum RestorationKind: u8
{
    None
    Wiener
    SelfGuided
    Switchable
}

struct RestorationSettings
{
    enabled:      bool
    kinds:        [3] RestorationKind     // By plane.
    unitSizeLog2: [3] u32     // In samples of the plane.
}

struct FrameHeader
{
    kind:                 FrameKind
    showExisting:         bool
    existingSlot:         u32
    show:                 bool
    showable:             bool
    errorResilient:       bool
    freezesSymbols:       bool     // Symbol tables stay the same through the tiles.
    keepsTileSymbols:     bool     // Later frames take over the tables of one tile.
    screenContentTools:   bool
    integerMotion:        bool
    frameId:              u32
    orderHint:            u32
    orderHints:           [8] u32     // Of each reference.
    primaryReference:     u32
    refreshFlags:         u32
    upscaledWidth:        u32
    width:                u32     // The width the blocks code, which super-resolution widens afterwards.
    height:               u32
    renderWidth:          u32
    renderHeight:         u32
    columns:              u32     // In 4x4 cells.
    rows:                 u32
    superresDenominator:  u32 = 8
    intraCopy:            bool
    references:           [7] u32      // The slot of each reference.
    referencesFollow:     [8] bool     // The reference is presented after this frame.
    highPrecisionMotion:  bool
    interpolation:        u32
    switchesMotionKind:   bool
    motionFields:         bool
    tiles:                TileLayout
    quantization:         Quantization
    segmentation:         Segmentation
    quantizerDeltas:      bool
    quantizerDeltaShift:  u32
    filterDeltas:         bool
    filterDeltaShift:     u32
    filterDeltasPerEdge:  bool
    lossless:             [8] bool     // By segment.
    allSegmentsLossless:  bool
    deblock:              DeblockSettings
    directional:          DirectionalFilterSettings
    restoration:          RestorationSettings
    choosesTransformSize: bool
    choosesCompound:      bool
    skipMode:             bool
    skipModeReferences:   [2] s8
    warpedMotion:         bool
    reducedTransforms:    bool
    globalMotion:         [8] GlobalMotion
    addsGrain:            bool
    grain:                FilmGrain
}

// One of the eight frames that later ones can refer to.
struct ReferenceSlot
{
    valid:     bool
    orderHint: u32
    frameId:   u32
    #[Swag.View]
    header:    maybe *const FrameHeader
    picture:   u8
}

// The layers of the unit that holds a header.
struct LayerIds
{
    temporal: u32
    spatial:  u32
}

impl FrameHeader
{
    #[Swag.Inline]
    mtd const isIntra()->bool => .kind == .Key or .kind == .IntraOnly

    #[Swag.Inline]
    mtd const segmentFeature(segment: u32, feature: SegmentFeature)->bool
    {
        return .segmentation.enabled and .segmentation.segments[segment].enabled[cast(u32, feature)]
    }

    #[Swag.Inline]
    mtd const segmentValue(segment: u32, feature: SegmentFeature)->s32
    {
        return .segmentation.segments[segment].values[cast(u32, feature)]
    }

    // Returns the quantizer index of a segment whose blocks start from `base`.
    #[Swag.Inline]
    mtd const quantizerIndex(segment, base: u32)->u32
    {
        if not .segmentFeature(segment, .Quantizer)
        {
            return base
        }

        return cast(u32, clamp(cast(s32, base) + .segmentValue(segment, .Quantizer), 0, 255))
    }
}
