#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// The five ETC1S base color textures of the Khronos FlightHelmet sample, trimmed to their 64x64
// mip chain, with a PSNR floor 1 dB under what each reaches against its box-filtered source PNG.
struct HelmetTexture
{
    name:    string
    minPsnr: f64
}

const HelmetTextures: [5] HelmetTexture = [
    {"glassplastic", 25.5},
    {"leatherparts", 33.5},
    {"lenses",       33.5},
    {"metalparts",   24},
    {"rubberwood",   30}]

// Peak signal-to-noise ratio of `actual` against `expected`, over RGB or RGBA.
func psnr(actual, expected: Image, withAlpha: bool)->f64
{
    Swag.require(actual.width == expected.width and actual.height == expected.height)
    var squared: f64
    for y in actual.height
    {
        for x in actual.width
        {
            let a = actual.pixelColor(x, y)
            let e = expected.pixelColor(x, y)
            let channels: [4] f64 = [cast(f64, a.r) - e.r, cast(f64, a.g) - e.g, cast(f64, a.b) - e.b, withAlpha ? cast(f64, a.a) - e.a : 0]
            for c in channels
            {
                squared += c * c
            }
        }
    }

    let samples = cast(f64, actual.width) * actual.height * (withAlpha ? 4.0 : 3.0)
    return squared ? 10.0 * Math.log10(255.0 * 255.0 * samples / squared) : 100.0
}

func loadFixtureBytes(fileName: string)->Array!{u8}
{
    return expect File.readAllBytes(getTestFixturePath(fileName))
}

// Every ETC1S texture of FlightHelmet decodes close to its source image.
#test
{
    for texture in HelmetTextures
    {
        let image   = expect Image.load(getTestFixturePath(Format.toString("flighthelmet-%-basecolor.ktx2", texture.name)))
        let source  = expect Image.load(getTestFixturePath(Format.toString("flighthelmet-%-basecolor.png", texture.name)))
        let quality = psnr(image, source, withAlpha: false)
        assertImage(image, 64, 64, .RGBA8)
        Swag.require(quality >= texture.minPsnr)
    }
}

// Each level of the mip chain decodes from the same global codebooks.
#test
{
    let bytes  = loadFixtureBytes("flighthelmet-metalparts-basecolor.ktx2")
    var reader = expect ImageReader.decode("metalparts.ktx2", bytes.toSlice())
    Swag.require(reader.info.frames.count == 7)
    for level in 7
    {
        let image = expect reader.read(cast(u32, level))
        let side  = 64 >> level
        assertImage(image, side, side, .RGBA8)
    }

    // Each level stays close to a 2x2 reduction of the level above it.
    for level in 4
    {
        let upper = expect reader.read(cast(u32, level))
        let lower = expect reader.read(cast(u32, level + 1))
        var squared: f64
        for y in lower.height
        {
            for x in lower.width
            {
                var sum: [3] s32
                for dy in 2
                {
                    for dx in 2
                    {
                        let color = upper.pixelColor(x * 2 + cast(s32, dx), y * 2 + cast(s32, dy))
                        sum[0] += color.r
                        sum[1] += color.g
                        sum[2] += color.b
                    }
                }

                let color = lower.pixelColor(x, y)
                let delta: [3] f64 = [sum[0] / 4.0 - color.r, sum[1] / 4.0 - color.g, sum[2] / 4.0 - color.b]
                for d in delta
                {
                    squared += d * d
                }
            }
        }

        let quality = 10.0 * Math.log10(255.0 * 255.0 * 3 * lower.width * lower.height / squared)
        Swag.require(quality >= 19)
    }
}

// An alpha slice fills the alpha channel.
#test
{
    let image  = expect Image.load(getTestFixturePath("ktxsoftware-alpha-simple-basislz.ktx2"))
    let source = expect Image.load(getTestFixturePath("ktxsoftware-alpha-simple.png"))
    assertImage(image, 8, 8, .RGBA8)
    Swag.require(image.pixelColor(3, 3).a < 255)
    Swag.require(psnr(image, source, withAlpha: true) >= 45)
}

// Corrupted files decode or fail with a format error; they never crash.
#test
{
    var state = 0x9E3779B9_u32

    func next(state: *u32)->u32
    {
        deref state ^= deref state << 13
        deref state ^= deref state >> 17
        deref state ^= deref state << 5
        return deref state
    }

    // Small limits keep a corrupted size from allocating a large image.
    const Limits: DecodeOptions = {maxPixels: 1 << 16, maxFrames: 64}
    var decoded, rejected: u32
    for texture in HelmetTextures
    {
        let original = loadFixtureBytes(Format.toString("flighthelmet-%-basecolor.ktx2", texture.name))
        for trial in 200
        {
            var bytes = original
            var count = bytes.count
            if trial % 8 == 7
            {
                count = 80 + next(ref state) % cast(u32, bytes.count - 80)
            }
            else
            {
                for 1 + next(ref state) % 4
                {
                    bytes[next(ref state) % cast(u32, bytes.count)] ^= cast(u8, 1 + next(ref state) % 255)
                }
            }

            var error: Swag.Error
            catch
            {
                var reader = try ImageReader.decode("fuzz.ktx2", bytes.toSlice()[0 until count], Limits)
                for frame in reader.info.frames.count
                {
                    discard try reader.read(cast(u32, frame))
                    discard try reader.readCompressedTexture(cast(u32, frame))
                }
            } into error

            if let failure = error.value()
            {
                Swag.require(failure is Errors.InvalidFormatError or failure is Errors.UnsupportedFormatError)
                rejected += 1
            }
            else
            {
                decoded += 1
            }
        }
    }

    Swag.require(decoded > 0 and rejected > 0)
}

// A BasisLZ image transcodes to BC7 blocks that decode close to the RGBA8 path, at every level.
#test
{
    for texture in HelmetTextures
    {
        let bytes  = loadFixtureBytes(Format.toString("flighthelmet-%-basecolor.ktx2", texture.name))
        var reader = expect ImageReader.decode("helmet.ktx2", bytes.toSlice())
        for level in reader.info.frames.count
        {
            let source = expect reader.readCompressedTexture(cast(u32, level))
            let side   = 64 >> level
            Swag.require(source.format == .BC7 and source.width == side and source.height == side)
            Swag.require(source.level == level and source.isSrgb and not source.hasAlpha)
            let blocksPerSide = cast(u64, (side + 3) / 4)
            Swag.require(source.data().count == blocksPerSide * blocksPerSide * 16)

            let transcoded = expect source.decode()
            let decoded    = expect reader.read(cast(u32, level))
            Swag.require(psnr(transcoded, decoded, withAlpha: true) >= 30)
        }
    }

    let alphaBytes  = loadFixtureBytes("ktxsoftware-alpha-simple-basislz.ktx2")
    var alphaReader = expect ImageReader.decode("alpha.ktx2", alphaBytes.toSlice())
    let alphaSource = expect alphaReader.readCompressedTexture(0)
    Swag.require(alphaSource.hasAlpha)
    let transcoded = expect alphaSource.decode()
    let decoded    = expect alphaReader.read(0)
    Swag.require(psnr(transcoded, decoded, withAlpha: true) >= 45)
    Swag.require(transcoded.pixelColor(3, 3).a == decoded.pixelColor(3, 3).a)
}
