#global private
#global #[Swag.StrictSafety]

// Texel encoders round to nearest even and pin their byte values.
#test
{
    let rgba = Gpu.CpuTexel.encode(.Rgba8, [0.5, 1, 0, 1])
    Swag.require(rgba[0] == 128 and rgba[1] == 255 and rgba[2] == 0)

    let srgb = Gpu.CpuTexel.encode(.Rgba8Srgb, [0.5, 1, 0, 1])
    Swag.require(srgb[0] == 188 and srgb[1] == 255)

    let half = Gpu.CpuTexel.encode(.Rgba16Float, [1, 0.5, 2, 0])
    Swag.require(half[0] == 0x00 and half[1] == 0x3C and half[2] == 0x00 and half[3] == 0x38 and half[5] == 0x40)
}
