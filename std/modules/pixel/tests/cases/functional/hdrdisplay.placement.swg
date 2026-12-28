#global private

using Core, Core.Errors, Core.Math.Simd

#test
{
    let boundaries = makeDisplayGainThresholds()
    Swag.require(boundaries.count == GainSteps + 1 and boundaries[0] == 0)
    for step in 1 until GainSteps + 1
    {
        let edge = boundaries[step]
        Swag.require(edge > boundaries[step - 1] and edge <= 0x3F800000)
        let input = cast #bit(F32x8, cast(U32x8, [edge - 1, edge, edge + 1, 0, 0x3F800000, 0, 0, 0]))
        let root = Math.sqrt(input) * cast(f32, GainSteps) + 0.5_f32
        let indices = truncateToS32(Math.min(root, splatWide(cast(f32, GainSteps))))
        Swag.require(indices[0] == step - 1 and indices[1] == step and indices[2] == step)
        Swag.require(indices[3] == 0 and indices[4] == GainSteps)
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyHdrDisplayDevice(device)
    let samples: [9] u16 = [0, 1023, 0, 1023, 0, 1023, 0, 1023, 0]
    var frame = expect hdrDisplayTestFrame(samples)
    frame.studioRange = false
    var display: HdrDisplay
    var result: Image
    for transfer in [HdrTransfer.Pq, .Hlg]
    {
        frame.transfer = transfer
        expect display.convertDisplayImageGpu(ref frame, ref result, device)
        Swag.require(result.pixelColor(0, 0) == Color.fromRgb(0, 0, 0))
        Swag.require(result.pixelColor(1, 0) == Color.fromRgb(255, 255, 255))
    }
}

#test
{
    let samples: [9] u16 = [0, 1, 16, 256, 511, 512, 768, 1022, 1023]
    let frame = expect hdrDisplayTestFrame(samples)
    var display: HdrDisplay
    var native, result: Image
    expect display.convertToImage(ref frame, ref native)
    let placement = expect display.convertToImage(ref frame, ref result, .Auto)
    Swag.require(placement == .Cpu)
    assertHdrDisplayImage(ref native, ref result)
    Swag.require(Slice.equals(native.pixels.toSlice(), result.pixels.toSlice()))

    result.metadata.add({tag: "Keep on failure", signature: 37})
    let storage = cast(u64, result.pixels.storage())
    var bad = frame
    bad.lumaStride = 2
    requireError(try display.convertToImage(ref bad, ref result, .Gpu), InvalidFormatError)
    bad = frame
    bad.primaries.x[0] = cast #bit(f32, 0x7FC00001_u32)
    requireError(try display.convertToImage(ref bad, ref result, .Gpu), InvalidFormatError)
    assertHdrDisplayImage(ref native, ref result)
    Swag.require(result.metadata[0].signature == 37 and cast(u64, result.pixels.storage()) == storage)

    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    bad = frame
    bad.primaries = {[0.1, 0.2, 0.3, 0.3127], [0.1, 0.2, 0.3, 0.3290]}
    requireError(try display.convertDisplayImageGpu(ref bad, ref result, device), InvalidFormatError)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let samples: [9] u16 = [512, 530, 556, 555, 529, 516, 535, 544, 553]
    var frame = expect hdrDisplayTestFrame(samples)
    frame.transfer = .Pq
    frame.studioRange = false
    // A nearly singular primary pair amplifies roundoff through color cancellation.
    frame.primaries = {[0.64, 0.64005, 0.15, 0.3127], [0.33, 0.33005, 0.06, 0.3290]}
    var display: HdrDisplay
    var target = Image.create(1, 1, .RGBA8, [1_u8, 2, 3, 4])
    target.metadata.add({tag: "Keep on failure", signature: 37})
    let storage = cast(u64, target.pixels.storage())
    requireError(try display.convertDisplayImageGpu(ref frame, ref target, device), ImageProcessingError)
    Swag.require(cast(u64, target.pixels.storage()) == storage and target.metadata[0].signature == 37)
    Swag.require(Slice.equals(target.pixels.toSlice(), [1_u8, 2, 3, 4]))
}
