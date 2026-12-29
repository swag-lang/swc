//! Format: MPEG-1 and MPEG-2 video (ISO/IEC 11172-2 and 13818-2) decoder component.
//! Supported: 8-bit 4:2:0 and 4:2:2 frames that hold both fields interleaved.
//! Not supported: Samples outside the coded picture, which no valid vector reads.
//! Role: This file owns picture storage and planar export.
//
#global #[Swag.StrictSafety]
#global namespace Mpeg2
#global internal

using Core, Pixel

// One decoded frame. A field picture writes every second row of it.
#[Swag.NoCopy]
struct Frame
{
    planes:   [3] Array!{u8}     // Luma, blue-difference chroma, red-difference chroma.
    strides:  [3] u64
    sample:   u64 = Swag.U64.Max     // Decoding-order sample the frame came from.
    sequence: Sequence     // What the stream states about it: a later sequence can have another size.
    order:    FieldOrder
    isReady:  bool     // Every macroblock of both fields is reconstructed.
}

impl Frame
{
    // Sizes the planes for one sequence, keeping what is already the right size.
    mtd prepare(sequence: *const Sequence)
        where ends me
    {
        let width  = cast(u64, sequence.mbWidth) * 16
        let height = cast(u64, sequence.mbHeight) * 16
        for index in 3_u64
        {
            let stride = spreadStride(index ? width / 2 : width)
            let rows   = index and sequence.chromaFormat == Chroma420 ? height / 2 : height
            .strides[index] = stride
            if .planes[index].count != stride * rows
            {
                .planes[index].resize(stride * rows)
            }
        }

        .sequence = deref sequence
        .isReady  = false
    }

    // Hands the part `stated` of the picture over as three tightly packed planes, or all of it when the part is
    // empty or belongs to a picture of another size.
    mtd const writePlanar(stated: PictureArea, target: *PlanarFrame)
        where ends target
    {
        let sequence = ref .sequence
        let shown    = stated.fitsIn(sequence.width, sequence.height) ? stated : PictureArea{0, 0, sequence.width, sequence.height}
        let is422    = sequence.chromaFormat == Chroma422
        target.resize(cast(s32, shown.width), cast(s32, shown.height), fullHeightChroma: is422)
        target.studioRange = true
        target.matrix      = sequence.yuvMatrix()
        target.color       = {range: .Limited,
                              primaries: colorCode(sequence.primaryCode),
                              transfer: colorCode(sequence.transferCode),
                              matrix: colorCode(sequence.matrixCode)}
        target.fieldOrder = .order

        let chromaRows = cast(u64, target.chromaHeight())
        let chromaTop  = is422 ? shown.y : shown.y / 2
        .writePlane(0, shown.x, shown.y, target.luma.toSlice(), target.strideLuma, shown.height)
        .writePlane(1, shown.x / 2, chromaTop, target.chromaB.toSlice(), target.strideChroma, chromaRows)
        .writePlane(2, shown.x / 2, chromaTop, target.chromaR.toSlice(), target.strideChroma, chromaRows)
    }

    private mtd const writePlane(index, left, top: u64, target: [..] u8, width, rows: u64)
    {
        let source = .planes[index].toSlice()
        for row in rows
        {
            let from = (top + row) * .strides[index] + left
            Slice.copy(target[row * width until (row + 1) * width], source[from until from + width])
        }
    }
}
