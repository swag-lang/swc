#global internal

using Core, Core.Math

// The device that encodes textures for the cooks. Loader workers never submit commands to the
// renderer's device, which has its own resources and submission thread.
//
// [[EncodeChooser]] decides for each texture whether the device encodes it. The device opens in the
// background once the processor has spent enough time encoding, so that no cook waits for it.
#[Swag.NoCopy]
struct TextureCookDevice
{
    mutex:      Swag.Mutex     // Serializes the cooks on the device.
    guard:      Swag.Mutex     // Protects the chooser, `opened`, and the publication of the device.
    chooser:    EncodeChooser  // For BC7.
    hdrChooser: EncodeChooser  // For BC6H, whose cost per block differs.
    opened:     bool           // Whether an open has started.
    always:     bool           // Whether the device encodes every texture it is offered, for measures and tests.
    validation: bool
    device:     maybe IDevice
    encoder:    Pixel.GpuTextureEncoder
    openThread: Executor
    openWork:   Work
}

impl TextureCookDevice
{
    mtd opDrop()
    {
        .openWork.wait()
        .openThread.close()
        if let device = .device
        {
            .encoder.close()
            closeDevice(device)
        }
    }

    // Returns a base level in top-first blocks of `format`, or empty when the CPU should encode it.
    // BC7 reads RGBA8 images and BC6H RGBAF16 ones.
    //
    // `required` asks for the device whatever the durations say, and waits for it: a detail level
    // must go on in the representation of its pack.
    mtd tryEncode(image: Pixel.Image, format: TextureFormat, required = false)->Array!{u8}
    {
        let chooser = .chooserOf(format)
        let blocks = blockCount(image)
        let forced = required or .always
        var predicted = 0_u64
        if not forced
        {
            .guard.lock()
            defer .guard.unlock()
            if not .opened and chooser.shouldOpen()
            {
                .startOpen()
            }

            if not .device
            {
                return {}
            }

            let choice = chooser.beginGpu(blocks)
            if not choice.accepted
            {
                return {}
            }

            predicted = choice.predicted
        }

        .mutex.lock()
        defer .mutex.unlock()
        if forced
        {
            .openNow()
        }

        var result: #returntype
        var watch: Time.Stopwatch
        watch.start()
        if .device
        {
            catch
            {
                var encoded: Pixel.CompressedTextureSource
                switch format
                {
                case .Bc6hUfloat: encoded = try .encoder.encodeBc6h(image)
                case .Bc6hSfloat: encoded = try .encoder.encodeBc6h(image, true)
                default:          encoded = try .encoder.encodeBc7(image)
                }

                result.add(encoded.data())
            }
        }

        watch.stop()
        if not forced
        {
            .guard.lock()
            defer .guard.unlock()
            chooser.endGpu(blocks, predicted, result.isEmpty() ? 0 : Math.max(watch.elapsedMicroseconds() * 1000, 1))
        }

        return result
    }

    // Records that the CPU encoded `image` in `microseconds`.
    mtd reportCpu(image: Pixel.Image, format: TextureFormat, microseconds: u64)
    {
        .guard.lock()
        defer .guard.unlock()
        .chooserOf(format).addCpu(blockCount(image), Math.max(microseconds * 1000, 1))
    }

    private mtd chooserOf(format: TextureFormat)->*EncodeChooser
        => format == .Bc6hUfloat or format == .Bc6hSfloat ? ref .hdrChooser : ref .chooser

    private func blockCount(image: Pixel.Image)->u64
    {
        return (cast(u64, image.width) + 3) / 4 * ((cast(u64, image.height) + 3) / 4)
    }

    // The caller holds `guard`.
    private mtd startOpen()
    {
        .opened = true

        // Compile-time code has no thread of its own to give.
        if Swag.jit()
        {
            return
        }

        .openThread.start("Prism Texture Device", .Background)
        let owner = me
        .openWork.submit(func|owner|() { catch owner.open() {} }, executor: ref .openThread)
    }

    // Opens the device on this thread, or waits for the open under way. The caller holds `mutex`.
    private mtd openNow()
    {
        var start = false
        scope
        {
            .guard.lock()
            defer .guard.unlock()
            start   = not .opened
            .opened = true
        }

        if not start
        {
            .openWork.wait()
            return
        }

        catch .open() {}
    }

    private mtd open() fail
    {
        let directory = Path.combine(defaultCacheDirectory(), "texture-cook")
        let device    = try openCookDevice(directory, .validation, requireHardware: not .always)
        defer #fail closeDevice(device)
        try .encoder.open(device)

        .guard.lock()
        defer .guard.unlock()
        .device = device
    }
}
