#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Cook.VirtualTexture

func atlas(width, height: s32)->Pixel.Image
{
    var image = Pixel.Image.create(width, height, .RGBA8)
    for texel in image.pixels.count / 4
    {
        let x = texel % cast(u64, width)
        let y = texel / cast(u64, width)
        image.pixels[texel * 4]     = cast(u8, (x * 7 + y * 31) & 255)
        image.pixels[texel * 4 + 1] = cast(u8, (x * 19 + y * 5) & 255)
        image.pixels[texel * 4 + 2] = cast(u8, (x * 3 + y * 11) & 255)
        image.pixels[texel * 4 + 3] = cast(u8, (x * 13 + y * 23) & 255)
    }

    return image
}

func referenceWrap(value, count: s64, mode: TextureWrap)->u64
{
    switch mode
    {
    case .ClampToEdge: return cast(u64, Math.clamp(value, 0, count - 1))
    case .Repeat: return cast(u64, value - count * cast(s64, Math.floor(cast(f64, value) / cast(f64, count))))
    default:
        let tile = cast(s64, Math.floor(cast(f64, value) / cast(f64, count)))
        let step = value - tile * count
        return cast(u64, tile % 2 == 0 ? step : count - 1 - step)
    }
}

// Read the tail first, then compare every texel of independently selected pages against the
// existing whole-mip cooker, including mixed wrap axes, odd borders and the 1x1 tail.
#test
{
    let image = atlas(257, 259)
    let cook = TextureCook.create(true, .Rgba8, linearLight: true)
    let whole = expect cook.cook(image)
    var files = documentFiles()
    let path  = files.write("paged-color.swagpack", [])
    let wraps: [3] TextureWrap = [.Repeat, .ClampToEdge, .MirroredRepeat]
    for wrap, index in wraps
    {
        let vertical = wraps[(index + 1) % wraps.count]
        let options = Options{format: .Rgba8, usage: .Color, wrapS: wrap, wrapT: vertical, gutter: 4}
        expect Cook.VirtualTexture.cook(path.toString(), ref image, options, key: 42)
        var file = Streaming.FileSource.create({threads: 1})
        var source: Streaming.Pack.Source
        source.open(expect Streaming.Pack.Index.load(path.toString()), path.toString(), ref file)
        let layout = expect describe(source.packIndex())
        Swag.require(layout.width() == 257 and layout.height() == 259)
        Swag.require(layout.levels() == 9 and layout.tailMip() == 2)
        Swag.require(layout.options().wrapT == vertical and source.packIndex().key == 42)
        for mip in reversed(9_u32)
        {
            let width  = Math.max(257_u32 >> mip, 1)
            let height = Math.max(259_u32 >> mip, 1)
            for py in reversed((height + 127) / 128)
            {
                for px in reversed((width + 127) / 128)
                {
                    let page = expect readPage(ref source, {mip, px, py})
                    Swag.require(page.coord.mip == mip and page.coord.x == px and page.coord.y == py)
                    let extent = page.extent
                    Swag.require(extent.width == Math.min(width - px * 128, 128))
                    Swag.require(extent.height == Math.min(height - py * 128, 128))
                    Swag.require(page.bytes.count == cast(u64, extent.storedWidth) * extent.storedHeight * 4)
                    for y in extent.storedHeight
                    {
                        let sy = referenceWrap(cast(s64, py * 128 + y) - 4, height, vertical)
                        for x in extent.storedWidth
                        {
                            let sx = referenceWrap(cast(s64, px * 128 + x) - 4, width, wrap)
                            let at = cast(u64, y * extent.storedWidth + x) * 4
                            let from = (sy * width + sx) * 4
                            Swag.require(page.bytes.toSlice()[at until at + 4] == whole.levels[mip].toSlice()[from until from + 4])
                        }
                    }
                }
            }
        }
    }
}

// A bad page in the last column of an odd extent falls back to the last valid
// parent column. The healthy neighbor and each independent tail resource still work.
#test
{
    let image = atlas(257, 23)
    var files = documentFiles()
    let path  = files.write("paged-scalar.swagpack", [])
    expect Cook.VirtualTexture.cook(path.toString(), ref image, {format: .R8, usage: .Alpha, gutter: 8})
    let index = expect Streaming.Pack.Index.load(path.toString())
    let damaged = index.find("page/0/2/0")
    Swag.require(damaged != Streaming.Pack.NoResource)
    let chunk = index.chunk(index.resourceChunks(damaged).first)
    scope
    {
        var stream = expect File.open(path.toString(), .Open, .ReadWrite, .Zero)
        expect stream.seek(.Begin, cast(s64, chunk.fileOffset))
        var bytes: [1] u8
        Swag.require(expect stream.readExact(bytes))
        bytes[0] ^= 0x40
        expect stream.writeAllAt(chunk.fileOffset, bytes)
    }

    var file = Streaming.FileSource.create({threads: 1})
    var source: Streaming.Pack.Source
    source.open(index, path.toString(), ref file)
    let tail = expect readPage(ref source, {1, 0, 0})
    let fallback = expect readPage(ref source, {0, 2, 0})
    Swag.require(fallback.coord.mip == 1 and fallback.coord.x == 0 and fallback.coord.y == 0)
    Swag.require(tail.extent.storedWidth == 144 and tail.bytes.toSlice() == fallback.bytes.toSlice())
    let neighbor = expect readPage(ref source, {0, 1, 0})
    Swag.require(neighbor.coord.mip == 0 and neighbor.coord.x == 1)
    let sample = cast(u64, 8 * neighbor.extent.storedWidth + 8)
    Swag.require(neighbor.bytes[sample] == image.pixels[(22 * 257 + 128) * 4 + 3])
    requireError(try source.readResource("page/0/2/0"))
    requireError(try readPage(ref source, {0, 3, 0}))
    requireError(try readPage(ref source, {9, 0, 0}))
}

// In clamp mode, page blocks match the independently encoded whole level exactly across
// both page boundaries and at the odd right and bottom edges. Compare every plane.
#test
{
    let image = atlas(257, 131)
    var alpha = Pixel.Image.create(image.width, image.height, .RGBA8, image.pixels.toSlice())
    for texel in alpha.pixels.count / 4
    {
        alpha.pixels[texel * 4] = image.pixels[texel * 4 + 3]
    }

    var files = documentFiles()
    let path = files.write("paged-blocks.swagpack", [])
    let formats: [5] TextureFormat = [.Bc1, .Bc4, .Bc4, .Bc5, .Bc7]
    let usages: [5] Usage = [.Color, .Scalar, .Alpha, .Normal, .Color]
    for format, i in formats
    {
        let usage = usages[i]
        expect Cook.VirtualTexture.cook(path.toString(), ref image, {format, usage, wrapS: .ClampToEdge, wrapT: .ClampToEdge, gutter: 4})
        var file = Streaming.FileSource.create({threads: 1})
        var source: Streaming.Pack.Source
        source.open(expect Streaming.Pack.Index.load(path.toString()), path.toString(), ref file)

        var whole: Array!{u8}
        if format == .Bc5
        {
            whole = expect Pixel.CompressedTextureSource.encodeNormalPlanes(image)
        }
        else
        {
            let blocks = format == .Bc1 ? Pixel.CompressedTextureFormat.BC1 :
                         (format == .Bc4 ? Pixel.CompressedTextureFormat.BC4 : Pixel.CompressedTextureFormat.BC7)
            let encoded = expect Pixel.CompressedTextureSource.encode(usage == .Alpha ? alpha : image, blocks)
            whole.add(encoded.data())
        }

        for coord in [Coord{0, 0, 0}, Coord{0, 1, 0}, Coord{0, 2, 1}]
        {
            let page = expect readPage(ref source, coord)
            let planes = format == .Bc5 ? 2_u64 : 1_u64
            let storedColumns = cast(u64, page.extent.storedWidth) / 4
            let storedRows = cast(u64, page.extent.storedHeight) / 4
            let firstBlockX = cast(s64, coord.x * 32) - 1
            let firstBlockY = cast(s64, coord.y * 32) - 1
            let wholeColumns = 65_u64
            let wholeRows = 33_u64
            for plane in planes
            {
                let bpb = format == .Bc1 or format == .Bc4 or plane == 1 ? 8_u64 : 16_u64
                let fullPlane = plane * wholeColumns * wholeRows * 16
                let pagePlane = plane * storedColumns * storedRows * 16
                for y in storedRows
                {
                    let sy = firstBlockY + cast(s64, y)
                    if sy < 0 or sy >= cast(s64, wholeRows)
                    {
                        continue
                    }

                    for x in storedColumns
                    {
                        let sx = firstBlockX + cast(s64, x)
                        if sx < 0 or sx >= cast(s64, wholeColumns)
                        {
                            continue
                        }

                        let start = pagePlane + (y * storedColumns + x) * bpb
                        let from = fullPlane + (cast(u64, sy) * wholeColumns + cast(u64, sx)) * bpb
                        Swag.require(page.bytes.toSlice()[start until start + bpb] == whole.toSlice()[from until from + bpb])
                    }
                }
            }
        }
    }
}

// Traditional mip packs remain readable by the traditional pack reader.
#test
{
    let image = atlas(7, 5)
    let cook = TextureCook.create(true, .Rgba8, linearLight: false)
    let cooked = expect cook.cook(image)
    let bytes = TextureCook.pack(cooked, {})
    let index = expect Streaming.Pack.Index.parse(bytes.toSlice())
    requireError(try describe(ref index))
    var file: Streaming.MemorySource
    file.add("legacy", bytes.toSlice())
    var source: Streaming.Pack.Source
    source.open(index, "legacy", ref file)
    let tail = expect source.readResource("texture")
    Swag.require(tail.count == (3 * 2 + 1) * 4)
}

// Compare filtered samples to the full image using the software GPU sampler at the same
// 16:1 footprints. A four-texel gutter clips at least one footprint near a page edge.
#test
{
    let image = atlas(256, 256)
    let mipCook = TextureCook.create(true, .Rgba8, linearLight: false)
    let levels = expect mipCook.cook(image)
    var whole = expect Gpu.SoftGpu.Image.Texture.create({width: 256, height: 256})
    expect whole.upload(0, 0, levels.levels[0].toSlice())

    let reference: Gpu.SoftGpu.Image.Sampler = {maxAnisotropy: 16}
    let sampler: Gpu.SoftGpu.Image.Sampler = {maxAnisotropy: 16, addressU: .ClampToEdge, addressV: .ClampToEdge}
    var files = documentFiles()
    let path  = files.write("paged-anisotropy.swagpack", [])
    for gutter in [4_u32, 8, 16]
    {
        expect Cook.VirtualTexture.cook(path.toString(), ref image, {gutter: gutter})
        var file = Streaming.FileSource.create({threads: 1})
        var source: Streaming.Pack.Source
        source.open(expect Streaming.Pack.Index.load(path.toString()), path.toString(), ref file)
        let page = expect readPage(ref source, {0, 0, 0})
        let size = cast(f32, page.extent.storedWidth)
        var tile = expect Gpu.SoftGpu.Image.Texture.create({width: page.extent.storedWidth, height: page.extent.storedHeight})
        expect tile.upload(0, 0, page.bytes.toSlice())

        var worst = 0.0_f32
        let diagonal = 0.70710678_f32
        let axes: [3] Vector2 = [{1, 0}, {0, 1}, {diagonal, diagonal}]
        let points: [4] Vector2 = [{0.25, 0.25}, {127.75, 0.25}, {0.25, 127.75}, {127.75, 127.75}]
        for point in points
        {
            for axis in axes
            {
                let wholeRequest = Gpu.SoftGpu.Image.SampleRequest{
                    coord: {point.x / 256, point.y / 256, 0}, lodMode: .Gradient,
                    dPdx: {axis.x * 16 / 256, axis.y * 16 / 256, 0},
                    dPdy: {-axis.y / 256, axis.x / 256, 0}}
                let tileRequest = Gpu.SoftGpu.Image.SampleRequest{
                    coord: {(point.x + cast(f32, gutter)) / size, (point.y + cast(f32, gutter)) / size, 0}, lodMode: .Gradient,
                    dPdx: {axis.x * 16 / size, axis.y * 16 / size, 0},
                    dPdy: {-axis.y / size, axis.x / size, 0}}
                let a = Gpu.SoftGpu.Image.Sampling.sample(ref whole, ref reference, wholeRequest)
                let b = Gpu.SoftGpu.Image.Sampling.sample(ref tile, ref sampler, tileRequest)
                worst = Math.max(worst, (a - b).length())
            }
        }

        Console.printf("Software virtual texture gutter % max RGBA delta %\n", gutter, worst)
        Swag.require(gutter == 4 ? worst > 0.01 : worst < 0.0001, Format.toString("gutter % has error %", gutter, worst))
    }
}

struct PageSamplePush
{
    texture: u32
    sampler: u32
    results: u32
    side:    u32
    gutter:  u32
}

const PageSampleStage = #run testStage("samplePages", """
    struct PageSamplePush
    {
        texture: u32
        sampler: u32
        results: u32
        side:    u32
        gutter:  u32
    }

    #[Swag.Shader.Compute(12)]
    func samplePages(push: PageSamplePush)
    {
        let index = Swag.Shader.globalInvocationId().x
        let point = index / 3
        let x = point & 1 ? 127.75_f32 : 0.25
        let y = point & 2 ? 127.75_f32 : 0.25
        let axis = index % 3
        let dx: F32x2 = axis == 0 ? [1.0, 0.0] : (axis == 1 ? [0.0, 1.0] : [0.70710678, 0.70710678])
        let dy: F32x2 = [-dx.y, dx.x]
        let scale = 1.0_f32 / cast(f32, push.side)
        let gutter = cast(f32, push.gutter)
        let coord: F32x2 = [x + gutter, y + gutter]
        writableAt!{F32x4}(push.results)[index] = Swag.Shader.sampleGradient(textureAt(push.texture),
            samplerAt(push.sampler), coord * scale, dx * (16 * scale), dy * scale)
    }
    """)

func vulkanPageSamples(gpu: IDevice, pipeline: PipelineHandle, bytes: [..] const u8, side, gutter: u32, wrap: bool, anisotropy = 16.0_f32)->Array!{f32}
{
    let texture = expect gpu.createTexture({width: side, height: side, format: .Rgba8, mipmaps: false}, bytes)
    defer gpu.destroyTexture(texture)
    let sampler = expect gpu.createSampler({maxAnisotropy: anisotropy,
        addressU: wrap ? .Repeat : .ClampToEdge, addressV: wrap ? .Repeat : .ClampToEdge})
    defer gpu.destroySampler(sampler)
    let textureId = expect gpu.createTextureDescriptor(texture)
    defer gpu.destroyDescriptor(textureId)
    let samplerId = expect gpu.createSamplerDescriptor(sampler)
    defer gpu.destroyDescriptor(samplerId)
    let results = expect gpu.createBuffer({size: 12 * 16, usage: .Storage | .CopySource}, [])
    defer gpu.destroyBuffer(results)
    let resultId = expect gpu.createBufferDescriptor(results, 0, 0)
    defer gpu.destroyDescriptor(resultId)
    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(results, .AnyRead, .ShaderWrite))
    commands.setPipeline(pipeline)
    commands.setPushConstants(PageSamplePush{textureId.index, samplerId.index, resultId.index, side, gutter})
    commands.dispatch(1)
    commands.barrier(Barrier.ofBuffer(results, .ShaderWrite, .AnyRead))
    discard expect submitList(gpu, ref commands)
    return readFloats(gpu, results, 0, 12 * 4)
}

// Exercise the native texture upload and compare samples with explicit anisotropic gradients.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let pipeline = expect gpu.createComputePipeline({shaders: {compute: PageSampleStage, name: "test.virtualTextureGutter"},
                                                     pushConstantBytes: #sizeof(PageSamplePush)})
    defer gpu.destroyPipeline(pipeline)
    let image = atlas(256, 256)
    let mipCook = TextureCook.create(true, .Rgba8, linearLight: false)
    let levels = expect mipCook.cook(image)
    let reference = vulkanPageSamples(gpu, pipeline, levels.levels[0].toSlice(), 256, 0, wrap: true)
    let isotropic = vulkanPageSamples(gpu, pipeline, levels.levels[0].toSlice(), 256, 0, wrap: true, anisotropy: 1)
    Swag.require(reference.count == 48 and reference[0] != reference[44])
    var gradientDelta = 0.0_f32
    for value, i in reference
    {
        gradientDelta = Math.max(gradientDelta, Math.abs(value - isotropic[i]))
    }

    Console.printf("Vulkan sampler cap %, 1x versus 16x max channel delta %\n", gpu.features().maxSamplerAnisotropy, gradientDelta)

    var files = documentFiles()
    let path  = files.write("paged-vulkan.swagpack", [])
    for gutter in [4_u32, 8, 16]
    {
        expect Cook.VirtualTexture.cook(path.toString(), ref image, {gutter: gutter})
        var file = Streaming.FileSource.create({threads: 1})
        var source: Streaming.Pack.Source
        source.open(expect Streaming.Pack.Index.load(path.toString()), path.toString(), ref file)
        let page = expect readPage(ref source, {0, 0, 0})
        let sampled = vulkanPageSamples(gpu, pipeline, page.bytes.toSlice(), page.extent.storedWidth, gutter, wrap: false)
        var worst = 0.0_f32
        for expected, i in reference
        {
            worst = Math.max(worst, Math.abs(expected - sampled[i]))
        }

        Console.printf("Vulkan virtual texture gutter % max channel delta %\n", gutter, worst)
        if gutter >= 8
        {
            Swag.require(worst < 0.016)
        }
    }
}
