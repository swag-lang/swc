#global internal

using Swag, Core

func renderCpu(width, height: s32, painter: *Painter)->Image
{
    var renderer: RenderCpu
    renderer.begin(width, height)
    let render: IRenderer = ref renderer
    expect render.draw(painter)
    render.end()
    return renderer.surfaceImage()
}

// Samples centered chroma with integer area weights, independently of the renderer's floats.
// Clamping repeats the plane's edge samples. A sample of a smaller plane covers two pixels, so the
// last one of an odd size goes past the picture.
func expectedChromaSample(plane: [..] const u8, stride: u64, planeWidth, planeHeight, width, height, x, y: s32)->u8
{
    let spanX = planeWidth < width ? planeWidth * 2 : width
    let spanY = planeHeight < height ? planeHeight * 2 : height
    let dx    = cast(s64, spanX) * 2
    let dy    = cast(s64, spanY) * 2
    let px    = Math.clamp((cast(s64, x) * 2 + 1) * planeWidth - spanX, 0, (planeWidth - 1) * dx)
    let py    = Math.clamp((cast(s64, y) * 2 + 1) * planeHeight - spanY, 0, (planeHeight - 1) * dy)
    let x0    = px / dx
    let y0    = py / dy
    let x1    = Math.min(x0 + 1, cast(s64, planeWidth - 1))
    let y1    = Math.min(y0 + 1, cast(s64, planeHeight - 1))
    let wx    = px % dx
    let wy    = py % dy

    let a   = cast(s64, plane[cast(u64, y0) * stride + cast(u64, x0)])
    let b   = cast(s64, plane[cast(u64, y0) * stride + cast(u64, x1)])
    let c   = cast(s64, plane[cast(u64, y1) * stride + cast(u64, x0)])
    let d   = cast(s64, plane[cast(u64, y1) * stride + cast(u64, x1)])
    let sum = (a * (dx - wx) + b * wx) * (dy - wy) +
              (c * (dx - wx) + d * wx) * wy
    let divisor = dx * dy
    return cast(u8, (sum + divisor / 2) / divisor)
}

private func testSourceRoot()->String
{
    let helpersDir = Path.directoryName(#curlocation.fileName)
    return unwrap Path.directoryName(helpersDir)
}

// A fixture is required even if its contents are expected to fail decoding.
func getTestFixturePath(fileName: string)->String
{
    let extension = Path.extension(fileName) orelse ""
    Swag.require(extension.count > 1)
    let path = Path.combine(testSourceRoot(), "fixtures", String.toLower(extension[1 to]), fileName)
    Swag.require(File.exists(path))
    return path
}

func makeTempImagePath(suffix: string, prefix = "swag_pixel_")->String
{
    var name: String = prefix
    name += Guid128.random().toString()
    name += suffix
    return Path.combine(Env.getSpecialDirectory(.Temp), name)
}

func makeTempBmpPath()->String  => makeTempImagePath(".bmp")
func makeTempTgaPath()->String  => makeTempImagePath(".tga")
func makeTempPngPath()->String  => makeTempImagePath(".png")
func makeTempGifPath()->String  => makeTempImagePath(".gif")
func makeTempTiffPath()->String => makeTempImagePath(".tif")
func makeTempIcoPath()->String  => makeTempImagePath(".ico")

func nnBytes(bytes: maybe [..] const u8)->[..] const u8 => unwrap bytes

func makeImage(width, height: s32, pf: PixelFormat, buffer: [..] const u8)->Image
{
    let expectedSize = cast(u64, (width * height * cast(s32, (pf.bitsPerPixel() >> 3))))
    Swag.require(buffer.count == expectedSize)
    return Image.create(width, height, pf, buffer)
}

func assertImage(img: Image, width, height: s32, pf: PixelFormat)
{
    Swag.require(img.isValid())
    Swag.require(img.width == width)
    Swag.require(img.height == height)
    Swag.require(img.pixelFormat == pf)
}

func assertPixel(img: Image, x, y: s32, expected: Color)
{
    let got = img.pixelColor(x, y)
    Swag.require(got.r == expected.r)
    Swag.require(got.g == expected.g)
    Swag.require(got.b == expected.b)
    Swag.require(got.a == expected.a)
}

func assertPixel(img: Image, x, y: s32, argb: u32)
{
    assertPixel(img, x, y, Color.fromArgb(argb))
}

// Signed area of one closed clipping contour, positive for one winding direction and negative for
// the other, so a solution's holes subtract themselves from its outers.
func contourArea(contour: Pixel.Clipper.ClipperPath)->f64
{
    let count = contour.count
    if count < 3
    {
        return 0
    }

    var total = 0.0_f64
    var prev  = count - 1
    for i in count
    {
        total += cast(f64, (contour[prev].x + contour[i].x)) * cast(f64, (contour[prev].y - contour[i].y))
        prev  = i
    }

    return total * 0.5
}

// Area of the region a clipping solution covers, whatever orientation the solver gave its contours.
func solutionArea(paths: Pixel.Clipper.ClipperPaths)->f64
{
    var total = 0.0_f64
    for path in paths
    {
        total += contourArea(path)
    }

    return Math.abs(total)
}

// An offscreen colored shape selects the two-matte reference for the same visible geometry.
func assertSvgMaskRaster(renderer: IRenderer, sampleTileSide: s32, ink: string)
{
    const Content = """

        <defs><clipPath id='c'><circle cx='46' cy='38' r='34'/></clipPath></defs>
        <g clip-path='url(#c)' fill='%' stroke='%' stroke-width='1.4'>
        <rect x='8' y='5' width='52' height='48' rx='5' fill-opacity='0.3'/>
        <circle cx='54' cy='40' r='25' fill-opacity='0.6'/>
        <path d='M4 68L82 7M9 10L84 64' fill='none' stroke-opacity='0.4'/>
        </g>

        """
    let content         = Format.toString(Content, ink, ink)
    let source          = Format.toString("<svg width='91' height='75'>%</svg>", content)
    let referenceSource = Format.toString("<svg width='91' height='75'>%<rect x='160' width='1' height='1' fill='red'/></svg>", content)
    let drawing         = expect Svg.Drawing.parse(source.toString())
    let reference       = expect Svg.Drawing.parse(referenceSource.toString())
    for samples in [1_u8, 2_u8, 4_u8, 8_u8]
    {
        var image    = drawing.rasterizeWithSampleTileSide(renderer, 91, 75, samples, sampleTileSide)
        var expected = reference.rasterizeWithSampleTileSide(renderer, 91, 75, samples, sampleTileSide)
        #static if #os == Swag.TargetOs.Windows
        {
            if renderer is RenderOgl as ogl where expect ogl.recoverLostDevice()
            {
                image    = drawing.rasterizeWithSampleTileSide(renderer, 91, 75, samples, sampleTileSide)
                expected = reference.rasterizeWithSampleTileSide(renderer, 91, 75, samples, sampleTileSide)
                Swag.require(not expect ogl.recoverLostDevice(), "OpenGL device reset again during SVG mask rendering")
            }
        }

        Swag.require(image.isValid() and expected.isValid())
        Swag.require(image.pixels.count == expected.pixels.count)
        for value, index in image.pixels
        {
            Swag.require(value == expected.pixels[index], Format.toString("SVG % mask differs at sample count %, byte %. Got %, expected %.", ink, samples, index, value, expected.pixels[index]))
        }
    }
}

// Reuse the existing font fixture. The second copy declares style traits in head.macStyle;
// its weight and italic trait make selection observable without adding another font binary.
func makeTypeFaceCollection(secondWeight: u16 = 400, secondItalic: bool = false)->Array!{u8}
{
    func read32(bytes: *Array!{u8}, offset: u64)->u32 => cast(u32, bytes[offset]) << 24 |
                                                         cast(u32, bytes[offset + 1]) << 16 |
                                                         cast(u32, bytes[offset + 2]) << 8 |
                                                         bytes[offset + 3]

    func write32(bytes: *Array!{u8}, offset: u64, value: u32)
    {
        for index in 4
        {
            bytes[offset + index] = cast(u8, (value >> ((3 - index) * 8)) & 255)
        }
    }

    let source = expect File.readAllBytes(getTestFixturePath("segoeui.ttf"))
    var bytes: Array!{u8}
    bytes.resize(20)
    write32(ref bytes, 0, 0x74746366)
    write32(ref bytes, 4, 0x00010000)
    write32(ref bytes, 8, 2)
    for index in 2
    {
        bytes.resize((bytes.count + 3) & ~3_u64)
        let offset = cast(u32, bytes.count)
        write32(ref bytes, 12 + index * 4, offset)
        bytes.add(source.toSlice())
        let tables    = cast(u32, bytes[offset + 4]) << 8 | bytes[offset + 5]
        var foundHead = false
        for table in tables
        {
            let record = cast(u64, offset) + 12 + table * 16
            let target = read32(ref bytes, record + 8) + offset
            write32(ref bytes, record + 8, target)
            if read32(ref bytes, record) == 0x68656164
            {
                bytes[target + 44] = 0
                bytes[target + 45] = cast(u8, index)
                if index == 1 and secondItalic
                {
                    bytes[target + 45] |= 2
                }

                foundHead = true
            }
            else if index == 1 and read32(ref bytes, record) == 0x4F532F32
            {
                bytes[target + 4] = cast(u8, secondWeight >> 8)
                bytes[target + 5] = cast(u8, secondWeight & 255)
            }
        }

        Swag.require(foundHead)
    }

    return bytes
}

// Reuse our own fixture's outlines with a deliberately small Unicode map. No test depends
// on an optional installed font. The supplementary rune deliberately maps to V so a mistaken
// cross-face A/V kerning lookup is observable, independently of any system font's coverage.
func makeFallbackTestBytes(symbols: bool)->Array!{u8} fail
{
    let original = try TypeFace.load(getTestFixturePath("segoeui.ttf"))
    var bytes    = try File.readAllBytes(getTestFixturePath("segoeui.ttf"))
    var reader   = ByteStream.openRead(bytes.toSlice())
    reader.setPosition(4)
    let tables            = try reader.readBigEndian!{u16}()
    var directory         = 0_u64
    var horizontalMetrics = 0_u32
    for index in tables
    {
        let offset = 12 + cast(u64, index) * 16
        reader.setPosition(offset)
        let tag = try reader.readBigEndian!{u32}()
        if tag == 0x636D6170
        {
            directory = offset
        }
        else if tag == 0x68686561
        {
            reader.setPosition(offset + 8)
            horizontalMetrics = try reader.readBigEndian!{u32}()
        }
    }

    Swag.require(directory != 0)

    let offset = bytes.count
    var writer = ByteStream.openWrite(ref bytes)
    writer.setPosition(offset)
    writer.writeBigEndian(0_u16)
    writer.writeBigEndian(1_u16)
    writer.writeBigEndian(3_u16)
    writer.writeBigEndian(10_u16)
    writer.writeBigEndian(12_u32)
    writer.writeBigEndian(12_u16)
    writer.writeBigEndian(0_u16)
    let count = symbols ? 5_u32 : 3_u32
    writer.writeBigEndian(16_u32 + count * 12)
    writer.writeBigEndian(0_u32)
    writer.writeBigEndian(count)
    const codes = [' '_rune, 'A'_rune, 'V'_rune, '\u2192'_rune, '\U0001F680'_rune]
    for index in count
    {
        let code  = codes[index]
        let glyph = original.face.glyphIndex(code == '\U0001F680'_rune ? 'V'_rune : code)
        Swag.require(glyph != 0)
        writer.writeBigEndian(cast(u32, code))
        writer.writeBigEndian(cast(u32, code))
        writer.writeBigEndian(glyph)
    }

    let length = bytes.count - offset
    writer.setPosition(directory + 8)
    writer.writeBigEndian(cast(u32, offset))
    writer.writeBigEndian(cast(u32, length))
    if not symbols
    {
        // Make a short primary line box: fallback ink must still fit, and drawing a fallback
        // face explicitly needs a different top coordinate to retain the primary baseline.
        Swag.require(horizontalMetrics != 0)
        writer.setPosition(horizontalMetrics + 4)
        writer.writeBigEndian(800_u16)
        writer.writeBigEndian(0xFF9C_u16)     // Signed descender: -100 font units.
    }

    return bytes
}

func fallbackTestFace(symbols: bool)->*const TypeFace fail
{
    let bytes = try makeFallbackTestBytes(symbols)
    return try TypeFace.create(symbols ? "pixel-fallback-symbol-fixture" : "pixel-fallback-primary-fixture", bytes.toSlice())
}

// Writes a copy of the font fixture with its own names, and a Japanese family name when one is given.
func makeNamedFontFile(family, style, typographicFamily, typographicStyle: string, weight: u16, localizedFamily = "")->String
{
    func read32(bytes: *Array!{u8}, offset: u64)->u32 => cast(u32, bytes[offset]) << 24 |
                                                         cast(u32, bytes[offset + 1]) << 16 |
                                                         cast(u32, bytes[offset + 2]) << 8 |
                                                         bytes[offset + 3]

    func write16(bytes: *Array!{u8}, offset: u64, value: u16)
    {
        bytes[offset]     = cast(u8, value >> 8)
        bytes[offset + 1] = cast(u8, value & 255)
    }

    func write32(bytes: *Array!{u8}, offset: u64, value: u32)
    {
        for index in 4
        {
            bytes[offset + index] = cast(u8, (value >> ((3 - index) * 8)) & 255)
        }
    }

    var names: Array!{u8}
    const Ids       = [1_u16, 2, 16, 17, 1]
    const Languages = [0x409_u16, 0x409, 0x409, 0x409, 0x411]
    const Strings   = 6 + Ids.count * 12
    names.resize(Strings)
    write16(ref names, 2, cast(u16, Ids.count))
    write16(ref names, 4, cast(u16, Strings))
    for text, index in [family, style, typographicFamily, typographicStyle, localizedFamily]
    {
        let record = 6 + index * 12
        write16(ref names, record, 3)
        write16(ref names, record + 2, 1)
        write16(ref names, record + 4, Languages[index])
        write16(ref names, record + 6, Ids[index])
        let units = Utf16.fromUtf8(text)
        write16(ref names, record + 8, cast(u16, units.count * 2))
        write16(ref names, record + 10, cast(u16, names.count - Strings))
        for unit in units
        {
            names.add(cast(u8, unit >> 8))
            names.add(cast(u8, unit & 255))
        }
    }

    var bytes      = expect File.readAllBytes(getTestFixturePath("segoeui.ttf"))
    let tableCount = cast(u32, bytes[4]) << 8 | bytes[5]
    var foundNames, foundWeight: bool
    for table in tableCount
    {
        let record = 12_u64 + table * 16
        let offset = read32(ref bytes, record + 8)
        let tag    = read32(ref bytes, record)
        if tag == 0x6E616D65
        {
            write32(ref bytes, record + 8, cast(u32, bytes.count))
            write32(ref bytes, record + 12, cast(u32, names.count))
            bytes.add(names.toSlice())
            foundNames = true
        }
        else if tag == 0x4F532F32
        {
            write16(ref bytes, offset + 4, weight)
            foundWeight = true
        }
    }

    Swag.require(foundNames and foundWeight)
    let path = makeTempImagePath(".ttf")
    discard expect File.writeAllBytes(path, bytes.toSlice())
    return path
}
