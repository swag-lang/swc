#global private
#global #[Swag.StrictSafety]

using Core, Core.Math

// The filter that builds mip levels as it was first written: every tap of every texel found and
// decoded from the format on its own.
func referenceDownsample(format: TextureFormat, source: [..] const u8, sourceWidth, sourceHeight, sourceDepth: u32, dest: [..] u8, destWidth, destHeight, destDepth: u32)
{
    let size = cast(u64, format.bytesPerTexel())
    for z in destDepth
    {
        let (z0, z1, zw) = Gpu.CpuTexel.taps(z, destDepth, sourceDepth)
        for y in destHeight
        {
            let (y0, y1, yw) = Gpu.CpuTexel.taps(y, destHeight, sourceHeight)
            for x in destWidth
            {
                let (x0, x1, xw) = Gpu.CpuTexel.taps(x, destWidth, sourceWidth)
                var sum: [4] f32
                for tap in 8
                {
                    let tx     = (tap & 1) != 0
                    let ty     = (tap & 2) != 0
                    let tz     = (tap & 4) != 0
                    let weight = (tx ? xw : 1 - xw) * (ty ? yw : 1 - yw) * (tz ? zw : 1 - zw)
                    if weight == 0
                    {
                        continue
                    }

                    let index = (cast(u64, tz ? z1 : z0) * sourceHeight + (ty ? y1 : y0)) * sourceWidth + (tx ? x1 : x0)
                    let value = Gpu.CpuTexel.decode(format, source.buffer, index)
                    for channel in 4
                    {
                        let product: f32 = value[channel] * weight
                        sum[channel] += product
                    }
                }

                let texel = Gpu.CpuTexel.encode(format, sum)
                Slice.copy(dest[((cast(u64, z) * destHeight + y) * destWidth + x) * size until ((cast(u64, z) * destHeight + y) * destWidth + x + 1) * size], texel[until size])
            }
        }
    }
}

// Fills `count` texels of `format` with values a texture holds: bytes for the integer formats, floats
// of both signs for the float ones.
func fillTexels(format: TextureFormat, bytes: [..] u8, state: *u32)
{
    let size = cast(u64, format.bytesPerTexel())
    var at   = 0_u64
    while at < bytes.count
    {
        var values: [4] f32
        for channel in 4
        {
            deref state     = deref state * #wrap 1664525 + #wrap 1013904223
            values[channel] = (cast(f32, (deref state >> 8) & 0xFFFF) / 8192) - 4
        }

        deref state = deref state * #wrap 1664525 + #wrap 1013904223
        if format == .Rgba8 or format == .Rgba8Srgb or format == .R8 or format == .Rgb10A2
        {
            for byte in size
            {
                deref state      = deref state * #wrap 1664525 + #wrap 1013904223
                bytes[at + byte] = cast #wrap (u8, deref state >> 16)
            }
        }
        else
        {
            let texel = Gpu.CpuTexel.encode(format, values)
            Slice.copy(bytes[at until at + size], texel[until size])
        }

        at += size
    }
}

// The filter of the CPU device gives the bytes of the filter as it was first written, for every format
// it filters, on sizes that halve, that do not, and on volumes.
#test
{
    let formats: [10] TextureFormat = [.Rgba8, .Rgba8Srgb, .R8, .Rgba16Float, .Rg16Float, .R16Float, .Rgba32Float, .Rg32Float, .R32Float, .Rgb10A2]
    let sizes:   [8] [3] u32        = [[2, 2, 1], [7, 5, 1], [8, 8, 1], [33, 17, 1], [64, 40, 1], [4, 4, 4], [5, 3, 3], [1, 9, 1]]
    var state = 12345_u32
    for format in formats
    {
        for size in sizes
        {
            let (width, height, depth) = (size[0], size[1], size[2])
            let (smallWidth, smallHeight, smallDepth) = (Math.max(width >> 1, 1), Math.max(height >> 1, 1), Math.max(depth >> 1, 1))
            let texel = cast(u64, format.bytesPerTexel())
            var source: Array!{u8}
            source.resize(cast(u64, width) * height * depth * texel)
            fillTexels(format, source.toSlice(), ref state)
            var expected, produced: Array!{u8}
            expected.resize(cast(u64, smallWidth) * smallHeight * smallDepth * texel)
            produced.resize(expected.count)
            referenceDownsample(format, source.toSlice(), width, height, depth, expected.toSlice(), smallWidth, smallHeight, smallDepth)
            Gpu.CpuTexel.downsample(format, source.toSlice(), width, height, depth, produced.toSlice(), smallWidth, smallHeight, smallDepth)
            Swag.require(Slice.equals(expected.toSlice(), produced.toSlice()), Format.toString("the mip filter differs for % % by % by %", format, width, height, depth))
        }
    }
}
