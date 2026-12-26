#global internal

using Core, Core.Math

// The repeatable slopes and foam cells shared by water bodies. Lower mips turn
// capillary slopes into the mean surface and preserve the foam's mean coverage.
struct WaterDetail
{
    texture: TextureHandle
    entry:   Descriptor
}

impl WaterDetail
{
    const Size = 128

    mtd prepare(device: IDevice) fail
    {
        if .entry.isValid()
        {
            return
        }

        let texels  = makeTexels()
        let texture = try device.createTexture({Size, Size, format: .Rgba8}, texels.toSlice())
        defer #fail device.destroyTexture(texture)
        .entry   = try device.createTextureDescriptor(texture)
        .texture = texture
    }

    mtd release(device: IDevice)
    {
        if .entry.isValid()
        {
            device.destroyDescriptor(.entry)
            device.destroyTexture(.texture)
        }

        deref me = {}
    }

    private func makeTexels()->Array!{u8}
    {
        func random(x, y, period, seed: u32)->f32
        {
            let hash = (x & (period - 1)) + (y & (period - 1)) * period + seed
            let a    = (hash ^ (hash >> 16)) * 0x7FEB352D_u32
            let b    = (a ^ (a >> 15)) * 0x846CA68B_u32
            return cast(f32, (b ^ (b >> 16)) >> 8) * (1.0 / 16777216.0)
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
        var result:  Array!{u8}
        result.resize(Size * Size * 4)
        for y in Size
        {
            for x in Size
            {
                let p = Vector2{cast(f32, x) / Size, cast(f32, y) / Size}
                heights[y * Size + x] = 0.63 * noise(p * 8, 8, 236) + 0.27 * noise(p * 16, 16, 888) + 0.10 * noise(p * 32, 32, 1520)
            }
        }

        const Cells = 24

        // Search the periodic neighbors of each cell and keep the two closest seeds.
        for y in Size
        {
            for x in Size
            {
                let p      = Vector2{cast(f32, x) * Cells / Size, cast(f32, y) * Cells / Size}
                let cx     = cast(s32, Math.floor(p.x))
                let cy     = cast(s32, Math.floor(p.y))
                var first  = Swag.F32.Max
                var second = first
                for j in -1 to 1
                {
                    for i in -1 to 1
                    {
                        let u = cast(u32, (cx + i + Cells) % Cells)
                        let v = cast(u32, (cy + j + Cells) % Cells)

                        // A power-of-two hash period does not constrain the cells' tile period.
                        let point = Vector2{cast(f32, cx + i) + 0.10 + random(u, v, 32, 9331) * 0.80,
                                            cast(f32, cy + j) + 0.10 + random(u, v, 32, 19733) * 0.80}
                        let distance = (point - p).lengthSquared()
                        if distance < first
                        {
                            second = first
                            first  = distance
                        }
                        else
                        {
                            second = Math.min(second, distance)
                        }
                    }
                }

                let left   = heights[y * Size + ((x + Size - 1) & (Size - 1))]
                let right  = heights[y * Size + ((x + 1) & (Size - 1))]
                let top    = heights[((y + Size - 1) & (Size - 1)) * Size + x]
                let bottom = heights[((y + 1) & (Size - 1)) * Size + x]
                let texel  = (y * Size + x) * 4
                result[texel]     = byte(0.5 + (right - left) * 3.2)
                result[texel + 1] = byte(0.5 + (bottom - top) * 3.2)
                result[texel + 2] = byte(1 - Math.clamp((second - first) * 3.8, 0, 1))
                result[texel + 3] = byte(heights[y * Size + x])
            }
        }

        return result
    }
}
