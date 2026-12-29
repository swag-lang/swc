#global #[Swag.StrictSafety]
#global public

using Core, Pixel

// Tells how the rows of a picture were captured.
enum FieldOrder
{
    Unspecified     // The stream does not say, as in formats that only know whole pictures.
    Progressive     // All rows at once.
    TopFirst        // Two fields: the even rows from the top one, then the odd ones.
    BottomFirst     // Two fields: the odd rows, then the even ones.
}

// One decoded picture in planar YUV, the layout every modern video codec produces.
//
// A codec reconstructs luma and two chroma planes; turning them into packed RGB costs more than
// every other stage of a 4K decode put together, and a consumer that draws the picture through a
// renderer does not need it done on the processor at all. A reader hands the planes over as they
// are through [[Pixel.IRenderer.addImage]]. The resulting texture is drawn with
// [[Pixel.Painter.drawTexture]]; a shader backend converts it while sampling.
//
// `resize` creates tightly packed rows, while the public strides also describe padded planes when
// their buffers cover every visible row. `chromaShift` halves the chroma width when set to one.
// That also halves the height unless `fullHeightChroma` selects 4:2:2. Half sizes round up.
// Storage is reused across frames, so a caller decoding a whole stream allocates one picture in total.
//
// ```swag
// var picture: PlanarFrame
// try reader.decodeFramePlanesInto(ref picture, index)
// let planes = picture.view()
// var texture = renderer.addImage(ref planes)
// painter.drawTexture(rectangle, texture)
// ```
//
// Keep `texture` alive until the submitted frame is rendered, then release it with
// [[Pixel.IRenderer.removeTexture]]. Reuse it for later pictures of the same size with
// [[Pixel.IRenderer.updateTexture]].
struct PlanarFrame
{
    public
    {
        luma:    Array!{u8}     // Full-resolution luma, `height` rows of `strideLuma`.
        chromaB: Array!{u8}     // Blue-difference chroma.
        chromaR: Array!{u8}     // Red-difference chroma.

        // Opacity of every luma sample from 0 to 255, in rows of `strideLuma`, or empty for an opaque picture.
        //
        // Only ProRes 4444 codes one. The colors are not multiplied by it.
        alpha: Array!{u8}

        width:  s32     // Visible picture width in luma samples.
        height: s32     // Visible picture height in luma samples.

        strideLuma:   u32     // Bytes between luma rows; at least `width`.
        strideChroma: u32     // Bytes between chroma rows; at least the chroma width.

        // The horizontal chroma shift. Use one for 4:2:0 or 4:2:2, and zero for 4:4:4.
        chromaShift: s32 = 1

        // Whether the samples use the studio range of 16 to 235 rather than the full range of 0 to 255.
        //
        // The studio range is what a camera or a screen recorder writes.
        studioRange: bool = true

        // Matrix the renderer uses to convert these planes to RGB.
        matrix: YuvMatrix = .Bt601

        fullHeightChroma: bool     // Keeps chroma at full height when it has half width.

        // What the stream declares about its colors, for information: `matrix` and `studioRange` describe the planes.
        //
        // The planes of a PQ or HLG picture of H.264, H.265, AV1, VP9, ProRes or DNxHD are not those the
        // stream codes. They hold green, blue and red sRGB, where diffuse white is the brightest level.
        color: FrameColor

        // How the stream says the rows were captured. A picture always holds both fields.
        fieldOrder: FieldOrder
    }
}

// Keeps rounding safe even at the largest positive signed dimension.
#[Swag.Inline]
private func chromaDimension(lumaDimension: s32, halfResolution: bool)->s32
{
    return halfResolution ? lumaDimension / 2 + lumaDimension % 2 : lumaDimension
}

// Returns the samples of a plane, from the first of `samples` to the last one shown. The rows are `stride` samples apart, and the last one needs no padding.
internal func planeSamples(samples: [..] const u8, stride: u64, width, height: s32)->[..] const u8
    where result from samples
{
    if width <= 0 or height <= 0
    {
        return []
    }

    return samples[until cast(u64, height - 1) * stride + cast(u64, width)]
}

impl PlanarFrame
{
    // Reports whether all planes contain the samples described by this picture.
    mtd const isValid()->bool
    {
        if .width <= 0 or .height <= 0 or (.chromaShift != 0 and .chromaShift != 1)
        {
            return false
        }

        let width        = cast(u64, .width)
        let height       = cast(u64, .height)
        let chromaWidth  = cast(u64, chromaDimension(.width, .chromaShift != 0))
        let chromaHeight = cast(u64, .chromaHeight())
        let lumaStride   = cast(u64, .strideLuma)
        let chromaStride = cast(u64, .strideChroma)
        if lumaStride < width or chromaStride < chromaWidth
        {
            return false
        }

        let lumaSize   = (height - 1) * lumaStride + width
        let chromaSize = (chromaHeight - 1) * chromaStride + chromaWidth
        return .luma.count >= lumaSize and
               (.alpha.isEmpty() or .alpha.count >= lumaSize) and
               .chromaB.count >= chromaSize and
               .chromaR.count >= chromaSize
    }

    // Returns the number of chroma rows: the luma rows shifted down and rounded up.
    mtd const chromaHeight()->s32 => chromaDimension(.height, .chromaShift != 0 and not .fullHeightChroma)

    // Describes the picture as a borrowed planar view.
    //
    // Hand it to [[Pixel.IRenderer.addImage]] or [[Pixel.IRenderer.updateTexture]] and the
    // renderer converts where it draws, which is the whole reason a decoder produces planes.
    // The planes borrow this frame's storage; keep the frame alive and unchanged while the
    // view is in use.
    mtd const view()->Pixel.YuvPlanarView
    {
        let hasAlpha = not .alpha.isEmpty()
        return {
            luma: .luma.toSlice(),
            chromaB: .chromaB.toSlice(),
            chromaR: .chromaR.toSlice(),
            lumaStride: cast(u64, .strideLuma),
            chromaStride: cast(u64, .strideChroma),
            width: .width,
            height: .height,
            chromaShift: .chromaShift,
            matrix: .matrix,
            studioRange: .studioRange,
            fullHeightChroma: .fullHeightChroma,
            alpha: hasAlpha ? .alpha.toSlice() : null,
            alphaStride: hasAlpha ? cast(u64, .strideLuma) : 0}
    }

    // Resizes the planes for a picture of `width` by `height`, keeping the storage it can.
    //
    // Dimensions must be nonnegative. `chromaShift` of zero selects 4:4:4. A shift of one
    // halves both axes for 4:2:0, or only the width for 4:2:2 when `fullHeightChroma` is set.
    // The picture is opaque unless `hasAlpha` asks for the plane of its opacity.
    mtd resize(width, height: s32, chromaShift = 1_s32, fullHeightChroma = false, hasAlpha = false)
        where ends me
    {
        Swag.assert(width >= 0 and height >= 0, "planar frame dimensions cannot be negative")
        Swag.assert(chromaShift == 0 or chromaShift == 1, "planar frame chroma shift must be zero or one")
        let chromaWidth = cast(u32, chromaDimension(width, chromaShift != 0))
        let chromaRows  = cast(u64, chromaDimension(height, chromaShift != 0 and not fullHeightChroma))
        let lumaSize    = cast(u64, width) * cast(u64, height)
        let chromaSize  = cast(u64, chromaWidth) * chromaRows

        .width            = width
        .height           = height
        .chromaShift      = chromaShift
        .fullHeightChroma = fullHeightChroma
        .strideLuma       = cast(u32, width)
        .strideChroma     = chromaWidth
        .fieldOrder       = .Unspecified
        if .luma.count != lumaSize
        {
            .luma.resize(lumaSize)
        }

        .alpha.resize(hasAlpha ? lumaSize : 0)
        if .chromaB.count != chromaSize
        {
            .chromaB.resize(chromaSize)
        }

        if .chromaR.count != chromaSize
        {
            .chromaR.resize(chromaSize)
        }
    }

    // Sizes this frame to weave two pictures like `field` into it.
    internal mtd prepareWeave(field: *const PlanarFrame)
        where ends me
    {
        .resize(field.width, field.height * 2, field.chromaShift, field.fullHeightChroma)
        .studioRange = field.studioRange
        .matrix      = field.matrix
    }

    // Copies this field into every other row of `target`, from `row` on. The target is twice as high.
    internal mtd const weaveInto(target: *PlanarFrame, row: u64)
    {
        for line in cast(u64, .height)
        {
            Slice.copy(target.luma.toSlice()[(line * 2 + row) * target.strideLuma until][until .strideLuma], .luma.toSlice()[line * .strideLuma until][until .strideLuma])
        }

        for line in cast(u64, .chromaHeight())
        {
            let from = line * .strideChroma
            let into = (line * 2 + row) * target.strideChroma
            Slice.copy(target.chromaB.toSlice()[into until][until .strideChroma], .chromaB.toSlice()[from until][until .strideChroma])
            Slice.copy(target.chromaR.toSlice()[into until][until .strideChroma], .chromaR.toSlice()[from until][until .strideChroma])
        }
    }

    // Replaces this picture with a copy of `view`, dropping the padding of its rows.
    internal mtd copyView(view: *const Pixel.YuvPlanarView)
        where ends me
        where me apart from view
    {
        .resize(view.width, view.height, view.chromaShift, view.fullHeightChroma)
        .matrix      = view.matrix
        .studioRange = view.studioRange
        .color       = {}

        for row in cast(u64, view.height)
        {
            let from = row * view.lumaStride
            Slice.copy(.luma[row * .strideLuma until (row + 1) * .strideLuma], view.luma[from until from + .strideLuma])
        }

        for row in cast(u64, .chromaHeight())
        {
            let start = row * .strideChroma
            let from  = row * view.chromaStride
            Slice.copy(.chromaB[start until start + .strideChroma], view.chromaB[from until from + .strideChroma])
            Slice.copy(.chromaR[start until start + .strideChroma], view.chromaR[from until from + .strideChroma])
        }
    }
}
