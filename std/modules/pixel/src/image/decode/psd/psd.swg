//! Format: Adobe Photoshop document decoder.
//! Supported: PSD and PSB files in bitmap, grayscale, duotone, indexed, RGB, CMYK, CIE L*a*b* and multichannel color,
//!            at 1, 8, 16 or 32 bits, with raw, PackBits, ZIP or predicted ZIP channels.
//!            The merged composite and every raster layer decode independently, with optional alpha.
//!            Layer masks, saved selections and spot inks decode as images of their own.
//!            CMYK follows an embedded lookup profile.
//! Not supported: The application of masks, layer effects and blend modes.
//! Role: This file reads the document header, the merged composite, and the indexed images.
//
#global #[Swag.StrictSafety]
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
        let x = cast(f64, Math.readBigEndian!{u32}(density, 0)) / 65536
        let y = cast(f64, Math.readBigEndian!{u32}(density, 8)) / 65536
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
    #[Swag.View]
    bytes: maybe [..] const u8

    header:  Header
    inks:    Icc.Transform
    hasInks: bool     // Whether `inks` give their colors to the document.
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

    let size  = cast(u64, Math.readBigEndian!{u32}(buffer, deref offset))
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
    where result from section
{
    var offset = 0_u64
    while section.count - offset >= 12
    {
        let source = section[offset to]
        if Math.readBigEndian!{u32}(source, 0) != ResourceSignature
        {
            return null
        }

        // The name and the data are padded to an even size.
        let sizeAt = offset + 6 + ((cast(u64, source[6]) + 2) & ~1_u64)
        if sizeAt > section.count or section.count - sizeAt < 4
        {
            return null
        }

        let size  = cast(u64, Math.readBigEndian!{u32}(section, sizeAt))
        let start = sizeAt + 4
        if size > section.count - start
        {
            return null
        }

        if Math.readBigEndian!{u16}(source, 4) == id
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
        try restorePredictedRows(result.toSlice(), rowBytes, rows, depth)
    }

    return result
}

// Undoes the white of a composite for the samples of one type.
private func removeMatte!{T}(image: *Image)
{
    const White = T == f32 ? 1_f32 : T == u16 ? 65535_f32 : 255_f32
    let channels = cast(u64, image.pixelFormat.channels())
    let stride   = cast(u64, image.rowStride)
    let width    = cast(u64, image.width)
    for y in cast(u64, image.height)
    {
        let row = image.pixels[y * stride until (y + 1) * stride]
        for x in width
        {
            let pixel = row[x * channels * #sizeof(T) until (x + 1) * channels * #sizeof(T)]
            let alpha = cast(f32, Slice.loadAt!{T}(pixel, (channels - 1) * #sizeof(T)))
            if alpha == 0 or alpha == White
            {
                continue
            }

            for channel in channels - 1
            {
                let value = Math.max(cast(f32, Slice.loadAt!{T}(pixel, channel * #sizeof(T))) - (White - alpha), 0) * White / alpha
                #static if T == f32
                {
                    Slice.storeAt(pixel, channel * #sizeof(T), value)
                }
                else
                {
                    Slice.storeAt(pixel, channel * #sizeof(T), cast(T, Math.min(value + 0.5, White)))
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

        let source = buffer[until HeaderSize]
        if source[0] != '8' or source[1] != 'B' or source[2] != 'P' or source[3] != 'S'
        {
            fail InvalidFormatError{"PSD signature is invalid"}
        }

        let version = Math.readBigEndian!{u16}(source, 4)
        if version != 1 and version != 2
        {
            fail UnsupportedFormatError{"PSD version is not supported"}
        }

        for i in 6 where source[6 + i]
        {
            fail InvalidFormatError{"PSD reserved header bytes must be zero"}
        }

        let channels = Math.readBigEndian!{u16}(source, 12)
        let height   = Math.readBigEndian!{u32}(source, 14)
        let width    = Math.readBigEndian!{u32}(source, 18)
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
        result.layout.depth = Math.readBigEndian!{u16}(source, 22)
        result.layout.mode  = Math.readBigEndian!{u16}(source, 24)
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

    mtd const readSize(source: [..] const u8, offset: u64 = 0)->u64
    {
        return .big ? Math.readBigEndian!{u64}(source, offset) : Math.readBigEndian!{u32}(source, offset)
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
        let size  = Math.readBigEndian!{u64}(buffer, deref offset)
        if size > buffer.count - start
        {
            fail InvalidFormatError{"PSD section exceeds the file"}
        }

        deref offset = start + size
        return buffer[start until start + size]
    }

    // Returns how the samples of a mask or of an extra channel are stored.
    mtd const maskLayout()->ColorLayout => {mode: .layout.depth == 1 ? cast(u16, ModeBitmap) : cast(u16, ModeGrayscale), depth: .layout.depth}

    // Reads the profile of a document in the color mode `mode` into `storage`. Without a usable one, inks filter the light evenly.
    func readInks(mode: u16, resources: [..] const u8, storage: *Icc.Transform)->bool
        where ends storage
    {
        if mode != ModeCmyk
        {
            return false
        }

        let bytes = findResource(resources, ProfileId)
        if not bytes
        {
            return false
        }

        deref storage = catch Icc.Transform.parse(bytes) { return false; }
        return storage.space == .Cmyk
    }

    // Reads the signed layer count of the document, which is zero for deeper samples.
    private mtd const layerCount(layerSection: [..] const u8)->s16
    {
        let start = .sizeBytes()
        if layerSection.count < start + 2
        {
            return 0
        }

        let size = .readSize(layerSection)
        return size >= 2 and size <= layerSection.count - start ? cast #bit(s16, Math.readBigEndian!{u16}(layerSection, start)) : 0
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
        if layerSection.count > start and .readSize(layerSection) <= layerSection.count - start
        {
            let tail  = start + .readSize(layerSection)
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

// Checks how the planes of a composite are stored, whose samples start at `offset`, and returns the ones that are inflated.
private func unpackComposite(header: *const Header, buffer: [..] const u8, offset: u64)->Array!{u8} fail
{
    if buffer.count - offset < 2
    {
        fail InvalidFormatError{"PSD composite compression is missing"}
    }

    let compression = Math.readBigEndian!{u16}(buffer, offset)
    let source      = buffer[offset + 2 to]
    let rowBytes    = header.layout.rowBytes(cast(u64, header.width))
    let rows        = cast(u64, header.height) * header.channels
    if rowBytes > Swag.U32.Max or rows > Swag.U64.Max / rowBytes
    {
        fail UnsupportedFormatError{"PSD composite is too large"}
    }

    switch compression
    {
    case CompressionPackBits:
        break

    case CompressionRaw:
        if rows * rowBytes > source.count
        {
            fail InvalidFormatError{"PSD raw composite is truncated"}
        }

    case CompressionZip, CompressionPredictedZip:
        return try inflatePlanes(source, rowBytes, rows, header.layout.depth, compression)

    default:
        fail UnsupportedFormatError{"PSD composite compression is not supported"}
    }

    return {}
}

// Opens every plane of a composite that [[unpackComposite]] accepted. `inflated` is what it returned.
private func openComposite(header: *const Header, buffer: [..] const u8, offset: u64, inflated: [..] const u8)->Array!{Plane} fail
    where result from buffer or inflated
{
    let source   = buffer[offset + 2 to]
    let rowBytes = header.layout.rowBytes(cast(u64, header.width))
    let height   = cast(u64, header.height)
    switch Math.readBigEndian!{u16}(buffer, offset)
    {
    case CompressionPackBits: return try packedPlanes(source, header.channels, height, header.big)
    case CompressionRaw:      return storedPlanes(source, header.channels, height * rowBytes, rowBytes)
    default: return storedPlanes(inflated, header.channels, height * rowBytes, rowBytes)
    }
}

// Returns `count` planes of `height` PackBits rows, whose sizes all come first in `source`.
private func packedPlanes(source: [..] const u8, count, height: u64, big: bool)->Array!{Plane} fail
    where result from source
{
    var result: #returntype
    var all:    Plane
    try all.openPacked(source, height * count, big)
    let tableRow = height * all.lengthSize
    for channel in count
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
        result.add(plane)
    }

    return result
}

// Returns `count` planes of `planeBytes` that follow each other in `data`.
private func storedPlanes(data: [..] const u8, count, planeBytes, rowBytes: u64)->Array!{Plane}
    where result from data
{
    var result: #returntype
    for plane in count
    {
        result.add({stored: data[plane * planeBytes until (plane + 1) * planeBytes], stride: rowBytes})
    }

    return result
}

// Checks the packed rows of the planes that the output does not store.
private func checkPlanes(planes: [..] Plane, height, rowBytes: u64) fail
{
    var scratch: Array!{u8}
    scratch.resizeUninitialized(rowBytes)
    for ref plane in planes
    {
        for y in height
        {
            discard try plane.readRow(y, scratch.toSlice())
        }
    }
}

// Decodes the picture that merges the layers of the document.
private func decodeComposite(buffer: [..] const u8, options: DecodeOptions)->Image fail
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
    if Header.readInks(header.layout.mode, resources, ref inks)
    {
        header.layout.inks = ref inks
    }

    let unpacked  = try unpackComposite(ref header, buffer, offset)
    var composite = try openComposite(ref header, buffer, offset, unpacked.toSlice())
    let planes    = composite.toSlice()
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

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"PSD - Adobe Photoshop Document", ".psd;.psb"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail => try decodeComposite(buffer, options)
}

// Adds a frame for each channel of the composite that its picture leaves out.
private func indexChannels(header: *const Header, inks: maybe *const Icc.Transform, resources: [..] const u8, hasAlpha: bool, options: DecodeOptions, info: *ImageSetInfo, sources: *Array!{FrameSource}) fail
    where ends info.frames
    where ends sources
{
    let first    = header.layout.colors()
    let count    = header.channels - first
    let channels = ChannelResources.find(resources)
    try options.checkFrameCount(info.frames.count + count)
    let format = try header.maskLayout().pixelFormat(false)
    for index in cast(u32, hasAlpha) until count
    {
        var frame: ImageFrameInfo
        frame.kind        = .Channel
        frame.width       = header.width
        frame.height      = header.height
        frame.pixelFormat = format
        frame.layer       = first + index
        if header.layout.mode == ModeMultichannel
        {
            frame.channelState = defaultInk(index)
        }

        channels.describe(index, inks, ref frame)
        info.frames.add(#move frame)
        sources.add({channel: first + index + 1})
    }
}

private impl Decoder
{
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
        let unpacked = try unpackComposite(ref .header, buffer, offset)
        var planes   = try openComposite(ref .header, buffer, offset, unpacked.toSlice())
        result.allocPixels()
        try layout.storeRows(ref result, planes[index until index + 1])
        return result
    }
}

impl IImageSetDecoder for Decoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
        where .bytes keeps buffer
        where .header keeps buffer
        where .layers keeps buffer
        where ends .inks
        where ends .layers
        where ends .sources
    {
        var probeOptions = options
        probeOptions.decodePixels = false
        let probe  = try decodeComposite(buffer, probeOptions)
        let header = try Header.parse(buffer)
        var result: #returntype
        result.frames.add({width: probe.width, height: probe.height, pixelFormat: probe.pixelFormat, name: String.from("Composite")})

        var offset = HeaderSize
        try skipSection(buffer, ref offset)
        let resources = try readSection(buffer, ref offset)
        .hasInks = Header.readInks(header.layout.mode, resources, ref .inks)
        let section = try header.readLayerSection(buffer, ref offset)
        var layers:  Array!{Layer}
        var sources: Array!{FrameSource}
        if section.count and header.layout.mode != ModeMultichannel
        {
            layers = try header.readDocument(section, options)
        }

        for ref layer, index in layers
        {
            if layer.info.width and layer.info.height
            {
                result.frames.add(layer.info)
                sources.add({cast(u32, index), 0})
            }

            for ref mask, maskIndex in layer.masks where mask.width != 0
            {
                result.frames.add(deref mask)
                sources.add({cast(u32, index), cast(u32, maskIndex) + 1})
            }
        }

        try indexChannels(ref header, .hasInks ? ref .inks : null, resources, probe.pixelFormat.hasAlpha(), options, ref result, ref sources)
        .layers  = #move layers
        .sources = #move sources
        .header  = header
        .bytes   = buffer
        return result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
    {
        if not index
        {
            return try decodeComposite(unwrap .bytes, options)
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
            return try layer.decodeMask(ref .header, source.mask - 1, options)
        }

        var header = .header
        if .hasInks
        {
            header.layout.inks = ref .inks
        }

        return try layer.decode(ref header, options)
    }
}
