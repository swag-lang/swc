#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

const HelmetNames: [5] string = ["glassplastic", "leatherparts", "lenses", "metalparts", "rubberwood"]

const AstcOptions: DecodeOptions = {transcodeTarget: .ASTC4x4}
const Etc2Options: DecodeOptions = {transcodeTarget: .ETC2}

// Squared error of `actual` against `expected`, over RGB or RGBA, as a PSNR.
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

// Every level of every FlightHelmet ETC1S texture transcodes to ETC2 RGB blocks that decode to
// exactly the RGBA8 path, and to ASTC blocks within 32 to 58 dB of it, like BC7.
#test
{
    for name in HelmetNames
    {
        let bytes     = loadFixtureBytes(Format.toString("flighthelmet-%-basecolor.ktx2", name))
        var etcReader = expect ImageReader.decode("helmet.ktx2", bytes.toSlice(), Etc2Options)
        var astReader = expect ImageReader.decode("helmet.ktx2", bytes.toSlice(), AstcOptions)
        for level in etcReader.info.frames.count
        {
            let decoded = expect etcReader.read(cast(u32, level))
            let side    = 64 >> level
            let blocks  = cast(u64, (side + 3) / 4) * cast(u64, (side + 3) / 4)

            let etc2 = expect etcReader.readCompressedTexture(cast(u32, level))
            Swag.require(etc2.format == .ETC2RGB and etc2.isSrgb and not etc2.hasAlpha)
            Swag.require(etc2.width == side and etc2.data().count == blocks * 8)
            Swag.require(psnr(expect etc2.decode(), decoded, withAlpha: true) == 100.0)

            let astc = expect astReader.readCompressedTexture(cast(u32, level))
            Swag.require(astc.format == .ASTC4x4 and astc.data().count == blocks * 16)
            Swag.require(psnr(expect astc.decode(), decoded, withAlpha: true) >= 31)
        }
    }
}

// An ETC1S texture with an alpha slice transcodes to ETC2 RGBA, whose colors stay exact and
// whose alpha comes close, and to dual-plane ASTC blocks close to the RGBA8 path.
#test
{
    let bytes   = loadFixtureBytes("ktxsoftware-alpha-simple-basislz.ktx2")
    var reader  = expect ImageReader.decode("alpha.ktx2", bytes.toSlice(), Etc2Options)
    let decoded = expect reader.read(0)
    let etc2    = expect reader.readCompressedTexture(0)
    Swag.require(etc2.format == .ETC2RGBA and etc2.hasAlpha and etc2.data().count == 4 * 16)
    let etcImage = expect etc2.decode()
    Swag.require(psnr(etcImage, decoded, withAlpha: false) == 100.0)
    Swag.require(psnr(etcImage, decoded, withAlpha: true) >= 50)

    var astReader = expect ImageReader.decode("alpha.ktx2", bytes.toSlice(), AstcOptions)
    let astc      = expect astReader.readCompressedTexture(0)
    Swag.require(astc.format == .ASTC4x4 and astc.hasAlpha)
    let astImage = expect astc.decode()
    Swag.require(psnr(astImage, decoded, withAlpha: true) >= 41)
    Swag.require(astImage.pixelColor(3, 3).a < 255)
}

// Corrupted ETC1S files transcode to ASTC or ETC2, or fail with a format error.
#test
{
    var state = 0x2545F491_u32

    func next(state: *u32)->u32
    {
        deref state ^= deref state << 13
        deref state ^= deref state >> 17
        deref state ^= deref state << 5
        return deref state
    }

    const Limits: [2] DecodeOptions = [{transcodeTarget: .ASTC4x4, maxPixels: 1 << 16, maxFrames: 64}, {transcodeTarget: .ETC2, maxPixels: 1 << 16, maxFrames: 64}]
    var decoded, rejected: u32
    for name in ["metalparts", "rubberwood"]
    {
        let original = loadFixtureBytes(Format.toString("flighthelmet-%-basecolor.ktx2", name))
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
                var reader = try ImageReader.decode("fuzz.ktx2", bytes.toSlice()[0 until count], Limits[trial % 2])
                for frame in reader.info.frames.count
                {
                    let source = try reader.readCompressedTexture(cast(u32, frame))
                    discard try source.decode()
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
