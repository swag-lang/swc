using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    verifyTiledImageBatch(device)
    let stats = device.stats()
    Swag.require(stats.dispatches == 38 and stats.submissions == 38 and stats.copies == 76)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var batch: ImageBatch
    batch.invert()
    let input = colorTableInput(.RGBA8)
    let before = input
    let reference = expect batch.run(ref input, .Cpu)
    let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 100_000,
                                      uploadBytesPerMs: 100_000, downloadBytesPerMs: 100_000}
    let interrupt = func||(completed: u32) fail
    {
        if completed == 2 { fail ImageProcessingError{"Injected tile failure"} }
    }
    var trace: ImageBatchTrace
    let result = expect batch.evaluateTiled(ref input, 268, .Auto, device, ref profile, ref trace, progress: interrupt)
    Swag.require(result.placement == .Cpu and trace.decision.reason == .GpuFailed)
    Swag.require(trace.fallbackError.value() is ImageProcessingError)
    Swag.require(trace.tileCount == 2 and trace.peakTileBufferBytes == 268 and trace.waits == 2)
    Swag.require(trace.uploadBytes == 264 and trace.readbackBytes == 8)
    Swag.require(Slice.equals(result.image.pixels.toSlice(), reference.image.pixels.toSlice()))
    Swag.require(Slice.equals(input.pixels.toSlice(), before.pixels.toSlice()))
    var failure: Swag.Error
    discard catch batch.evaluateTiled(ref input, 268, .Gpu, device, progress: interrupt) into failure
    Swag.require(failure.value() is ImageProcessingError)
    Swag.require(Slice.equals(input.pixels.toSlice(), before.pixels.toSlice()))
}

#test
{
    var batch: ImageBatch
    batch.invert()
    let input = colorTableInput(.RGBA8)
    var failure: Swag.Error
    discard catch batch.runTiled(ref input, 267, .Gpu) into failure
    Swag.require(failure.value() is ImageProcessingError)
    batch.crop(0, 0, 7, 5)
    var unsupported: Swag.Error
    discard catch batch.runTiled(ref input, 4096, .Gpu) into unsupported
    Swag.require(unsupported.value() is ImageProcessingError)
    let reference = expect batch.run(ref input, .Cpu)
    for mode in [Swag.ComputePlacement.Cpu, .Auto]
    {
        let result = expect batch.runTiled(ref input, 4096, mode)
        Swag.require(result.placement == .Cpu)
        Swag.require(Slice.equals(reference.image.pixels.toSlice(), result.image.pixels.toSlice()))
    }
}

#test
{
    var batch: ImageBatch
    batch.invert()
    let input = colorTableInput(.RGBA8)
    var trace: ImageBatchTrace
    let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 100_000,
                                      uploadBytesPerMs: 100_000, downloadBytesPerMs: 100_000, submitWaitUs: 1_000}
    let result = expect batch.runTiled(ref input, 268, profile: ref profile, trace: ref trace)
    Swag.require(result.placement == .Cpu and trace.decision.reason == .NativeCost)
    Swag.require(trace.tileCount == 0 and trace.uploadBytes == 0 and trace.fallbackError.isEmpty())

    // Complete 4096-wide rows and a short final row each get a valid dispatch.
    let layout = imageTileLayout(4 * (8192 + 4096 + 7), 256 + 12 * 8192, null)
    Swag.require(layout.width == 4096 and layout.pixels == 8192 and layout.count == 3)
}

#test
{
    if Swag.jit()
    {
        return
    }

    var entered, ready: Sync.Event
    entered.init()
    ready.init()
    var task: Swag.Task!{bool}
    var worker: Swag.Executor
    worker.start()
    task.submit(func|ref entered, ref ready|()->bool
    {
        defer entered.signal()
        let device = expect Gpu.CpuDevice.open({checkShaders: true})
        defer Gpu.CpuDevice.close(device)
        var batch: ImageBatch
        batch.invert()
        let input = colorTableInput(.RGBA8)
        let before = input
        let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 100_000,
                                          uploadBytesPerMs: 100_000, downloadBytesPerMs: 100_000}
        let interrupt = func|ref entered, ref ready|(completed: u32) fail
        {
            if completed == 1
            {
                entered.signal()
                ready.wait()
            }
        }
        var failure: Swag.Error
        discard catch batch.evaluateTiled(ref input, 268, .Auto, device, ref profile, progress: interrupt) into failure
        return failure.value() is ImageProcessingError and device.stats().submissions == 1 and
               Slice.equals(input.pixels.toSlice(), before.pixels.toSlice())
    }, executor: ref worker)

    entered.wait()
    task.cancel()
    ready.signal()
    Swag.require(expect task.take())
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyTiledConvolution(device)

    var batch: ImageBatch
    batch.applyKernel(.Laplacian4)
    let source = byteKernelTestImage(.RGBA8, 17, 17)
    let original = source
    let native = expect batch.run(ref source, .Cpu)
    var failure: Swag.Error
    discard catch batch.evaluateTiled(ref source, 475, .Gpu, device) into failure
    Swag.require(failure.value() is ImageProcessingError)
    let interrupt = func||(completed: u32) fail
    {
        if completed == 1
        {
            fail ImageProcessingError{"stop after the first stripe"}
        }
    }
    let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 100_000,
                                      uploadBytesPerMs: 100_000, downloadBytesPerMs: 100_000}
    var trace: ImageBatchTrace
    let recovered = expect batch.evaluateTiled(ref source, 884, .Auto, device, ref profile, ref trace, progress: interrupt)
    Swag.require(recovered.placement == .Cpu and trace.decision.reason == .GpuFailed)
    Swag.require(trace.tileCount == 1 and trace.submissions == 1 and trace.waits == 1)
    assertRearrangedImage(ref recovered.image, ref native.image)
    assertRearrangedImage(ref source, ref original)
}
