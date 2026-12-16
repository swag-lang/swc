#global internal

using Swag, Core, SoftGpu.Image

// Requires two byte sequences to be identical.
func requireBytes(actual: [..] const u8, expected: [..] const u8)
{
    Swag.require(actual.count == expected.count)
    for index in expected.count
    {
        Swag.require(actual[index] == expected[index])
    }
}

// Creates a single-level 2D texture, or stops the test.
func makeTexture2D(format: Image.Format, width, height: u32, levels: u32 = 1)->Texture
{
    return expect Texture.create({format: format, width: width, height: height, levels: levels})
}

// Returns the float bits of a value, to compare floats exactly.
func bitsOf(value: f32)->u32 => cast #bit (u32, value)
