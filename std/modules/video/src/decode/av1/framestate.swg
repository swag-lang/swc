//! Format: AV1 frame state.
//! Role: Holds the pictures that references keep and what the tiles of a frame share.
//
#global namespace Av1
#global internal

using Core, Core.Errors, Core.Math

// The motion a frame leaves for later ones, by squares of eight luma samples.
struct SavedMotion
{
    vector:    MotionVector
    reference: s8     // No motion when it is not a reference.
}

// A motion of an earlier frame that crosses a square of the current one.
struct ProjectedMotion
{
    vector:   MotionVector
    distance: u8     // How many frames the vector spans, or zero for no motion.
}

// A decoded picture with the state that later frames take over.
struct Picture
{
    header:     FrameHeader
    symbols:    SymbolTables
    planes:     [3] Array!{u8}     // Native samples, extended to whole superblocks.
    strides:    [3] u32            // In samples.
    planeCount: u32
    bitDepth:   u32
    shiftX:     u32
    shiftY:     u32
    segments:   Array!{u8}     // By 4x4 cell.
    motion:     Array!{SavedMotion}
    spatial:    u32     // The layer it belongs to.
    users:      u32
}

impl Picture
{
    // Prepares the planes of a picture whose coded or upscaled width is `width`.
    mtd resize(width, height: u32, sequence: *const SequenceHeader)
    {
        const Side = 128_u32
        .planeCount = sequence.monochrome ? 1 : 3
        .bitDepth   = sequence.bitDepth
        .shiftX     = sequence.shiftX
        .shiftY     = sequence.shiftY
        let alignedWidth  = (width + Side - 1) & ~(Side - 1)
        let alignedHeight = (height + Side - 1) & ~(Side - 1)
        for plane in .planeCount
        {
            .strides[plane] = plane ? alignedWidth >> .shiftX : alignedWidth
            let rows = plane ? alignedHeight >> .shiftY : alignedHeight
            .planes[plane].resize(cast(u64, .strides[plane]) * rows * (.bitDepth > 8 ? 2 : 1))
        }
    }

    #[Swag.Inline]
    mtd const planeAt!{T}(plane: u32)->[*] T => cast([*] T, .planes[plane].storage())

    // Describes a plane as a reference, whose samples repeat outside of the picture.
    mtd const reference(plane: u32)->ReferencePlane
    {
        let shiftX = plane ? .shiftX : 0
        let shiftY = plane ? .shiftY : 0
        return {
            samples: .planes[plane].storage(),
            stride: .strides[plane],
            lastColumn: cast(s32, (.header.upscaledWidth + shiftX) >> shiftX) - 1,
            lastRow: cast(s32, (.header.height + shiftY) >> shiftY) - 1}
    }
}

// The filter of one restoration unit.
struct RestorationUnit
{
    kind:    RestorationKind
    filter:  WienerFilter
    set:     u8
    weights: [2] s8
}

struct RestorationGrid
{
    units:   Array!{RestorationUnit}
    columns: u32
    rows:    u32
}

struct FrameState
{
    sequence:           SequenceHeader
    header:             FrameHeader
    picture:            maybe *Picture
    references:         [8] maybe *const Picture     // By reference, from the last one on.
    referencePlanes:    [8, 3] ReferencePlane        // Those of the frame itself come first.
    scales:             [8] ReferenceScale
    warps:              [8] WarpModel     // The global motion of each reference.
    primarySegments:    maybe [*] const u8
    grid:               BlockGrid
    transforms:         Array!{TransformSize}       // Of luma, by 4x4 cell.
    motionField:        Array!{ProjectedMotion}     // By squares of eight samples.
    directionalIndices: Array!{s8}     // By squares of 64 samples, or -1 for none.
    restoration:        [3] RestorationGrid
    matrices:           Array!{u8}     // What [[prepareMatrices]] expands.
    matrixOffsets:      [3, 19] u32
    tileSymbols:        SymbolTables     // What the tiles start from.
}

impl FrameState
{
    #[Swag.Inline]
    mtd const planeCount()->u32 => .sequence.monochrome ? 1 : 3

    #[Swag.Inline]
    mtd const isScaled(reference: s8)->bool
    {
        let scale = .scales[reference]
        return scale.x != 16384 or scale.y != 16384
    }

    // Prepares the grids of a frame before its tiles.
    mtd prepare()
    {
        let header = ref .header
        let count  = cast(u64, header.columns) * header.rows
        .grid.resize(header.columns, header.rows)
        .transforms.resize(count)
        .directionalIndices.resize(cast(u64, (header.columns + 15) >> 4) * ((header.rows + 15) >> 4))
        .directionalIndices.fill(-1)
        for plane in .planeCount()
        {
            let grid = ref .restoration[plane]
            grid.units.clear()
            if header.restoration.kinds[plane] == .None
            {
                continue
            }

            let shiftX = plane ? .sequence.shiftX : 0
            let shiftY = plane ? .sequence.shiftY : 0
            let size   = 1_u32 << header.restoration.unitSizeLog2[plane]
            grid.columns = max((((header.upscaledWidth + shiftX) >> shiftX) + size / 2) / size, 1_u32)
            grid.rows    = max((((header.height + shiftY) >> shiftY) + size / 2) / size, 1_u32)
            grid.units.resize(cast(u64, grid.columns) * grid.rows)
        }

        .prepareReferences()
        for reference in 1_u32 until 8
        {
            let motion = ref header.globalMotion[reference]
            let model  = ref .warps[reference]
            model.values = motion.parameters
            deriveShears(model)
        }

        prepareMatrices(ref .matrices, ref .matrixOffsets, header.quantization, .planeCount())
    }

    private mtd prepareReferences()
    {
        let header  = ref .header
        let picture = unwrap .picture
        for index in 8_u32
        {
            .scales[index] = {16384, 16384}
            let source = .references[index]
            if not index or not source
            {
                continue
            }

            .scales[index] = referenceScale(source.header.upscaledWidth, source.header.height, header.width, header.height)
            for plane in source.planeCount
            {
                .referencePlanes[index, plane] = source.reference(plane)
            }
        }

        // A copy inside of the frame reaches the whole cells past its edges.
        for plane in picture.planeCount
        {
            let shiftX = plane ? picture.shiftX : 0
            let shiftY = plane ? picture.shiftY : 0
            .referencePlanes[0, plane] = {
                picture.planes[plane].storage(),
                picture.strides[plane],
                cast(s32, (header.columns * 4) >> shiftX) - 1,
                cast(s32, (header.rows * 4) >> shiftY) - 1}
        }
    }
}
