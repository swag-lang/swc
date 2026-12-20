#global internal
#global namespace SoftGpu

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

// Creates a float texture whose texel `(x, y)` of level zero holds `x + 10 * y` in every channel
// but alpha, and a constant `100 * (level + 1)` in the deeper levels.
func makeRamp(width, height, levels: u32)->Texture
{
    var texture = makeTexture2D(.Rgba32Float, width, height, levels)
    for y in height
    {
        for x in width
        {
            let value = cast(f32, x) + 10 * cast(f32, y)
            texture.storeFloat(cast(s32, x), cast(s32, y), 0, 0, 0, 0, {value, value, value, 1})
        }
    }

    for level in 1 until levels
    {
        let value = 100 * cast(f32, level + 1)
        texture.clear(level, 0, {value, value, value, 1})
    }

    return texture
}

// Samples at normalized coordinates with an explicit level of detail and returns the first channel.
func sampleLod(texture: *const Texture, sampler: *const Sampler, u, v: f32, lod: f32 = 0)->f32
{
    let request: SampleRequest = {coord: {u, v, 0}, lodMode: .Explicit, lod: lod}
    return Sampling.sample(texture, sampler, request).x
}

// Loads a texture and its reference texels, then interleaves them for the block checks.
func loadBlockFixture(name, extension: string,
                      headerBytes, blockBytes, texelBytes, count: u64,
                      referenceName = "",
                      loc: Swag.SourceCodeLocation = #callerlocation)->Array!{u8}
{
    let texturePath = Prism.testFixturePath(Format.toString("%.%", name, extension), loc)
    let answerName  = referenceName.count ? referenceName : name
    let answerPath  = Prism.testFixturePath(Format.toString("%.bin", answerName), loc)
    let texture     = expect File.readAllBytes(texturePath)
    let answers     = expect File.readAllBytes(answerPath)
    Swag.require(texture.count == headerBytes + count * blockBytes)
    Swag.require(answers.count == count * texelBytes)
    var result: #returntype
    result.reserve(count * (blockBytes + texelBytes))
    let blocks = texture.toSlice()
    let texels = answers.toSlice()
    for index in count
    {
        let blockStart = headerBytes + index * blockBytes
        let texelStart = index * texelBytes
        result.add(blocks[blockStart until blockStart + blockBytes])
        result.add(texels[texelStart until texelStart + texelBytes])
    }

    return result
}

// Decodes known-answer blocks. `cases` holds, for each case, the bytes of one block of `blockBytes`
// bytes followed by the 16 expected RGBA texels as bytes, row by row. An sRGB format decodes its
// color through the exact 8-bit curve and keeps alpha linear.
func requireBlocks(format: Image.Format, blockBytes: u32, cases: [..] const u8)
{
    let stride  = cast(u64, blockBytes) + 64
    let srgb    = format.isSrgb()
    var texture = makeTexture2D(format, 4, 4)
    var wrong   = 0
    for index in cases.count / stride
    {
        let start = index * stride
        expect texture.upload(0, 0, cases[start to start + blockBytes - 1])
        for texel in 16
        {
            let value   = texture.fetchFloat(cast(s32, texel & 3), cast(s32, texel >> 2), 0, 0, 0, 0)
            let offset  = start + blockBytes + cast(u64, texel) * 4
            let channel = [value.x, value.y, value.z, value.w]
            var bad     = false
            for c in 4
            {
                let byte     = cast(u32, cases[offset + cast(u64, c)])
                let expected = (srgb and c < 3) ? srgbToLinear(byte) : cast(f32, byte) / 255
                if bitsOf(channel[c]) != bitsOf(expected)
                {
                    bad = true
                }
            }

            if bad
            {
                Console.printf("block % texel % got % % % % expected % % % %\n",
                               index,
                               texel,
                               value.x,
                               value.y,
                               value.z,
                               value.w,
                               cases[offset],
                               cases[offset + 1],
                               cases[offset + 2],
                               cases[offset + 3])
                wrong += 1
            }
        }
    }

    Swag.require(wrong == 0)
}

// Decodes known-answer BC6H blocks. `cases` holds, for each case, the 16 bytes of a block followed by
// the expected 16 RGBA texels, each channel as the 16-bit pattern of a half-float, little-endian.
func requireHalfBlocks(format: Image.Format, cases: [..] const u8)
{
    let stride  = 16 + 128
    var texture = makeTexture2D(format, 4, 4)
    var wrong   = 0
    for index in cases.count / stride
    {
        let start = index * stride
        expect texture.upload(0, 0, cases[start to start + 15])
        for texel in 16
        {
            let value   = texture.fetchFloat(cast(s32, texel & 3), cast(s32, texel >> 2), 0, 0, 0, 0)
            let offset  = start + 16 + cast(u64, texel) * 8
            let channel = [value.x, value.y, value.z, value.w]
            for c in 4
            {
                let low      = cast(u32, cases[offset + cast(u64, c) * 2])
                let high     = cast(u32, cases[offset + cast(u64, c) * 2 + 1])
                let expected = halfToFloat(low | (high << 8))
                if bitsOf(channel[c]) != bitsOf(expected)
                {
                    Console.printf("block % texel % channel % got % expected %\n", index, texel, c, channel[c], expected)
                    wrong += 1
                }
            }
        }
    }

    Swag.require(wrong == 0)
}

// Decodes known-answer ASTC blocks in the sRGB format. `cases` holds, for each case, the 16 bytes of
// a block followed by the 16 RGB bytes of the reference. Color decodes through the exact 8-bit curve;
// alpha is linear and must equal what the same block gives in the linear format.
func requireAstcSrgb(cases: [..] const u8)
{
    let stride = 16 + 48
    var srgb   = makeTexture2D(.Astc4x4Srgb, 4, 4)
    var linear = makeTexture2D(.Astc4x4, 4, 4)
    var wrong  = 0
    for index in cases.count / stride
    {
        let start = index * stride
        expect srgb.upload(0, 0, cases[start to start + 15])
        expect linear.upload(0, 0, cases[start to start + 15])
        for texel in 16
        {
            let value   = srgb.fetchFloat(cast(s32, texel & 3), cast(s32, texel >> 2), 0, 0, 0, 0)
            let alpha   = linear.fetchFloat(cast(s32, texel & 3), cast(s32, texel >> 2), 0, 0, 0, 0).w
            let offset  = start + 16 + cast(u64, texel) * 3
            let channel = [value.x, value.y, value.z]
            var bad     = bitsOf(value.w) != bitsOf(alpha)
            for c in 3
            {
                if bitsOf(channel[c]) != bitsOf(srgbToLinear(cast(u32, cases[offset + cast(u64, c)])))
                {
                    bad = true
                }
            }

            if bad
            {
                Console.printf("block % texel % got % % % % expected % % %\n",
                               index,
                               texel,
                               value.x,
                               value.y,
                               value.z,
                               value.w,
                               cases[offset],
                               cases[offset + 1],
                               cases[offset + 2])
                wrong += 1
            }
        }
    }

    Swag.require(wrong == 0)
}
