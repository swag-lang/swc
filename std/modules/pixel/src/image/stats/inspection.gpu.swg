#global #[Swag.StrictSafety]

using Core

private struct InspectBytePush
{
    source:          Gpu.Canvas.ConstElements!{u32}
    target:          Gpu.Canvas.Elements!{u32}
    ties:            Gpu.Canvas.ConstElements!{u32}
    width, height:   u32
    blueFirst:       u32
    rendition:       ImageRendition
    shadowCount:     u32
    firstHighlight:  u32
    shadowColor:     u32
    highlightColor:  u32
}

#[Swag.Shader.Compute(8, 8)]
private func inspectByteImage(push: InspectBytePush)
{
    let at = Swag.Shader.globalInvocationId()
    if at.x >= push.width or at.y >= push.height
    {
        return
    }
    let index = at.y * push.width + at.x
    let pixel = push.source[index]
    let first = pixel & 255
    let green = (pixel >> 8) & 255
    let third = (pixel >> 16) & 255
    let alpha = pixel >> 24
    let red   = push.blueFirst != 0 ? third : first
    let blue  = push.blueFirst != 0 ? first : third

    var level: u32
    switch push.rendition
    {
    case .Red:       level = red
    case .Green:     level = green
    case .Blue:      level = blue
    case .Alpha:     level = alpha
    case .Luminance: level = byteLuminanceLevel(red, green, blue, push.ties)
    default:
        var output = red | (green << 8) | (blue << 16) | ((push.rendition == .Opaque ? 255_u32 : alpha) << 24)
        if red >= push.firstHighlight or green >= push.firstHighlight or blue >= push.firstHighlight
        {
            output = push.highlightColor
        }
        else if red < push.shadowCount and green < push.shadowCount and blue < push.shadowCount
        {
            output = push.shadowColor
        }
        push.target[index] = output
        return
    }

    var output = (level * 0x0001_0101_u32) | 0xFF00_0000_u32
    if push.rendition != .Alpha and push.rendition != .Luminance
    {
        if level >= push.firstHighlight      { output = push.highlightColor }
        else if level < push.shadowCount      { output = push.shadowColor }
    }
    push.target[index] = output
}

internal func inspectionColorWord(color: Color)->u32
{
    return cast(u32, color.r) | (cast(u32, color.g) << 8) | (cast(u32, color.b) << 16) | (cast(u32, color.a) << 24)
}

public impl Image
{
    // Returns the inspected picture and the processor used. Gpu accepts straight RGBA8 and
    // BGRA8 with unmarked luminance, and straight packed floats for all individual channels,
    // the composite view and the opaque view.
    mtd const inspected(inspection: ImageInspection, placement: Swag.ComputePlacement,
                        device: maybe *Gpu.VulkanDevice = null)->{image: Image, placement: Swag.ComputePlacement} fail
        where waits
    {
        if placement != .Gpu
        {
            return {.inspected(inspection), .Cpu}
        }
        try .checkInspectionGpu(inspection)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image inspection needs a hardware compute device"}
            }
            return {try .inspectedGpu(inspection, borrowed), .Gpu}
        }
        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        return {try .inspectedGpu(inspection, owned), .Gpu}
    }
}

impl Image
{
    private mtd const checkInspectionGpu(inspection: ImageInspection) fail
    {
        if .pixelFormat.isFloat()
        {
            try .checkPixelMapCompute()
            if .alphaMode != .Straight or inspection.rendition == .Luminance
            {
                fail ImageProcessingError{"GPU float inspection needs straight samples and a channel, composite or opaque view"}
            }
            return
        }

        try .checkStraightColorCompute()
        if inspection.rendition == .Luminance and inspection.markClipping
        {
            fail ImageProcessingError{"GPU byte luminance inspection needs clipping marks disabled"}
        }
    }

    internal mtd const inspectedGpu(inspection: ImageInspection, device: Gpu.IDevice)->Image fail
        where waits
    {
        try .checkInspectionGpu(inspection)
        if .pixelFormat.isFloat()
        {
            return try .inspectedFloatGpu(inspection, device)
        }

        var push = InspectBytePush{width: cast(u32, .width), height: cast(u32, .height),
                                   blueFirst: .pixelFormat == .BGRA8 ? 1_u32 : 0_u32,
                                   rendition: inspection.rendition, firstHighlight: 256,
                                   shadowColor: inspectionColorWord(inspection.shadowColor),
                                   highlightColor: inspectionColorWord(inspection.highlightColor)}
        if inspection.markClipping
        {
            let levels = byteClippingLevels(inspection.thresholds)
            push.shadowCount = levels.shadowCount
            push.firstHighlight = levels.firstHighlight
        }
        var ties: ImageComputeBuffer
        defer if ties.handle.id { releaseImageComputeBuffer(device, ties) }
        if inspection.rendition == .Luminance
        {
            let bits = byteLumaTies(forGrayStorage: true)
            let bytes = Slice.asBytes(bits)
            ties = try createImageComputeBuffer(device, bytes.count, bytes)
            push.ties = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(ties.descriptor)
        }
        let bind = func|ref push|(input: Gpu.Canvas.ConstElements!{u32}, output: Gpu.Canvas.Elements!{u32})->InspectBytePush
        {
            var args = push
            args.source = input
            args.target = output
            return args
        }
        var result = Image.create(.width, .height, .RGBA8)
        result.setColorEncoding(.colorEncoding)
        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchTransformBytes(Swag.Shader.of!{InspectBytePush}(inspectByteImage), .pixels.toSlice(),
                                          result.pixels.toSlice(), bind, push.width, push.height)
        return #move result
    }
}
