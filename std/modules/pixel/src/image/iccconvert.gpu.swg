#global #[Swag.StrictSafety]

using Core, Core.Errors

private struct GrayProfilePush
{
    source:              Gpu.Canvas.ConstElements!{u32}
    curve:               Gpu.Canvas.ConstElements!{u32}
    target:              Gpu.Canvas.Elements!{u32}
    samples, gridWidth:  u32
    bits, channels:      u32
}

#[Swag.Shader.Compute(8, 8)]
private func grayProfileShader(push: GrayProfilePush)
{
    let id = Swag.Shader.globalInvocationId()
    if id.x >= push.gridWidth
    {
        return
    }

    let word = id.y * push.gridWidth + id.x
    let lanes = 32 / push.bits
    let first = word * lanes
    if first >= push.samples
    {
        return
    }

    let original = push.source[word]
    let mask = (1_u32 << push.bits) - 1
    var packed: u32
    for lane in lanes
    {
        let shift = lane * push.bits
        let sample = (original >> shift) & mask
        let converted = (first + lane) % push.channels == 0 ? push.curve[sample] : sample
        packed |= converted << shift
    }
    push.target[word] = packed
}

public impl Image
{
    // Converts an embedded ICC profile to sRGB with the selected processor.
    // Gpu applies the exact native grayscale transfer table to straight Gray8, GrayAlpha8,
    // Gray16 and GrayAlpha16. Profile parsing and table preparation remain on the host.
    // A strict GPU failure preserves the original pixels and metadata.
    mtd convertIccToSrgb(placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where ends .metadata
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        if placement != .Gpu
        {
            try .convertIccToSrgb()
            return .Cpu
        }

        let bytes = try Icc.profileBytes(.metadata.toSlice())
        let profile = try Icc.Transform.parse(bytes.toSlice())
        try .applyGrayProfileOnHardware(ref profile, device)
        Icc.removeProfile(ref .metadata)
        return .Gpu
    }
}

internal impl Image
{
    mtd const checkGrayProfileGpu(profile: *const Icc.Transform) fail
    {
        try .checkPixelMapCompute()
        if profile.space != .Gray or not .pixelFormat.isGrayscale() or .pixelFormat.isFloat() or .alphaMode != .Straight
        {
            fail UnsupportedFormatError{"GPU ICC conversion requires a grayscale profile and straight packed integer gray pixels"}
        }
    }

    mtd applyGrayProfileOnHardware(profile: *const Icc.Transform, device: maybe *Gpu.VulkanDevice) fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        try .checkGrayProfileGpu(profile)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"ICC conversion needs a hardware compute device"}
            }
            try .applyGrayProfileGpu(profile, borrowed)
            return
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        try .applyGrayProfileGpu(profile, owned)
    }

    mtd applyGrayProfileGpu(profile: *const Icc.Transform, device: Gpu.IDevice) fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        try .checkGrayProfileGpu(profile)
        let bits = .pixelFormat.bitDepth()
        let channels = cast(u32, .bytesPerPixel) * 8 / bits
        let pixels = .byteCount / .bytesPerPixel
        let table = bits == 8 ? Icc.grayComputeTable!{u8}(profile, pixels) : Icc.grayComputeTable!{u16}(profile, pixels)
        let curve = try createImageComputeBuffer(device, table.count * #sizeof(u32), Slice.asBytes(table.toSlice()))
        defer releaseImageComputeBuffer(device, curve)

        let source = .pixels.toSlice()
        let whole = source.count & ~3_u64
        let input = try createImageComputeBuffer(device, (source.count + 3) & ~3_u64, source[until whole])
        defer releaseImageComputeBuffer(device, input)
        if whole < source.count
        {
            var tail: [4] u8
            Slice.copy(tail[until source.count - whole], source[whole to])
            try device.writeBuffer(input.handle, whole, tail)
        }

        let words = cast(u32, (source.count + 3) / 4)
        let gridWidth = Math.min(words, 4096_u32)
        let rows = (words + gridWidth - 1) / gridWidth
        let push = GrayProfilePush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                   curve: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(curve.descriptor),
                                   samples: cast(u32, pixels) * channels,
                                   gridWidth: gridWidth, bits: bits, channels: channels}
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->GrayProfilePush
        {
            var args = push
            args.target = target
            return args
        }

        var image = Image.create(.width, .height, .pixelFormat)
        image.colorEncoding = .colorEncoding
        try image.writePackedCompute(Swag.Shader.of!{GrayProfilePush, .Compute}(grayProfileShader), bind, gridWidth, rows, device)
        .applyWorkingImage(ref image)
    }
}
