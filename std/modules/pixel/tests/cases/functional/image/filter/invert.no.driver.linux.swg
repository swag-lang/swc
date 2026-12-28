#global if #os == Swag.TargetOs.Linux
#global private

using Core

const NoImageComputeDriverPeer = "--pixel-compute-without-driver"

#premain
{
    if Env.hasArgument(NoImageComputeDriverPeer)
    {
        const Input = [9_u8, 41_u8, 88_u8, 3_u8, 255_u8, 127_u8, 0_u8, 0_u8]
        const Expected = [246_u8, 214_u8, 167_u8, 3_u8, 0_u8, 128_u8, 255_u8, 0_u8]
        for placement in [Swag.ComputePlacement.Cpu, .Auto]
        {
            var image = Image.create(2, 1, .RGBA8, Input)
            let actual = expect image.invert(placement)
            Swag.require(actual == .Cpu)
            Swag.require(Slice.equals(image.pixels.toSlice(), Expected))
        }

        let codec = "upright.tiff"
        let packet = expect orientedCodecPacket(codec)
        let referenceImage = expect Image.decode(codec, packet.toSlice(), {orientationPlacement: .Cpu})
        let autoImage = expect Image.decode(codec, packet.toSlice(), {orientationPlacement: .Auto})
        assertDecodedOrientation(ref autoImage, ref referenceImage)

        let dds = syntheticChromaDds(true)
        let nativeDds = expect Image.decode("packed.dds", dds, {yuvPlacement: .Cpu})
        let autoDds = expect Image.decode("packed.dds", dds)
        Swag.require(Slice.equals(autoDds.pixels.toSlice(), nativeDds.pixels.toSlice()))

        let payload = bcPlacementPayload(.BC3, 7, 5)
        let blocks = syntheticBcPlacementDds(77, 7, 5, payload.toSlice())
        let cpuBlocks = expect Image.decode("blocks.dds", blocks.toSlice(), {blockPlacement: .Cpu})
        let autoBlocks = expect Image.decode("blocks.dds", blocks.toSlice())
        assertExpandedStorage(ref autoBlocks, ref cpuBlocks)
        let blockProbe = expect Image.decode("blocks.dds", blocks.toSlice(), {blockPlacement: .Gpu, decodePixels: false})
        Swag.require(blockProbe.width == 7 and blockProbe.height == 5 and not blockProbe.pixels.count)

        let ktxFixture = ktx2BcFixture(137, payload.toSlice(), width: 7, height: 5)
        let ktxBytes = ktxFixture.toArray()
        let ktxImage = expect Image.decode("blocks.ktx2", ktxBytes.toSlice(), {blockPlacement: .Auto})
        assertExpandedStorage(ref ktxImage, ref cpuBlocks)
        var ktxReader = expect ImageReader.decode("blocks.ktx2", ktxBytes.toSlice(), {blockPlacement: .Gpu})
        let ktxBlocks = expect ktxReader.readCompressedTexture(0)
        let ownedImage = expect ktxBlocks.decode(.Auto)
        assertExpandedStorage(ref ownedImage, ref cpuBlocks)

        let ktx1 = ktxBcPlacementFixture(0x83F3, 7, 5, payload.toSlice())
        let pvr = pvrBcPlacementFixture(11, 7, 5, payload.toSlice())
        let legacyTextures = [{name: "blocks.ktx", bytes: ktx1.toSlice()}, {"blocks.pvr", pvr.toSlice()}]
        for container in legacyTextures
        {
            let decoded = expect Image.decode(container.name, container.bytes, {blockPlacement: .Auto})
            assertExpandedStorage(ref decoded, ref cpuBlocks)
        }

        let pngBytes = expect indexedPngFixture(27, 9, 13, true, true)
        let pngCpu = expect Image.decode("indexed.png", pngBytes.toSlice(), {palettePlacement: .Cpu})
        let pngAuto = expect Image.decode("indexed.png", pngBytes.toSlice(), {palettePlacement: .Auto})
        assertIndexedPng(ref pngAuto, ref pngCpu)
        let pngProbe = expect Image.decode("indexed.png", pngBytes.toSlice(), {palettePlacement: .Gpu, decodePixels: false})
        Swag.require(pngProbe.width == 27 and pngProbe.height == 9 and pngProbe.pixels.count == 0)

        let pngSampleInput = pngSampleFixtureImage(.RGB16)
        let pngSamples = expect pngSampleFixture(ref pngSampleInput, true, true)
        let samplesCpu = expect Image.decode("samples.png", pngSamples.toSlice(), {samplePlacement: .Cpu})
        let samplesAuto = expect Image.decode("samples.png", pngSamples.toSlice())
        assertExpandedStorage(ref samplesAuto, ref samplesCpu)
        let samplesProbe = expect Image.decode("samples.png", pngSamples.toSlice(),
                                             {samplePlacement: .Gpu, decodePixels: false})
        Swag.require(samplesProbe.pixelFormat == .RGBA16 and not samplesProbe.pixels.count)

        let basis = expect clippedEtc1sPlacementFixture()
        let basisCpu = expect Image.decode("basis.ktx2", basis.toSlice(), {blockPlacement: .Cpu})
        let basisAuto = expect Image.decode("basis.ktx2", basis.toSlice())
        assertExpandedStorage(ref basisAuto, ref basisCpu)
        var basisReader = expect ImageReader.decode("basis.ktx2", basis.toSlice(), {blockPlacement: .Gpu})
        let basisBlocks = expect basisReader.readCompressedTexture(0)
        Swag.require(basisBlocks.hasAlpha and basisBlocks.width == 7 and basisBlocks.height == 5)

        let jpeg = expect jpegChromaFixture(.Yuv420, true)
        let jpegCpu = expect Image.decode("chroma.jpg", jpeg.toSlice(), {yuvPlacement: .Cpu})
        let jpegAuto = expect Image.decode("chroma.jpg", jpeg.toSlice())
        assertExpandedStorage(ref jpegAuto, ref jpegCpu)
        let jpegProbe = expect Image.decode("chroma.jpg", jpeg.toSlice(), {yuvPlacement: .Gpu, decodePixels: false})
        Swag.require(jpegProbe.pixelFormat == .BGR8 and not jpegProbe.pixels.count)

        let webpImage = vp8PlacementImage()
        let webp = expect webpImage.encodeToBytes("colors.webp", Webp.EncodeOptions{compression: .Lossy})
        let webpCpu = expect Image.decode("colors.webp", webp.toSlice(), {yuvPlacement: .Cpu})
        let webpAuto = expect Image.decode("colors.webp", webp.toSlice())
        assertExpandedStorage(ref webpAuto, ref webpCpu)
        let webpProbe = expect Image.decode("colors.webp", webp.toSlice(), {yuvPlacement: .Gpu, decodePixels: false})
        Swag.require(webpProbe.pixelFormat == .RGBA8 and not webpProbe.pixels.count)

        let packedIndex = expect pngPackedRowsFixture(17, 1, true, true)
        let packedGray = expect pngPackedRowsFixture(17, 2, false, false)
        let packedIndexCpu = expect Image.decode("indexed.png", packedIndex.encoded.toSlice(), {palettePlacement: .Cpu})
        let packedIndexAuto = expect Image.decode("indexed.png", packedIndex.encoded.toSlice())
        assertExpandedStorage(ref packedIndexAuto, ref packedIndexCpu)
        let packedGrayCpu = expect Image.decode("gray.png", packedGray.encoded.toSlice(), {samplePlacement: .Cpu})
        let packedGrayAuto = expect Image.decode("gray.png", packedGray.encoded.toSlice())
        assertExpandedStorage(ref packedGrayAuto, ref packedGrayCpu)

        let maps = expect File.readAllText("/proc/self/maps")
        Swag.require(Utf8.contains(maps.toString(), "[stack]"))
        Swag.require(not Utf8.contains(maps.toString(), "libvulkan.so"), "CPU processing must leave the Vulkan loader unmapped")

        var batch: ImageBatch
        batch.resize(13, 7)
        batch.gamma(2.2)
        let original = Image.create(2, 1, .RGBA8, Input)
        let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 100_000,
                                          uploadBytesPerMs: 100_000, downloadBytesPerMs: 100_000}
        var trace: ImageBatchTrace
        let result = expect batch.run(ref original, profile: ref profile, trace: ref trace)
        let reference = expect batch.run(ref original, .Cpu)
        Swag.require(result.placement == .Cpu and trace.decision.reason == .GpuFailed)
        Swag.require(trace.fallbackError.value() is Gpu.VulkanStartupError and trace.submissions == 0)
        Swag.require(Slice.equals(result.image.pixels.toSlice(), reference.image.pixels.toSlice()))
        Swag.require(Slice.equals(original.pixels.toSlice(), Input))

        batch.clear()
        batch.invert()
        let tiled = expect batch.runTiled(ref original, 268, profile: ref profile, trace: ref trace)
        Swag.require(tiled.placement == .Cpu and trace.decision.reason == .GpuFailed)
        Swag.require(trace.fallbackError.value() is Gpu.VulkanStartupError and trace.tileCount == 0)
        Swag.require(Slice.equals(tiled.image.pixels.toSlice(), Expected))
        Swag.require(Slice.equals(original.pixels.toSlice(), Input))

        var image = Image.create(2, 1, .RGBA8, Input)
        var failure: Swag.Error
        discard catch image.invert(.Gpu) into failure
        if failure.value() is Gpu.VulkanStartupError as unavailable
        {
            Swag.require(unavailable.reason == .NoDriver or unavailable.reason == .NoLoader or unavailable.reason == .NoDevice)
        }
        else
        {
            Swag.require(false, "expected a typed Vulkan startup error")
        }
        Swag.require(Slice.equals(image.pixels.toSlice(), Input))

        var codecFailure: Swag.Error
        discard catch Image.decode(codec, packet.toSlice(), {orientationPlacement: .Gpu}) into codecFailure
        Swag.require(codecFailure.value() is Gpu.VulkanStartupError)

        discard catch Image.decode("chroma.jpg", jpeg.toSlice(), {yuvPlacement: .Gpu}) into codecFailure
        Swag.require(codecFailure.value() is Gpu.VulkanStartupError)

        discard catch Image.decode("colors.webp", webp.toSlice(), {yuvPlacement: .Gpu}) into codecFailure
        Swag.require(codecFailure.value() is Gpu.VulkanStartupError)

        discard catch Image.decode("packed.dds", dds, {yuvPlacement: .Gpu}) into codecFailure
        Swag.require(codecFailure.value() is Gpu.VulkanStartupError)

        discard catch Image.decode("blocks.dds", blocks.toSlice(), {blockPlacement: .Gpu}) into codecFailure
        Swag.require(codecFailure.value() is Gpu.VulkanStartupError)

        discard catch ktxReader.read(0) into codecFailure
        Swag.require(codecFailure.value() is Gpu.VulkanStartupError)
        discard catch ktxBlocks.decode(.Gpu) into codecFailure
        Swag.require(codecFailure.value() is Gpu.VulkanStartupError)
        Swag.require(ktxBlocks.data() == payload.toSlice())

        for container in legacyTextures
        {
            discard catch Image.decode(container.name, container.bytes, {blockPlacement: .Gpu}) into codecFailure
            Swag.require(codecFailure.value() is Gpu.VulkanStartupError)
        }

        discard catch Image.decode("indexed.png", pngBytes.toSlice(), {palettePlacement: .Gpu}) into codecFailure
        Swag.require(codecFailure.value() is Gpu.VulkanStartupError)

        discard catch Image.decode("samples.png", pngSamples.toSlice(), {samplePlacement: .Gpu}) into codecFailure
        Swag.require(codecFailure.value() is Gpu.VulkanStartupError)
        discard catch Image.decode("indexed.png", packedIndex.encoded.toSlice(), {palettePlacement: .Gpu}) into codecFailure
        Swag.require(codecFailure.value() is Gpu.VulkanStartupError)
        discard catch Image.decode("gray.png", packedGray.encoded.toSlice(), {samplePlacement: .Gpu}) into codecFailure
        Swag.require(codecFailure.value() is Gpu.VulkanStartupError)
        for indexed in [false, true]
        {
            let adam7 = expect pngPackedAdam7Animation(indexed ? 8 : 2, indexed)
            var reader = expect ImageReader.decode("packed.apng", adam7.toSlice(), {palettePlacement: .Gpu, samplePlacement: .Gpu})
            discard catch reader.readFrame(1, composeAnimation: false) into codecFailure
            Swag.require(codecFailure.value() is Gpu.VulkanStartupError)
        }
        let rgb8 = pngSampleFixtureImage(.RGB8, 5, 9)
        let keyedAdam7 = expect pngSampleFixture(ref rgb8, true, true)
        discard catch Image.decode("samples.png", keyedAdam7.toSlice(), {samplePlacement: .Gpu}) into codecFailure
        Swag.require(codecFailure.value() is Gpu.VulkanStartupError)
        let alpha16 = expect pngRgba16Adam7AnimationFixture()
        var alphaReader = expect ImageReader.decode("samples.apng", alpha16.toSlice(), {samplePlacement: .Gpu})
        discard catch alphaReader.readFrame(1, composeAnimation: false) into codecFailure
        Swag.require(codecFailure.value() is Gpu.VulkanStartupError)
        discard catch basisReader.read(0) into codecFailure
        Swag.require(codecFailure.value() is Gpu.VulkanStartupError)

        let cpuDevice = expect Gpu.CpuDevice.open({checkShaders: true})
        defer Gpu.CpuDevice.close(cpuDevice)
        for extension in FrameCompositionFormats
        {
            let buffer = expect frameCompositionAnimationFixture(extension)
            let name = extension == ".webp" ? "test.webp" : "test.apng"
            var cpuReader = expect ImageReader.decode(name, buffer.toSlice())
            var replacementReader = expect ImageReader.decode(name, buffer.toSlice(), {frameCompositionPlacement: .Gpu})
            let first = expect cpuReader.read(1)
            let cached = expect replacementReader.readFrame(1, composeAnimation: true, compositionDevice: cpuDevice)
            assertExpandedStorage(ref cached, ref first)

            // The first Over reaches hardware acquisition after its preceding disposal.
            discard catch replacementReader.read(3) into codecFailure
            Swag.require(codecFailure.value() is Gpu.VulkanStartupError and replacementReader.lastIndex == -1)
            assertExpandedStorage(ref cached, ref first)

            let reference = expect cpuReader.read(3)
            let retry = expect replacementReader.readFrame(3, composeAnimation: true, compositionDevice: cpuDevice)
            assertExpandedStorage(ref retry, ref reference)
        }

        Env.exit(0)
    }
}

// Only the native test binary can launch itself as the no-driver peer.
#[Swag.TestTag("native.only")]
#test
{
    var environment     = Env.currentEnvironment()
    let missingManifest = Path.combine(Env.executablePath(), "no-pixel-test-icd.json")
    environment.set("VK_DRIVER_FILES", missingManifest.toString())
    environment.set("VK_ICD_FILENAMES", missingManifest.toString())
    environment.remove("VK_ADD_DRIVER_FILES")
    environment.remove("DISPLAY")
    environment.remove("WAYLAND_DISPLAY")
    let result = expect Env.runProcess({fileName: Env.executablePath(), arguments: [NoImageComputeDriverPeer],
                                        environment: ref environment, standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(result.exitCode() == 0, result.standardError())
}
