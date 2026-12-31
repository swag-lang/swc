#global #[Swag.StrictSafety]
#global private

// The shader query preserves linear light on and between local influence boundaries, behind the
// eye, and when the light or hit moves. Enlarging the world keeps the local candidate count small.
#test
{
    let device = openStageDevice()
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let pipeline = expect lampQueryPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)
    for count in [1_u32, 100, 1000, 10000]
    {
        checkLampQuery(gpu, pipeline, count)
    }

    checkSampledLamps(gpu, pipeline)
}

// A refused optional hierarchy preserves the exhaustive table, and a later build can recover.
#test
{
    var device = RecordingDevice{bufferQuota: 0, bufferBudgetDenial: true}
    let gpu: IDevice = ref device
    let lamps = lampsOf(100)
    var bounds: TracedLightBounds
    defer bounds.data.release(gpu)
    expect bounds.prepare(gpu, lamps.toSlice(), 1)
    Swag.require(bounds.index == 0 and not bounds.data.buffer.isValid())

    device.bufferQuota = 1
    expect bounds.prepare(gpu, lamps.toSlice(), 1)
    Swag.require(bounds.index != 0 and bounds.data.buffer.isValid())

    device.featureSet.maxStorageBufferBytes = 16
    expect bounds.prepare(gpu, lamps.toSlice(), 1)
    Swag.require(bounds.index == 0 and not bounds.data.buffer.isValid())
}
