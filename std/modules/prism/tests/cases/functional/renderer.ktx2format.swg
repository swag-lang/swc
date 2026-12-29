#global private

using Core, Core.Math

const Width    = 17_u32
const Height   = 9_u32
const MipCount = 5_u32

// The reduced level has its own mask and different alpha on each row.
private func authoredTexelKtx2()->Array!{u8}
{
    const Identifier: [12] u8 = [0xAB, 'K', 'T', 'X', ' ', '2', '0', 0xBB, 0x0D, 0x0A, 0x1A, 0x0A]
    const Descriptor          = 80 + 2 * 24
    const DescriptorSize      = 92_u32
    const Tail                = Descriptor + DescriptorSize
    let header: [17] u32 = [43, 1, 4, 4, 0, 0, 1, 2, 0, Descriptor, DescriptorSize, 0, 0, 0, 0, 0, 0]
    var file:   #returntype
    file.add(Identifier)
    for word in header
    {
        appendLittle(ref file, word, 4)
    }

    for word in [Tail + 16, 64, 64, Tail, 16, 16]
    {
        appendLittle(ref file, word, 8)
    }

    let descriptor: [7] u32 = [DescriptorSize, 0, ((DescriptorSize - 4) << 16) | 2, 0x00020101, 0, 4, 0]
    for word in descriptor
    {
        appendLittle(ref file, word, 4)
    }

    for channel, index in [0_u32, 1, 2, 0x1F]
    {
        appendLittle(ref file, (cast(u32, index) * 8) | (7 << 16) | (channel << 24), 4)
        appendLittle(ref file, 0, 8)
        appendLittle(ref file, 255, 4)
    }

    for alpha in [12_u8, 201, 188, 16]
    {
        file.add([24_u8, 172, 37, alpha])
    }

    for _ in 16
    {
        file.add([24_u8, 172, 37, 81])
    }

    return file
}

// Eager import uploads the authored mask instead of generating it from level zero.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var files        = documentFiles()
    let input        = authoredTexelKtx2()
    discard files.write("leaves.ktx2", input.toSlice())
    let document = files.write("leaves.gltf", #raw """
        {"asset":{"version":"2.0"},"images":[{"uri":"leaves.ktx2"}],
         "textures":[{"source":0}],"materials":[{"alphaMode":"MASK","normalTexture":{"index":0},
         "pbrMetallicRoughness":{"baseColorTexture":{"index":0}}}]}
        """)
    let scene    = expect Scene.load(document.toString())
    var renderer = expect Renderer.create(gpu, {preparePipelines: false, cook: {enabled: false}, brdfTableSize: 8, brdfTableSamples: 4})
    expect renderer.upload(ref scene)
    expect gpu.wait(expect gpu.submit({lists: []}))

    let mips = expect Pixel.Ktx2Levels.parse(input.toSlice())
    for texture in [renderer.colorTextures[0], renderer.dataTextures[0]]
    {
        for level in mips.levelCount
        {
            let range = mips.range(level)
            var actual: Array!{u8}
            expect gpu.readTextureBytes({texture, level}, ref actual)
            Swag.require(actual.toSlice() == input.toSlice()[range.offset until range.offset + range.size])
        }
    }
}

// Builds a block-compressed KTX2 chain with odd extents and authored row orientation.
func blockKtx2(redOnly, topDown: bool)->Array!{u8}
{
    const DescriptorSize = 44_u32
    const OrientationSize = 24_u32
    const DescriptorStart = 80 + MipCount * 24
    const OrientationStart = DescriptorStart + DescriptorSize
    const PayloadStart = (OrientationStart + OrientationSize + 7) & ~7_u32
    const Identifier: [12] u8 = [0xAB, 'K', 'T', 'X', ' ', '2', '0', 0xBB, 0x0D, 0x0A, 0x1A, 0x0A]
    let header: [17] u32 = [redOnly ? 139 : 131, 1, Width, Height, 0, 0, 1, MipCount, 0,
                            DescriptorStart, DescriptorSize, OrientationStart, OrientationSize, 0, 0, 0, 0]
    var file: #returntype
    file.add(Identifier)
    for word in header
    {
        appendLittle(ref file, word, 4)
    }

    var offsets: [MipCount] u64
    var sizes: [MipCount] u64
    var offset = cast(u64, PayloadStart)
    for level in reversed(MipCount)
    {
        let w = Math.max(Width >> level, 1)
        let h = Math.max(Height >> level, 1)
        offsets[level] = offset
        sizes[level] = cast(u64, (w + 3) / 4) * ((h + 3) / 4) * 8
        offset += sizes[level]
    }

    for level in MipCount
    {
        appendLittle(ref file, offsets[level], 8)
        appendLittle(ref file, sizes[level], 8)
        appendLittle(ref file, sizes[level], 8)
    }

    // Khronos basic descriptor for BC1 or BC4, one 64-bit sample in a 4×4 block.
    let model = redOnly ? 131_u32 : 128_u32
    let descriptor: [11] u32 = [DescriptorSize, 0, 2 | (40 << 16), model | (1 << 8) | (1 << 16),
                               0x0303, 8, 0, 63 << 16, 0, 0, Swag.U32.Max]
    for word in descriptor
    {
        appendLittle(ref file, word, 4)
    }

    appendLittle(ref file, 18, 4)
    file.add(cast([..] const u8, "KTXorientation"))
    file.add([0_u8, 'r', topDown ? 'd' : 'u', 0, 0, 0])
    file.resize(PayloadStart)
    let block: [8] u8 = redOnly ? [255, 0, 0, 0, 0, 0, 0, 0] : [0, 0xF8, 0x1F, 0, 0x55, 0x55, 0, 0]
    for level in reversed(MipCount)
    {
        for _ in sizes[level] / block.count
        {
            file.add(block)
        }
    }

    return file
}

// The planner and uploader use the same format for every level, including the tiny mips.
#test
{
    let cases = [{redOnly: false, topDown: false, bc: true, format: TextureFormat.Rgba8},
                 {redOnly: false, topDown: true,  bc: true, format: TextureFormat.Bc1},
                 {redOnly: true,  topDown: true,  bc: true, format: TextureFormat.Rgba8},
                 {redOnly: false, topDown: true,  bc: false, format: TextureFormat.Rgba8}]
    for trial in cases
    {
        var files   = documentFiles()
        let content = blockKtx2(trial.redOnly, trial.topDown)
        let path    = files.write("chain.ktx2", content.toSlice())
        var scene = texturedSquare({})
        addImageFile(ref scene, path)
        scene.imageFiles[0].maxDecodedBytes = cast(u64, Width) * Height * 4
        var device: RecordingDevice
        device.featureSet.bcTextures = trial.bc
        let gpu: IDevice = ref device
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        let target = expect gpu.createTarget({width: 8, height: 8})
        defer gpu.destroyTarget(target)
        var camera: OrbitCamera
        camera.fit(squareBounds(0))
        drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(r: *Renderer)->bool => r.imageStreamingStats().complete == 1)

        let image = streamed(ref renderer, 0)
        let desc  = device.texture(renderer.colorTextures[0].id)
        Swag.require(image.levels.format == trial.format and image.format == trial.format)
        Swag.require(desc.format == trial.format.srgbVariant() and desc.levels == MipCount)
        var bytes = 0_u64
        for level in MipCount
        {
            bytes += trial.format.byteCount(Math.max(Width >> level, 1), Math.max(Height >> level, 1))
        }

        Swag.require(image.residentBytes == bytes)
        if trial.format == .Rgba8
        {
            let levels = expect Pixel.Ktx2Levels.parse(content.toSlice())
            let first = levels.range(MipCount - 1).offset
            var context = Streaming.DecodeContext{input: content.toSlice()[first to]}
            context.dependencies.add(content.toSlice()[0 until levels.metadataSize])
            expect decodeLevels(ref context, {0, MipCount, .Rgba8, .Bc7})

            var reader = expect Pixel.ImageReader.decode("chain.ktx2", content.toSlice())
            var expected: Array!{u8}
            for level in MipCount
            {
                let mip = expect reader.read(level)
                var pixels = mip.convertedSamplesTo(.RGBA8)
                pixels.flip()
                expected.add(pixels.pixels.toSlice())
            }

            Swag.require(context.output.toSlice()[#sizeof(StreamedLevels) to] == expected.toSlice())
        }
    }
}

// Reject an oversized base level before scheduling even a small mip tail.
#test
{
    var files   = documentFiles()
    let content = blockKtx2(redOnly: false, topDown: true)
    let path    = files.write("bounded.ktx2", content.toSlice())
    let stream  = ImageStreaming.create({}, null, false)
    defer ImageStreaming.close(stream)
    stream.loader = Streaming.Loader.create({manual: true})
    const Pixels = cast(u64, Width) * Height
    let image = ImageFile{path: path, size: content.count, maxPixels: Pixels - 1}
    stream.add(0, image, {color: true})
    let mapped = ref stream.images[0]
    stream.loader.waitFor(mapped.head)
    stream.readHeader(mapped)
    Swag.require(mapped.stage == .Failed and mapped.requests.isEmpty() and not mapped.head.isValid())
}

// A whole-image decode and a KTX2 range share the process budget even on different loaders.
// Busy requests keep their reads, and releasing one parked request takes it out of the wait list.
#test
{
    const Budget = 12 * 1024_u64
    const Color: [4] u8 = [15, 92, 175, 255]
    var sourceImage = Pixel.Image.create(16, 16, .RGBA8)
    for texel in 16 * 16
    {
        Memory.copy(ref sourceImage.pixels[texel * 4], Color.buffer, Color.count)
    }

    let png = (expect sourceImage.encode("flat.png")).toArray()
    let ktx = blockKtx2(redOnly: false, topDown: true)
    let levels = expect Pixel.Ktx2Levels.parse(ktx.toSlice())
    let tail   = levels.range(MipCount - 1).offset
    var source: Streaming.MemorySource
    source.add("flat", cast(string, png.toSlice()))
    source.add("header", cast(string, ktx.toSlice()[0 until levels.metadataSize]))
    source.add("levels", cast(string, ktx.toSlice()[tail to]))

    for manual in [true, false]
    {
        var wholeLoader = Streaming.Loader.create({manual: manual})
        var levelLoader = Streaming.Loader.create({manual: manual})
        var claim = Cook.reserveProcessCookMemory(Budget - 1, Budget)
        Swag.require(claim.hasValue())

        let whole = Streaming.RequestDesc{source: ref source, resource: "flat", size: png.count}
        var decoded = whole
        decoded.decode = func(context: *Streaming.DecodeContext) fail
        {
            try decodeWhole(context, TextureCook{}, Budget)
        }

        let image = wholeLoader.request(decoded)
        let dropped = wholeLoader.request(decoded)
        let header = levelLoader.request({source: ref source, resource: "header", size: levels.metadataSize})
        let mips = levelLoader.request({source: ref source, resource: "levels", size: ktx.count - tail, after: [header],
                                       decode: func(context: *Streaming.DecodeContext) fail
                                       {
                                           try decodeLevels(context, {0, MipCount, .Rgba8, .Bc7, decodeBudget: Budget})
                                       }})
        var delivered: Array!{Streaming.Request}
        Threading.waitUntil("uncached image decodes park for CPU workspace", func|ref wholeLoader, ref levelLoader, ref delivered, image, dropped, mips|()->bool
        {
            wholeLoader.pump(ref delivered)
            levelLoader.pump(ref delivered)
            let first = wholeLoader.state(image)
            let second = levelLoader.state(mips)
            let cancelled = wholeLoader.state(dropped)
            Swag.require(first != .Ready and first != .Failed and second != .Ready and second != .Failed)
            Swag.require(cancelled != .Ready and cancelled != .Failed)
            return wholeLoader.memoryWaitCount.load() == 2 and levelLoader.memoryWaitCount.load() == 1
        })

        let readBytes = wholeLoader.stats().bytesRead + levelLoader.stats().bytesRead
        wholeLoader.release(dropped)
        Swag.require(wholeLoader.state(dropped) == .Released)
        claim = {}
        wholeLoader.waitFor(image)
        levelLoader.waitFor(mips)
        Swag.require(wholeLoader.state(image) == .Ready and levelLoader.state(mips) == .Ready)
        let pixel = wholeLoader.data(image)[#sizeof(StreamedLevels) to]
        Swag.require(pixel == sourceImage.pixels.toSlice())
        Swag.require(levelLoader.data(mips).count > #sizeof(StreamedLevels) and levelLoader.state(header) == .Ready)
        Swag.require(wholeLoader.stats().bytesRead + levelLoader.stats().bytesRead == readBytes)
        Swag.require(wholeLoader.memoryWaitCount.load() == 0 and levelLoader.memoryWaitCount.load() == 0)
        claim = Cook.reserveProcessCookMemory(Budget, Budget)
        Swag.require(claim.hasValue())

        wholeLoader.release(image)
        levelLoader.release(mips)
        levelLoader.release(header)
    }
}
