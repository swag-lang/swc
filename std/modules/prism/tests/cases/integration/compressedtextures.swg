#global private

using Core

// Copies texel for texel the chosen level of the texture its push constants name into the target.
const FetchFragment = #run testStage("fetchPixel", """
    struct FetchPush
    {
        texture: u32
        level:   s32
    }

    #[Swag.Shader.Fragment]
    func fetchPixel(push: FetchPush)->F32x4 => fetchTexel(push.texture, cast(S32x2, Swag.Shader.fragmentPosition().xy), push.level)
    """)

// Creates the pipeline that copies a texture into a texture pass.
func fetchPipeline(gpu: IDevice)->PipelineHandle
{
    return expect gpu.createPipeline({shaders: {CoverScreenSwag, FetchFragment, name: "test.FetchFragment"}, pushConstantBytes: 8, cullMode: .None, depthTest: false})
}

// Copies one level of `texture` into `output` with `pipeline` and reads it back.
func fetchTexels(gpu: IDevice, pipeline: PipelineHandle, texture, output: TextureHandle, level = 0_u32)->Pixel.Image
{
    let entry = expect gpu.createTextureDescriptor(texture)
    defer gpu.destroyDescriptor(entry)

    var commands: CommandList
    commands.barrier(Barrier.ofTexture(output, .ShaderRead, .ColorTarget))
    commands.beginTexturePass({output}, {})
    commands.setPipeline(pipeline)
    commands.setPushConstants([entry.index, level])
    commands.draw(3)
    commands.endPass()
    commands.barrier(Barrier.ofTexture(output, .ColorTarget, .ShaderRead))
    discard expect submitList(gpu, ref commands)
    return expect Prism.readTexture(gpu, {output})
}

// These helpers build local DDS inputs and compare uploaded blocks with Pixel's decoder.
// Returns a 16 by 16 DDS file of pseudo-random blocks: legacy under `fourCc` with alpha pixels,
// or DX10 when `dxgi` is set.
func blocksDds(fourCc: u32, blockSize: u64, dxgi: u32)->Array!{u8}
{
    var header: [32] u32
    header[0]  = 0x20534444
    header[1]  = 124
    header[2]  = 0x00081007
    header[3]  = 16
    header[4]  = 16
    header[5]  = cast(u32, blockSize * 16)
    header[19] = 32
    header[20] = 5
    header[21] = dxgi ? 0x30315844 : fourCc
    header[27] = 0x1000

    var result: #returntype
    result.add(Swag.makeSlice(cast([*] const u8, header.buffer), 128))
    if dxgi
    {
        let dx10: [5] u32 = [dxgi, 3, 0, 1, 0]
        result.add(Swag.makeSlice(cast([*] const u8, dx10.buffer), 20))
    }

    var state = 0x9E3779B9_u32
    for _ in blockSize * 16
    {
        state = state * #wrap 1664525 + #wrap 1013904223
        result.add(cast(u8, state >> 24))
    }

    return result
}

// Each BC1 to BC6H format the device samples reads, texel for texel, what Pixel decodes from the
// same blocks. BC4 reads as red alone, and BC6H as the same half floats.
#[Swag.TestTag("integration.renderer.vulkan"),
  Swag.Safety(.Overflow, false)]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features     = gpu.features()

    let pipeline = fetchPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: 16, height: 16, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(output)

    const Formats: [7] TextureFormat = [.Bc1, .Bc2, .Bc3, .Bc4, .Bc5, .Bc6hUfloat, .Bc6hSfloat]
    const Codes:   [7] u32 = [0x31545844, 0x33545844, 0x35545844, 0x31495441, 0x32495441, 0, 0]
    const Dxgi:    [7] u32 = [0, 0, 0, 0, 0, 95, 96]
    for index in 7
    {
        let format = Formats[index]
        if not features.samplesFormat(format)
        {
            continue
        }

        let file   = blocksDds(Codes[index], format.bytesPerBlock(), Dxgi[index])
        let reader = expect Pixel.ImageReader.decode("blocks.dds", file.toSlice())
        var source = expect reader.readCompressedTexture(0)
        Swag.require(source.turnTopDown())
        let texture = expect gpu.createTexture({width: 16, height: 16, format: format, mipmaps: false}, source.data())
        defer gpu.destroyTexture(texture)

        let actual   = fetchTexels(gpu, pipeline, texture, output)
        let expected = expect source.decode()

        if format == .Bc6hUfloat or format == .Bc6hSfloat
        {
            let decoded = expected.convertedTo(.RGBAF32)
            Swag.require(actual.pixelFormat == .RGBAF32 and decoded.pixelFormat == .RGBAF32)
            let a = assume cast([*] const f32, actual.pixels.buffer)
            let e = assume cast([*] const f32, decoded.pixels.buffer)
            for i in 16 * 16
            {
                Swag.require(a[i * 4] == e[i * 4] and
                             a[i * 4 + 1] == e[i * 4 + 1] and
                             a[i * 4 + 2] == e[i * 4 + 2],
                             "BC6H texel differs from its decoded image")
            }

            continue
        }

        // Decoders interpolate the values of BC1 to BC5 blocks differently: Pixel truncates as
        // bcdec does, and Direct3D allows a device 3 percent of the distance between the two ends.
        const DecoderTolerance = 8
        let colors = actual.convertedTo(.RGBA8)
        for y in 16
        {
            for x in 16
            {
                let a = colors.pixelColor(x, y)
                let e = expected.pixelColor(x, y)
                Swag.require(Math.abs(cast(s32, a.r) - e.r) <= DecoderTolerance, "BC texel differs from its decoded image")
                if format == .Bc4
                {
                    Swag.require(a.g == 0 and a.b == 0 and a.a == 255)
                    continue
                }

                Swag.require(Math.abs(cast(s32, a.g) - e.g) <= DecoderTolerance and
                             Math.abs(cast(s32, a.b) - e.b) <= DecoderTolerance and
                             Math.abs(cast(s32, a.a) - e.a) <= DecoderTolerance,
                             "BC texel differs from its decoded image")
            }
        }
    }
}

// The encoded blocks sample in the correct orientation on Vulkan, including partial edge blocks.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Width  = 9
    const Height = 7
    var image  = Pixel.Image.create(Width, Height, .RGBA8)
    let pixels = image.pixels.storage()
    for y in Height
    {
        for x in Width
        {
            let at    = (y * Width + x) * 4
            let alpha = y >= 3 ? 255_u8 : 0_u8
            let red   = cast(u8, 24 + 20 * x + (alpha & 1))
            pixels[at]     = red
            pixels[at + 1] = red
            pixels[at + 2] = red
            pixels[at + 3] = alpha
        }
    }

    var encoder = TextureCookDevice{validation: true, always: true}
    let blocks  = encoder.tryEncode(image, .Bc7)
    Swag.require(blocks.count == TextureFormat.Bc7.byteCount(Width, Height))
    let gpu: IDevice = unwrap encoder.device
    let texture      = expect gpu.createTexture({width: Width, height: Height, format: .Bc7, mipmaps: false}, blocks.toSlice())
    defer gpu.destroyTexture(texture)
    let output = expect gpu.createTexture({width: Width, height: Height, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(output)
    let pipeline = fetchPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)

    let actual = fetchTexels(gpu, pipeline, texture, output).convertedTo(.RGBA8)
    for y in Height
    {
        for x in Width
        {
            let a = actual.pixelColor(x, y)
            let e = image.pixelColor(x, y)
            Swag.require(Math.abs(cast(s32, a.r) - e.r) <= 5 and a.a == e.a)
        }
    }

    let encoding = assume cast(*VulkanDevice, encoder.device)
    Swag.require(encoding.stats().validationMessages == 0)
}

// Cold cooking and warm streaming deliver the same mip for both cutoffs. Another
// usage of the same PNG retains its averaged opacity for blending.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = Path.combine(directory, "mask.png")
    let image = maskMipChart()
    discard expect File.writeAllBytes(path.toString(), expect image.encode("mask.png"))

    var scene = texturedSquares(3, {mipmapFilter: .None})
    addImageFile(ref scene, path)
    addImageFile(ref scene, path)
    scene.materials[0].alphaMode = .Mask
    scene.materials[0].alphaCutoff = 0.75
    scene.materials[1].alphaMode = .Blend
    scene.materials[2].alphaMode = .Mask
    scene.materials[2].alphaCutoff = 0.5
    scene.materials[2].setTexture(.BaseColor, {texture: 0})
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    let target = expect gpu.createTarget({width: 128, height: 64})
    defer gpu.destroyTarget(target)
    let pipeline = fetchPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: 32, height: 16, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(output)

    var cold: Pixel.Image
    for pass in 2
    {
        var renderer = expect Renderer.create(gpu, {cook: {directory: directory, racyWindow: 0}})
        renderer.settings = cpuRenderSettings()
        expect renderer.upload(ref scene)
        drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(r: *Renderer)->bool => r.imageStreamingStats().complete == 2)
        let mask = streamed(ref renderer, 0)
        let blend = streamed(ref renderer, 1)
        Swag.require(mask.cook.maskCutoffs.contains(128) and mask.cook.maskCutoffs.contains(192))
        Swag.require(blend.cook.maskCutoffs.isEmpty() and mask.cook.key != blend.cook.key)
        (unwrap renderer.cookCache).waitPublications()
        let adjusted = fetchTexels(gpu, pipeline, renderer.colorTextures[0], output, level: 2)
        let averaged = fetchTexels(gpu, pipeline, renderer.colorTextures[1], output, level: 2)
        let cutout = cast([*] const f32, adjusted.pixels.storage())
        let alpha = cast([*] const f32, averaged.pixels.storage())
        var covering = 0_u32
        var coveringLo = 0_u32
        var sum = 0.0_f32
        for i in 32 * 16
        {
            if cutout[i * 4 + 3] >= 0.75
            {
                covering += 1
            }

            if cutout[i * 4 + 3] >= 0.5
            {
                coveringLo += 1
            }

            let a = alpha[i * 4 + 3]
            Swag.require(a < 0.5)
            sum += a
        }

        Swag.require(covering == 64 and coveringLo == 64)
        Swag.require(sum > 62 and sum < 66)
        if pass == 0
        {
            cold = adjusted
        }
        else
        {
            Swag.require(mask.pack != null and blend.pack != null)
            Swag.require(cold.pixels.toSlice() == adjusted.pixels.toSlice())
        }
    }
}

// A decoded cutout cooks after upload. A supplied block chain, including
// its original alpha mip, keeps the content the author provided.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let pipeline = fetchPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: 32, height: 16, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(output)

    var scene = texturedSquares(1, {})
    let image = maskMipChart()
    scene.images.add(image)
    scene.materials[0].alphaMode = .Mask
    scene.materials[0].alphaCutoff = 0.75
    var renderer = expect Renderer.create(gpu, {brdfTableSize: 16, brdfTableSamples: 16})
    expect renderer.upload(ref scene)
    Threading.waitUntil("the decoded cutout is published", func|renderer = ref renderer|()->bool
    {
        discard expect renderer.serviceStreaming()
        return renderer.isStreamingSettled()
    })
    let eager = fetchTexels(gpu, pipeline, renderer.colorTextures[0], output, level: 2)

    func mipCoverage(image: *const Pixel.Image)->u64
    {
        let pixels = cast([*] const f32, image.pixels.toSlice().buffer)
        var result = 0_u64
        for i in cast(u64, image.width) * cast(u64, image.height) where pixels[i * 4 + 3] >= 0.75
        {
            result += 1
        }

        return result
    }

    Swag.require(mipCoverage(ref eager) == 64)
    scope
    {
        var uncooked = expect Renderer.create(gpu, {cook: {enabled: false}, brdfTableSize: 16, brdfTableSamples: 16})
        expect uncooked.upload(ref scene)
        let generated = fetchTexels(gpu, pipeline, uncooked.colorTextures[0], output, level: 2)
        Swag.require(mipCoverage(ref generated) == 0)
    }

    if gpu.features().samplesFormat(.Bc7) and gpu.features().samplesFormat(.Bc7Srgb)
    {
        let plain = TextureCook.create(false, .Bc7, linearLight: true)
        let cooked = expect plain.cook(image)
        var supplied = CompressedImage{format: .Bc7, width: cooked.width, height: cooked.height, levels: cast(u32, cooked.levels.count)}
        for ref level in cooked.levels
        {
            supplied.blocks.add(level.toSlice())
        }

        scene.compressedImages.add(#move supplied)
        expect renderer.upload(ref scene)
        let kept = fetchTexels(gpu, pipeline, renderer.colorTextures[0], output, level: 2)
        Swag.require(mipCoverage(ref kept) == 0)
    }

    Swag.require(device.stats().stateMismatches == 0)
}

// An interpolated cutoff and opacity share one mip chain. At each pose its coverage
// follows the authored image at the effective cutoff, including between keys.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let pipeline = fetchPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: 8, height: 1, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(output)

    var scene = texturedSquares(1, {})
    let image = gradedMaskMipChart()
    scene.images.add(image)
    scene.materials[0].alphaMode = .Mask
    scene.materials[0].alphaCutoff = 0.25
    var opacity = AnimationSampler{components: 4}
    opacity.times.add([0, 0.5, 1])
    opacity.values.add([1, 1, 1, 1, 1, 1, 1, 0.75, 1, 1, 1, 0.5])
    var cutoff = AnimationSampler{components: 1}
    cutoff.times.add([0, 0.5, 1])
    cutoff.values.add([0.25, 0.375, 0.375])
    var clip: Animation
    clip.samplers.add(#move opacity)
    clip.samplers.add(#move cutoff)
    clip.channels.add([{target: 0, path: .BaseColor, sampler: 0}, {target: 0, path: .AlphaCutoff, sampler: 1}])
    scene.animations.add(#move clip)

    var renderer = expect Renderer.create(gpu, {brdfTableSize: 16, brdfTableSamples: 16})
    expect renderer.upload(ref scene)
    Threading.waitUntil("the animated cutout is published", func|renderer = ref renderer|()->bool
    {
        discard expect renderer.serviceStreaming()
        return renderer.isStreamingSettled()
    })
    let texture = renderer.colorTextures[0]
    let mip = fetchTexels(gpu, pipeline, texture, output, level: 2)
    let filtered = cast([*] const f32, mip.pixels.storage())
    let authored = image.pixels.toSlice()

    var world: RenderWorld
    world.extract(ref scene)
    let rig = AnimationRig.create(ref scene)
    var pose = AnimationInstance.create(ref rig)
    pose.bind(ref world)
    pose.players.add(AnimationPlayer{clip: 0, looping: false})
    for time in [0.0_f32, 0.25, 0.5, 0.75, 1, 0]
    {
        pose.players[0].time = time
        pose.evaluate(ref world)
        renderer.applyWorldMaterials(ref world)
        let value = (unwrap renderer.animatedMaterial(0)).current
        var expected = 0_u64
        for i in authored.count / 4 where cast(f32, authored[4 * i + 3]) / 255 * value.baseColor.w >= value.alphaCutoff
        {
            expected += 1
        }

        var covered = 0_u64
        for i in 8 where filtered[4 * i + 3] * value.baseColor.w >= value.alphaCutoff
        {
            covered += 1
        }

        Swag.require(covered * 16 == expected and renderer.colorTextures[0] == texture)
    }

    Swag.require(device.stats().stateMismatches == 0)
}


// Linear filtering between texels and levels should leave a sparse mask
// recognizable as the camera moves, including across half-integer mip levels.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    const Size = 256_u32
    let target = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(target)
    var scene = texturedSquares(1, {wrapS: .ClampToEdge, wrapT: .ClampToEdge})
    var mask = Pixel.Image.create(Size, Size, .RGBA8)
    let pixels = mask.pixels.toSlice()
    for y in Size
    {
        for x in Size
        {
            let at = (y * Size + x) * 4
            pixels[at]     = 255
            pixels[at + 1] = 255
            pixels[at + 2] = 255
            pixels[at + 3] = (x | y) & 1 == 0 ? 255 : 0
        }
    }

    scene.images.add(#move mask)
    scene.materials[0].alphaMode = .Mask
    scene.materials[0].alphaCutoff = 0.5
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, brdfTableSize: 8, brdfTableSamples: 4})
    renderer.settings = cpuRenderSettings()
    expect renderer.upload(ref scene)
    Threading.waitUntil("the coverage cutout is published", func|renderer = ref renderer|()->bool
    {
        discard expect renderer.serviceStreaming()
        return renderer.isStreamingSettled()
    })
    var world: RenderWorld
    world.extract(ref scene)

    for distance in [6.65_f32, 7.49, 8.34, 9.20, 10.05, 11.76]
    {
        let camera = OrbitCamera{distance: distance, sceneRadius: 2, nearClip: 0.08, verticalFov: Math.Angle.fromDegrees(45)}
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let image = expect Prism.readTarget(gpu, target)
        let half = cast(s32, cast(f32, Size) * 0.46 / (distance * Math.tan(camera.verticalFov.radians * 0.5)))
        let middle = cast(s32, Size / 2)
        var covered = 0_u32
        for y in middle - half until middle + half
        {
            for x in middle - half until middle + half
            {
                covered += cast(u32, image.pixelColor(x, y).r >= 128)
            }
        }

        let fraction = cast(f32, covered) / cast(f32, 4 * half * half)
        Swag.require(fraction > 0.18 and fraction < 0.33, Format.toString("a quarter mask covers % at distance %", fraction, distance))
    }

    Swag.require(device.stats().stateMismatches == 0)
}

// A physical device must sample the BC6H blocks its compute encoder wrote as Pixel decodes them.
#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    const Width  = 16
    const Height = 16
    let device = openTestDevice({validation: true, shaderFallbacks: false, requireHardwareCompute: true})
    defer closeTestDevice(device)
    let gpu:     IDevice     = device
    let compute: Gpu.IDevice = device
    var encoder: Pixel.GpuTextureEncoder
    expect encoder.open(compute)
    defer encoder.close()

    let pipeline = fetchPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: Width, height: Height, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(output)

    for signed in [false, true]
    {
        let format = signed ? TextureFormat.Bc6hSfloat : .Bc6hUfloat
        Swag.require(gpu.features().samplesFormat(format), "the physical device cannot sample BC6H")
        var image = Pixel.Image.create(Width, Height, .RGBAF32)
        for y in Height
        {
            for x in Width
            {
                let offset = cast(u64, (y * Width + x) * 16)
                let red    = signed ? cast(f32, x) / 4 - 2 : cast(f32, x) / 4
                let green  = cast(f32, y) / 8 + 0.5
                let blue   = cast(f32, x + y) / 16 + 1
                Slice.storeAt(image.pixels.toSlice(), offset, red)
                Slice.storeAt(image.pixels.toSlice(), offset + 4, green)
                Slice.storeAt(image.pixels.toSlice(), offset + 8, blue)
                Slice.storeAt(image.pixels.toSlice(), offset + 12, 1.0_f32)
            }
        }

        let blocks  = expect encoder.encodeBc6h(image, signed)
        let texture = expect gpu.createTexture({width: Width, height: Height, format: format, mipmaps: false}, blocks.data())
        defer gpu.destroyTexture(texture)
        let actual  = fetchTexels(gpu, pipeline, texture, output)
        let decoded = (expect blocks.decode()).convertedTo(.RGBAF32)
        let a       = assume cast([*] const f32, actual.pixels.buffer)
        let e       = assume cast([*] const f32, decoded.pixels.buffer)
        for i in Width * Height
        {
            Swag.require(a[i * 4] == e[i * 4] and a[i * 4 + 1] == e[i * 4 + 1] and a[i * 4 + 2] == e[i * 4 + 2],
                         "hardware BC6H sampling differs from Pixel decoding")
        }
    }
}
