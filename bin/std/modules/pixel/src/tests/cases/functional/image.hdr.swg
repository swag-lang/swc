#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors

const Header = "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n"

func imageBytes(header: string, pixels: const [..] u8, resolution: string = "")->Array!{u8}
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
    let rgb = cast(const [*] f32, image.pixels.storage())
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
        let rgb = cast(const [*] f32, image.pixels.storage())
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
    let rgb   = cast(const [*] f32, image.pixels.storage())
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
    func invalid(data: const [..] u8)
    {
        var decoded: Image
        var issue:   Swag.Error
        catch { decoded = try Image.decode("invalid.hdr", data) } as issue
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
    catch { decoded = try Image.decode("limit.hdr", manyPixels.toSlice(), {decodePixels: false, maxPixels: 63}) } as limited
    Swag.require(limited.value() is UnsupportedFormatError)

    let onePixel = imageBytes(Header, "", "-Y 1 +X 1\n")
    var bytesLimited: Swag.Error
    catch { decoded = try Image.decode("limit.hdr", onePixel.toSlice(), {decodePixels: false, maxDecodedBytes: 11}) } as bytesLimited
    Swag.require(bytesLimited.value() is UnsupportedFormatError)
}
