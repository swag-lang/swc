#global #[Swag.StrictSafety]

using Core

private const ShadowMark = 256_u32
private const HighlightMark = 512_u32

private struct InspectBytePush
{
    source:          Gpu.Canvas.ConstElements!{u32}
    target:          Gpu.Canvas.Elements!{u32}
    lookup:          Gpu.Canvas.ConstElements!{u32}
    width, height:   u32
    blueFirst:       u32
    associated:      u32
    rendition:       ImageRendition
    shadowCount:     u32
    firstHighlight:  u32
    shadowColor:     u32
    highlightColor:  u32
}

private func inspectByteSample(push: InspectBytePush, stored, alpha: u32)->u32
{
    if push.associated != 0
    {
        return push.lookup[alpha * 256 + stored]
    }

    return stored | (stored < push.shadowCount ? ShadowMark : 0) |
           (stored >= push.firstHighlight ? HighlightMark : 0)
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

    if push.rendition == .Alpha or push.rendition == .Luminance
    {
        let level = push.rendition == .Alpha ? alpha : byteLuminanceLevel(red, green, blue, push.lookup)
        push.target[index] = (level * 0x0001_0101_u32) | 0xFF00_0000_u32
        return
    }

    let r = inspectByteSample(push, red, alpha)
    let g = inspectByteSample(push, green, alpha)
    let b = inspectByteSample(push, blue, alpha)
    switch push.rendition
    {
    case .Red, .Green, .Blue:
        let sample = push.rendition == .Red ? r : push.rendition == .Green ? g : b
        if sample & HighlightMark
        {
            push.target[index] = push.highlightColor
        }
        else if sample & ShadowMark
        {
            push.target[index] = push.shadowColor
        }
        else
        {
            push.target[index] = ((sample & 255) * 0x0001_0101_u32) | 0xFF00_0000_u32
        }

    default:
        if (r | g | b) & HighlightMark
        {
            push.target[index] = push.highlightColor
        }
        else if (r & g & b) & ShadowMark
        {
            push.target[index] = push.shadowColor
        }
        else
        {
            let a = push.rendition == .Opaque ? 255_u32 : alpha
            push.target[index] = (r & 255) | ((g & 255) << 8) | ((b & 255) << 16) | (a << 24)
        }
    }
}

private func associatedInspectionTable(inspection: ImageInspection)->Array!{u32}
{
    var table: Array!{u32}
    table.resize(256 * 256)
    for alpha in 256
    {
        let coverage = cast(f32, alpha) / 255.0
        for stored in 256
        {
            let color = coverage > 0 ? (cast(f32, stored) / 255.0) / coverage : 0
            let shadow = inspection.markClipping and inspection.thresholds.isShadow(color) ? ShadowMark : 0
            let highlight = inspection.markClipping and inspection.thresholds.isHighlight(color) ? HighlightMark : 0
            table[alpha * 256 + stored] = cast(u32, normalizedToU8(color)) | shadow | highlight
        }
    }
    return table
}

internal func inspectionColorWord(color: Color)->u32
{
    return cast(u32, color.r) | (cast(u32, color.g) << 8) | (cast(u32, color.b) << 16) | (cast(u32, color.a) << 24)
}

public impl Image
{
    // Returns the inspected picture and the processor used. Gpu accepts packed straight
    // integers and floats for channel, composite and opaque views. Premultiplied RGBA8,
    // BGRA8 and GrayAlpha8 also support these views. Grayscale supports luminance.
    // Straight byte and float color layouts support luminance with clipping marks disabled.
    // Float color luminance accepts color components in [0, 1], treats NaN as zero,
    // and stays within one output byte of the CPU. It needs strict binary32 controls.
    mtd const inspected(inspection: ImageInspection, placement: Swag.ComputePlacement,
                        device: maybe *Gpu.VulkanDevice = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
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
        try .checkPixelMapCompute()
        if .width > 8 * 65535 or .height > 8 * 65535 or
           cast(u64, .width) * cast(u64, .height) > ImageMapStorageBytes / 4
        {
            fail ImageProcessingError{"GPU image inspection exceeds the supported extent or output size"}
        }
        if .pixelFormat.isFloat()
        {
            if .alphaMode != .Straight
            {
                fail ImageProcessingError{"GPU float inspection requires straight samples"}
            }
            if inspection.rendition == .Luminance and inspection.markClipping and not .pixelFormat.isGrayscale()
            {
                fail ImageProcessingError{"GPU float color luminance requires clipping marks to be disabled"}
            }
            return
        }

        let bits = .pixelFormat.bitDepth()
        if not .pixelFormat.isNormalizedInteger()
        {
            fail ImageProcessingError{"GPU integer inspection requires packed integer samples"}
        }
        if bits == 16 and .alphaMode == .Premultiplied
        {
            fail ImageProcessingError{"GPU 16-bit integer inspection requires straight samples"}
        }
        if inspection.rendition == .Luminance and not .pixelFormat.isGrayscale() and
           (bits != 8 or inspection.markClipping or .alphaMode != .Straight)
        {
            fail ImageProcessingError{"GPU color luminance inspection requires straight byte samples and clipping marks disabled"}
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

        if .pixelFormat != .RGBA8 and .pixelFormat != .BGRA8
        {
            return try .inspectedPackedIntegerGpu(inspection, device)
        }

        var push = InspectBytePush{width: cast(u32, .width), height: cast(u32, .height),
                                   blueFirst: .pixelFormat == .BGRA8 ? 1_u32 : 0_u32,
                                   associated: .alphaMode == .Premultiplied ? 1_u32 : 0_u32,
                                   rendition: inspection.rendition, firstHighlight: 256,
                                   shadowColor: inspectionColorWord(inspection.shadowColor),
                                   highlightColor: inspectionColorWord(inspection.highlightColor)}
        if inspection.markClipping
        {
            let levels = byteClippingLevels(inspection.thresholds)
            push.shadowCount = levels.shadowCount
            push.firstHighlight = levels.firstHighlight
        }
        var lookup: ImageComputeBuffer
        defer if lookup.handle.id { releaseImageComputeBuffer(device, lookup) }
        if inspection.rendition == .Luminance
        {
            let bits = byteLumaTies(forGrayStorage: true)
            let bytes = Slice.asBytes(bits)
            lookup = try createImageComputeBuffer(device, bytes.count, bytes)
        }
        else if push.associated != 0 and inspection.rendition != .Alpha
        {
            let table = associatedInspectionTable(inspection)
            let bytes = Slice.asBytes(table.toSlice())
            lookup = try createImageComputeBuffer(device, bytes.count, bytes)
        }
        if lookup.handle.id
        {
            push.lookup = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(lookup.descriptor)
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
        try compute.dispatchTransformBytes(Swag.Shader.of!{InspectBytePush, .Compute}(inspectByteImage), .pixels.toSlice(),
                                          result.pixels.toSlice(), bind, push.width, push.height)
        return #move result
    }
}
