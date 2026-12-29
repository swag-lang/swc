#global #[Swag.StrictSafety]
//! Format: PQ and HLG pictures of HEIF and AVIF items.
//! Supported: HEVC and AV1 samples of 8 to 12 bits, single or in a grid, and the pictures of the other codecs.
//! Role: Finds the transfer function of an item and converts its samples to linear light.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

// The color signal of an item, as codes of Rec. ITU-T H.273. Two is unspecified.
struct ColorSignal
{
    primaries: u32 = 2
    transfer:  u32 = 2
}

func isHighRangeTransfer(code: u32)->bool => code == 16 or code == 18

impl ColorSignal
{
    mtd const isHighRange()->bool => isHighRangeTransfer(.transfer)

    // Reports whether decoded samples of standard range have other colors than sRGB. The curves of video show as the
    // sRGB one, and samples of high range already became sRGB light.
    mtd const needsConversion()->bool
    {
        let isPlain = .primaries == 1 or .primaries == 2
        return not .isHighRange() and (not isPlain or .transfer == 4 or .transfer == 5 or .transfer == 8)
    }

    mtd const conversion()->HdrColor fail
    {
        // BT.2100 pictures use the primaries of BT.2020 unless they name others.
        let primaries = try ColorPrimaries.fromCicp(.primaries == 2 ? 9 : .primaries)
        return try HdrColor.create(.transfer == 16 ? .Pq : .Hlg, primaries)
    }
}

// Reads the color signal of the sequence that an AV1 configuration holds, if any.
func av1ColorSignal(configuration: *const Av1.Configuration)->ColorSignal fail
{
    var position: u64
    while position < configuration.setup.count
    {
        let unit = try Av1.readUnit(configuration.setup.toSlice(), ref position)
        if unit.kind == Av1.SequenceHeaderUnit
        {
            var bits     = Av1.BitReader{bytes: unit.payload}
            let sequence = try Av1.readSequenceHeader(ref bits)
            return {sequence.primaries, sequence.transfer}
        }
    }

    return {}
}

impl Container
{
    // Reads the color signal of a resolved image from its properties, or from its first coded picture.
    mtd const colorSignal(image: *const ResolvedImage)->ColorSignal fail
        where waits
    {
        let layout = image.outputLayout()
        if layout.hasColor
        {
            return {layout.colorPrimaries, layout.colorTransfer}
        }

        let item = image.source
        let configuration = image.sourceLayout.configuration
        switch item.kind
        {
        case GridId:
            if item.sources.count
            {
                let tile = try .resolveImage(item.sources[0], ancestor: image.sourceId)
                if tile.source.kind != GridId
                {
                    return try .colorSignal(ref tile)
                }
            }

        case Hvc1Id, Hev1Id:
            if configuration.count
            {
                let decoder = Memory.new!{Hevc.Decoder}()
                defer Memory.delete(decoder)
                discard try Hevc.readConfigurationArrays(decoder, configuration, parameterSetsOnly: true)
                for ref sequence in decoder.sps where sequence.valid
                {
                    return {sequence.colourPrimaries, sequence.transferCharacteristics}
                }
            }

        case Av1Id:
            if configuration.count
            {
                let record = try Av1.readConfigurationRecord(configuration)
                return try av1ColorSignal(ref record)
            }
        }

        return {}
    }
}

// The decoded samples of a picture at their coded precision, without padding.
struct DeepPlanes
{
    luma, chromaB, chromaR: Array!{u16}
    width, height:          s32
    chromaWidth:            s32
    subWidthC, subHeightC:  s32
    bitDepth:               u32
}

impl DeepPlanes
{
    // Allocates the planes. `chromaFormat` is the `chroma_format_idc` of the pictures.
    mtd resize(width, height: s32, chromaFormat: u8, bitDepth: u32)
        where ends .chromaB
        where ends .chromaR
        where ends .luma
    {
        .width      = width
        .height     = height
        .subWidthC  = chromaFormat == 1 or chromaFormat == 2 ? 2 : 1
        .subHeightC = chromaFormat == 1 ? 2 : 1
        .bitDepth   = bitDepth
        .luma.resize(cast(u64, width) * cast(u64, height))
        .chromaWidth = chromaFormat ? (width + .subWidthC - 1) / .subWidthC : 0
        let size = cast(u64, .chromaWidth) * cast(u64, (height + .subHeightC - 1) / .subHeightC)
        .chromaB.resize(size)
        .chromaR.resize(size)
    }

    // Copies a rectangle of the visible picture to (`x`, `y`), clipped to the planes. Every origin
    // is aligned with the chroma samples.
    mtd copyRegion(frame: *Hevc.Frame, x, y, sourceLeft, sourceTop, sourceWidth, sourceHeight: s32) fail
    {
        if frame.bitDepth != .bitDepth or
           (frame.chromaWidth == 0) != (.chromaWidth == 0) or
           (.chromaWidth and
            (cast(s32, frame.subWidthC) != .subWidthC or
             cast(s32, frame.subHeightC) != .subHeightC))
        {
            fail InvalidFormatError{"HEIF grid tiles use different sample layouts"}
        }

        if .chromaWidth and frame.chromaDepth != .bitDepth
        {
            fail UnsupportedFormatError{"HEIF image stores luma and chroma at different depths"}
        }

        let width  = Math.min(sourceWidth, .width - x)
        let height = Math.min(sourceHeight, .height - y)
        let left   = cast(s32, frame.cropLeft * frame.subWidthC) + sourceLeft
        let top    = cast(s32, frame.cropTop * frame.subHeightC) + sourceTop
        for row in height
        {
            let target = cast(u64, y + row) * cast(u64, .width) + cast(u64, x)
            let source = cast(u64, top + row + cast(s32, Hevc.FramePadding)) * frame.strideLuma + cast(u64, left + cast(s32, Hevc.FramePadding))
            Slice.copy(.luma.toSlice()[target until target + cast(u64, width)], frame.luma.toSlice()[source until source + cast(u64, width)])
        }

        if not .chromaWidth
        {
            return
        }

        let columns = cast(u64, (width + .subWidthC - 1) / .subWidthC)
        for row in (height + .subHeightC - 1) / .subHeightC
        {
            let target = cast(u64, y / .subHeightC + row) * cast(u64, .chromaWidth) + cast(u64, x / .subWidthC)
            let source = cast(u64, top / .subHeightC + row + cast(s32, Hevc.FramePadding)) * frame.strideChroma +
                         cast(u64, left / .subWidthC + cast(s32, Hevc.FramePadding))
            Slice.copy(.chromaB.toSlice()[target until target + columns], frame.chromaB.toSlice()[source until source + columns])
            Slice.copy(.chromaR.toSlice()[target until target + columns], frame.chromaR.toSlice()[source until source + columns])
        }
    }

    // Interpolates one row of a chroma plane at the centers of the luma samples.
    private mtd const chromaRow(plane: [..] const u16, y: s32, target: [..] f32, middle, scale: f32)
    {
        // The nearest chroma sample holds three quarters of the weight along a halved axis.
        let last  = (.height + .subHeightC - 1) / .subHeightC - 1
        let near  = y / .subHeightC
        let far   = .subHeightC == 1 ? near : Math.clamp(y & 1 ? near + 1 : near - 1, 0_s32, last)
        let first = plane[cast(u64, near) * cast(u64, .chromaWidth) to]
        let other = plane[cast(u64, far) * cast(u64, .chromaWidth) to]
        for x in .width
        {
            let column    = x / .subWidthC
            let neighbor  = .subWidthC == 1 ? column : Math.clamp(x & 1 ? column + 1 : column - 1, 0_s32, .chromaWidth - 1)
            let nearValue = 3 * cast(f32, first[column]) + cast(f32, first[neighbor])
            let farValue  = 3 * cast(f32, other[column]) + cast(f32, other[neighbor])
            target[x] = ((3 * nearValue + farValue) / 16 - middle) * scale
        }
    }

    // Converts the planes to linear light in `image`, whose format holds one or three colors.
    mtd const convert(image: *Image, format: PixelFormat, color: *const HdrColor, matrix: YuvMatrix, identity, studioRange: bool)
        where ends image
        where lends image
    {
        deref image = Image.create(.width, .height, format)
        image.setColorEncoding(.Linear)
        let planes = me
        let layout = image.layout()
        let rows   = Swag.partsOf(image.pixels.toSlice()[until image.byteCount], cast(u64, image.rowStride))
        parallel for |planes, const layout, const rows, color, matrix, identity, studioRange| row in rows.count()
        {
            planes.convertRow(rows.fromEnd(row), ref layout, cast(s32, row), color, matrix, identity, studioRange)
        }
    }

    // Converts the row `y` of the picture to `output`, the bytes of this row in an image that `layout` describes.
    private mtd const convertRow(output: [..] u8, layout: *const ImageLayout, y: s32, color: *const HdrColor, matrix: YuvMatrix, identity, studioRange: bool)
    {
        let width     = cast(u64, .width)
        let unit      = cast(f32, 1_u32 << (.bitDepth - 8))
        let maximum   = cast(f32, (1_u32 << .bitDepth) - 1)
        let black     = studioRange ? 16 * unit : 0_f32
        let lumaScale = 1 / (studioRange ? 219 * unit : maximum)
        var rows: Array!{f32}
        rows.resize(3 * width)
        let samples = rows.toSlice()
        let first   = samples[until width]
        let second  = samples[width until 2 * width]
        let third   = samples[2 * width to]
        let source  = .luma.toSlice()[cast(u64, y) * width until]
        for x in width
        {
            first[x] = (cast(f32, source[x]) - black) * lumaScale
        }

        if not .chromaWidth
        {
            color.writeRow(output, layout, first, first, first)
            return
        }

        if identity
        {
            // The coded planes contain green, blue and red.
            .chromaRow(.chromaB.toSlice(), y, second, black, lumaScale)
            .chromaRow(.chromaR.toSlice(), y, third, black, lumaScale)
            color.writeRow(output, layout, third, first, second)
            return
        }

        let middle      = 128 * unit
        let chromaScale = 1 / (studioRange ? 224 * unit : maximum)
        .chromaRow(.chromaB.toSlice(), y, second, middle, chromaScale)
        .chromaRow(.chromaR.toSlice(), y, third, middle, chromaScale)
        let redWeight   = matrix == .Bt709 ? 0.2126_f32 : matrix == .Bt2020 ? 0.2627_f32 : 0.299_f32
        let blueWeight  = matrix == .Bt709 ? 0.0722_f32 : matrix == .Bt2020 ? 0.0593_f32 : 0.114_f32
        let greenWeight = 1 - redWeight - blueWeight
        for x in width
        {
            let red  = Math.saturate(first[x] + 2 * (1 - redWeight) * third[x])
            let blue = Math.saturate(first[x] + 2 * (1 - blueWeight) * second[x])
            second[x] = Math.saturate((first[x] - redWeight * (first[x] + 2 * (1 - redWeight) * third[x]) -
                                       blueWeight * (first[x] + 2 * (1 - blueWeight) * second[x])) / greenWeight)
            first[x] = red
            third[x] = blue
        }

        color.writeRow(output, layout, first, second, third)
    }
}
