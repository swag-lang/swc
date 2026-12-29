#global public
#global namespace Cook.VirtualTexture

using Core, Core.Math, Core.Errors

// Maximum number of useful texels along a page axis.
const PageTexels = 128_u32

// How a virtual texture's channels are interpreted when preparing its mipmaps and pages.
enum Usage: u32
{
    Data        // Linear RGBA data.
    Color       // sRGB color, with alpha filtered independently in linear space.
    Scalar      // Linear data taken from red when stored in a single channel.
    Alpha       // Linear coverage taken from alpha when stored in a single channel.
    Normal      // Linear XYZ samples, with a second BC4 plane when using BC5.
}

// The encoding and addressing of one virtual texture.
struct Options
{
    public
    {
        format: TextureFormat = .Rgba8    // Linear storage format. Color usage identifies sRGB samples.
        usage:  Usage         = .Data    // Interpretation of the source channels.
        wrapS:  TextureWrap   = .Repeat  // How gutters extend across the left and right edges.
        wrapT:  TextureWrap   = .Repeat  // How gutters extend across the top and bottom edges.
        gutter: u32           = 8        // Texels at each side. The supported widths are 0, 4, 8, 12 and 16.
    }
}

// Addresses a page within a full mip chain.
struct Coord
{
    public
    {
        mip: u32    // Level zero is the finest.
        x:   u32    // Page column from the left.
        y:   u32    // Page row from the top.
    }
}

// Gives the useful and stored extents of a page.
struct Extent
{
    public
    {
        width:        u32    // Useful columns from the left gutter.
        height:       u32    // Useful rows from the top gutter.
        storedWidth:  u32    // Columns including gutters, unused edge texels and block alignment.
        storedHeight: u32    // Rows including gutters, unused edge texels and block alignment.
    }
}

// Describes a virtual texture pack without reading any page payloads.
#[Swag.Opaque]
struct Layout
{
    textureWidth:  u32
    textureHeight: u32
    settings:      Options
}

impl Layout
{
    // Returns the width in texels of level zero.
    mtd const width()->u32 => .textureWidth

    // Returns the height in texels of level zero.
    mtd const height()->u32 => .textureHeight

    // Returns the storage options recorded in the pack.
    mtd const options()->Options => .settings

    // Returns the number of levels down to one texel.
    mtd const levels()->u32 => TextureCook.levelCountOf(.textureWidth, .textureHeight)

    // Returns the first level whose useful texels fit in a single page.
    mtd const tailMip()->u32
    {
        var size = Math.max(.textureWidth, .textureHeight)
        var mip  = 0_u32
        while size > PageTexels
        {
            size >>= 1
            mip  += 1
        }

        return mip
    }

    // Returns the page extents, failing with [[Core.Errors.BadParameterError]] for an invalid coordinate.
    mtd const extent(coord: Coord)->Extent fail
    {
        if coord.mip >= .levels()
        {
            fail BadParameterError{"virtual texture mip is outside the chain"}
        }

        let {width, height} = .mipSize(coord.mip)
        if coord.x >= pagesAlong(width) or coord.y >= pagesAlong(height)
        {
            fail BadParameterError{"virtual texture page is outside its mip"}
        }

        return {Math.min(PageTexels, width - coord.x * PageTexels),
                Math.min(PageTexels, height - coord.y * PageTexels),
                storedAxis(width, .settings.gutter), storedAxis(height, .settings.gutter)}
    }

    private mtd const mipSize(mip: u32)->struct {width, height: u32}
    {
        return {Math.max(.textureWidth >> mip, 1), Math.max(.textureHeight >> mip, 1)}
    }
}

// Holds an independently decoded page and the coordinates of the level it came from.
struct Page
{
    public
    {
        coord:  Coord        // The resolved page, possibly coarser than requested.
        extent: Extent       // The resolved page's useful and stored extents.
        bytes:  Array!{u8}   // Owned GPU upload bytes, starting at the top row.
    }
}

private const Producer = 0x3130584554565250_u64 // PRVTEX01
private const Section = 1_u32
private const Version = 1_u32
private const FirstPage = "page/0/0/0"

private struct Header
{
    version: u32
    width:   u32
    height:  u32
    options: Options
}

#assert(#sizeof(Header) == 32)

// Writes the full mip chain of the image as independently readable page resources at path.
//
// The destination is published atomically once all pages have been written. The key identifies
// this cook to applications and is recorded in the container. The source must have decoded
// pixels. Rows and page coordinates start at the top in the pack. Pages at each mip share a
// storage extent, rounded up to a multiple of four. The coarse levels can each be read in one
// page. GPU upload bytes use RGBA8, R8, BC1, BC4, BC5 plus BC4, or BC7 according to the options.
//
// R8 and BC4 require scalar or alpha usage. BC1 requires color usage, and BC5 requires
// normal usage. When using BC5, the XY blocks precede the Z blocks. The raw and BC7 RGBA
// encodings keep alpha in the fourth channel. Color usage expects sRGB source samples.
//
// For example, cook a color texture with the default repeat policy and open its
// coarse level through the regular pack source.
//
// ```swag
// let image = try Pixel.Image.load("atlas.png")
// try Prism.Cook.VirtualTexture.cook("atlas.swagpack", ref image, {usage: .Color})
// let index = try Prism.Streaming.Pack.Index.load("atlas.swagpack")
// let layout = try Prism.Cook.VirtualTexture.describe(ref index)
// var files = Prism.Streaming.FileSource.create()
// var source: Prism.Streaming.Pack.Source
// source.open(index, "atlas.swagpack", ref files)
// let coarse = try Prism.Cook.VirtualTexture.readPage(ref source, {layout.tailMip(), 0, 0})
// ```
func cook(path: string, image: *const Pixel.Image, options: Options = {}, key = 0_u64) fail
{
    if not validOptions(options)
    {
        fail BadParameterError{"invalid virtual texture storage options"}
    }

    let limits = Pixel.DecodeOptions{}
    try limits.checkImage(image.width, image.height, .RGBA8)
    if not image.pixels.count
    {
        fail BadParameterError{"a virtual texture requires decoded pixels"}
    }

    var source = image
    var filtered: Pixel.Image
    if image.pixelFormat != .RGBA8
    {
        filtered = image.convertedSamplesTo(.RGBA8)
        source   = ref filtered
    }

    let layout = Layout{cast(u32, image.width), cast(u32, image.height), options}
    let header = Header{Version, layout.width(), layout.height(), options}
    var descriptor: Array!{u8}
    Streaming.Pack.appendRaw(ref descriptor, header)

    var writer = try Streaming.Pack.SequentialWriter.create(path)
    var page: Pixel.Image
    var bytes: Array!{u8}
    let count = layout.levels()
    for mip in count
    {
        let width  = cast(u32, source.width)
        let height = cast(u32, source.height)
        let storedWidth  = storedAxis(width, options.gutter)
        let storedHeight = storedAxis(height, options.gutter)
        if page.width != cast(s32, storedWidth) or page.height != cast(s32, storedHeight)
        {
            page = Pixel.Image.create(cast(s32, storedWidth), cast(s32, storedHeight), .RGBA8)
        }

        for y in pagesAlong(height)
        {
            for x in pagesAlong(width)
            {
                let coord = Coord{mip, x, y}
                fillPage(ref page, source, coord, options)
                try encodePage(ref bytes, ref page, options)
                let name = resourceName(coord)
                try writer.add(Section, name.toString(), bytes.toSlice(),
                               mip == 0 and x == 0 and y == 0 ? descriptor.toSlice() : [])
            }
        }

        if mip + 1 < count
        {
            filtered = halveTextureLevel(source, options.usage == .Color)
            source   = ref filtered
        }
    }

    try writer.publish(Producer, key)
}

// Returns the pack resource name of a page for use with [[Prism.Streaming.Pack.Source]].
func resourceName(coord: Coord)->String => Format.toString("page/%/%/%", coord.mip, coord.x, coord.y)

// Reads and validates the virtual texture metadata from a parsed pack index.
//
// Fails with [[Core.Errors.InvalidFormatError]] for a different kind of pack or malformed
// metadata, or [[Core.Errors.UnsupportedFormatError]] for an unknown page layout.
func describe(index: *const Streaming.Pack.Index)->Layout fail
{
    if index.producer != Producer
    {
        fail InvalidFormatError{"the pack does not hold a virtual texture"}
    }

    let first = index.find(FirstPage)
    if first == Streaming.Pack.NoResource or index.resourceKind(first) != Section
    {
        fail InvalidFormatError{"the virtual texture has no base page"}
    }

    let bytes = index.descriptor(first)
    if bytes.count != #sizeof(Header)
    {
        fail InvalidFormatError{"the virtual texture descriptor has the wrong size"}
    }

    let header = Streaming.Pack.readRaw!{Header}(bytes, 0)
    if header.version != Version
    {
        fail UnsupportedFormatError{"the virtual texture has another page layout"}
    }

    if header.width > Swag.S32.Max or header.height > Swag.S32.Max or not validOptions(header.options)
    {
        fail InvalidFormatError{"invalid virtual texture descriptor"}
    }


    let limits = Pixel.DecodeOptions{}
    try limits.checkImage(cast(s32, header.width), cast(s32, header.height), .RGBA8)
    return {header.width, header.height, header.options}
}

// Reads a page synchronously, trying its parent when the resource is missing or damaged.
//
// The coordinate must be within the texture. A fallback returns its actual coordinate and extent.
// For nonblocking reads, give the resource name, offset zero and its bytes from the pack
// index to [[Prism.Streaming.Loader]] through the same pack source.
func readPage(source: *Streaming.Pack.Source, coord: Coord)->Page fail
{
    let index   = source.packIndex()
    let layout  = try describe(index)
    let options = layout.options()
    var resolved = coord
    for
    {
        let extent = try layout.extent(resolved)
        let name   = resourceName(resolved)
        let last   = resolved.mip + 1 == layout.levels()
        if pageResourceSize(index, name.toString(), extent, options.format)
        {
            if last
            {
                return {resolved, extent, try source.readResource(name.toString())}
            }

            var bytes = catch source.readResource(name.toString()) orelse Array!{u8}{}
            if bytes.count
            {
                return {resolved, extent, #move bytes}
            }
        }

        if last
        {
            fail InvalidFormatError{"the virtual texture has no readable ancestor page"}
        }

        let {width, height} = layout.mipSize(resolved.mip + 1)
        // The last fine page of an odd extent can extend beyond the final parent page's grid.
        resolved = {resolved.mip + 1, Math.min(resolved.x >> 1, pagesAlong(width) - 1),
                    Math.min(resolved.y >> 1, pagesAlong(height) - 1)}
    }
}

internal func pageResourceSize(index: *const Streaming.Pack.Index, name: string, extent: Extent, format: TextureFormat)->u64
{
    let id = index.find(name)
    let size = pageBytes(extent, format)
    return id != Streaming.Pack.NoResource and index.resourceKind(id) == Section and index.resourceSize(id) == size ? size : 0
}

private func validOptions(options: Options)->bool
{
    if options.gutter > 16 or options.gutter % 4 or
       cast(u32, options.usage) > cast(u32, Usage.Normal) or
       cast(u32, options.wrapS) > cast(u32, TextureWrap.MirroredRepeat) or
       cast(u32, options.wrapT) > cast(u32, TextureWrap.MirroredRepeat)
    {
        return false
    }

    switch options.format
    {
    case .Rgba8, .Bc7: return true
    case .R8, .Bc4:    return options.usage == .Scalar or options.usage == .Alpha
    case .Bc1:        return options.usage == .Color
    case .Bc5:        return options.usage == .Normal
    default:          return false
    }
}

private func pagesAlong(size: u32)->u32 => (size - 1) / PageTexels + 1

private func storedAxis(size, gutter: u32)->u32 => (Math.min(size, PageTexels) + 2 * gutter + 3) & ~3_u32

private func pageBytes(extent: Extent, format: TextureFormat)->u64
{
    let texels = cast(u64, extent.storedWidth) * extent.storedHeight
    switch format
    {
    case .Rgba8: return texels * 4
    case .Bc1, .Bc4: return texels / 2
    case .Bc5: return texels + texels / 2
    default: return texels
    }
}

private func wrapped(at: s64, size: s64, wrap: TextureWrap)->s64
{
    if wrap == .ClampToEdge
    {
        return Math.clamp(at, 0, size - 1)
    }

    let period = wrap == .Repeat ? size : size * 2
    let index  = at % period
    let offset = index < 0 ? index + period : index
    return offset < size ? offset : period - 1 - offset
}

private func fillPage(page: *Pixel.Image, image: *const Pixel.Image, coord: Coord, options: Options)
{
    let left = cast(s64, coord.x) * PageTexels - cast(s64, options.gutter)
    let top  = cast(s64, coord.y) * PageTexels - cast(s64, options.gutter)
    let src  = cast([*] const u32, image.pixels.storage())
    let dst  = cast([*] u32, page.pixels.storage())
    var columns: [PageTexels + 32] u64
    for x in cast(u64, page.width)
    {
        columns[x] = cast(u64, wrapped(left + cast(s64, x), image.width, options.wrapS))
    }

    for y in cast(u64, page.height)
    {
        // Both Image buffers count rows bottom first.
        let row    = cast(u64, image.height - 1 - wrapped(top + cast(s64, y), image.height, options.wrapT))
        let input  = src + row * cast(u64, image.width)
        let output = dst + (cast(u64, page.height) - 1 - y) * cast(u64, page.width)
        for x in cast(u64, page.width)
        {
            output[x] = input[columns[x]]
        }
    }
}

private func encodePage(bytes: *Array!{u8}, page: *Pixel.Image, options: Options) fail
{
    if options.format == .Bc5
    {
        deref bytes = try Pixel.CompressedTextureSource.encodeNormalPlanes(deref page)
        return
    }

    if options.format.isCompressed()
    {
        if options.format == .Bc4 and options.usage == .Alpha
        {
            for texel in page.pixels.count / 4
            {
                page.pixels[texel * 4] = page.pixels[texel * 4 + 3]
            }
        }

        let format = options.format == .Bc1 ? Pixel.CompressedTextureFormat.BC1 :
                     (options.format == .Bc4 ? Pixel.CompressedTextureFormat.BC4 : Pixel.CompressedTextureFormat.BC7)
        let encoded = try Pixel.CompressedTextureSource.encode(deref page, format)
        bytes.clear()
        bytes.add(encoded.data())
        return
    }

    let pitch = cast(u64, page.width) * 4
    let rows  = cast(u64, page.height)
    if options.format == .R8
    {
        let stride = cast(u64, page.width)
        let channel = options.usage == .Alpha ? 3_u64 : 0_u64
        bytes.resize(stride * rows)
        for y in rows
        {
            let at = (rows - 1 - y) * pitch + channel
            for x in stride
            {
                (deref bytes)[y * stride + x] = page.pixels[at + x * 4]
            }
        }

        return
    }

    bytes.resize(rows * pitch)
    for y in rows
    {
        Memory.copy(bytes.storage() + y * pitch, page.pixels.storage() + (rows - 1 - y) * pitch, pitch)
    }
}
