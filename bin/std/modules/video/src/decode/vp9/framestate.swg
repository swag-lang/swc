//! Format: VP9 frame reconstruction state.
//! Role: Gathers what the tiles and the loop filter of one frame read and write.
//
#global namespace Vp9
#global internal

using Core, Core.Errors, Core.Math

// A reference frame and how its samples map to the samples of the current frame.
struct FrameReference
{
    planes: [3] ReferencePlane
    scaleX: s32     // Reference samples for one current sample, with 14 fractional bits.
    scaleY: s32
    valid:  bool     // The format bounds how far the two sizes may differ.
    scaled: bool
}

private const ScaleShift = 14_u32

impl FrameReference
{
    #[Swag.Inline]
    mtd const mapX(value: s32)->s32 => cast(s32, (cast(s64, value) * .scaleX) >> ScaleShift)

    #[Swag.Inline]
    mtd const mapY(value: s32)->s32 => cast(s32, (cast(s64, value) * .scaleY) >> ScaleShift)
}

func frameReference(frame: *const PlanarFrame, width, height: u32)->FrameReference
{
    let sourceWidth  = cast(u32, frame.width)
    let sourceHeight = cast(u32, frame.height)
    let chromaWidth  = (frame.width + 1) / 2
    let chromaHeight = (frame.height + 1) / 2
    return {
        planes: [
            {frame.luma.storage(),    frame.strideLuma,   frame.width, frame.height},
            {frame.chromaB.storage(), frame.strideChroma, chromaWidth, chromaHeight},
            {frame.chromaR.storage(), frame.strideChroma, chromaWidth, chromaHeight}],
        scaleX: cast(s32, (sourceWidth << ScaleShift) / width),
        scaleY: cast(s32, (sourceHeight << ScaleShift) / height),
        valid: 2 * width >= sourceWidth and
               2 * height >= sourceHeight and
               width <= 16 * sourceWidth and
               height <= 16 * sourceHeight,
        scaled: sourceWidth != width or sourceHeight != height}
}

struct FrameState
{
    layout:             *const FrameLayout
    compressed:         CompressedHeader
    context:            ProbabilityContext
    frame:              *PlanarFrame
    grid:               *BlockGrid
    previousGrid:       maybe *BlockGrid     // Supplies the motion of the preceding frame when it applies.
    segments:           [*] u8     // The segment map this frame writes.
    previousSegments:   maybe [*] const u8
    references:         [4] FrameReference     // By reference number. The intra entry stays empty.
    signBias:           [4] bool
    fixedReference:     s8     // One reference of a compound block is common to the frame, the other varies.
    variableReferences: [2] s8
    quantizers:         [8, 2] BlockQuantizer     // By segment and plane kind.
    filterLevels:       [8, 4, 2] u8     // By segment, first reference and whether the block moves.
    columns:            u32     // In 8x8 cells.
    rows:               u32
    intraOnly:          bool
    counting:           bool     // The probabilities adapt to the frame afterwards.
    counts:             SymbolCounts

    // Contexts of the blocks above, which carry through the tile rows of a tile column.
    abovePartitions: Array!{u8}     // The base two logarithm of the width of the block above.
    aboveResiduals:  [3] Array!{u8}
}

impl FrameState
{
    mtd prepare()
    {
        let layout       = .layout
        let segmentation = ref layout.segmentation
        .prepareContexts()
        .prepareCompound()
        for segment in 8_u32
        {
            var quantization = layout.quantization
            let feature      = segmentation.features[segment, 0]
            if segmentation.enabled and feature.enabled
            {
                let base = segmentation.absolute ? 0_s32 : cast(s32, quantization.baseIndex)
                quantization.baseIndex = cast(u8, clamp(base + feature.value, 0, 255))
            }

            .quantizers[segment, 0] = blockQuantizer(ref quantization, false)
            .quantizers[segment, 1] = blockQuantizer(ref quantization, true)
        }

        .filterLevels = blockFilterLevels(ref layout.loopFilter, segmentation)
    }

    private mtd prepareContexts()
    {
        // Superblocks at the right edge record their whole width.
        let cells = cast(u64, .columns + 7) / 8 * 8
        .abovePartitions.resize(cells)
        Memory.set(.abovePartitions.storage(), 6, cells)
        for ref plane, index in .aboveResiduals
        {
            plane.resize(index ? cells : cells * 2)
        }
    }

    private mtd prepareCompound()
    {
        if .signBias[LastReference] == .signBias[GoldenReference]
        {
            .fixedReference     = AltReference
            .variableReferences = [LastReference, GoldenReference]
        }
        else if .signBias[LastReference] == .signBias[AltReference]
        {
            .fixedReference     = GoldenReference
            .variableReferences = [LastReference, AltReference]
        }
        else
        {
            .fixedReference     = LastReference
            .variableReferences = [GoldenReference, AltReference]
        }
    }

    // Returns the start of a plane, with zero for luma, and its stride.
    #[Swag.Inline]
    mtd const plane(index: u32)->{samples: [*] u8, stride: u32}
    {
        let frame = .frame
        switch index
        {
        case 0:  return {frame.luma.storage(), frame.strideLuma}
        case 1:  return {frame.chromaB.storage(), frame.strideChroma}
        default: return {frame.chromaR.storage(), frame.strideChroma}
        }
    }
}
