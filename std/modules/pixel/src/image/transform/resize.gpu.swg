#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Resizes in place and returns the compute placement used.
    //
    // Cpu and Auto use the eager [[Pixel.Image.resize]] implementation. Gpu supports nearest
    // sampling on valid packed images and weighted sampling on straight RGBA8, BGRA8 and
    // GrayF32, plus bounded RGBF32 and RGBAF32. Weighted GrayF32 accepts samples in [-1, 1]
    // and matches the eager sample values. Weighted modes require strict 32-bit float controls.
    // The operation borrows a supplied hardware compute device for the call. Failure leaves the
    // previous image untouched.
    mtd resize(width, height: s32, mode: ResizeMode, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        if placement != .Gpu
        {
            .resize(width, height, mode)
            return .Cpu
        }

        var result = try .resizedOnHardware(width, height, mode, device)
        .applyWorkingImage(ref result)
        return .Gpu
    }

    // Returns a resized copy and the compute placement used, with the source metadata intact.
    mtd const resized(width, height: s32, mode: ResizeMode, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
    {
        if placement != .Gpu
        {
            return {.resized(width, height, mode), .Cpu}
        }

        var result = try .resizedOnHardware(width, height, mode, device)
        result.metadata = .metadata
        return {#move result, .Gpu}
    }

    // Writes a resized image into the destination and returns the compute placement used.
    //
    // Keeps matching destination pixel storage and replaces its metadata. Source and destination
    // must be distinct. Failed GPU processing leaves both images untouched.
    mtd const resizedInto(target: *Image, width, height: s32, mode: ResizeMode, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where target.metadata keeps me
        where lends target
        where ends target
        where waits
    {
        if placement != .Gpu
        {
            .resizedInto(target, width, height, mode)
            return .Cpu
        }

        if target == me
        {
            fail ImageProcessingError{"Resize the source image in place with Image.resize"}
        }

        var result = try .resizedOnHardware(width, height, mode, device)
        if target.isValid() and
           target.width == result.width and target.height == result.height and
           target.pixelFormat == result.pixelFormat and target.alphaMode == result.alphaMode and
           target.colorEncoding == result.colorEncoding
        {
            Slice.copy(target.pixels.toSlice(), result.pixels.toSlice())
        }
        else
        {
            deref target = #move result
        }
        target.metadata = .metadata
        return .Gpu
    }
}

impl Image
{
    private mtd const resizedOnHardware(width, height: s32, mode: ResizeMode, device: maybe *Gpu.VulkanDevice)->Image fail
        where waits
    {
        if mode != .Nearest
        {
            switch mode
            {
            case .Bilinear, .Bicubic, .Gaussian, .Quadratic, .Hermite, .Hamming, .CatmullRom, .Area:
                try .checkWeightedResizeFormat()
            default:
                fail ImageProcessingError{"Unknown GPU image resampling mode"}
            }
        }

        let map = try .nearestPixelMap(width, height)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image resizing needs a hardware compute device"}
            }
            return try .resizeOnDevice(map, mode, borrowed)
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        return try .resizeOnDevice(map, mode, owned)
    }

    private mtd const resizeOnDevice(map: ImagePixelMap, mode: ResizeMode, device: Gpu.IDevice)->Image fail
    {
        if mode == .Nearest
        {
            return try .rearrangedGpu(map, device)
        }

        return try .weightedResizeGpu(map.width, map.height, mode, device)
    }

    internal mtd const nearestPixelMap(width, height: s32)->ImagePixelMap fail
    {
        try .checkPixelMapCompute()
        return try nearestPixelMapOf(.width, .height, .bytesPerPixel, width, height)
    }
}

internal func imageResizeExtent(sourceWidth, sourceHeight, width, height: s32)->struct { width, height: s32 } fail
{
    if width < 0 or height < 0 or (width == 0 and height == 0)
    {
        fail ImageProcessingError{"Image resizing needs at least one positive dimension"}
    }

    let nw = width != 0 ? cast(s64, width) : scaledImageAspect(sourceWidth, sourceHeight, height)
    let nh = height != 0 ? cast(s64, height) : scaledImageAspect(sourceHeight, sourceWidth, width)
    if nw > Swag.S32.Max or nh > Swag.S32.Max
    {
        fail ImageProcessingError{"Resized image exceeds the supported dimensions"}
    }

    return {cast(s32, nw), cast(s32, nh)}
}

internal func nearestPixelMapOf(sourceWidth, sourceHeight: s32, pixelBytes: u8, width, height: s32)->ImagePixelMap fail
{
    let extent = try imageResizeExtent(sourceWidth, sourceHeight, width, height)
    if cast(u64, extent.width) * cast(u64, extent.height) > ImageMapStorageBytes / pixelBytes
    {
        fail ImageProcessingError{"Resized image exceeds the compute buffer limit"}
    }

    return {width: extent.width, height: extent.height, nearest: true}
}
