#global #[Swag.StrictSafety]
#global private

using Core, Gpu.Vulkan

enum ChannelCase
{
    Red
    XY
    XYZ
    CookRed
    CookNormal
}

struct ChannelSample
{
    elapsed: u64
    blocks:  Pixel.CompressedTextureSource
    planes:  Array!{u8}
    chain:   CookedLevels
}

func sampleChannels(image: Pixel.Image, mode: ChannelCase, encoder: maybe *TextureCookDevice)->ChannelSample
{
    var result: #returntype
    var cook = TextureCook.create(true, mode == .CookRed ? .Bc4 : .Bc7, linearLight: false)
    if mode == .CookNormal
    {
        cook.candidate = .Bc5
    }

    var watch: Time.Stopwatch
    watch.start()
    if mode == .CookRed or mode == .CookNormal
    {
        result.chain = expect cook.cook(image, encoder)
    }
    else if encoder
    {
        switch mode
        {
        case .Red: result.blocks = expect encoder.encoder.encodeBc4(image)
        case .XY:  result.blocks = expect encoder.encoder.encodeBc5(image)
        case .XYZ: result.planes = expect encoder.encoder.encodeNormalPlanes(image)
        default: Swag.require(false)
        }
    }
    else if mode == .XYZ
    {
        result.planes = expect Pixel.CompressedTextureSource.encodeNormalPlanes(image)
    }
    else
    {
        result.blocks = expect Pixel.CompressedTextureSource.encode(image, mode == .Red ? .BC4 : .BC5)
    }

    watch.stop()
    result.elapsed = watch.elapsedMicroseconds()
    return result
}

func verifyChannels(cpu, gpu: *const ChannelSample, mode: ChannelCase)
{
    if mode == .CookRed or mode == .CookNormal
    {
        Swag.require(not cpu.chain.vulkanChannels and gpu.chain.vulkanChannels)
        Swag.require(cpu.chain.format == gpu.chain.format)
        Swag.require(cpu.chain.levels.count == TextureCook.levelCountOf(cpu.chain.width, cpu.chain.height))
        Swag.require(cpu.chain.levels.count == gpu.chain.levels.count)
        for level, index in cpu.chain.levels
        {
            Swag.require(Slice.equals(level.toSlice(), gpu.chain.levels[index].toSlice()))
        }
    }
    else if mode == .XYZ
    {
        Swag.require(cpu.planes.count and Slice.equals(cpu.planes.toSlice(), gpu.planes.toSlice()))
    }
    else
    {
        Swag.require(cpu.blocks.data().count and Slice.equals(cpu.blocks.data(), gpu.blocks.data()))
    }
}

// One separate warmup pair per case, then twenty pairs with alternating order.
func measureChannels(image: Pixel.Image, mode: ChannelCase, encoder: *TextureCookDevice)
{
    var cpuTimes, gpuTimes: Array!{u64}
    for sample in 21_u32
    {
        let first = sampleChannels(image, mode, sample & 1 == 0 ? null : encoder)
        let last  = sampleChannels(image, mode, sample & 1 == 0 ? encoder : null)
        let cpu = sample & 1 == 0 ? ref first : ref last
        let gpu = sample & 1 == 0 ? ref last : ref first
        verifyChannels(cpu, gpu, mode)
        if sample == 0
        {
            let device = unwrap encoder.device
            Swag.require(device.hasHardwareCompute())
            Console.printf("case=% width=% cpu_first_us=% gpu_first_us=%\n", mode, image.width, cpu.elapsed, gpu.elapsed)
        }
        else
        {
            cpuTimes.add(cpu.elapsed)
            gpuTimes.add(gpu.elapsed)
        }
    }

    Slice.sort(cpuTimes.toSlice())
    Slice.sort(gpuTimes.toSlice())
    Console.printf("case=% width=% cpu_p50_us=% cpu_p95_us=% gpu_p50_us=% gpu_p95_us=%\n",
                   mode, image.width, cpuTimes[9], cpuTimes[18], gpuTimes[9], gpuTimes[18])
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let path  = Path.combine(testSourceRoot(), "../../../../apps/modules/swagscope/tests/fixtures/glb/avocado.glb")
    let scene = expect Scene.load(path)
    Swag.require(scene.images.count == 3)
    var encoder: TextureCookDevice
    var normal = scene.images[2].convertedSamplesTo(.RGBA8)
    var scalar = scene.images[1].convertedSamplesTo(.RGBA8)
    Swag.require(normal.width == 2048 and normal.height == 2048 and scalar.width == 2048 and scalar.height == 2048)
    // glTF stores roughness in green. Present it as a scalar red texture.
    for i in scalar.pixels.count / 4
    {
        scalar.pixels[i * 4] = scalar.pixels[i * 4 + 1]
    }

    while normal.width >= 256
    {
        measureChannels(normal, .CookNormal, ref encoder)
        measureChannels(scalar, .CookRed, ref encoder)
        measureChannels(normal, .XY, ref encoder)
        measureChannels(normal, .XYZ, ref encoder)
        measureChannels(scalar, .Red, ref encoder)
        normal = halveTextureLevel(ref normal, false)
        scalar = halveTextureLevel(ref scalar, false)
    }

    let device = unwrap encoder.device
    let gpu: Gpu.IDevice = device
    Console.printf("adapter=%\n", gpu.features().identity)
    Swag.require(device.stats().stateMismatches == 0)
}
