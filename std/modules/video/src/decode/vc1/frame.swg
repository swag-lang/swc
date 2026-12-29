//! Format: VC-1 (SMPTE ST 421) decoder component.
//! Supported: The pictures that others refer to, their motion vectors, and the changes of their samples.
//! Not supported: This file does not interpolate samples.
//! Role: This file owns decoded pictures, how a prediction reads them past their edges, and how they are shown.
//
#global namespace Vc1
#global internal
#global #[Swag.StrictSafety]

using Core, Core.Errors, Pixel

// Bytes past a plane that a vector load of its last samples can read.
private const PlanePadding = 32_u64

// The motion of one block of 8 by 8 luma samples.
struct Vector
{
    x:          s16
    y:          s16
    isIntra:    bool
    isOpposite: bool     // The reference field has the other parity than the picture.
    isField:    bool     // The vector of one field of a macroblock of an interlaced frame.
}

impl Vector
{
    mtd const opEquals(other: Vector)->bool => .x == other.x and .y == other.y and .isOpposite == other.isOpposite
}

// What prediction reads instead of the samples of one field.
struct LevelMap
{
    luma:   [256] u8
    chroma: [256] u8
    isUsed: bool
}

impl LevelMap
{
    mtd clear() { .isUsed = false }

    // Adds a change that applies after the ones already there.
    mtd compose(luma, chroma: [256] u8)
    {
        for index in 256_u64
        {
            .luma[index]   = luma[.isUsed ? .luma[index] : cast(u8, index)]
            .chroma[index] = chroma[.isUsed ? .chroma[index] : cast(u8, index)]
        }

        .isUsed = true
    }
}

// One plane of a picture as prediction reads it. Lines are those of the frame.
struct Reference
{
    #[Swag.View]
    samples:      maybe [..] const u8
    stride:       u64
    width:        s32
    height:       s32
    isInterlaced: bool     // The lines past an edge repeat the closest one of the same field.
    isMapped:     bool
    #[Swag.View]
    maps:         [2] maybe *const ([256] u8)     // For the even and the odd lines.
}

// Samples that one prediction reads: a block of 16 by 16 and the three more of its filter.
const ScratchStride = 32_u64
const ScratchRows   = 20_u64

impl Reference
{
    // Returns the block whose first sample is at `x`, `y`, and where its lines are `stride` apart.
    // `step` is the distance between two lines in lines of the frame. A block that leaves the
    // picture, or whose samples change, is built in `scratch`.
    mtd const locate(x, y, width, height, step: s32, scratch: [..] u8, stride: *u64)->[..] const u8
        where result from me or scratch
    {
        let isInside = x >= 0 and y >= 0 and x + width <= .width and y + (height - 1) * step < .height
        if isInside and not .isMapped
        {
            deref stride = .stride * cast(u64, step)
            let samples = unwrap .samples
            return samples[cast(u64, y) * .stride + cast(u64, x) to]
        }

        for row in height
        {
            let samples = unwrap .samples
            let line    = samples[cast(u64, .rowAt(y + row * step)) * .stride to]
            let target = scratch[cast(u64, row) * ScratchStride to]
            if x >= 0 and x + width <= .width
            {
                Slice.copy(target[until cast(u64, width)], line[cast(u64, x) until cast(u64, x + width)])
            }
            else
            {
                for column in width
                {
                    target[column] = line[Math.clamp(x + column, 0, .width - 1)]
                }
            }

            if .isMapped
            {
                let map = unwrap .maps[(y + row * step) & 1]
                for column in width
                {
                    target[column] = (deref map)[target[column]]
                }
            }
        }

        deref stride = ScratchStride
        return scratch
    }

    // Returns the line that `y` reads, section 8.3.2.
    private mtd const rowAt(y: s32)->s32
    {
        if .isInterlaced and .height > 1
        {
            let last = .height - 1
            return y < 0 ? y & 1 : (y > last ? last - ((last - y) & 1) : y)
        }

        return Math.clamp(y, 0, .height - 1)
    }
}

// One decoded picture.
#[Swag.NoCopy]
struct Frame
{
    planes:      [3] Array!{u8}
    vectors:     Array!{Vector}     // Four a macroblock, in rows. Those of a bottom field follow those of a top one.
    levels:      [2] LevelMap       // For the top and the bottom field.
    columns:     u64     // Macroblocks.
    rows:        u64
    width:       s32     // Size to show.
    height:      s32
    edgeWidth:   s32     // Size whose edge predictions repeat.
    edgeHeight:  s32
    coding:      PictureCoding
    kinds:       [2] PictureType
    isHalf:      [2] bool     // The vectors of a field count half samples.
    refDistance: s32
    isReduced:   bool     // The samples are coded over half their range.
    resolution:  u32      // Bit 0 says that the planes have half the width, and bit 1 half the height.
    lumaRange:   u32      // Multiplier of the samples to show in eighths, or zero.
    chromaRange: u32
    matrix:      YuvMatrix
    color:       FrameColor
    order:       FieldOrder
}

// Returns `count` macroblocks, or as many as half their samples take, section 8.1.1.3.
func halvedCount(count: u64, isHalved: u32)->u64 => isHalved ? (count + 1) / 2 : count

// The samples of one plane.
private func samplesOf(plane: *const Array!{u8})->[..] const u8
    where result from plane
{
    return plane.toSlice()
}

func mutableSamplesOf(plane: *Array!{u8})->[..] u8
    where result from plane
{
    return plane.toSlice()
}

// The level map of one plane.
private func mapOf(levels: *const LevelMap, plane: u64)->*const ([256] u8)
    where result from levels
{
    return plane ? ref levels.chroma : ref levels.luma
}

impl Frame
{
    mtd const stride(plane: u64)->u64 => plane ? .columns * 8 : .columns * 16

    // Rows of macroblocks that each field has at most.
    mtd const fieldRows()->u64 => (.rows + 1) / 2

    // Returns the first vector of a frame, or of one of its fields.
    mtd const vectorBase(isBottomField: bool)->u64 => isBottomField ? .fieldRows() * .columns * 4 : 0

    // Sizes the picture for a sequence and forgets what it held.
    mtd prepare(sequence: *const Sequence, resolution: u32)
        where ends me
    {
        .resolution = resolution
        .columns    = halvedCount(sequence.macroblockColumns(), resolution & 1)
        .rows       = halvedCount(sequence.macroblockRows(), resolution >> 1)
        let rows = .fieldRows() * 2
        for index in 3_u64
        {
            .planes[index].resize(.stride(index) * rows * (index ? 8_u64 : 16_u64) + PlanePadding)
        }

        .vectors.resize(rows * .columns * 4)
        Slice.clear(.vectors.toSlice())
        .levels[0].clear()
        .levels[1].clear()
        let isAdvanced = sequence.profile == .Advanced
        .width       = cast(s32, sequence.width)
        .height      = cast(s32, sequence.height)
        .edgeWidth   = isAdvanced ? .width : cast(s32, .columns) * 16
        .edgeHeight  = isAdvanced ? .height : cast(s32, .rows) * 16
        .lumaRange   = sequence.lumaRange
        .chromaRange = sequence.chromaRange
        .matrix      = sequence.yuvMatrix()
        .color       = sequence.color()
        .isHalf      = [false, false]
        .refDistance = 0
        .isReduced   = false
    }

    mtd const hasSizeOf(other: *const Frame)->bool
        => .width == other.width and .height == other.height and .resolution == other.resolution

    // Makes the picture grey, for a stream whose pictures refer to one it lacks.
    mtd fill()
    {
        for ref plane in .planes
        {
            Slice.fill(plane.toSlice(), 128)
        }
    }

    // Copies what a picture shows. The vectors stay clear, section 10.8.1.
    mtd copyFrom(other: *const Frame)
        where ends me
    {
        for index in 3_u64
        {
            .planes[index].clear()
            .planes[index].add(other.planes[index].toSlice())
        }

        .levels      = other.levels
        .coding      = other.coding
        .isReduced   = other.isReduced
        .lumaRange   = other.lumaRange
        .chromaRange = other.chromaRange
        .kinds       = [PictureType.Predicted, .Predicted]
        .order       = other.order
    }

    // Returns a plane as prediction reads it.
    mtd const reference(plane: u64)->Reference
        where result from me
    {
        let shift = plane ? 1_u32 : 0_u32
        let samples = samplesOf(ref .planes[plane])
        return Reference{
            samples: samples,
            stride: .stride(plane),
            width: (.edgeWidth + cast(s32, shift)) >> shift,
            height: (.edgeHeight + cast(s32, shift)) >> shift,
            isInterlaced: .coding != .Progressive,
            isMapped: .levels[0].isUsed or .levels[1].isUsed,
            maps: [mapOf(ref .levels[0], plane), mapOf(ref .levels[1], plane)]}
    }

    // Applies a change of levels to one field, or to the whole frame, section 8.3.8.
    mtd changeLevels(change: IntensityChange, field: u64)
    {
        var luma, chroma: [256] u8
        for index in 256_s32
        {
            luma[index]   = cast(u8, Math.clamp((change.scale * index + change.shift + 32) >> 6, 0, 255))
            chroma[index] = cast(u8, Math.clamp((change.scale * (index - 128) + 128 * 64 + 32) >> 6, 0, 255))
        }

        .compose(luma, chroma, field)
    }

    // Brings the samples to the range of a picture that refers to them, section 8.3.4.11.
    mtd changeRange(isReduced: bool)
    {
        if .isReduced == isReduced
        {
            return
        }

        var levels: [256] u8
        for index in 256_s32
        {
            levels[index] = cast(u8, isReduced ? ((index - 128) >> 1) + 128 : Math.clamp((index - 128) * 2 + 128, 0, 255))
        }

        .compose(levels, levels, 0)
        .compose(levels, levels, 1)
    }

    // Keeps both fields mapped once one of them is, for a prediction that takes lines of both.
    private mtd compose(luma, chroma: [256] u8, field: u64)
    {
        let other = ref .levels[1 - field]
        if not other.isUsed
        {
            var same: [256] u8
            for index in 256_u64
            {
                same[index] = cast(u8, index)
            }

            other.compose(same, same)
        }

        .levels[field].compose(luma, chroma)
    }

    // Hands the visible picture over as three tightly packed planes.
    mtd const writePlanar(target: *PlanarFrame)
        where ends target
    {
        target.resize(.width, .height)
        target.studioRange = true
        target.matrix      = .matrix
        target.color       = .color
        target.fieldOrder  = .order
        let chromaWidth  = cast(u64, (.width + 1) / 2)
        let chromaHeight = cast(u64, (.height + 1) / 2)
        .writePlane(0, target.luma.toSlice(), cast(u64, .width), cast(u64, .height), .lumaRange)
        .writePlane(1, target.chromaB.toSlice(), chromaWidth, chromaHeight, .chromaRange)
        .writePlane(2, target.chromaR.toSlice(), chromaWidth, chromaHeight, .chromaRange)
    }

    private mtd const writePlane(plane: u64, target: [..] u8, width, height: u64, range: u32)
    {
        if not .resolution
        {
            .copyPlane(plane, target, width, height, range)
            return
        }

        let isNarrow    = .resolution & 1 != 0
        let isShort     = .resolution & 2 != 0
        let codedWidth  = isNarrow ? (width + 1) / 2 : width
        let codedHeight = isShort ? (height + 1) / 2 : height
        var coded: Array!{u8}
        coded.resize(codedWidth * codedHeight)
        .copyPlane(plane, coded.toSlice(), codedWidth, codedHeight, range)

        // The samples stand over the even columns, and between two rows, figure 160.
        for y in height
        {
            let row   = isShort ? y / 2 : y
            let other = isShort ? (y & 1 ? Math.min(row + 1, codedHeight - 1) : row - Math.min(row, 1)) : row
            let near  = coded[row * codedWidth until (row + 1) * codedWidth]
            let far   = coded[other * codedWidth until (other + 1) * codedWidth]
            let line  = target[y * width until (y + 1) * width]
            for x in width
            {
                let left  = isNarrow ? x / 2 : x
                let right = isNarrow and x & 1 ? Math.min(left + 1, codedWidth - 1) : left
                let above = cast(u32, near[left]) + near[right]
                let below = cast(u32, far[left]) + far[right]
                line[x] = cast(u8, (above * 3 + below + 4) >> 3)
            }
        }
    }

    // Copies the coded part of a plane that covers `width` and `height`, in its full range.
    private mtd const copyPlane(plane: u64, target: [..] u8, width, height: u64, range: u32)
    {
        for row in height
        {
            let from = row * .stride(plane)
            Slice.copy(target[row * width until (row + 1) * width], .planes[plane][from until from + width])
        }

        if not range and not .isReduced
        {
            return
        }

        // Sections 8.1.1.4 and 6.2.15.
        let scale = .isReduced ? 16_s32 : cast(s32, range)
        for index in width * height
        {
            target[index] = cast(u8, Math.clamp((((cast(s32, target[index]) - 128) * scale + 4) >> 3) + 128, 0, 255))
        }
    }
}
