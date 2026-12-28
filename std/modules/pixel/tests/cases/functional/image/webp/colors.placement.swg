#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyVp8ColorKernel(device)
}

#test
{
    let input = expect File.readAllBytes(getTestFixturePath("vp8-row-window.webp"))
    let cpu = expect Image.decode("colors.webp", input.toSlice(), {yuvPlacement: .Cpu})
    let automatic = expect Image.decode("colors.webp", input.toSlice())
    assertExpandedStorage(ref automatic, ref cpu)

    let probe = expect Image.decode("colors.webp", input.toSlice(), {yuvPlacement: .Gpu, decodePixels: false})
    Swag.require(probe.width == cpu.width and probe.height == cpu.height and not probe.pixels.count)

    var cpuReader = expect ImageReader.decode("colors.webp", input.toSlice(), {yuvPlacement: .Cpu})
    var gpuReader = expect ImageReader.decode("colors.webp", input.toSlice(), {yuvPlacement: .Gpu})
    let previewCpu = expect cpuReader.readPreview(0, 29)
    let previewGpu = expect gpuReader.readPreview(0, 29)
    assertExpandedStorage(ref previewGpu.image, ref previewCpu.image)
}

#test
{
    let input = expect File.readAllBytes(getTestFixturePath("rows.lossless.webp"))
    let cpu = expect Image.decode("colors.webp", input.toSlice(), {yuvPlacement: .Cpu})
    let gpu = expect Image.decode("colors.webp", input.toSlice(), {yuvPlacement: .Gpu})
    assertExpandedStorage(ref gpu, ref cpu)
}

#test
{
    let input = expect File.readAllBytes(getTestFixturePath("video-001.lossy.webp"))
    let bytes = input.toSlice()
    var error: Swag.Error
    discard catch Image.decode("truncated.webp", bytes[until bytes.count - 1], {yuvPlacement: .Gpu}) into error
    Swag.require(error.value() is InvalidFormatError)
}
