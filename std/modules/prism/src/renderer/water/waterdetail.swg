#global #[Swag.StrictSafety]
#global internal

using Core, Core.Math

// The repeatable capillary slopes and porous foam shared by water bodies.
// Lower mips retain the mean surface and foam coverage.
struct WaterDetail
{
    texture:        TextureHandle
    curvature:      TextureHandle
    entry:          Descriptor
    curvatureEntry: Descriptor
}

impl WaterDetail
{
    const Size = 128

    // The texels of an RGBA8 image, made by the compiler: they would take milliseconds of the first frame that shows water.
    alias Texels = [Size * Size * 4] u8
    private const Detail:    Texels = #run makeTexels()
    private const Curvature: Texels = #run makeSlopeDifferences(Detail)

    mtd prepare(device: IDevice) fail
    {
        if .entry.isValid()
        {
            return
        }

        let texture = try device.createTexture({Size, Size, format: .Rgba8}, Detail)
        defer #fail device.destroyTexture(texture)
        let entry = try device.createTextureDescriptor(texture)
        defer #fail device.destroyDescriptor(entry)

        let curvature = try device.createTexture({Size, Size, format: .Rgba8}, Curvature)
        defer #fail device.destroyTexture(curvature)
        .curvatureEntry = try device.createTextureDescriptor(curvature)
        .texture        = texture
        .entry          = entry
        .curvature      = curvature
    }

    mtd release(device: IDevice)
    {
        if .entry.isValid()
        {
            device.destroyDescriptor(.entry)
            device.destroyTexture(.texture)
            device.destroyDescriptor(.curvatureEntry)
            device.destroyTexture(.curvature)
        }

        deref me = {}
    }

    // Store two forward differences of both normal channels with a bias of 128.
    // Two texels of the 3.2 m tile match the smallest resolved caustic patch.
    private func makeSlopeDifferences(texels: Texels)->Texels
    {
        func difference(a, b: u8)->u8 => cast(u8, 128 + Math.clamp(cast(s32, b) - a, -127, 127))

        var result: Texels
        for z in Size
        {
            let row   = z * Size
            let north = ((z + 2) & (Size - 1)) * Size
            for x in Size
            {
                let at = (row + x) * 4
                let dx = (row + ((x + 2) & (Size - 1))) * 4
                let dz = (north + x) * 4
                result[at]     = difference(texels[at], texels[dx])
                result[at + 1] = difference(texels[at + 1], texels[dx + 1])
                result[at + 2] = difference(texels[at], texels[dz])
                result[at + 3] = difference(texels[at + 1], texels[dz + 1])
            }
        }

        return result
    }

    private func makeTexels()->Texels
    {
        func random(x, y, period, seed: u32)->f32
        {
            let hash = (x & (period - 1)) + (y & (period - 1)) * period + seed
            return Shading.unitOf(Shading.mixBits(hash))
        }

        func noise(p: Vector2, period, seed: u32)->f32
        {
            let x  = cast(u32, Math.floor(p.x))
            let y  = cast(u32, Math.floor(p.y))
            let fx = p.x - cast(f32, x)
            let fy = p.y - cast(f32, y)
            let tx = fx * fx * (3 - 2 * fx)
            let ty = fy * fy * (3 - 2 * fy)
            let a  = Math.lerp(random(x, y, period, seed), random(x + 1, y, period, seed), tx)
            let b  = Math.lerp(random(x, y + 1, period, seed), random(x + 1, y + 1, period, seed), tx)
            return Math.lerp(a, b, ty)
        }

        func byte(value: f32)->u8 => cast(u8, Math.round(Math.clamp(value, 0, 1) * 255))
        var heights: [Size * Size] f32
        var result:  Texels
        for y in Size
        {
            for x in Size
            {
                let p = Vector2{cast(f32, x) / Size, cast(f32, y) / Size}
                heights[y * Size + x] = 0.63 * noise(p * 8, 8, 236) + 0.27 * noise(p * 16, 16, 888) + 0.10 * noise(p * 32, 32, 1520)
            }
        }

        for y in Size
        {
            for x in Size
            {
                // Warped, overlapping patches break up the foam at several scales.
                let p      = Vector2{cast(f32, x) / Size, cast(f32, y) / Size}
                let warp   = Vector2{noise(p * 8, 8, 3271), noise(p * 8, 8, 5911)}
                let q      = p + warp * 0.19
                let lobes  = noise(q * 16, 16, 9331)
                let pores  = noise(q * 32, 32, 19733)
                let grains = noise(q * 64, 64, 24781)
                let foam   = Math.smoothstep(0.25, 0.76, 0.60 * lobes + 0.27 * pores + 0.13 * grains)

                let left   = heights[y * Size + ((x + Size - 1) & (Size - 1))]
                let right  = heights[y * Size + ((x + 1) & (Size - 1))]
                let top    = heights[((y + Size - 1) & (Size - 1)) * Size + x]
                let bottom = heights[((y + 1) & (Size - 1)) * Size + x]
                let texel  = (y * Size + x) * 4
                result[texel]     = byte(0.5 + (right - left) * 3.2)
                result[texel + 1] = byte(0.5 + (bottom - top) * 3.2)
                result[texel + 2] = byte(foam)
                result[texel + 3] = byte(heights[y * Size + x])
            }
        }

        return result
    }
}
