#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyPackedYuvGpu(device)
    Swag.require(device.stats().submissions != 0)
}

#test
{
    const Y = [9_u8, 37, 111]
    const Cb = [177_u8, 91, 64]
    const Cr = [93_u8, 18, 245]
    var view = YuvPlanarView{luma: Y, chromaB: Cb, chromaR: Cr, width: 3, height: 1,
                             chromaShift: 0, lumaStride: 3, chromaStride: 3}
    var target: Image
    var expected: Image
    view.convertToRgb(ref expected)
    Swag.require((expect view.convertToRgb(ref target, .Auto)) == .Cpu)
    Swag.require(Slice.equals(target.pixels.toSlice(), expected.pixels.toSlice()))
    target.fill(Color.fromRgb(1, 21, 79))
    let untouched = target
    Swag.require((expect view.convertRowsToRgb(ref target, 1, 1, .Gpu)) == .Cpu)
    Swag.require(Slice.equals(target.pixels.toSlice(), untouched.pixels.toSlice()))
    requireError(try view.convertRowsToRgb(ref target, -1, 1, .Gpu), ImageProcessingError)
    requireError(try view.convertRowsToRgb(ref target, 0, 2, .Gpu), ImageProcessingError)
    Swag.require(Slice.equals(target.pixels.toSlice(), untouched.pixels.toSlice()))
    Swag.require((expect view.convertRowsToRgb(ref target, 0, 1, .Auto)) == .Cpu)
    Swag.require(Slice.equals(target.pixels.toSlice(), expected.pixels.toSlice()))
    view.chromaStride = 2
    var error: Swag.Error
    discard catch view.convertToRgb(ref target, .Gpu) into error
    Swag.require(error.value() is ImageProcessingError)
    Swag.require(Slice.equals(target.pixels.toSlice(), expected.pixels.toSlice()))
}
