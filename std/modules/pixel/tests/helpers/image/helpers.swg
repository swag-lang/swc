#global #[Swag.StrictSafety]
#global internal

using Swag, Core

// Folds the color of every pixel into one FNV-1a value.
func hashImage(image: *Image)->u64
{
    var hash = 14695981039346656037_u64
    for y in image.height
    {
        for x in image.width
        {
            hash = (hash ^ cast(u64, image.pixelColor(cast(s32, x), cast(s32, y)).argb)) * #wrap 1099511628211_u64
        }
    }

    return hash
}

// Returns the peak signal-to-noise ratio between two pictures in decibels, 100 when they are identical.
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

// Reads a whole fixture into memory.
func loadFixtureBytes(fileName: string)->Array!{u8}
{
    return expect File.readAllBytes(getTestFixturePath(fileName))
}

// Stores a big-endian 32-bit word at the byte `offset`, as an ICC profile lays it out.
func putBigEndianWord(buffer: [..] u8, offset: u64, value: u32)
{
    Math.writeBigEndian!{u32}(buffer, offset, value)
}

// Checks that decoding `bytes` as `name` fails because they do not follow the format.
func requireInvalidImage(name: string, bytes: [..] const u8)
    where waits
{
    var error: Swag.Error
    discard catch Image.decode(name, bytes) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// Steps a xorshift generator, which places reproducible corruptions.
func nextRandom(state: *u32)->u32
{
    deref state ^= deref state << 13
    deref state ^= deref state >> 17
    deref state ^= deref state << 5
    return deref state
}
