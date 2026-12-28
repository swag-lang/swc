#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let modes = [ImageRendition.Composite, .Opaque, .Red, .Green, .Blue, .Alpha, .Luminance]
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let source = colorTableInput(format)
        for mode in modes
        {
            for marks in [false, true] where not marks or mode != .Luminance
            {
                for levels in [ClippingThresholds{}, {0.25, 0.75}, {0, 1}, {0.5, 0.5}]
                {
                    let settings = ImageInspection{rendition: mode, markClipping: marks, thresholds: levels,
                                                   shadowColor: Color.fromArgb(17_u8, 63_u8, 101_u8, 202_u8),
                                                   highlightColor: Color.fromArgb(23_u8, 91_u8, 35_u8, 103_u8)}
                    let native = source.inspected(settings)
                    let actual = expect source.inspectedGpu(settings, device)
                    Swag.require(actual.pixelFormat == .RGBA8 and actual.alphaMode == .Straight)
                    Swag.require(actual.colorEncoding == native.colorEncoding and actual.metadata.count == native.metadata.count)
                    Swag.require(Slice.equals(actual.pixels.toSlice(), native.pixels.toSlice()))
                }
            }
        }
    }
}

#test
{
    let source = colorTableInput(.RGBA8)
    let settings = ImageInspection{rendition: .Luminance, markClipping: true}
    let actual = expect source.inspected(settings, .Auto)
    let reference = source.inspected(settings)
    Swag.require(actual.placement == .Cpu and Slice.equals(actual.image.pixels.toSlice(), reference.pixels.toSlice()))
    var failure: Swag.Error
    discard catch source.inspected(settings, .Gpu) into failure
    Swag.require(failure.value() is ImageProcessingError)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let source = grayTieStressImage(format)
        let settings = ImageInspection{rendition: .Luminance}
        let native = source.inspected(settings)
        let actual = expect source.inspectedGpu(settings, device)
        Swag.require(Slice.equals(actual.pixels.toSlice(), native.pixels.toSlice()))
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    for format in FloatInspectionFormats
    {
        for encoding in [ColorEncoding.Srgb, .Linear]
        {
            let source = floatInspectionFixture(format, encoding)
            for rendition in FloatInspectionRenditions
            {
                for levels in [ClippingThresholds{}, {0.25, 0.75}, {cast #bit(f32, 0x7FC00000_u32), 0.5}]
                {
                    let settings = ImageInspection{rendition: rendition, markClipping: true, thresholds: levels,
                                                   shadowColor: Color.fromArgb(17_u8, 63_u8, 101_u8, 202_u8),
                                                   highlightColor: Color.fromArgb(23_u8, 91_u8, 35_u8, 103_u8)}
                    let native = source.inspected(settings)
                    let actual = expect source.inspectedGpu(settings, device)
                    Swag.require(actual.colorEncoding == .Srgb and actual.alphaMode == .Straight)
                    for pixel in native.pixels.count / 4
                    {
                        let at = pixel * 4
                        Swag.require(Slice.equals(actual.pixels[at until at + 4], native.pixels[at until at + 4]),
                                     Format.toString("% % % % %", format, encoding, rendition, levels, pixel).toString())
                    }
                }
            }

            let settings = ImageInspection{rendition: .Opaque}
            let native = source.inspected(settings)
            let gpu = expect source.inspectedGpu(settings, device)
            Swag.require(Slice.equals(gpu.pixels.toSlice(), native.pixels.toSlice()))
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let source = associatedInspectionFixture(format, true)
        for rendition in FloatInspectionRenditions
        {
            let inspection = ImageInspection{rendition: rendition, markClipping: true, thresholds: {0.25, 0.75},
                                              shadowColor: Color.fromArgb(17_u8, 63_u8, 101_u8, 202_u8),
                                              highlightColor: Color.fromArgb(23_u8, 91_u8, 35_u8, 103_u8)}
            let native = source.inspected(inspection)
            let gpu = expect source.inspectedGpu(inspection, device)
            Swag.require(Slice.equals(gpu.pixels.toSlice(), native.pixels.toSlice()))
        }
        let noMarks = ImageInspection{rendition: .Composite}
        let native = source.inspected(noMarks)
        let gpu = expect source.inspectedGpu(noMarks, device)
        Swag.require(Slice.equals(gpu.pixels.toSlice(), native.pixels.toSlice()))
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyPackedIntegerInspection(device)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyFloatGrayLuminance(device)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyFloatColorLuminance(device)
    let source = floatInspectionFixture(.RGBF32, .Linear)
    let settings = ImageInspection{rendition: .Luminance, markClipping: true}
    requireError(try source.inspected(settings, .Gpu), ImageProcessingError)
    let native = source.inspected(settings)
    let automatic = expect source.inspected(settings, .Auto)
    Swag.require(automatic.placement == .Cpu and Slice.equals(automatic.image.pixels.toSlice(), native.pixels.toSlice()))
}
