//! Format: Adobe Photoshop document decoder.
//! Supported: PSD and PSB files in bitmap, grayscale, duotone, indexed, RGB, CMYK, CIE L*a*b* and multichannel color,
//!            at 1, 8, 16 or 32 bits, with raw, PackBits, ZIP or predicted ZIP channels.
//!            The merged composite and every raster layer decode independently, with optional alpha.
//!            Layer masks, saved selections and spot inks decode as images of their own.
//!            CMYK follows an embedded lookup profile.
//! Not supported: The application of masks, layer effects and blend modes.
//! Role: This file reads the document header, the merged composite, and the indexed images.
//
#global namespace Psd

using Core, Core.Errors, Core.Math

const HeaderSize = 26_u64

// Image resources that change how the composite is read.
private const ResourceSignature = 0x3842494D_u32     // "8BIM"
private const ProfileId         = 1039_u16
private const DensityId         = 1005_u16
private const ExifId            = 1058_u16
private const XmpId             = 1060_u16

// Meaning of the first plane after the colors of a composite.
enum ExtraPlane
{
    Unnamed          // The document does not tell. Many writers store transparency this way.
    Transparency     // The merged transparency of the layers, over white.
    Selection        // A saved selection or a spot color, which does not change the picture.
}

// Reads the resources that other formats also have. The density is a 16.16 number per inch
// whatever the unit that Photoshop shows.
private func readMetadata(resources: [..] const u8, options: DecodeOptions, metadata: *Array!{ImageMetadata}) fail
{
    let density = findResource(resources, DensityId) orelse []
    if density.count >= 16
    {
        let x = cast(f64, Math.readBigEndian!{u32}(density.buffer)) / 65536
        let y = cast(f64, Math.readBigEndian!{u32}(density.buffer + 8)) / 65536
        if x > 0 and y > 0
        {
            metadata.add(Metadata.densityRecord({x, y}))
        }
    }

    let exif = findResource(resources, ExifId) orelse []
    let xmp  = findResource(resources, XmpId) orelse []
    try options.checkRetainedBytes(0, exif.count + xmp.count)
    if exif.count
    {
        var record = ImageMetadata{signature: 1}
        record.tag = "Exif"
        record.value.add(exif)
        metadata.add(#move record)
        Exif.resetOrientation(metadata)     // Documents store upright pixels.
    }

    if xmp.count
    {
        metadata.add(Metadata.xmpRecord(xmp))
    }
}

// Fixed fields of a document.
struct Header
{
    big:      bool     // PSB documents widen sizes and packed row lengths.
    channels: u16      // Every plane of the composite.
    width:    s32
    height:   s32
    layout:   ColorLayout
    format:   PixelFormat     // Pixels of the merged composite.
}

// Names the image that a frame shows.
struct FrameSource
{
    layer:   u32
    mask:    u32     // One more than the index of the mask, or zero for the layer itself.
    channel: u32     // Plane of the composite, or zero for a layer or its masks. Colors have no frame.
}

internal struct Decoder
{
    bytes:   maybe [..] const u8
    header:  Header
    inks:    Icc.Transform
    layers:  Array!{Layer}
    sources: Array!{FrameSource}
}

// Returns the content of a section with a 32-bit size and moves `offset` after it.
func readSection(buffer: [..] const u8, offset: *u64)->[..] const u8 fail
    where result from buffer
{
    if deref offset > buffer.count or buffer.count - deref offset < 4
    {
        fail InvalidFormatError{"PSD section length is truncated"}
    }

    let size  = cast(u64, Math.readBigEndian!{u32}(buffer.buffer + deref offset))
    let start = deref offset + 4
    if size > buffer.count - start
    {
        fail InvalidFormatError{"PSD section exceeds the file"}
    }

    deref offset = start + size
    return buffer[start until start + size]
}

func skipSection(buffer: [..] const u8, offset: *u64) fail
{
    discard try readSection(buffer, offset)
}

// Returns the data of an image resource. Damaged resources end the search, since none is required.
func findResource(section: [..] const u8, id: u16)->maybe [..] const u8
{
    var offset = 0_u64
    while section.count - offset >= 12
    {
        let source = section.buffer + offset
        if Math.readBigEndian!{u32}(source) != ResourceSignature
        {
            return null
        }

        // The name and the data are padded to an even size.
        let sizeAt = offset + 6 + ((cast(u64, source[6]) + 2) & ~1_u64)
        if sizeAt > section.count or section.count - sizeAt < 4
        {
            return null
        }

        let size  = cast(u64, Math.readBigEndian!{u32}(section.buffer + sizeAt))
        let start = sizeAt + 4
        if size > section.count - start
        {
            return null
        }

        if Math.readBigEndian!{u16}(source + 4) == id
        {
            return section[start until start + size]
        }

        offset = Math.min(start + ((size + 1) & ~1_u64), section.count)
    }

    return null
}

// Inflates `rows` consecutive rows and undoes their prediction.
func inflatePlanes(source: [..] const u8, rowBytes, rows: u64, depth, compression: u16)->Array!{u8} fail
{
    var zlib:   Compress.ZLib
    var result: #returntype = try zlib.decompress(source, rowBytes * rows)
    if result.count != rowBytes * rows
    {
        fail InvalidFormatError{"PSD ZIP channel has an invalid decoded size"}
    }

    if compression == CompressionPredictedZip
    {
        try restorePredictedRows(result.storage(), rowBytes, rows, depth)
    }

    return result
}

// Undoes the white of a composite for the samples of one type.
private func removeMatte!{T}(image: *Image)
{
    const White = T == f32 ? 1_f32 : T == u16 ? 65535_f32 : 255_f32
    let channels = cast(u64, image.pixelFormat.channels())
    for y in cast(u64, image.height)
    {
        let row = cast([*] T, image.pixels.storage() + y * cast(u64, image.rowStride))
        for x in cast(u64, image.width)
        {
            let pixel = row + x * channels
            let alpha = cast(f32, pixel[channels - 1])
            if alpha == 0 or alpha == White
            {
                continue
            }

            for channel in channels - 1
            {
                let value = Math.max(cast(f32, pixel[channel]) - (White - alpha), 0) * White / alpha
                #static if T == f32
                {
                    pixel[channel] = value
                }
                else
                {
                    pixel[channel] = cast(T, Math.min(value + 0.5, White))
                }
            }
        }
    }
}

// The saved gray and RGB composites have white mixed into their partially covered pixels.
// Recover straight colors before the viewer applies the actual background.
private func removeWhiteMatte(image: *Image)
{
    switch image.pixelFormat
    {
    case .GrayAlpha8, .RGBA8:     removeMatte!{u8}(image)
    case .GrayAlpha16, .RGBA16:   removeMatte!{u16}(image)
    case .GrayAlphaF32, .RGBAF32: removeMatte!{f32}(image)
    default: break
    }
}

impl Header
{
    func parse(buffer: [..] const u8)->Header fail
    {
        if buffer.count < HeaderSize
        {
            fail InvalidFormatError{"PSD header is truncated"}
        }

        let source = buffer.buffer
        if source[0] != '8' or source[1] != 'B' or source[2] != 'P' or source[3] != 'S'
        {
            fail InvalidFormatError{"PSD signature is invalid"}
        }

        let version = Math.readBigEndian!{u16}(source + 4)
        if version != 1 and version != 2
        {
            fail UnsupportedFormatError{"PSD version is not supported"}
        }

        for i in 6 where source[6 + i]
        {
            fail InvalidFormatError{"PSD reserved header bytes must be zero"}
        }

        let channels = Math.readBigEndian!{u16}(source + 12)
        let height   = Math.readBigEndian!{u32}(source + 14)
        let width    = Math.readBigEndian!{u32}(source + 18)
        if width == 0 or
           height == 0 or
           width > cast(u32, Swag.S32.Max) or
           height > cast(u32, Swag.S32.Max)
        {
            fail UnsupportedFormatError{"PSD dimensions exceed the image limits"}
        }

        var result: #returntype
        result.big          = version == 2
        result.channels     = channels
        result.width        = cast(s32, width)
        result.height       = cast(s32, height)
        result.layout.depth = Math.readBigEndian!{u16}(source + 22)
        result.layout.mode  = Math.readBigEndian!{u16}(source + 24)
        let colors = result.layout.colors()
        result.format = try result.layout.pixelFormat(channels > colors and result.layout.acceptsAlpha())
        if channels < Math.max(colors, 1)
        {
            fail InvalidFormatError{"PSD color mode needs more channels"}
        }

        return result
    }

    // Returns the width of a size that large documents extend.
    mtd const sizeBytes()->u64 => .big ? 8_u64 : 4_u64

    mtd const readSize(source: [*] const u8)->u64
    {
        return .big ? Math.readBigEndian!{u64}(source) : Math.readBigEndian!{u32}(source)
    }

    // Returns the layer and mask information, and moves `offset` after it.
    mtd const readLayerSection(buffer: [..] const u8, offset: *u64)->[..] const u8 fail
        where result from buffer
    {
        if not .big
        {
            return try readSection(buffer, offset)
        }

        if buffer.count - deref offset < 8
        {
            fail InvalidFormatError{"PSD section length is truncated"}
        }

        let start = deref offset + 8
        let size  = Math.readBigEndian!{u64}(buffer.buffer + deref offset)
        if size > buffer.count - start
        {
            fail InvalidFormatError{"PSD section exceeds the file"}
        }

        deref offset = start + size
        return buffer[start until start + size]
    }

    // Returns how the samples of a mask or of an extra channel are stored.
    mtd const maskLayout()->ColorLayout => {mode: .layout.depth == 1 ? cast(u16, ModeBitmap) : cast(u16, ModeGrayscale), depth: .layout.depth}

    // Uses the profile of a CMYK document. Without a usable one, inks filter the light evenly.
    mtd readInks(resources: [..] const u8, storage: *Icc.Transform)
        where .layout.inks keeps storage
    {
        .layout.inks = null
        if .layout.mode != ModeCmyk
        {
            return
        }

        let bytes = findResource(resources, ProfileId)
        if not bytes
        {
            return
        }

        deref storage = catch Icc.Transform.parse(bytes) { return; }
        if storage.space != .Cmyk
        {
            return
        }

        .layout.inks = storage
    }

    // Reads the signed layer count of the document, which is zero for deeper samples.
    private mtd const layerCount(layerSection: [..] const u8)->s16
    {
        let start = .sizeBytes()
        if layerSection.count < start + 2
        {
            return 0
        }

        let size = .readSize(layerSection.buffer)
        return size >= 2 and size <= layerSection.count - start ? cast #bit(s16, Math.readBigEndian!{u16}(layerSection.buffer + start)) : 0
    }

    // Tells what the first plane after the colors of the composite holds.
    //
    // A negative layer count marks it as the merged transparency, and a block does for deeper
    // samples. Other documents with layers store a saved selection. Without layers, a named
    // plane is a selection or a spot color unless its name is the one of the transparency.
    mtd const readExtraPlane(layerSection, resources: [..] const u8)->ExtraPlane
    {
        let count = .layerCount(layerSection)
        if count < 0
        {
            return .Transparency
        }

        let start = .sizeBytes()
        if layerSection.count > start and .readSize(layerSection.buffer) <= layerSection.count - start
        {
            let tail  = start + .readSize(layerSection.buffer)
            let depth = .layout.depth
            let mark  = catch .findBlock(layerSection, tail, depth == 16 ? "Mt16" : depth == 32 ? "Mt32" : "Mtrn") { return .Unnamed; }
            if mark
            {
                return .Transparency
            }

            let deep = catch .deepLayers(layerSection, tail) { return .Unnamed; }
            if count > 0 or deep.count
            {
                return .Selection
            }
        }

        return ChannelResources.find(resources).firstPlane()
    }
}

// The planes of a composite. `unpacked` owns the ones that are inflated.
private struct Composite
{
    planes:   Array!{Plane}
    unpacked: Array!{u8}
}

// Opens every plane of the composite whose samples start at `offset`.
private func openComposite(header: Header, buffer: [..] const u8, offset: u64)->Composite fail
{
    if buffer.count - offset < 2
    {
        fail InvalidFormatError{"PSD composite compression is missing"}
    }

    let compression = Math.readBigEndian!{u16}(buffer.buffer + offset)
    let source      = buffer[offset + 2 to]
    let rowBytes    = header.layout.rowBytes(cast(u64, header.width))
    let height      = cast(u64, header.height)
    let rows        = height * header.channels
    if rowBytes > Swag.U32.Max or rows > Swag.U64.Max / rowBytes
    {
        fail UnsupportedFormatError{"PSD composite is too large"}
    }

    var result: #returntype
    switch compression
    {
    case CompressionPackBits:
        var all: Plane
        try all.openPacked(source, rows, header.big)
        let tableRow = height * all.lengthSize
        for channel in cast(u64, header.channels)
        {
            var plane = all
            plane.lengths = all.lengths[channel * tableRow until (channel + 1) * tableRow]
            var size = 0_u64
            for y in height
            {
                size += plane.packedSize(y)
            }

            if size > all.packed.count
            {
                fail InvalidFormatError{"PSD PackBits row is truncated"}
            }

            plane.packed = all.packed[0 until size]
            all.packed   = all.packed[size to]
            result.planes.add(plane)
        }

        return result

    case CompressionRaw:
        if rows * rowBytes > source.count
        {
            fail InvalidFormatError{"PSD raw composite is truncated"}
        }

    case CompressionZip, CompressionPredictedZip:
        result.unpacked = try inflatePlanes(source, rowBytes, rows, header.layout.depth, compression)

    default:
        fail UnsupportedFormatError{"PSD composite compression is not supported"}
    }

    let data = compression == CompressionRaw ? source.buffer : result.unpacked.storage()
    for channel in cast(u64, header.channels)
    {
        result.planes.add({stored: data + channel * height * rowBytes, stride: rowBytes})
    }

    return result
}

// Checks the packed rows of the planes that the output does not store.
private func checkPlanes(planes: [..] Plane, height, rowBytes: u64) fail
{
    var scratch: Array!{u8}
    scratch.reserve(rowBytes)
    for ref plane in planes
    {
        for y in height
        {
            discard try plane.readRow(y, scratch.storage(), rowBytes)
        }
    }
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"PSD - Adobe Photoshop Document", ".psd;.psb"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        var header = try Header.parse(buffer)
        var offset = HeaderSize
        header.layout.palette = try readSection(buffer, ref offset)
        let resources    = try readSection(buffer, ref offset)
        let layerSection = try header.readLayerSection(buffer, ref offset)
        let extra        = header.format.hasAlpha() ? header.readExtraPlane(layerSection, resources) : ExtraPlane.Unnamed
        if extra == .Selection
        {
            header.format = try header.layout.pixelFormat(false)
        }

        if cast(u32, header.width) > cast(u32, Swag.S32.Max) / (header.format.bitsPerPixel() / 8)
        {
            fail UnsupportedFormatError{"PSD image row exceeds the image limits"}
        }

        try options.checkImage(header.width, header.height, header.format)

        var result: #returntype
        result.init(header.width, header.height, header.format)
        if header.format.isFloat()
        {
            // Documents of 32 bits per channel hold linear light.
            result.setColorEncoding(.Linear)
        }

        if options.decodeMetadata
        {
            try readMetadata(resources, options, ref result.metadata)
        }

        if not options.decodePixels
        {
            return result
        }

        if header.layout.mode == ModeIndexed and header.layout.palette.count < PaletteSize
        {
            fail InvalidFormatError{"PSD palette is truncated"}
        }

        var inks: Icc.Transform
        header.readInks(resources, ref inks)
        var composite = try openComposite(header, buffer, offset)
        let planes    = composite.planes.toSlice()
        result.allocPixels()
        if header.layout.mode == ModeMultichannel
        {
            try storeInks(ref result, header.layout, planes, ChannelResources.find(resources))
            return result
        }

        let visible = cast(u64, header.layout.colors()) + cast(u64, header.format.hasAlpha())
        try header.layout.storeRows(ref result, planes[until visible])
        try checkPlanes(planes[visible to], cast(u64, header.height), header.layout.rowBytes(cast(u64, header.width)))
        if (header.layout.mode == ModeRgb or header.layout.mode == ModeGrayscale) and extra == .Transparency
        {
            removeWhiteMatte(ref result)
        }

        return result
    }
}

private impl Decoder
{
    // Adds a frame for each channel of the composite that its picture leaves out.
    mtd indexChannels(resources: [..] const u8, hasAlpha: bool, options: DecodeOptions, info: *ImageSetInfo) fail
    {
        let first    = .header.layout.colors()
        let count    = .header.channels - first
        let channels = ChannelResources.find(resources)
        try options.checkFrameCount(info.frames.count + count)
        for index in cast(u32, hasAlpha) until count
        {
            var frame: ImageFrameInfo
            frame.kind        = .Channel
            frame.width       = .header.width
            frame.height      = .header.height
            frame.pixelFormat = try .header.maskLayout().pixelFormat(false)
            frame.layer       = first + index
            if .header.layout.mode == ModeMultichannel
            {
                frame.channelState = defaultInk(index)
            }

            channels.describe(index, .header.layout.inks, ref frame)
            info.frames.add(#move frame)
            .sources.add({channel: first + index + 1})
        }
    }

    // Decodes the stored samples of a channel of the composite.
    mtd readChannel(index: u32, options: DecodeOptions)->Image fail
    {
        let layout = .header.maskLayout()
        let format = try layout.pixelFormat(false)
        try options.checkImage(.header.width, .header.height, format)
        var result: #returntype
        result.init(.header.width, .header.height, format)
        if not options.decodePixels
        {
            return result
        }

        // The samples follow the palette, the resources and the layers.
        let buffer = unwrap .bytes
        var offset = HeaderSize
        try skipSection(buffer, ref offset)
        try skipSection(buffer, ref offset)
        discard try .header.readLayerSection(buffer, ref offset)
        var composite = try openComposite(.header, buffer, offset)
        result.allocPixels()
        try layout.storeRows(ref result, composite.planes[index until index + 1])
        return result
    }
}

impl IImageSetDecoder for Decoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
    {
        .bytes = buffer
        .layers.clear()
        .sources.clear()
        var probeOptions = options
        probeOptions.decodePixels = false
        let single: IImageDecoder = me
        let probe = try single.decode(buffer, probeOptions)
        .header = try Header.parse(buffer)
        var result: #returntype
        result.frames.add({width: probe.width, height: probe.height, pixelFormat: probe.pixelFormat, name: String.from("Composite")})

        var offset = HeaderSize
        try skipSection(buffer, ref offset)
        let resources = try readSection(buffer, ref offset)
        .header.readInks(resources, ref .inks)
        let section = try .header.readLayerSection(buffer, ref offset)
        if section.count and .header.layout.mode != ModeMultichannel
        {
            try .indexDocument(section, options)
        }

        for index in .layers.count
        {
            let layer = ref .layers[index]
            if layer.info.width and layer.info.height
            {
                result.frames.add(layer.info)
                .sources.add({cast(u32, index), 0})
            }

            for ref mask, maskIndex in layer.masks where mask.width != 0
            {
                result.frames.add(deref mask)
                .sources.add({cast(u32, index), cast(u32, maskIndex) + 1})
            }
        }

        try .indexChannels(resources, probe.pixelFormat.hasAlpha(), options, ref result)
        return result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
    {
        if not index
        {
            let single: IImageDecoder = me
            return try single.decode(unwrap .bytes, options)
        }

        if index > .sources.count
        {
            fail InvalidFormatError{"PSD layer index is out of range"}
        }

        let source = .sources[index - 1]
        if source.channel
        {
            return try .readChannel(source.channel - 1, options)
        }

        let layer = ref .layers[source.layer]
        if source.mask
        {
            return try layer.decodeMask(.header, source.mask - 1, options)
        }

        return try layer.decode(.header, options)
    }
}
