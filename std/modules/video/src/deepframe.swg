#global #[Swag.StrictSafety]
#global public

using Core, Core.Errors, Core.Math, Pixel

// One decoded picture in planar YUV, at the precision its codec decodes.
//
// It has the layout of [[Video.PlanarFrame]], with samples of sixteen bits whose low `bitDepth` bits are
// used, so nothing is rounded. An eight-bit stream gives eight-bit samples. [[Video.PlanarFrame]] is
// smaller, and what a renderer draws; this one is for measuring, grading, or encoding again, and for
// drawing a PQ or HLG picture through [[Video.DeepFrame.hdrView]].
//
// The samples are those the codec decoded, whatever `color` states about them. PQ and HLG samples
// stay on their curve, and [[Video.DeepFrame.convertToLinear]] turns them into light.
//
// Storage is reused across frames, so decoding a whole stream allocates one picture in total.
struct DeepFrame
{
    public
    {
        luma:    Array!{u16}     // Full-resolution luma, `height` rows of `strideLuma`.
        chromaB: Array!{u16}     // Blue-difference chroma.
        chromaR: Array!{u16}     // Red-difference chroma.
        alpha:   Array!{u16}     // Full-resolution opacity with the rows of luma, or empty for an opaque picture.

        width:  s32     // Visible picture width in luma samples.
        height: s32     // Visible picture height in luma samples.

        strideLuma:   u32     // Samples between luma rows, and between alpha rows.
        strideChroma: u32     // Samples between chroma rows.

        bitDepth:       u32 = 8     // Bits of a luma sample.
        chromaBitDepth: u32 = 8     // Bits of a chroma sample, which some streams code apart from those of luma.
        alphaBitDepth:  u32         // Bits of an alpha sample, or zero without alpha. Alpha always uses its full range.

        chromaShift:      s32       = 1          // The horizontal chroma shift: one for 4:2:0 or 4:2:2, and zero for 4:4:4.
        fullHeightChroma: bool                   // Keeps chroma at full height when it has half width.
        studioRange:      bool      = true       // Whether the samples use the studio range rather than the full one.
        matrix:           YuvMatrix = .Bt601     // Matrix that converts the planes to RGB, the usual one when `color` leaves it unspecified.
        color:            FrameColor             // What the stream declares about its colors.
        fieldOrder:       FieldOrder             // How the stream says the rows were captured.
    }

    internal narrow: PlanarFrame     // Holds the picture of a codec that decodes eight bits.
}

impl DeepFrame
{
    // Returns the number of chroma rows: the luma rows shifted down and rounded up.
    mtd const chromaHeight()->s32 => .chromaShift and not .fullHeightChroma ? .height / 2 + .height % 2 : .height

    // Sizes the planes for a picture of `width` by `height` with samples of the given depths, keeping the
    // storage it can. Rows are tightly packed, and what the planes hold is unspecified.
    //
    // `chromaShift` and `fullHeightChroma` have the meaning of the fields. An `alphaBitDepth` of zero makes the
    // picture opaque. What describes the colors stays.
    mtd resize(width, height, chromaShift: s32, fullHeightChroma: bool, bitDepth, chromaBitDepth: u32, alphaBitDepth = 0_u32)
        where ends .alpha
        where ends .chromaB
        where ends .chromaR
        where ends .luma
    {
        .width            = width
        .height           = height
        .chromaShift      = chromaShift
        .fullHeightChroma = fullHeightChroma
        .bitDepth         = bitDepth
        .chromaBitDepth   = chromaBitDepth
        .alphaBitDepth    = alphaBitDepth
        .fieldOrder       = .Unspecified
        .strideLuma       = cast(u32, width)
        .strideChroma     = cast(u32, chromaShift ? width / 2 + width % 2 : width)

        let lumaSize   = cast(u64, .strideLuma) * cast(u64, height)
        let chromaSize = cast(u64, .strideChroma) * cast(u64, .chromaHeight())
        resizePlane(ref .luma, lumaSize)
        resizePlane(ref .chromaB, chromaSize)
        resizePlane(ref .chromaR, chromaSize)
        resizePlane(ref .alpha, alphaBitDepth ? lumaSize : 0)
    }

    private func resizePlane(plane: *Array!{u16}, count: u64)
    {
        if plane.count != count
        {
            plane.resize(count)
        }
    }

    // Converts a PQ or HLG picture to linear sRGB light, one row of `target` for each row of luma.
    //
    // `target` becomes `RGBF16`. One is [[Pixel.HdrDiffuseWhite]], brighter samples exceed it, and colors
    // outside the sRGB gamut have negative components. Nothing is clipped nor tone-mapped. HLG is
    // converted for a display of 1000 candelas per square meter. Chroma is interpolated from the middle of
    // its luma samples, wherever `color` places it. A picture that declares a transfer without its primaries
    // or matrix has those of Rec. ITU-R BT.2020. Alpha is left out.
    //
    // Fails with [[Core.Errors.UnsupportedFormatError]] when the picture has another transfer curve, or
    // primaries that [[Pixel.ColorPrimaries.fromCicp]] does not know.
    mtd const convertToLinear(target: *Image) fail
        where ends target
        where lends target
    {
        if not .color.isHighDynamicRange()
        {
            fail UnsupportedFormatError{"linear light conversion needs PQ or HLG samples"}
        }

        let view = try .hdrView()
        try view.convertToLinear(target)
    }

    // Describes a PQ or HLG picture as a borrowed planar view, which a renderer draws as sRGB.
    //
    // Hand it to [[Pixel.IRenderer.addImage]] or [[Pixel.IRenderer.updateTexture]]. A graphics processor
    // then converts the picture, which costs a processor more than decoding it at high resolutions. The
    // colors are those [[Video.PlanarFrame]] gives for such a film. The planes borrow this frame's
    // storage; keep the frame alive and unchanged while the view is in use.
    //
    // Fails with [[Core.Errors.UnsupportedFormatError]] when the picture has another transfer curve, or
    // primaries that [[Pixel.ColorPrimaries.fromCicp]] does not know.
    mtd const hdrView()->HdrPlanarView fail
    {
        if not .color.isHighDynamicRange()
        {
            fail UnsupportedFormatError{"a high dynamic range view needs PQ or HLG samples"}
        }

        return .hdrViewIn(try sourcePrimaries(.color.primaries))
    }
}

internal impl DeepFrame
{
    // Describes the samples of a PQ or HLG picture as if they had `primaries`.
    mtd const hdrViewIn(primaries: ColorPrimaries)->HdrPlanarView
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
            bitDepth: .bitDepth,
            chromaBitDepth: .chromaBitDepth,
            chromaShift: .chromaShift,
            fullHeightChroma: .fullHeightChroma,
            matrix: .matrix,
            studioRange: .studioRange,
            transfer: .color.transfer == PqTransfer ? .Pq : .Hlg,
            primaries: primaries,
            alpha: hasAlpha ? .alpha.toSlice() : null,
            alphaStride: hasAlpha ? cast(u64, .strideLuma) : 0,
            alphaBitDepth: hasAlpha ? .alphaBitDepth : 16}
    }

    // Gives a picture without colors its neutral chroma.
    mtd clearChroma()
    {
        let middle = cast(u16, 1_u32 << (.chromaBitDepth - 1))
        .chromaB.fill(middle)
        .chromaR.fill(middle)
    }

    // Takes an eight-bit picture over.
    mtd widen(source: *const PlanarFrame)
        where ends .alpha
        where ends .chromaB
        where ends .chromaR
        where ends .luma
    {
        .resize(source.width, source.height, source.chromaShift, source.fullHeightChroma, 8, 8)
        .studioRange = source.studioRange
        .matrix      = source.matrix
        .color       = source.color
        .fieldOrder  = source.fieldOrder
        let chromaRows = cast(u64, .chromaHeight())
        copyDeepPlane!{u8}(.luma.toSlice(), .strideLuma, source.luma.toSlice(), source.strideLuma, .strideLuma, cast(u64, .height))
        copyDeepPlane!{u8}(.chromaB.toSlice(), .strideChroma, source.chromaB.toSlice(), source.strideChroma, .strideChroma, chromaRows)
        copyDeepPlane!{u8}(.chromaR.toSlice(), .strideChroma, source.chromaR.toSlice(), source.strideChroma, .strideChroma, chromaRows)
    }

    // Copies this field into every other row of `target`, from `row` on. The target is twice as high.
    mtd const weaveInto(target: *DeepFrame, row: u64)
    {
        let lumaRows   = cast(u64, .height)
        let chromaRows = cast(u64, .chromaHeight())
        let chroma     = row * target.strideChroma
        copyDeepPlane!{u16}(target.luma.toSlice()[row * target.strideLuma until], 2 * target.strideLuma, .luma.toSlice(), .strideLuma, .strideLuma, lumaRows)
        copyDeepPlane!{u16}(target.chromaB.toSlice()[chroma until], 2 * target.strideChroma, .chromaB.toSlice(), .strideChroma, .strideChroma, chromaRows)
        copyDeepPlane!{u16}(target.chromaR.toSlice()[chroma until], 2 * target.strideChroma, .chromaR.toSlice(), .strideChroma, .strideChroma, chromaRows)
    }

    // Sizes this frame to weave two pictures like `field` into it.
    mtd prepareWeave(field: *const DeepFrame)
        where ends .alpha
        where ends .chromaB
        where ends .chromaR
        where ends .luma
    {
        .resize(field.width, field.height * 2, field.chromaShift, field.fullHeightChroma, field.bitDepth, field.chromaBitDepth)
        .studioRange = field.studioRange
        .matrix      = field.matrix
    }
}

// Copies rows of samples whose pitches are in samples.
internal func copyDeepPlane!{T}(target: [..] u16, targetStride: u64, source: [..] const T, sourceStride, width, height: u64)
{
    for row in height
    {
        let output = target[row * targetStride until row * targetStride + width]
        let input  = source[row * sourceStride until row * sourceStride + width]
        #static if T == u16
        {
            Slice.copy(output, input)
        }
        else
        {
            for column in width
            {
                output[column] = input[column]
            }
        }
    }
}
