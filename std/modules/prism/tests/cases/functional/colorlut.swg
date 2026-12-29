#global private

using Core, Core.Math

const Look = """

    TITLE "Test cube"
    # Red changes fastest.
    LUT_3D_SIZE 2
    DOMAIN_MIN 0 0 0
    DOMAIN_MAX 1 1 1
    0 1 0
    0 1 1
    0 0 0
    0 0 1
    1 1 0
    1 1 1
    1 0 0
    1 0 1

    """

// Incomplete cubes and unsupported domains fail before they can replace the loaded look.
#test
{
    requireError(try ColorLut.parse("LUT_3D_SIZE 2\n0 0 0"))
    requireError(try ColorLut.parse("LUT_3D_SIZE 65\nDOMAIN_MIN -1 0 0"))
    requireError(try ColorLut.parse("LUT_3D_SIZE 66"))
}

// Strip coordinates and display-referred samples match the same .cube table.
#test
{
    var strip = Pixel.Image.create(4, 2, .RGBA8)
    let samples = [0_u8, 0, 0, 255, 0, 0, 255, 255, 255, 0, 0, 255, 255, 0, 255, 255,
                   0, 255, 0, 255, 0, 255, 255, 255, 255, 255, 0, 255, 255, 255, 255, 255]
    Slice.copy(strip.pixels.toSlice(), samples)
    let fromStrip = expect ColorLut.fromStrip(ref strip)
    let cube = expect ColorLut.parse(Look)
    Swag.require(fromStrip.size == cube.size)
    for texel, index in fromStrip.texels
    {
        for channel in 4
        {
            Swag.require(texel[channel] == cube.texels[index][channel])
        }
    }

    strip.pixels[16] = 128
    let encoded = expect ColorLut.fromStrip(ref strip)
    Swag.require(encoded.texels[0][0] == Gpu.CpuTexel.floatToHalf(128_f32 / 255))

    let invalid = Pixel.Image.create(3, 2, .RGBA8)
    requireError(try ColorLut.fromStrip(ref invalid))
}

// Verifies the display-space domain, texel centers, channel order and partial intensity.
#test
{
    const Side = 16_u32
    let look = expect ColorLut.parse(Look)
    Swag.require(look.size == 2)

    var radiance: Array!{Shading.F32x4}
    for y in Side
    {
        for x in Side
        {
            let pixel: Shading.F32x4 = [(x % 2) != 0 ? 0.25_f32 : 0, y != 0 ? 0.125_f32 : 0, 1, 1]
            radiance.add(pixel)
        }
    }

    for strength in [0.0_f32, 0.5, 1]
    {
        var trial: StageTrial
        trial.addTexture(Side, Side, .Rgba32Float, radiance.toSlice())
        trial.addVolume(look.size, look.size, look.size, .Rgba16Float, look.texels.toSlice())
        let push = Shading.TonemapPush{toneAndGrain: packToneAndGrain(.Clamp), lutControls: packColorLut(look.size, strength)}
        trial.draw!{Shading.TonemapPush}({desc: Renderer.toneMapDesc(), width: Side, height: Side}, push, func(push, tables)
        {
            push.source     = tables[0]
            push.lutTexture = (push.lutControls & 0xFFFFFF) != 0 ? tables[1] : 0
            push.sampler    = tables[2]
        })

        let pixels = cast([*] const Vector4, trial.results[0].toSlice().buffer)
        let corner = pixels[0]
        Swag.require(Math.abs(corner.x - strength) < 1e-5)
        Swag.require(Math.abs(corner.y - strength) < 1e-5)
        Swag.require(Math.abs(corner.z - (1 - strength)) < 1e-5)
        let interior = pixels[Side + 1]
        let red   = 1.055_f32 * Math.pow(0.25_f32, 1.0 / 2.4) - 0.055
        let green = 1.055_f32 * Math.pow(0.125_f32, 1.0 / 2.4) - 0.055
        Swag.require(Math.abs(interior.x - (red + (1 - red) * strength)) < 1e-4)
        Swag.require(Math.abs(interior.y - (green + (1 - 2 * green) * strength)) < 1e-4)
        Swag.require(Math.abs(interior.z - (1 + (red - 1) * strength)) < 1e-4)
        Swag.require(interior.w == 1)
    }
}
