#global private

using Core, Core.Errors

const Header = "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n"

func imageBytes(header: string, pixels: [..] const u8, resolution: string = "")->Array!{u8}
{
    var bytes: #returntype = header
    bytes.add(resolution)
    bytes.add(pixels)
    return bytes
}

// The portable RGBE signature, CRLF, and repeated header properties survive probing.
#test
{
    const RleHeader       = "#?RGBE\r\nFORMAT=32-bit_rle_rgbe\r\nEXPOSURE=2.0\r\nEXPOSURE=1.5\r\n\r\n-Y 1 +X 8\r\n"
    const Planes: [24] u8 = [
        2, 2, 0, 8,
        4, 64, 128, 192, 255, 132, 32,
        136, 16,
        8, 1, 2, 3, 4, 5, 6, 7, 8,
        136, 136]
    let probe = expect Image.decode("probe.HDR", RleHeader, {decodePixels: false})
    Swag.require(probe.width == 8 and
                 probe.height == 1 and
                 probe.pixelFormat == .RGBF32 and
                 probe.pixels.isEmpty())
    Swag.require(probe.metadata.count == 3)
    Swag.require(probe.metadata[1].isTag("EXPOSURE") and cast(string, probe.metadata[1].toSlice()) == "2.0")
    Swag.require(probe.metadata[2].isTag("EXPOSURE") and cast(string, probe.metadata[2].toSlice()) == "1.5")

    let bytes = imageBytes(RleHeader, Planes)
    let image = expect Image.decode("run.rgbe", bytes.toSlice(), {decodeMetadata: false})
    Swag.require(image.width == 8 and
                 image.height == 1 and
                 image.pixelFormat == .RGBF32 and
                 image.metadata.isEmpty())
    let rgb = cast([*] const f32, image.pixels.storage())
    const Red: [8] f32 = [64.5, 128.5, 192.5, 255.5, 32.5, 32.5, 32.5, 32.5]
    for i in Red.count
    {
        Swag.require(rgb[i * 3] == Red[i])
        Swag.require(rgb[i * 3 + 1] == 16.5_f32)
        Swag.require(rgb[i * 3 + 2] == cast(f32, i) + 1.5_f32)
    }
}

// Pixel storage places the lower row first regardless of the resolution axis order.
#test
{
    const Orders: [8] [6] u8 = [
        [5, 6, 3, 4, 1, 2],
        [6, 5, 4, 3, 2, 1],
        [1, 2, 3, 4, 5, 6],
        [2, 1, 4, 3, 6, 5],
        [1, 3, 5, 2, 4, 6],
        [5, 3, 1, 6, 4, 2],
        [2, 4, 6, 1, 3, 5],
        [6, 4, 2, 5, 3, 1]]
    const Resolutions: [8] string = [
        "-Y 3 +X 2\n",
        "-Y 3 -X 2\n",
        "+Y 3 +X 2\n",
        "+Y 3 -X 2\n",
        "+X 2 +Y 3\n",
        "+X 2 -Y 3\n",
        "-X 2 +Y 3\n",
        "-X 2 -Y 3\n"]

    for orientation in Resolutions.count
    {
        var bytes: Array!{u8} = Header
        bytes.add(Resolutions[orientation])
        for value in Orders[orientation]
        {
            const Green    = 40_u8
            const Blue     = 80_u8
            const Exponent = 136_u8
            bytes.add([value, Green, Blue, Exponent])
        }

        let image = expect Image.decode("orientation.hdr", bytes.toSlice())
        Swag.require(image.width == 2 and image.height == 3 and image.pixelFormat == .RGBF32)
        let rgb = cast([*] const f32, image.pixels.storage())
        for pixel in 6
        {
            Swag.require(rgb[pixel * 3] == cast(f32, pixel) + 1.5_f32)
            Swag.require(rgb[pixel * 3 + 1] == 40.5_f32)
            Swag.require(rgb[pixel * 3 + 2] == 80.5_f32)
        }
    }
}

// Two legacy run digits repeat the previous pixel 256 times.
#test
{
    let bytes = imageBytes(Header, [16_u8, 8, 4, 136, 1, 1, 1, 0, 1, 1, 1, 1, 200, 200, 200, 0], "-Y 1 +X 258\n")
    let image = expect Image.decode("legacy.hdr", bytes.toSlice())
    let rgb   = cast([*] const f32, image.pixels.storage())
    Swag.require(image.width == 258 and image.height == 1)
    for pixel in 257
    {
        Swag.require(rgb[pixel * 3] == 16.5_f32)
        Swag.require(rgb[pixel * 3 + 1] == 8.5_f32)
        Swag.require(rgb[pixel * 3 + 2] == 4.5_f32)
    }

    Swag.require(rgb[257 * 3] == 0 and rgb[257 * 3 + 1] == 0 and rgb[257 * 3 + 2] == 0)
}

// Malformed packets and oversized outputs fail through the decoder contract.
#test
{
    func invalid(data: [..] const u8)
    {
        var decoded: Image
        var issue:   Swag.Error
        catch { decoded = try Image.decode("invalid.hdr", data) } into issue
        Swag.require(issue.value() is InvalidFormatError)
    }

    let short = imageBytes(Header, [2_u8, 2, 0, 8, 8], "-Y 1 +X 8\n")
    invalid(short.toSlice())

    let overrun = imageBytes(Header, [2_u8, 2, 0, 8, 137, 64], "-Y 1 +X 8\n")
    invalid(overrun.toSlice())

    let wrongWidth = imageBytes(Header, [2_u8, 2, 0, 7], "-Y 1 +X 8\n")
    invalid(wrongWidth.toSlice())

    let orphan = imageBytes(Header, [1_u8, 1, 1, 1], "-Y 1 +X 1\n")
    invalid(orphan.toSlice())
    let badAxes = imageBytes(Header, "", "-Y 1 +Y 2\n")
    invalid(badAxes.toSlice())

    var decoded: Image
    let manyPixels = imageBytes(Header, "", "-Y 8 +X 8\n")
    var limited: Swag.Error
    catch { decoded = try Image.decode("limit.hdr", manyPixels.toSlice(), {decodePixels: false, maxPixels: 63}) } into limited
    Swag.require(limited.value() is UnsupportedFormatError)

    let onePixel = imageBytes(Header, "", "-Y 1 +X 1\n")
    var bytesLimited: Swag.Error
    catch { decoded = try Image.decode("limit.hdr", onePixel.toSlice(), {decodePixels: false, maxDecodedBytes: 11}) } into bytesLimited
    Swag.require(bytesLimited.value() is UnsupportedFormatError)
}

// Small images use raw RGBE; rows are serialized top-down from bottom-up Pixel storage.
#test
{
    var source = Image.create(2, 2, .RGBF32)
    let pixels = cast([*] f32, source.pixels.storage())
    const Values: [12] f32 = [0, 0, 0, 0.5, 0.25, 0.125,
                              1, 0.5, 0.25, 2, 1, 0.5]
    for i in Values.count
    {
        pixels[i] = Values[i]
    }

    const ExpectedHeader = "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 2 +X 2\n"
    const ExpectedPixels: [16] u8 = [128, 64, 32, 129, 128, 64, 32, 130,
                                     0, 0, 0, 0, 128, 64, 32, 128]
    Swag.require(Image.canSave("out.hdr") and Image.canSave("out.rgbe"))
    let encoded = expect source.encodeToBytes("out.hdr")
    Swag.require(encoded.count == cast(u64, ExpectedHeader.count) + ExpectedPixels.count)
    Swag.require(Slice.equals(encoded[0 until ExpectedHeader.count], cast([..] const u8, ExpectedHeader)))
    Swag.require(Slice.equals(encoded[ExpectedHeader.count until encoded.count], ExpectedPixels))

    let decoded = expect Image.decode("out.hdr", encoded.toSlice())
    Swag.require(decoded.width == 2 and decoded.height == 2 and decoded.pixelFormat == .RGBF32)
    let roundtrip = cast([*] const f32, decoded.pixels.storage())
    for i in Values.count
    {
        Swag.require(Math.abs(roundtrip[i] - Values[i]) <= 0.01_f32)
    }
}

// Wider scanlines use planar RLE; GrayF32 is replicated into RGB.
#test
{
    let source = Image.create(8, 1, .GrayF32)
    let gray   = cast([*] f32, source.pixels.storage())
    for i in 8
    {
        gray[i] = 1
    }

    const ExpectedHeader = "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 1 +X 8\n"
    const ExpectedPixels: [12] u8 = [2, 2, 0, 8, 136, 128, 136, 128, 136, 128, 136, 129]
    let encoded = expect source.encodeToBytes("gray.rgbe")
    Swag.require(Slice.equals(encoded[0 until ExpectedHeader.count], cast([..] const u8, ExpectedHeader)))
    Swag.require(Slice.equals(encoded[ExpectedHeader.count until encoded.count], ExpectedPixels))
    let decoded = expect Image.decode("gray.rgbe", encoded.toSlice())
    Swag.require(decoded.pixelFormat == .RGBF32 and decoded.width == 8 and decoded.height == 1)
    let rgb = cast([*] const f32, decoded.pixels.storage())
    for i in 8
    {
        Swag.require(Math.abs(rgb[i * 3] - 1) <= 0.01_f32)
        Swag.require(Math.abs(rgb[i * 3 + 1] - 1) <= 0.01_f32)
        Swag.require(Math.abs(rgb[i * 3 + 2] - 1) <= 0.01_f32)
    }
}

// The exponent keeps its exact RGBE byte at subnormal and power-of-two boundaries.
#test
{
    const Samples: [7] u32 = [0x0020_0000, 0x007F_FFFF, 0x0080_0000,
                              0x3F7F_FFFF, 0x3F80_0000, 0x3F80_0001, 0x7EFF_FFFF]
    const Expected: [28] u8 = [128, 0, 0, 1, 255, 0, 0, 2, 128, 0, 0, 3,
                               255, 0, 0, 128, 128, 0, 0, 129, 128, 0, 0, 129, 255, 0, 0, 255]
    const Header = "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 1 +X 7\n"
    let source = Image.create(Samples.count, 1, .RGBF32)
    let pixels = cast([*] f32, source.pixels.storage())
    for bits, i in Samples
    {
        pixels[3 * i]     = cast #bit(f32, bits)
        pixels[3 * i + 1] = 0
        pixels[3 * i + 2] = 0
    }

    let encoded = expect source.encodeToBytes("boundaries.hdr")
    Swag.require(Slice.equals(encoded[0 until Header.count], cast([..] const u8, Header)))
    Swag.require(Slice.equals(encoded[Header.count until encoded.count], Expected))
}

// RGBE has no representation for negative, non-finite or out-of-range components, so reject them explicitly.
#test
{
    func rejected(value: f32)
    {
        var image  = Image.create(1, 1, .RGBF32)
        let pixels = cast([*] f32, image.pixels.storage())
        pixels[0] = value
        pixels[1] = 0
        pixels[2] = 0
        var issue: Swag.Error
        discard catch image.encodeToBytes("invalid.hdr") into issue
        Swag.require(issue.value() is UnsupportedFormatError)
    }

    rejected(-1)
    rejected(cast #bit (f32, 0x7FC00000_u32))
    rejected(cast #bit (f32, 0x7F800000_u32))
    rejected(cast #bit(f32, 0x001F_FFFF_u32))
    rejected(cast #bit(f32, 0x7F00_0000_u32))

    let alpha = Image.create(1, 1, .RGBAF32)
    var issue: Swag.Error
    discard catch alpha.encodeToBytes("alpha.hdr") into issue
    Swag.require(issue.value() is UnsupportedFormatError)
}

// Rows encoded on several workers give the bytes and the first failure of one worker.
#test
{
    let workers = Swag.workerCount()
    defer Swag.setWorkerCount(workers)

    var state = 5_u32
    for format in [PixelFormat.RGBF32, .GrayF32]
    {
        for width in [7, 129, 1021]
        {
            var image    = Image.create(width, width == 7 ? 40_000 : 701, format)
            let samples  = cast([*] f32, image.pixels.storage())
            let count    = image.pixels.count / 4
            let channels = format == .GrayF32 ? 1_u64 : 3_u64
            var held: f32
            for i in count
            {
                state = state * #wrap 1_664_525_u32 + #wrap 1_013_904_223_u32
                if state >> 30 == 0
                {
                    // Keep each value for a while to mix runs with literals.
                    held = cast(f32, (state >> 8) & 1023) / cast(f32, 1 + ((state >> 18) & 255))
                }

                samples[i] = held
            }

            Swag.setWorkerCount(1)
            let serial = expect image.encodeToBytes("bands.hdr")
            Swag.setWorkerCount(4)
            let joined = expect image.encodeToBytes("bands.hdr")
            Swag.require(Slice.equals(serial.toSlice(), joined.toSlice()))

            let decoded = expect Image.decode("bands.hdr", joined.toSlice())
            let values  = cast([*] const f32, decoded.pixels.storage())
            for i in count / channels
            {
                var largest: f32
                for channel in channels
                {
                    largest = Math.max(largest, samples[i * channels + channel])
                }

                for channel in 3_u64
                {
                    let expected = samples[i * channels + (channels == 1 ? 0_u64 : channel)]
                    Swag.require(Math.abs(values[i * 3 + channel] - expected) <= largest / 128)
                }
            }

            // Storage is bottom up, so the invalid sample near the end of the buffer comes first.
            let kept = samples[count - 2]
            samples[1]         = -1
            samples[count - 2] = cast #bit(f32, 0x7FC0_0000_u32)
            var issue: Swag.Error
            discard catch image.encodeToBytes("bands.hdr") into issue
            Swag.require(issue.value() is UnsupportedFormatError)
            Swag.require(Utf8.indexOf(cast(string, Format.toString("%", issue.value())), "non-finite") != Swag.U64.Max)

            samples[count - 2] = kept
            discard catch image.encodeToBytes("bands.hdr") into issue
            Swag.require(Utf8.indexOf(cast(string, Format.toString("%", issue.value())), "negative") != Swag.U64.Max)
        }
    }
}

// Several workers share the planar scanlines of a large image. Flat scanlines always decode in
// order, so they give the reference. A flat scanline in the middle stops the shared part early.
#test
{
    const Width  = 517_u64
    const Height = 301_u64
    const Resolutions: [3] string = ["-Y 301 +X 517\n", "+Y 301 -X 517\n", "+X 301 -Y 517\n"]
    var flat, planar, mixed: Array!{u8}
    var damagedAt: u64
    for y in Height
    {
        let flatStart = flat.count
        for x in Width
        {
            flat.add([cast(u8, 3 + (x / 7 + y) % 250), cast(u8, 3 + (x * y) % 250), cast(u8, 3 + (y / 5) % 250), cast(u8, (x + y * 3) & 255)])
        }

        let planarStart = planar.count
        planar.add([2_u8, 2, cast(u8, Width >> 8), cast(u8, Width & 255)])
        for channel in 4_u64
        {
            var x: u64
            while x < Width
            {
                // Runs and literals alternate, with lengths that change between scanlines.
                let first = flat[flatStart + x * 4 + channel]
                var run   = 1_u64
                while x + run < Width and run < 127 and flat[flatStart + (x + run) * 4 + channel] == first
                {
                    run += 1
                }

                if run > 2
                {
                    planar.add([cast(u8, 128 + run), first])
                    x += run
                    continue
                }

                let count = Math.min(Width - x, 1 + (y + x) % 128)
                planar.add(cast(u8, count))
                for i in count
                {
                    planar.add(flat[flatStart + (x + i) * 4 + channel])
                }

                x += count
            }
        }

        if y == Height / 2
        {
            damagedAt = planarStart
            mixed.add(flat.toSlice()[flatStart to])
        }
        else
        {
            mixed.add(planar.toSlice()[planarStart to])
        }
    }

    for resolution in Resolutions
    {
        let expected = expect Image.decode("flat.hdr", imageBytes(Header, flat.toSlice(), resolution).toSlice())
        for data in [ref planar, ref mixed]
        {
            let actual = expect Image.decode("planar.hdr", imageBytes(Header, data.toSlice(), resolution).toSlice())
            Swag.require(actual.width == expected.width and actual.height == expected.height)
            Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
        }

        // The first damaged scanline decides the error.
        var damaged = planar
        damaged[damagedAt + 3] += 1
        var errorOutcome: Swag.Error
        catch { discard try Image.decode("damaged.hdr", imageBytes(Header, damaged.toSlice()[until damaged.count - 100], resolution).toSlice()) } into errorOutcome
        Swag.require(errorOutcome.value() is InvalidFormatError)
        let failure = expect cast(*const InvalidFormatError, unwrap errorOutcome.value())
        Swag.require(failure.message == "Radiance scanline width differs from its resolution")
    }
}
