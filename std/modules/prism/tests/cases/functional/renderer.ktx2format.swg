#global private

using Core, Core.Math

const Width    = 17_u32
const Height   = 9_u32
const MipCount = 5_u32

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
