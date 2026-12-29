//! Format: VP9 frame reconstruction state.
//! Role: Gathers what the tiles and the loop filter of one frame read and write.
//
#global namespace Vp9
#global internal
#global #[Swag.StrictSafety]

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

func frameReference(frame: *const Surface, width, height: u32)->FrameReference
{
    let sourceWidth  = cast(u32, frame.width)
    let sourceHeight = cast(u32, frame.height)
    let chromaWidth  = frame.chromaWidth()
    let chromaHeight = frame.chromaHeight()
    let bitDepth     = frame.format.bitDepth
    return {
        planes: [
            {frame.luma.toSlice(),    frame.strideLuma,   frame.width, frame.height, bitDepth},
            {frame.chromaB.toSlice(), frame.strideChroma, chromaWidth, chromaHeight, bitDepth},
            {frame.chromaR.toSlice(), frame.strideChroma, chromaWidth, chromaHeight, bitDepth}],
        scaleX: cast(s32, (sourceWidth << ScaleShift) / width),
        scaleY: cast(s32, (sourceHeight << ScaleShift) / height),
        valid: 2 * width >= sourceWidth and
               2 * height >= sourceHeight and
               width <= 16 * sourceWidth and
               height <= 16 * sourceHeight,
        scaled: sourceWidth != width or sourceHeight != height}
}

// One plane of the frame being decoded.
struct FramePlane
{
    #[Swag.View]
    samples: [..] u8     // Native samples. The stride counts samples.
    stride:  u32
    shiftX:  u32     // How the plane divides the luma sides.
    shiftY:  u32
    unitsX:  u32     // The 4x4 units of the plane in one 8x8 cell.
    unitsY:  u32
}

struct FrameState
{
    #[Swag.View]
    layout:             *const FrameLayout
    compressed:         CompressedHeader
    context:            ProbabilityContext
    #[Swag.View]
    frame:              *Surface
    planes:             [3] FramePlane
    bitDepth:           u32
    #[Swag.View]
    grid:               *BlockGrid
    #[Swag.View]
    previousGrid:       maybe *BlockGrid     // Supplies the motion of the preceding frame when it applies.
    segments:           [..] u8    // The segment map this frame writes.
    previousSegments:   maybe [..] const u8
    references:         [4] FrameReference     // By reference number. The intra entry stays empty.
    signBias:           [4] bool
    fixedReference:     s8     // One reference of a compound block is common to the frame, the other varies.
    variableReferences: [2] s8
    quantizers:         [8, 2] BlockQuantizer     // By segment and plane kind.
    chromaTransforms:   [13] u8          // The largest one of each block size, or `NoChromaTransform`.
    filterLevels:       [8, 4, 2] u8     // By segment, first reference and whether the block moves.
    columns:            u32              // In 8x8 cells.
    rows:               u32
    intraOnly:          bool
    counting:           bool     // The probabilities adapt to the frame afterwards.
    counts:             SymbolCounts

    // Contexts of the blocks above, which carry through the tile rows of a tile column.
    abovePartitions: Array!{u8}     // The base two logarithm of the width of the block above.
    aboveResiduals:  [3] Array!{u8}
}

func framePlanes(frame: *Surface)->[3] FramePlane
{
    let format = ref frame.format
    let shiftX = format.shiftX
    let shiftY = format.shiftY
    let unitsX = 2_u32 >> shiftX
    let unitsY = 2_u32 >> shiftY
    return [{frame.luma.toSlice(), frame.strideLuma, 0, 0, 2, 2},
            {frame.chromaB.toSlice(), frame.strideChroma, shiftX, shiftY, unitsX, unitsY},
            {frame.chromaR.toSlice(), frame.strideChroma, shiftX, shiftY, unitsX, unitsY}]
}

private func resizeResiduals(residuals: *[3] Array!{u8}, cells: u64, unitsX: [3] u32)
    where ends residuals
{
    for index in 3_u64
    {
        (deref residuals)[index].resize(cells * unitsX[index])
    }
}

impl FrameState
{
    mtd prepare()
        where ends .abovePartitions
        where ends .aboveResiduals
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

            .quantizers[segment, 0] = blockQuantizer(ref quantization, false, .bitDepth)
            .quantizers[segment, 1] = blockQuantizer(ref quantization, true, .bitDepth)
        }

        .filterLevels     = blockFilterLevels(ref layout.loopFilter, segmentation)
        .chromaTransforms = largestChromaTransforms(.planes[1].shiftX, .planes[1].shiftY)
    }

    private mtd prepareContexts()
    {
        // Superblocks at the right edge record their whole width.
        let cells = cast(u64, .columns + 7) / 8 * 8
        .abovePartitions.resize(cells)
        Slice.fill(.abovePartitions.toSlice(), 6)
        resizeResiduals(ref .aboveResiduals, cells, [.planes[0].unitsX, .planes[1].unitsX, .planes[2].unitsX])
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
}
