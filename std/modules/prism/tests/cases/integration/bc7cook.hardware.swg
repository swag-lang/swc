#global #[Swag.StrictSafety]
#global private

using Core, Gpu.Vulkan

func basePsnr(image: Pixel.Image, blocks: Pixel.CompressedTextureSource, cooked: CookedLevels)->f64
{
    Swag.require(Slice.equals(blocks.data(), cooked.levels[0].toSlice()))
    let decoded = expect blocks.decode()
    var squared = 0_f64
    for sample, index in image.pixels
    {
        let delta = cast(f64, sample) - cast(f64, decoded.pixels[index])
        squared += delta * delta
    }

    return squared == 0 ? 99 : 10 * Math.log10(255 * 255 * cast(f64, image.pixels.count) / squared)
}

func reportFirst(index: u64, width: s32, cpuUs, gpuUs: u64, cpuPsnr, gpuPsnr: f64, hash: u64)
{
    Console.printf("image=% width=% cpu_first_us=% gpu_first_us=% cpu_psnr_db=% gpu_psnr_db=% blocks=%\n",
                   index, width, cpuUs, gpuUs, cpuPsnr, gpuPsnr, hash)
}

// Time complete in-memory chains. Only the first Vulkan cook opens the device.
// The repeated base encodes for decoding and quality checks are outside the timer.
func measureChain(image: Pixel.Image, index: u64, encoder: *TextureCookDevice)
{
    let cook = TextureCook.create(true, .Bc7, linearLight: false)
    var cpuTimes, gpuTimes: Array!{u64}
    for sample in 6_u32
    {
        var watch: Time.Stopwatch
        watch.start()
        let cpu = expect cook.cook(image)
        watch.stop()
        let cpuUs = watch.elapsedMicroseconds()

        var gpuWatch: Time.Stopwatch
        gpuWatch.start()
        let gpu = expect cook.cook(image, encoder)
        gpuWatch.stop()
        let gpuUs = gpuWatch.elapsedMicroseconds()
        Swag.require(not cpu.gpuBc7 and gpu.gpuBc7)
        Swag.require(cpu.levels.count == TextureCook.levelCountOf(cpu.width, cpu.height))
        Swag.require(gpu.levels.count == cpu.levels.count)
        for level in 1_u64 until cpu.levels.count
        {
            Swag.require(Slice.equals(cpu.levels[level].toSlice(), gpu.levels[level].toSlice()))
        }

        if sample == 0
        {
            let device = assume cast(*VulkanDevice, unwrap encoder.device)
            Swag.require(device.hasHardwareCompute())
            let reference = expect Pixel.CompressedTextureSource.encode(image, .BC7)
            let cpuPsnr   = basePsnr(image, reference, cpu)
            let candidate = expect encoder.encoder.encodeBc7(image)
            let gpuPsnr   = basePsnr(image, candidate, gpu)
            let hash      = Hash.xxHash64(candidate.data())
            reportFirst(index, image.width, cpuUs, gpuUs, cpuPsnr, gpuPsnr, hash)
        }
        else
        {
            cpuTimes.add(cpuUs)
            gpuTimes.add(gpuUs)
        }
    }

    Slice.sort(cpuTimes.toSlice())
    Slice.sort(gpuTimes.toSlice())
    Console.printf("image=% width=% cpu_p50_us=% cpu_p95_us=% gpu_p50_us=% gpu_p95_us=%\n",
                   index, image.width, cpuTimes[2], cpuTimes[4], gpuTimes[2], gpuTimes[4])
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let path  = Path.combine(testSourceRoot(), "../../../../apps/modules/swagscope/tests/fixtures/glb/avocado.glb")
    let scene = expect Scene.load(path)
    Swag.require(scene.images.count == 3)
    var encoder: TextureCookDevice
    // This measure compares both paths, whatever the chooser would take.
    encoder.always = true
    for source, index in scene.images
    {
        let image = source.convertedSamplesTo(.RGBA8)
        Swag.require(image.width == 2048 and image.height == 2048)
        measureChain(image, index, ref encoder)
        let half = halveTextureLevel(ref image, false)
        measureChain(half, index, ref encoder)
        measureChain(halveTextureLevel(ref half, false), index, ref encoder)
    }

    let gpu    = unwrap encoder.device
    let device = assume cast(*VulkanDevice, gpu)
    Console.printf("adapter=% shader=%\n", gpu.features().identity, Pixel.GpuTextureEncoder.identity())
    Swag.require(device.stats().stateMismatches == 0)
}
