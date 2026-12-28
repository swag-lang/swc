using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        for mode in [AlphaMode.Straight, .Premultiplied]
        {
            for size in [[2, 2], [3, 3], [2, 11], [11, 2], [17, 9], [129, 19]]
            {
                let input = byteHalfTestImage(format, mode, size[0], size[1])
                let reference = input.halved()
                let result = expect input.halvedIntegerGpu(device)
                assertByteHalfImage(ref result, ref reference, ref input)
            }
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    // Every ordered pair of the first two alpha bytes. Vary the last two
    // and land on the exact half-byte quantization boundary for every pair.
    var input = byteHalfTestImage(.BGRA8, .Straight, 512, 512)
    let stride = cast(u64, input.rowStride)
    for i in 65536_u64
    {
        let offset = 2 * (i / 256) * stride + (i % 256) * 8
        let a = cast(u8, i >> 8)
        let b = cast #wrap(u8, i)
        let c = cast #wrap(u8, i * 157)
        let modSum = (cast(u32, a) + b + c) & 3
        let d = (cast #wrap(u8, i * 47) & 0xFC) | cast(u8, (6 - modSum) & 3)
        input.pixels[offset + 3] = a
        input.pixels[offset + 7] = b
        input.pixels[offset + stride + 3] = c
        input.pixels[offset + stride + 7] = d
    }

    let reference = input.halved()
    let result = expect input.halvedIntegerGpu(device)
    assertByteHalfImage(ref result, ref reference, ref input)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var input = Image.create(2, 2, .RGBA8)
    let bytes = input.pixels.toSlice()
    for i in 4_u64
    {
        Slice.storeAt(bytes, i * 4, 0x00FF7F01_u32)
    }

    let uncovered = expect input.halvedIntegerGpu(device)
    Swag.require(Slice.loadAt!{u32}(uncovered.pixels.toSlice()) == 0)

    // A nonzero source alpha survives into the color computation even when the
    // final stored alpha rounds to zero.
    Slice.storeAt(bytes, 0, 0x01AA5231_u32)
    let faint = expect input.halvedIntegerGpu(device)
    Swag.require(Slice.loadAt!{u32}(faint.pixels.toSlice()) == 0x00AA5231)
    let reference = input.halved()
    assertByteHalfImage(ref faint, ref reference, ref input)
}

#test
{
    let input = byteHalfTestImage(.RGBA8, .Premultiplied, 17, 9)
    let reference = input.halved()
    let result = expect input.halved(.Auto)
    Swag.require(result.placement == .Cpu and result.image.metadata[0].signature == 37)
    Swag.require(Slice.equals(result.image.pixels.toSlice(), reference.pixels.toSlice()))

    var image = input
    let placement = expect image.halve(.Cpu)
    Swag.require(placement == .Cpu and image.metadata[0].signature == 37)
    Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))

    var thin = byteHalfTestImage(.RGBA8, .Straight, 1, 7)
    let before = thin
    var error: Swag.Error
    discard catch thin.halve(.Gpu) into error
    Swag.require(error.value() is ImageProcessingError)
    Swag.require(Slice.equals(thin.pixels.toSlice(), before.pixels.toSlice()))
    Swag.require(thin.metadata[0].signature == 37)

    let unsupported = byteHalfTestImage(.GrayF16, .Straight, 3, 5)
    error = {}
    discard catch unsupported.halved(.Gpu) into error
    Swag.require(error.value() is ImageProcessingError)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyPackedHalf(device)
}
