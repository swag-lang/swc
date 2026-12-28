#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyJpegChromaKernel(device)
}

#test
{
    let color = expect jpegChromaFixture(.Yuv420, false)
    let cpu = expect Image.decode("color.jpg", color.toSlice(), {yuvPlacement: .Cpu})
    let automatic = expect Image.decode("color.jpg", color.toSlice())
    assertExpandedStorage(ref automatic, ref cpu)
    let probe = expect Image.decode("color.jpg", color.toSlice(), {yuvPlacement: .Gpu, decodePixels: false})
    Swag.require(probe.width == cpu.width and probe.height == cpu.height and probe.pixelFormat == .BGR8 and not probe.pixels.count)

    // Strict conversion leaves the dedicated reduced and raw-sample paths available.
    let previewCpu = expect Jpg.decodePreview(color.toSlice(), 4, {yuvPlacement: .Cpu})
    let previewGpu = expect Jpg.decodePreview(color.toSlice(), 4, {yuvPlacement: .Gpu})
    assertExpandedStorage(ref previewGpu, ref previewCpu)

    let rawCpu = expect Image.decode("raw.jpg", color.toSlice(), {yuvPlacement: .Cpu, keepJpegRgbSamples: true})
    let rawGpu = expect Image.decode("raw.jpg", color.toSlice(), {yuvPlacement: .Gpu, keepJpegRgbSamples: true})
    assertExpandedStorage(ref rawGpu, ref rawCpu)
    Swag.require(not Slice.equals(rawGpu.pixels.toSlice(), cpu.pixels.toSlice()))
}

#test
{
    for name in ["jpeg-baseline-gray.jpg", "icc-cmyk.jpg", "ycck-odd-grid.jpg", "deep-sequential.jpg", "lossless-subsampled.jpg"]
    {
        let bytes = expect File.readAllBytes(getTestFixturePath(name))
        let cpu = expect Image.decode(name, bytes.toSlice(), {yuvPlacement: .Cpu, keepJpegGrayscale: true})
        let gpu = expect Image.decode(name, bytes.toSlice(), {yuvPlacement: .Gpu, keepJpegGrayscale: true})
        assertExpandedStorage(ref gpu, ref cpu)
    }
}

#test
{
    let color = expect jpegChromaFixture(.Yuv422, false)
    let bytes = color.toSlice()
    var error: Swag.Error
    discard catch Image.decode("truncated.jpg", bytes[until bytes.count - 2], {yuvPlacement: .Gpu}) into error
    Swag.require(error.value() is InvalidFormatError)
}
