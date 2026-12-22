using Swag, Core

func assertNearByte(value, expected: u8, tolerance: u8)
{
    let diff = Math.abs(cast(s32, value) - cast(s32, expected))
    Swag.require(diff <= tolerance)
}

func assertJpgPixelNear(img: Image, b, g, r: u8, tolerance: u8)
{
    Swag.require(img.isValid())
    Swag.require(img.pixels.buffer != null)
    assertNearByte(img.pixels.buffer[0], b, tolerance)
    assertNearByte(img.pixels.buffer[1], g, tolerance)
    assertNearByte(img.pixels.buffer[2], r, tolerance)
}

func assertLoadedJpg(fileName: string, width, height: s32, b, g, r: u8)
{
    let img = expect Image.load(getTestFixturePath(fileName))
    Swag.require(img.isValid())
    Swag.require(img.width == width)
    Swag.require(img.height == height)
    Swag.require(img.pixelFormat == .BGR8)
    Swag.require(img.bitsPerPixel == 24)
    Swag.require(img.bytesPerPixel == 3)
    Swag.require(img.pixels.count == cast(u64, width) * cast(u64, height) * 3)
    assertJpgPixelNear(img, b, g, r, 8_u8)
}

// Direct RGB output keeps the existing JPEG colours and reuses matching pixel storage.
#test
{
    for name in ["gray.jpg", "h1v1.jpg", "h2v1.jpg", "h2v2.jpg", "restart-sequential.jpg", "restart-progressive.jpg",
                 "sampling-thirds.jpg", "progh1v1.jpg", "cmyk.jpg", "ycck-odd-grid.jpg"]
    {
        let input    = expect File.readAllBytes(getTestFixturePath(name))
        let expected = (expect Image.decode(name, input.toSlice())).convertedTo(.RGB8)
        var actual: Image
        expect Jpg.decodeRgbInto(ref actual, input.toSlice(), expected.width, expected.height)
        Swag.require(actual.isValid() and actual.pixelFormat == .RGB8)
        Swag.require(Memory.compare(actual.pixels.storage(), expected.pixels.storage(), actual.byteCount) == 0)
        let pixels = actual.pixels.buffer
        expect Jpg.decodeRgbInto(ref actual, input.toSlice())
        Swag.require(actual.pixels.buffer == pixels)

        var errorOutcome: Swag.Error
        catch { try Jpg.decodeRgbInto(ref actual, input.toSlice(), expected.width + 1, expected.height) } into errorOutcome
        Swag.require(errorOutcome.value() is InvalidFormatError)
        Swag.require(actual.pixels.buffer == pixels)
        Swag.require(Memory.compare(actual.pixels.storage(), expected.pixels.storage(), actual.byteCount) == 0)

        if name == "h1v1.jpg"
        {
            Swag.require(input.count <= actual.byteCount)
            Memory.copy(actual.pixels.storage(), input.storage(), input.count)
            let overlapping = actual.pixels.toSlice()[until input.count]
            expect Jpg.decodeRgbInto(ref actual, overlapping)
            Swag.require(actual.pixels.buffer != pixels)
            Swag.require(Memory.compare(actual.pixels.storage(), expected.pixels.storage(), actual.byteCount) == 0)
        }
    }
}

func assertJpgHasMarker(bytes: [..] const u8, marker: u8)
{
    for i in bytes.count - 1
    {
        if bytes[i] == 0xFF and bytes[i + 1] == marker
        {
            return
        }
    }

    Swag.require(false)
}

func addAdobeRgbMarker(encoded: [..] const u8)->Array!{u8}
{
    Swag.require(encoded.count >= 2)
    Swag.require(encoded[0] == 0xFF and encoded[1] == 0xD8)

    const app14: [16] u8 = [
        0xFF, 0xEE, 0, 14,
        'A', 'd', 'o', 'b', 'e',
        0, 100,
        0, 0,
        0, 0,
        0]

    var result: ConcatBuffer
    result.addBytes(encoded[until 2])
    result.addBytes(app14)
    result.addBytes(encoded[2 to])
    return result.toArray()
}

func fillSolidImage(img: *Image, b, g, r, a: u8)
{
    var pix = img.pixels.storage()
    for img.width * img.height
    {
        switch img.pixelFormat
        {
        case .BGR8:
            pix[0] = b
            pix[1] = g
            pix[2] = r

        case .RGB8:
            pix[0] = r
            pix[1] = g
            pix[2] = b

        case .BGRA8:
            pix[0] = b
            pix[1] = g
            pix[2] = r
            pix[3] = a

        case .RGBA8:
            pix[0] = r
            pix[1] = g
            pix[2] = b
            pix[3] = a

        default:
            break
        }

        pix += img.bytesPerPixel
    }
}

func assertEncodedJpgRoundtrip(src: Image, expectedB, expectedG, expectedR: u8, tolerance: u8, quality: u8 = 100_u8)
{
    var opt: Jpg.EncodeOptions
    opt.quality = quality

    let cb    = expect src.encode("memory.jpg", opt)
    let bytes = nnBytes(cb.toSlice())
    Swag.require(bytes.count > 20)
    Swag.require(bytes[0] == 0xFF and bytes[1] == 0xD8)
    Swag.require(bytes[bytes.count - 2] == 0xFF and bytes[bytes.count - 1] == 0xD9)
    assertJpgHasMarker(bytes, 0xDB_u8)
    assertJpgHasMarker(bytes, 0xC0_u8)
    assertJpgHasMarker(bytes, 0xC4_u8)
    assertJpgHasMarker(bytes, 0xDA_u8)

    let img = expect Image.decode("encoded.jpg", bytes, {})
    Swag.require(img.width == src.width)
    Swag.require(img.height == src.height)
    Swag.require(img.pixelFormat == .BGR8)
    Swag.require(img.pixels.count == cast(u64, src.width) * cast(u64, src.height) * 3)
    assertJpgPixelNear(img, expectedB, expectedG, expectedR, tolerance)
}

// Flat color blocks round to the nearest JPEG samples, including the chroma endpoints.
#test
{
    const Colors: [4, 3] u8 = [[24, 96, 180], [19, 81, 167], [255, 0, 0], [0, 0, 255]]
    var source = Image.create(9, 7, .RGB8)
    for index in 4_u64
    {
        let blue  = Colors[index, 0]
        let green = Colors[index, 1]
        let red   = Colors[index, 2]
        fillSolidImage(ref source, blue, green, red, 255)
        assertEncodedJpgRoundtrip(source, blue, green, red, 1)
    }
}

// The decoder registry accepts JPEG aliases, including stereoscopic JPEG containers.
#test
{
    let bytes     = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    let reference = expect Image.decode("photo.jpg", bytes.toSlice())
    for name in ["photo.jpeg", "photo.JPE", "photo.jfif", "photo.jif", "photo.jfi", "photo.JPS", "photo.PJP", "photo.pjpeg"]
    {
        Swag.require(Jpg.matchesFileName(name) and Image.canLoad(name))
        var reader = expect ImageReader.decode(name, bytes.toSlice())
        Swag.require(reader.info.frames.count == 1)
        let image = expect reader.read(0)
        Swag.require(image.width == reference.width and image.height == reference.height)
        Swag.require(image.pixelFormat == reference.pixelFormat and image.byteCount == reference.byteCount)
        Swag.require(Memory.compare(image.pixels.storage(), reference.pixels.storage(), reference.byteCount) == 0)
    }

    Swag.require(not Jpg.matchesFileName("photo.jxl"))
    Swag.require(not Image.canLoad("photo.unsupported"))
    Swag.require(not Image.canSave("photo.jps"))
    Swag.require(Image.canSave("photo.jpg"))
    Swag.require(Image.canSave("photo.jpeg"))
    for extension in ["jpe", "jfif", "pjp", "pjpeg"]
    {
        Swag.require(Image.canSave(Format.toString("photo.%", extension).toString()))
    }
}

// Every advertised JPEG encoder alias writes bytes that decode through the same suffix.
#test
{
    var source = Image.create(9, 7, .RGB8)
    fillSolidImage(ref source, 24, 96, 180, 255)
    for extension in ["jpe", "jfif", "pjp", "pjpeg"]
    {
        let name  = Format.toString("photo.%", extension).toString()
        let bytes = nnBytes((expect source.encode(name)).toSlice())
        Swag.require(bytes.count > 4 and bytes[0] == 0xFF and bytes[1] == 0xD8)
        Swag.require(bytes[bytes.count - 2] == 0xFF and bytes[bytes.count - 1] == 0xD9)
        let decoded = expect Image.decode(name, bytes, {})
        Swag.require(decoded.width == source.width and decoded.height == source.height)
        Swag.require(decoded.pixelFormat == .BGR8)
        assertJpgPixelNear(decoded, 24, 96, 180, 1)
    }
}

// Load real baseline JPEG fixtures with different sampling layouts.
#test
{
    assertLoadedJpg("h1v1.jpg", 660, 441, 201_u8, 205_u8, 194_u8)
    assertLoadedJpg("h2v1.jpg", 660, 441, 112_u8, 122_u8, 109_u8)
    assertLoadedJpg("h2v2.jpg", 1024, 768, 30_u8, 26_u8, 25_u8)
}

// Cb has the widest sampling grid and Cr the tallest. Both axes use ratios of three.
#test
{
    let image = expect Image.load(getTestFixturePath("sampling-thirds.jpg"))
    Swag.require(image.width == 43 and image.height == 35 and image.pixelFormat == .BGR8)
    Swag.require(Hash.Crc64.compute(image.pixels.toSlice()) == 14265801161445841991_u64)
}

// Encode sampling-thirds.jpg with ImageMagick at quality 86 using progressive scans
// and sampling factors 1x1, 3x1, and 1x3. The odd dimensions leave padded MCU blocks.
#test
{
    let image = expect Image.load(getTestFixturePath("sampling-thirds-progressive.jpg"))
    Swag.require(image.width == 43 and image.height == 35 and image.pixelFormat == .BGR8)
    Swag.require(Hash.Crc64.compute(image.pixels.toSlice()) == 16640517855835253306_u64)
}

// Pillow 12.3.0 baseline JPEG of one gray sample at 128, saved at quality 77.
// The short scan reaches the end of the input window during marker lookahead.
#test
{
    let image = expect Image.load(getTestFixturePath("pillow-gray-1x1.jpg"))
    Swag.require(image.width == 1 and image.height == 1 and image.pixelFormat == .BGR8)
    assertJpgPixelNear(image, 128, 128, 128, 0)
}

// Load grayscale-like, progressive, and larger JPEG fixtures.
#test
{
    assertLoadedJpg("gray.jpg", 660, 441, 202_u8, 202_u8, 202_u8)
    let gray = expect Image.load(getTestFixturePath("gray.jpg"))
    for pixel in cast(u64, gray.width) * cast(u64, gray.height)
    {
        let offset = pixel * 3
        Swag.require(gray.pixels.storage()[offset] == gray.pixels.storage()[offset + 1])
        Swag.require(gray.pixels.storage()[offset] == gray.pixels.storage()[offset + 2])
    }

    assertLoadedJpg("progh1v1.jpg", 660, 441, 202_u8, 206_u8, 195_u8)
    assertLoadedJpg("test-a.jpg", 1200, 704, 30_u8, 30_u8, 30_u8)
}

// Progressive scans may replace a Huffman table used by an earlier scan.
// The fixture is a 13×11 grayscale pattern with samples (23*x + 17*y + 7*x*y) % 256,
// encoded by ImageMagick at quality 87 with progressive scans and stripped metadata.
#test
{
    let image = expect Image.load(getTestFixturePath("progressive-huffman-redefine.jpg"))
    Swag.require(image.width == 13 and image.height == 11 and image.pixelFormat == .BGR8)
    Swag.require(Hash.Crc64.compute(image.pixels.toSlice()) == 15585297770857937225_u64)
}

// Compact rows match expanded output for baseline and progressive single-component JPEGs.
#test
{
    let options = DecodeOptions{keepJpegGrayscale: true}
    for name in ["gray.jpg", "pillow-gray-1x1.jpg", "progressive-huffman-redefine.jpg"]
    {
        let expected = expect Image.load(getTestFixturePath(name))
        let actual   = expect Image.load(getTestFixturePath(name), options)
        Swag.require(actual.isValid() and actual.pixelFormat == .Gray8)
        Swag.require(actual.width == expected.width and actual.height == expected.height)
        for index in actual.byteCount
        {
            Swag.require(actual.pixels.storage()[index] == expected.pixels.storage()[index * 3])
        }
    }

    let rgb = expect Image.load(getTestFixturePath("h1v1.jpg"), options)
    Swag.require(rgb.isValid() and rgb.pixelFormat == .BGR8)
}

// A four-component frame is the ink layout a print-ready photograph is written in.
//
// The fixture is a red, green and blue band saved as CMYK, so a correct decode returns exactly
// the colours it was made from: the Adobe marker says the inks are stored complemented, and the
// three bands are what proves the complement and the ink-to-screen conversion agree.
#test
{
    let img = expect Image.load(getTestFixturePath("cmyk.jpg"))
    Swag.require(img.width == 48 and img.height == 32)
    Swag.require(img.pixelFormat == .BGR8)

    let row = cast(u64, (img.height - 1 - 16)) * cast(u64, img.width) * 3
    let red = img.pixels.storage() + row + 8 * 3
    assertNearByte(red[0], 0_u8, 8_u8)
    assertNearByte(red[1], 0_u8, 8_u8)
    assertNearByte(red[2], 255_u8, 8_u8)

    let green = img.pixels.storage() + row + 24 * 3
    assertNearByte(green[0], 0_u8, 8_u8)
    assertNearByte(green[1], 255_u8, 8_u8)
    assertNearByte(green[2], 0_u8, 8_u8)

    let blue = img.pixels.storage() + row + 40 * 3
    assertNearByte(blue[0], 255_u8, 8_u8)
    assertNearByte(blue[1], 0_u8, 8_u8)
    assertNearByte(blue[2], 0_u8, 8_u8)
}

// The four direct ink tables map the unsubsampled Adobe bands before mixing black.
#test
{
    let bytes = expect File.readAllBytes(getTestFixturePath("cmyk.jpg"))
    let image = expect Jpg.decodeCmyk(bytes.toSlice(), [{0.25, 1}, {0.75, 0}, {0.25, 0.75}, {0.95, 0.05}])
    Swag.require(image.pixelColor(8, 16) == Color.fromRgb(0, 61, 181))
    Swag.require(image.pixelColor(24, 16) == Color.fromRgb(181, 242, 181))
    Swag.require(image.pixelColor(40, 16) == Color.fromRgb(181, 61, 61))
}

// A single padded MCU has 2×2 cyan and black sampling, with constant ink values 20, 80, 140 and 50.
#test
{
    let bytes    = expect File.readAllBytes(getTestFixturePath("cmyk-subsampled-11x13.jpg"))
    let standard = expect Image.decode(".jpg", bytes.toSlice())
    Swag.require(standard.isValid() and standard.width == 11 and standard.height == 13)

    let direct   = expect Jpg.decodeCmyk(bytes.toSlice(), [{0, 1}, {0, 1}, {0, 1}, {0, 1}])
    let reversed = expect Jpg.decodeCmyk(bytes.toSlice(), [{1, 0}, {1, 0}, {1, 0}, {1, 0}])
    let remapped = expect Jpg.decodeCmyk(bytes.toSlice(), [{1, 1}, {0, 0}, {0, 0}, {0.25, 0.25}])
    let keyed    = expect Jpg.decodeCmykKeyed(bytes.toSlice(), [{0, 1}, {0, 1}, {0, 1}, {0, 1}], [20, 20, 80, 80, 140, 140, 50, 50])
    Swag.require(direct.pixelFormat == .BGR8)
    Swag.require(keyed.pixelFormat == .BGRA8)
    for y in 13_s32
    {
        for x in 11_s32
        {
            Swag.require(direct.pixelColor(x, y) == Color.fromRgb(189, 141, 92))
            Swag.require(reversed.pixelColor(x, y) == Color.fromRgb(4, 16, 27))
            Swag.require(remapped.pixelColor(x, y) == Color.fromRgb(0, 191, 191))
            Swag.require(keyed.pixelColor(x, y).a == 0)
            Swag.require(keyed.pixelColor(x, y).r == 189)
            Swag.require(keyed.pixelColor(x, y).g == 141)
            Swag.require(keyed.pixelColor(x, y).b == 92)
        }
    }

    for channel in 4
    {
        var colorKey: [8] s64 = [20, 20, 80, 80, 140, 140, 50, 50]
        colorKey[channel * 2]     += 1
        colorKey[channel * 2 + 1] += 1
        let opaque = expect Jpg.decodeCmykKeyed(bytes.toSlice(), [{0, 1}, {0, 1}, {0, 1}, {0, 1}], colorKey)
        for y in 13_s32
        {
            for x in 11_s32
            {
                Swag.require(opaque.pixelColor(x, y).a == 255)
            }
        }
    }
}

// ImageMagick encoded this 13×11 RGB pattern as unsubsampled Adobe YCCK at quality 87.
// Channel c of pixel (x, y) is (23*x + 17*y + c*(7*x + 3*y + 43)) % 256.
#test
{
    let bytes = expect File.readAllBytes(getTestFixturePath("ycck-odd-grid.jpg"))
    let image = expect Image.load(getTestFixturePath("ycck-odd-grid.jpg"))
    Swag.require(image.width == 13 and image.height == 11 and image.pixelFormat == .BGR8)
    Swag.require(Hash.Crc64.compute(image.pixels.toSlice()) == 12978266227832538400_u64)

    let color = expect Jpg.decodeCmyk(bytes.toSlice(), [{0, 1}, {0, 1}, {0, 1}, {0, 1}])
    let keyed = expect Jpg.decodeCmykKeyed(bytes.toSlice(), [{0, 1}, {0, 1}, {0, 1}, {0, 1}], [0, 255, 0, 255, 0, 255, 0, 255])
    Swag.require(keyed.pixelFormat == .BGRA8)
    let impossible = expect Jpg.decodeCmykKeyed(bytes.toSlice(), [{0, 1}, {0, 1}, {0, 1}, {0, 1}], [256, 257, 0, 255, 0, 255, 0, 255])
    Swag.require(impossible.pixelFormat == .BGRA8)
    for y in 11_s32
    {
        for x in 13_s32
        {
            let expected    = color.pixelColor(x, y)
            let transparent = keyed.pixelColor(x, y)
            let opaque      = impossible.pixelColor(x, y)
            Swag.require(transparent.a == 0)
            Swag.require(opaque.a == 255)
            Swag.require(transparent.r == expected.r and
                         transparent.g == expected.g and
                         transparent.b == expected.b)
            Swag.require(opaque.r == expected.r and opaque.g == expected.g and opaque.b == expected.b)
        }
    }
}

// Decode from preloaded bytes and verify .jpeg extension routing.
#test
{
    let bytes = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    let img   = expect Image.decode("fixture.jpeg", bytes.toSlice(), {})
    Swag.require(img.width == 660)
    Swag.require(img.height == 441)
    Swag.require(img.pixelFormat == .BGR8)
    assertJpgPixelNear(img, 202_u8, 200_u8, 192_u8, 8_u8)
}

// A wide scan line can exceed 65,535 pixels after padding to whole MCUs.
#test
{
    const sizes: [2] {width: s32, height: s32} = [{65_528, 9}, {9, 8_193}]
    for size in sizes
    {
        var source = Image.create(size.width, size.height, .BGR8)
        fillSolidImage(ref source, 24, 96, 180, 255)
        let encoded = expect source.encode("large.jpg")
        let bytes   = encoded.toArray()
        let image   = expect Image.decode("large.jpg", bytes.toSlice())
        Swag.require(image.width == size.width and image.height == size.height)
        let corner = image.pixelColor(image.width - 1, image.height - 1)
        assertNearByte(corner.b, 24, 4)
        assertNearByte(corner.g, 96, 4)
        assertNearByte(corner.r, 180, 4)
    }
}

// An odd height can end on the first row of a directly written 4:2:0 pair.
#test
{
    var bytes = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let full  = expect Image.decode("full.jpg", bytes.toSlice())
    Swag.require(full.width == 1024 and full.height == 768)

    const StartOfFrame: [2] u8 = [0xFF, 0xC0]
    let marker = Slice.findSubslice(bytes.toSlice(), StartOfFrame)
    Swag.require(marker < bytes.count and bytes.count - marker > 11 and bytes[marker + 11] == 0x22)

    // Trimming one row within the final MCU leaves every entropy-coded block in place.
    bytes[marker + 5] = 0x02
    bytes[marker + 6] = 0xFF
    let cropped = expect Image.decode("cropped.jpg", bytes.toSlice())
    Swag.require(cropped.width == 1024 and cropped.height == 767)
    Swag.require(Slice.equals(cropped.pixels.toSlice(), full.pixels.toSlice()[cast(u64, full.rowStride) to]))
}

// Metadata-only decode must populate dimensions without allocating pixels.
#test
{
    let bytes = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    var opts: DecodeOptions
    opts.decodePixels = false

    let img = expect Image.decode("meta.jpg", bytes.toSlice(), opts)
    Swag.require(img.width == 1024)
    Swag.require(img.height == 768)
    Swag.require(img.pixelFormat == .BGR8)
    Swag.require(not img.isValid())
}

// JPEG metadata collection is independent of pixel decoding, including header-only probes.
#test
{
    var source = Image.create(8, 8, .RGB8)
    source.fill(Color.fromRgb(32, 64, 96))
    var record: ImageMetadata
    record.signature = 1
    record.tag       = "Source"
    record.value.resize(8192)
    for i in record.value.count
    {
        record.value[i] = cast(u8, i % 251)
    }

    source.metadata.add(record)
    let encoded = expect source.encode("metadata.jpg")
    let bytes   = encoded.toArray()
    for pixels in [true, false]
    {
        for metadata in [true, false]
        {
            let decoded = expect Image.decode("metadata.jpg", bytes.toSlice(), {decodePixels: pixels, decodeMetadata: metadata})
            Swag.require(decoded.isValid() == pixels)
            Swag.require(decoded.width == 8 and decoded.height == 8)
            var found = false
            for item in decoded.metadata where item.isTag("Source")
            {
                Swag.require(item.opCompare(record) == 0)
                found = true
            }

            Swag.require(found == metadata)
            if not metadata
            {
                Swag.require(decoded.metadata.isEmpty())
            }
        }
    }
}

#test
{
    var image = Image.create(1, 1, .BGR8)
    var record: ImageMetadata
    record.signature = 0
    record.tag.resize(65_533)
    image.metadata.add(record)

    var encoded:      ConcatBuffer
    var errorOutcome: Swag.Error
    catch { encoded = try image.encode("oversized-metadata.jpg") } into errorOutcome
    Swag.require(errorOutcome.value() != null)

    record.signature = 16
    record.tag       = "Vendor"
    record.value     = "metadata"
    image.metadata.clear()
    image.metadata.add(record)
    errorOutcome = {}
    catch { encoded = try image.encode("invalid-metadata-signature.jpg") } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

#test
{
    var image = Image.create(1, 1, .BGR8)
    var record: ImageMetadata
    record.signature = 1
    record.tag.add(0x41_u8)
    record.tag.add(0_u8)
    record.tag.add(0x42_u8)
    record.value = "payload"
    image.metadata.add(record)

    var encoded:      ConcatBuffer
    var errorOutcome: Swag.Error
    catch { encoded = try image.encode("nul-metadata-tag.jpg") } into errorOutcome
    let error = errorOutcome.value()
    Swag.require(error is UnsupportedFormatError)
    Swag.require(Errors.message(error) == "JPEG metadata tags cannot contain NUL")
}

#test
{
    let image = Image.create(1, 1, .Gray16)
    var encoded:      ConcatBuffer
    var errorOutcome: Swag.Error
    catch { encoded = try image.encode("unsupported-gray16.jpg") } into errorOutcome
    let error = errorOutcome.value()
    Swag.require(error is UnsupportedFormatError)
    Swag.require(Errors.message(error) == "JPEG encoder supports Gray8, BGR8, RGB8, BGRA8, and RGBA8")
}

// Invalid and truncated buffers should fail without producing an image.
#test
{
    let bad:         [8] u8 = [0, 1, 2, 3, 4, 5, 6, 7]
    var img:         Image
    var err8Outcome: Swag.Error
    catch { img = try Image.decode("bad.jpg", Swag.makeSlice(ref bad[0], bad.count), {}) } into err8Outcome
    let err8 = err8Outcome.value()
    Swag.require(err8 != null)

    let bytes = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    var err10Outcome: Swag.Error
    catch { img = try Image.decode("truncated.jpg", Swag.makeSlice(bytes.buffer, 32), {}) } into err10Outcome
    let err10 = err10Outcome.value()
    Swag.require(err10 != null)
}

// Indexing a progressive JPEG reads its headers. Reading the frame checks the scans and EOI.
#test
{
    let bytes = expect File.readAllBytes(getTestFixturePath("progh1v1.jpg"))
    let end   = bytes.count - 2
    Swag.require(bytes[end] == 0xFF and bytes[end + 1] == 0xD9)
    var reader = expect ImageReader.decode("progressive.jpg", bytes.toSlice()[until end])
    Swag.require(reader.info.frames[0].width == 660 and reader.info.frames[0].height == 441)

    var errorOutcome: Swag.Error
    catch { discard try reader.read(0) } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

// The baseline and progressive fixtures encode the same noise pattern with a one-MCU
// restart interval. An inserted JPEG comment moves a marker across the input-buffer boundary.
#test
{
    const ExpectedPixels = 17371034535124610586_u64
    for name in ["restart-sequential.jpg", "restart-progressive.jpg"]
    {
        let bytes = expect File.readAllBytes(getTestFixturePath(name))
        for marker in [0_u8, 0xD0]
        {
            var offset = U64.Max
            for i in bytes.count - 1
            {
                if bytes[i] == 0xFF and bytes[i + 1] == marker
                {
                    offset = i
                    break
                }
            }

            Swag.require(offset < 4091)
            var padding: Array!{u8}
            padding.resize(4091 - offset)
            let length  = padding.count + 2
            let comment = [0xFF_u8, 0xFE, cast(u8, length >> 8), cast(u8, length & 0xFF)]
            var padded: ConcatBuffer
            padded.addBytes(bytes.toSlice()[until 2])
            padded.addBytes(comment)
            padded.addBytes(padding.toSlice())
            padded.addBytes(bytes.toSlice()[2 to])

            let contiguous = padded.toArray()
            let image      = expect Image.decode(name, contiguous.toSlice())
            Swag.require(image.width == 29 and image.height == 19 and image.pixelFormat == .BGR8)
            Swag.require(Hash.Crc64.compute(image.pixels.toSlice()) == ExpectedPixels)
        }
    }
}

// Flat blocks in these refinement scans alternate with textured blocks. The seven-MCU
// restart interval also cuts across the seventeen-MCU rows.
// Generated with Pillow 12.3.0 at quality 86. Textured columns 4, 11, and 16 use
// (47*x + 23*y + x*y) % 256. All other samples are 96.
#test
{
    let image = expect Image.load(getTestFixturePath("progressive-refinement-restart-run.jpg"))
    Swag.require(image.width == 129 and image.height == 49 and image.pixelFormat == .BGR8)
    Swag.require(Hash.Crc64.compute(image.pixels.toSlice()) == 1293689605102947012_u64)
}

// A DC Huffman symbol can request at most fifteen amplitude bits.
#test
{
    var bytes  = expect File.readAllBytes(getTestFixturePath("restart-sequential.jpg"))
    var symbol = U64.Max
    for i in bytes.count - 21
    {
        if bytes[i] == 0xFF and bytes[i + 1] == 0xC4 and bytes[i + 4] == 0
        {
            symbol = i + 21
            break
        }
    }

    Swag.require(symbol != U64.Max)
    bytes[symbol] = 16
    var errorOutcome: Swag.Error
    catch { discard try Image.decode("dc-symbol.jpg", bytes.toSlice()) } into errorOutcome
    Swag.require(errorOutcome.value() is InvalidFormatError)
}

// Three codes of one bit cannot exist, so a table that counts them is damaged.
#test
{
    var bytes = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    var table = U64.Max
    for i in bytes.count - 21
    {
        if bytes[i] == 0xFF and bytes[i + 1] == 0xC4
        {
            table = i + 5
        }
    }

    Swag.require(table != U64.Max)
    for length in 16_u64
    {
        // The total stays the same, which keeps the marker length valid.
        if length and bytes[table + length] >= 3
        {
            bytes[table + length] -= 3
            bytes[table] += 3
            break
        }
    }

    Swag.require(bytes[table] >= 3)
    var errorOutcome: Swag.Error
    catch { discard try Image.decode("code-lengths.jpg", bytes.toSlice()) } into errorOutcome
    Swag.require(errorOutcome.value() is InvalidFormatError)
}

// A component can only name one of the four quantization tables.
#test
{
    var bytes = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    for i in bytes.count - 11
    {
        if bytes[i] == 0xFF and bytes[i + 1] == 0xC0
        {
            bytes[i + 12] = 10
        }
    }

    var errorOutcome: Swag.Error
    catch { discard try Image.decode("quant-table.jpg", bytes.toSlice()) } into errorOutcome
    Swag.require(errorOutcome.value() is InvalidFormatError)
}

// The final MCU must be followed by an actual EOI marker, not synthetic EOF padding.
#test
{
    let bytes = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    Swag.require(bytes.count > 2)
    var image:        Image
    var errorOutcome: Swag.Error
    catch { image = try Image.decode("missing-eoi.jpg", Swag.makeSlice(bytes.buffer, bytes.count - 2), {}) } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

#test
{
    var bytes     = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    var sofOffset = Swag.U64.Max

    // EXIF thumbnails can contain their own SOF marker before the main image.
    for i in bytes.count - 11
    {
        if bytes[i] == 0xFF and bytes[i + 1] == 0xC0
        {
            sofOffset = i
        }
    }

    Swag.require(sofOffset != Swag.U64.Max)
    bytes[sofOffset + 11] = 0     // The first component's horizontal sampling factor.

    var image:        Image
    var errorOutcome: Swag.Error
    catch { image = try Image.decode("zero-sampling.jpg", bytes.toSlice()) } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

#test
{
    var bytes     = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    var sosOffset = Swag.U64.Max
    for i in bytes.count - 7
    {
        if bytes[i] == 0xFF and bytes[i + 1] == 0xDA
        {
            sosOffset = i
        }
    }

    Swag.require(sosOffset != Swag.U64.Max)
    bytes[sosOffset + 7] = bytes[sosOffset + 5]
    var options: DecodeOptions
    options.decodePixels = false
    var image:        Image
    var errorOutcome: Swag.Error
    catch { image = try Image.decode("duplicate-scan-component.jpg", bytes.toSlice(), options) } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

#test
{
    var bytes     = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    var sofOffset = Swag.U64.Max
    for i in bytes.count - 11
    {
        if bytes[i] == 0xFF and bytes[i + 1] == 0xC0
        {
            sofOffset = i
        }
    }

    Swag.require(sofOffset != Swag.U64.Max)
    Swag.require(bytes[sofOffset + 9] == 3)
    bytes[sofOffset + 13] = bytes[sofOffset + 10]
    var sosOffset = Swag.U64.Max
    for i in bytes.count - 7
    {
        if bytes[i] == 0xFF and bytes[i + 1] == 0xDA
        {
            sosOffset = i
        }
    }

    Swag.require(sosOffset != Swag.U64.Max)
    bytes[sosOffset + 7] = bytes[sosOffset + 5]
    var options: DecodeOptions
    options.decodePixels = false
    var image:        Image
    var errorOutcome: Swag.Error
    catch { image = try Image.decode("duplicate-component-id.jpg", bytes.toSlice(), options) } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

#test
{
    var bytes     = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    var dhtOffset = Swag.U64.Max

    // EXIF thumbnails can define their own Huffman tables before the main image.
    for i in bytes.count - 5
    {
        if bytes[i] == 0xFF and bytes[i + 1] == 0xC4
        {
            dhtOffset = i
        }
    }

    Swag.require(dhtOffset != Swag.U64.Max)
    bytes[dhtOffset + 4] = 0x20     // Huffman table class 2 is reserved.

    var image:        Image
    var errorOutcome: Swag.Error
    catch { image = try Image.decode("invalid-huffman-class.jpg", bytes.toSlice()) } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

#test
{
    var bytes     = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    var sosOffset = Swag.U64.Max

    // EXIF thumbnails can contain their own scan markers before the main image.
    for i in bytes.count - 7
    {
        if bytes[i] == 0xFF and bytes[i + 1] == 0xDA
        {
            sosOffset = i
        }
    }

    Swag.require(sosOffset != Swag.U64.Max)
    bytes[sosOffset + 6] = 0x40     // DC Huffman table id 4 is outside the supported range.

    var image:        Image
    var errorOutcome: Swag.Error
    catch { image = try Image.decode("invalid-sos-table.jpg", bytes.toSlice()) } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

#test
{
    var bytes     = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    var sosOffset = Swag.U64.Max

    // EXIF thumbnails can contain their own scan markers before the main image.
    for i in bytes.count - 7
    {
        if bytes[i] == 0xFF and bytes[i + 1] == 0xDA
        {
            sosOffset = i
        }
    }

    Swag.require(sosOffset != Swag.U64.Max)
    bytes[sosOffset + 6] = 0x04     // AC Huffman table id 4 is outside the supported range.

    var image:        Image
    var errorOutcome: Swag.Error
    catch { image = try Image.decode("invalid-sos-table.jpg", bytes.toSlice()) } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

#test
{
    let wideImage = Image.create(65_536, 1, .BGR8)
    var encoded:      ConcatBuffer
    var errorOutcome: Swag.Error
    catch { encoded = try wideImage.encode("too-wide.jpg") } into errorOutcome
    Swag.require(errorOutcome.value() != null)

    let tallImage = Image.create(1, 65_536, .BGR8)
    errorOutcome = {}
    catch { encoded = try tallImage.encode("too-tall.jpg") } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

// Encode BGR8 and round-trip through the JPEG decoder.
#test
{
    var src = Image.create(8, 8, .BGR8)
    fillSolidImage(ref src, 40_u8, 90_u8, 210_u8, 255_u8)
    assertEncodedJpgRoundtrip(src, 40_u8, 90_u8, 210_u8, 6_u8)
}

// Encode BGRA8; alpha is ignored by JPEG, while B/G/R survive the round-trip.
#test
{
    var src = Image.create(8, 8, .BGRA8)
    fillSolidImage(ref src, 15_u8, 170_u8, 80_u8, 33_u8)
    assertEncodedJpgRoundtrip(src, 15_u8, 170_u8, 80_u8, 6_u8)
}

// Encode RGB8 by converting from RGB memory order to JPEG RGB components.
#test
{
    var src = Image.create(8, 8, .RGB8)
    fillSolidImage(ref src, 25_u8, 60_u8, 230_u8, 255_u8)
    assertEncodedJpgRoundtrip(src, 25_u8, 60_u8, 230_u8, 6_u8)
}

// Encode RGBA8 by converting from RGBA memory order and dropping alpha.
#test
{
    var src = Image.create(8, 8, .RGBA8)
    fillSolidImage(ref src, 190_u8, 40_u8, 70_u8, 11_u8)
    assertEncodedJpgRoundtrip(src, 190_u8, 40_u8, 70_u8, 6_u8)
}

// Encode dimensions that require MCU padding; the decoded image keeps original dimensions.
#test
{
    var src = Image.create(5, 7, .BGR8)
    fillSolidImage(ref src, 120_u8, 30_u8, 200_u8, 255_u8)
    assertEncodedJpgRoundtrip(src, 120_u8, 30_u8, 200_u8, 8_u8, 95_u8)
}

// Direct reads of full and partial blocks preserve channel order and ignore alpha.
#test
{
    for width in [1_s32, 8, 17]
    {
        let height = width == 1 ? 37 : 9
        var source = Image.create(width, height, .BGR8)
        let count  = cast(u64, width) * cast(u64, height)
        for i in count
        {
            let pixel = source.pixels.storage() + i * 3
            pixel[0] = cast(u8, ((i * 71 + 11) & 255))
            pixel[1] = cast(u8, ((i * 31 + 19) & 255))
            pixel[2] = cast(u8, ((i * 13 + 97) & 255))
        }

        let options  = Jpg.EncodeOptions{quality: 100}
        let expected = expect source.encodeToBytes("memory.jpg", options)
        for format in [PixelFormat.RGB8, PixelFormat.BGRA8, PixelFormat.RGBA8]
        {
            var converted = source.convertedTo(format)
            if converted.bytesPerPixel == 4
            {
                for i in count
                {
                    converted.pixels[i * 4 + 3] = cast(u8, (i & 255))
                }
            }

            let actual = expect converted.encodeToBytes("memory.jpg", options)
            Swag.require(actual.count == expected.count)
            Swag.require(Memory.compare(actual.storage(), expected.storage(), expected.count) == 0)
        }
    }
}

// Each sampling mode averages the expected component samples through odd and partial blocks.
#test
{
    const Sizes:      [6, 2] s32 = [[1, 1], [5, 7], [9, 8], [16, 16], [19, 17], [35, 19]]
    const Colors:     [4, 3] u8  = [[255, 0, 0], [0, 0, 255], [0, 255, 0], [255, 255, 255]]
    const Components: [4, 3] s32 = [[76, 85, 255], [29, 255, 107], [150, 44, 21], [255, 128, 128]]

    for size in 6
    {
        let width  = Sizes[size, 0]
        let height = Sizes[size, 1]
        var source = Image.create(width, height, .RGB8)
        for y in height
        {
            for x in width
            {
                let color = (y & 1) * 2 + (x & 1)
                let pixel = source.pixels.storage() + ((height - 1 - y) * width + x) * 3
                pixel[0] = Colors[color, 0]
                pixel[1] = Colors[color, 1]
                pixel[2] = Colors[color, 2]
            }
        }

        for mode in [Jpg.EncodeChromaMode.Yuv422, .Yuv420]
        {
            let bytes  = expect source.encodeToBytes("memory.jpg", Jpg.EncodeOptions{quality: 100, chroma: mode})
            let result = expect Image.decode("memory.jpg", bytes.toSlice(), {keepJpegRgbSamples: true})
            Swag.require(result.width == width and result.height == height)

            var foundSof = false
            for offset in bytes.count - 18 where bytes[offset] == 0xFF and bytes[offset + 1] == 0xC0
            {
                Swag.require(bytes[offset + 11] == (mode == .Yuv420 ? 0x22 : 0x21))
                Swag.require(bytes[offset + 14] == 0x11 and bytes[offset + 17] == 0x11)
                foundSof = true
                break
            }

            Swag.require(foundSof)
            for y in height
            {
                for x in width
                {
                    let color  = (y & 1) * 2 + (x & 1)
                    let firstX = x & ~1
                    let lastX  = Math.min(firstX + 1, width - 1)
                    let firstY = mode == .Yuv420 ? y & ~1 : y
                    let lastY  = mode == .Yuv420 ? Math.min(firstY + 1, height - 1) : firstY
                    let a      = (firstY & 1) * 2 + (firstX & 1)
                    let b      = (firstY & 1) * 2 + (lastX & 1)
                    let c      = (lastY & 1) * 2 + (firstX & 1)
                    let d      = (lastY & 1) * 2 + (lastX & 1)

                    let actual = result.pixelColor(x, y)
                    let cb     = cast(u8, (Components[a, 1] + Components[b, 1] + Components[c, 1] + Components[d, 1] + 2) / 4)
                    let cr     = cast(u8, (Components[a, 2] + Components[b, 2] + Components[c, 2] + Components[d, 2] + 2) / 4)
                    assertNearByte(actual.r, cast(u8, Components[color, 0]), 3)
                    assertNearByte(actual.g, cb, 3)
                    assertNearByte(actual.b, cr, 3)
                }
            }
        }
    }
}

// The old positional quality and the explicit full chroma mode emit the same JPEG.
#test
{
    var source = Image.create(9, 17, .BGRA8)
    fillSolidImage(ref source, 120, 35, 211, 99)
    let defaults = expect source.encodeToBytes("memory.jpg")
    let legacy   = expect source.encodeToBytes("memory.jpg", Jpg.EncodeOptions{95_u8})
    let explicit = expect source.encodeToBytes("memory.jpg", Jpg.EncodeOptions{95_u8, .Yuv444})
    Swag.require(Slice.equals(defaults.toSlice(), legacy.toSlice()))
    Swag.require(Slice.equals(legacy.toSlice(), explicit.toSlice()))
}

// Adobe APP14 transform 0 marks three equally sampled components as direct RGB.
#test
{
    var src = Image.create(8, 8, .RGB8)
    fillSolidImage(ref src, 0, 0, 255, 255)

    var options: Jpg.EncodeOptions
    options.quality = 100
    let encoded  = expect src.encode("memory.jpg", options)
    let adobeRgb = addAdobeRgbMarker(nnBytes(encoded.toSlice()))
    let decoded  = expect Image.decode("adobe-rgb.jpg", nnBytes(adobeRgb.toSlice()), {})
    Swag.require(decoded.width == 8 and decoded.height == 8)

    // The source encoder's Y, Cb and Cr component samples become direct R, G and B.
    assertJpgPixelNear(decoded, 255, 85, 76, 4)
}

// Low-frequency blocks use the same rounding and output clamp as the full IDCT.
#test
{
    var rng = 0xADB361CB_u32
    for 4096
    {
        var coefficients: [64] s16
        for row in 4
        {
            for column in 4
            {
                rng *= #wrap 1664525
                rng += #wrap 1013904223
                coefficients[row * 8 + column] = cast #bit(s16, cast(u16, rng >> 16))
            }
        }

        var full, sparse: [64] u8
        Jpg.Decoder.idctFull!{false}(coefficients, full)
        Jpg.Decoder.idctFull!{true}(coefficients, sparse)
        Swag.require(Memory.compare(full, sparse, 64) == 0)
    }
}

// Dense coefficient blocks cover both rounding passes and the final unsigned clamp.
#test
{
    var checksum: Hash.Crc64
    var rng = 0x6B1F724E_u32
    for block in 256
    {
        var coefficients: [64] s16
        for index in 64
        {
            rng *= #wrap 1664525
            rng += #wrap 1013904223
            let coefficient = cast #bit(s16, cast(u16, rng >> 16))
            coefficients[index] = coefficient >> (block & 7)
        }

        var samples: [64] u8
        Jpg.Decoder.idctFull!{false}(coefficients, samples)
        checksum.update(samples)
    }

    Swag.require(checksum.value() == 0x2302380FE3DB762_u64)
}

// Separate components remain available in sequential and progressive 4:2:0 JPEGs.
#test
{
    for name in ["restart-sequential.jpg", "restart-progressive.jpg"]
    {
        let input = expect File.readAllBytes(getTestFixturePath(name))
        let image = expect Image.decode(name, input.toSlice(), {keepJpegRgbSamples: true})
        Swag.require(image.width == 29 and image.height == 19)
        let top = image.pixelColor(0, 0)
        assertNearByte(top.r, 190, 1)
        assertNearByte(top.g, 132, 1)
        assertNearByte(top.b, 135, 1)
    }

    for name in ["h1v1.jpg", "gray.jpg", "cmyk.jpg"]
    {
        let input = expect File.readAllBytes(getTestFixturePath(name))
        let plain = expect Image.decode(name, input.toSlice())
        let image = expect Image.decode(name, input.toSlice(), {keepJpegRgbSamples: true})
        Swag.require(Slice.equals(plain.pixels.toSlice(), image.pixels.toSlice()))
    }
}
