#global private

using Core, Core.Errors

#test
{
    for scale in [127_u32, 635, 889, 1023]
    {
        for offset in scale * 2 + 1
        {
            let numerator = cast(s32, offset) - cast(s32, scale)
            let native = floatToHalf(cast(f32, numerator) / cast(f32, scale))
            Swag.require(TextureBlocks.normalizedSampleHalfBits(numerator, scale) == native)
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifySignedBcDevice(device)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let payload = signedBcPayload(.BC5Signed, 7, 5)
    var target = expandTestImage(.RGBF16, .Straight, 7, 5)
    let reference = target
    var error: Swag.Error
    catch TextureBlocks.decodeBlocksGpu(ref target, payload.toSlice()[until payload.count - 1], .BC5Signed, device) into error
    Swag.require(error.value() is InvalidFormatError)
    assertRearrangedImage(ref target, ref reference)
    error = {}
    catch TextureBlocks.decodeBlocksGpu(ref target, payload.toSlice(), .BC4Signed, device) into error
    Swag.require(error.value() is ImageProcessingError)
    assertRearrangedImage(ref target, ref reference)
}
