//! Format: AV1 still pictures stored as HEIF and AVIF items.
//! Supported: Intra stills of 8, 10 and 12 bits in monochrome, 4:2:0, 4:2:2 and 4:4:4.
//! Role: This file decodes one AV1 item into the frame the HEIF reader converts, crops and places.
//
#global namespace Heif
#global internal

using Core, Core.Errors, Pixel

// Decodes AV1 items one after the other and keeps the picture of the last one.
#[Swag.NoCopy]
struct Av1StillDecoder
{
    decoder: maybe *Av1.Decoder     // Allocated by the first item, since it is large.
    frame:   Hevc.Frame
    matrixCoefficients: u32
}

impl Av1StillDecoder
{
    mtd opDrop()
    {
        if let decoder = .decoder
        {
            Memory.delete(decoder)
            .decoder = null
        }
    }

    mtd decode(bytes: [..] const u8, layout: *const Layout, options: DecodeOptions, opacity: bool)->*Hevc.Frame fail
        where ends any Av1.Decoder
    {
        if not layout.configuration.count
        {
            fail InvalidFormatError{"HEIF image item has no AV1 configuration"}
        }

        let configuration = try Av1.readConfigurationRecord(layout.configuration)
        try .restart(ref configuration)
        return try .decodeNext(bytes, ref configuration, layout, options, opacity)
    }

    // Forgets the pictures decoded so far, before a picture that needs none of them.
    mtd restart(configuration: *const Av1.Configuration) fail
        where ends any Av1.Decoder
    {
        let decoder = .decoder orelse Memory.new!{Av1.Decoder}()
        .decoder = decoder
        decoder.reset()
        discard try decoder.decodePacket(configuration.setup.toSlice())
    }

    // Decodes the picture that follows the one decoded last.
    mtd decodeNext(bytes: [..] const u8, configuration: *const Av1.Configuration, layout: *const Layout, options: DecodeOptions, opacity: bool)->*Hevc.Frame fail
        where ends any Av1.Decoder
    {
        try checkSequence(bytes, configuration, layout, options, opacity)
        let picture = try (unwrap .decoder).decodePacket(bytes)
        if not picture
        {
            fail InvalidFormatError{"HEIF item has no complete AV1 picture"}
        }

        if picture.width != cast(u32, layout.width) or picture.height != cast(u32, layout.height)
        {
            fail InvalidFormatError{"HEIF item's AV1 geometry does not match its spatial extents"}
        }

        .copyPicture(picture)
        if opacity and not (layout.hasColor ? layout.fullRange : picture.fullRange)
        {
            .expandLuma()
        }

        .matrixCoefficients = picture.matrix
        return ref .frame
    }

    // Spreads limited range opacity over every value of its depth, because opacity has no range of its own.
    private mtd expandLuma()
    {
        let shift   = .frame.bitDepth - 8
        let black   = 16_u32 << shift
        let range   = 219_u32 << shift
        let maximum = (1_u32 << .frame.bitDepth) - 1
        for row in .frame.visibleHeight
        {
            let line = .frame.lumaAtMutable(0, cast(s32, row))
            for column in .frame.visibleWidth
            {
                let level = Math.clamp(cast(u32, line[column]), black, black + range) - black
                line[column] = cast(u16, (level * maximum + range / 2) / range)
            }
        }
    }

    // Copies the coded samples in the padded layout HEVC stills use.
    private mtd copyPicture(picture: *const Av1.Surface)
    {
        let monochrome = picture.planeCount == 1
        var geometry: Hevc.Sps
        geometry.width              = picture.width
        geometry.height             = picture.height
        geometry.subWidthC          = 1_u32 << picture.shiftX
        geometry.subHeightC         = 1_u32 << picture.shiftY
        geometry.bitDepthLuma       = picture.bitDepth
        geometry.bitDepthChroma     = picture.bitDepth
        geometry.fullRange          = picture.fullRange
        geometry.matrixCoefficients = cast(u8, picture.matrix)
        .frame.prepare(ref geometry, monochrome)
        .frame.chromaWidth  = monochrome ? 0 : picture.planeWidth(1)
        .frame.chromaHeight = monochrome ? 0 : picture.planeHeight(1)
        for plane in picture.planeCount
        {
            let source = unwrap picture.planes[plane]
            let output = plane ? .frame.chromaAtMutable(plane - 1, 0, 0) : .frame.lumaAtMutable(0, 0)
            let stride = plane ? .frame.strideChroma : .frame.strideLuma
            let width  = cast(u64, picture.planeWidth(plane))
            for row in cast(u64, picture.planeHeight(plane))
            {
                let target = output + row * stride
                if picture.bitDepth > 8
                {
                    Memory.copy(target, source + row * picture.strides[plane] * 2, width * 2)
                    continue
                }

                let line = source + row * picture.strides[plane]
                for column in width
                {
                    target[column] = line[column]
                }
            }
        }
    }
}

// Checks what an item declares against its coded sequence, before any picture is allocated.
private func checkSequence(bytes: [..] const u8, configuration: *const Av1.Configuration, layout: *const Layout, options: DecodeOptions, opacity: bool) fail
{
    var position: u64
    while position < bytes.count
    {
        let unit = try Av1.readUnit(bytes, ref position)
        if unit.kind != Av1.SequenceHeaderUnit
        {
            continue
        }

        var bits     = Av1.BitReader{bytes: unit.payload}
        let sequence = try Av1.readSequenceHeader(ref bits)
        if sequence.profile != configuration.profile
        {
            fail UnsupportedFormatError{"HEIF item uses an AV1 profile its configuration does not declare"}
        }

        if sequence.bitDepth != configuration.bitDepth or
           sequence.monochrome != configuration.monochrome or
           (not sequence.monochrome and
            (sequence.shiftX != configuration.shiftX or
             sequence.shiftY != configuration.shiftY))
        {
            fail InvalidFormatError{"HEIF item's AV1 sequence does not match its configuration"}
        }

        if sequence.width < cast(u32, layout.width) or sequence.height < cast(u32, layout.height)
        {
            fail InvalidFormatError{"HEIF item's AV1 geometry does not match its spatial extents"}
        }

        try checkGeometry(cast(s32, sequence.width), cast(s32, sequence.height), options, opacity ? .Gray8 : .RGB8)
        if opacity or layout.hasColor
        {
            continue
        }

        try layout.checkCodedTransfer(sequence.transfer)

        switch sequence.matrix
        {
        case 0, 1, 2, 5, 6, 9: break
        default: fail UnsupportedFormatError{"HEIF image uses an unsupported color matrix"}
        }
    }
}

// Returns the luma of a monochrome picture over the whole range of a gray format.
func grayscaleImage(frame: *const Hevc.Frame, format: PixelFormat, studioRange: bool)->Image
{
    var result  = Image.create(cast(s32, frame.visibleWidth), cast(s32, frame.visibleHeight), format)
    let black   = studioRange ? 16_u32 << (frame.bitDepth - 8) : 0
    let range   = studioRange ? 219_u32 << (frame.bitDepth - 8) : (1_u32 << frame.bitDepth) - 1
    let maximum = format == .Gray8 ? 255_u32 : 65535
    for row in result.height
    {
        let input  = unwrap frame.lumaAt(0, row)
        let output = result.pixels.storage() + cast(u64, result.height - 1 - row) * cast(u64, result.rowStride)
        let words  = cast([*] u16, output)
        for column in cast(u64, result.width)
        {
            let sample = cast(u32, input[column])
            let level  = Math.min(sample - Math.min(sample, black), range)
            let value  = (level * maximum + range / 2) / range
            if format == .Gray8
            {
                output[column] = cast(u8, value)
            }
            else
            {
                words[column] = cast(u16, value)
            }
        }
    }

    return #move result
}
