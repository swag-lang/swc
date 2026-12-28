#global #[Swag.StrictSafety]

using Core

internal func clampedImageCrop(sourceWidth, sourceHeight, x, y, w, h: s32)->struct { x, y, width, height: s32 }
{
    let cx = Math.clamp(x, 0, sourceWidth - 1)
    let cy = Math.clamp(y, 0, sourceHeight - 1)
    return {cx, cy, Math.min(w, sourceWidth - cx), Math.min(h, sourceHeight - cy)}
}

impl Image
{
    internal mtd const cropBounds(x, y, w, h: s32)->struct { x, y, width, height: s32 }
    {
        return clampedImageCrop(.width, .height, x, y, w, h)
    }

    private mtd const doCrop(destination: *Image, x, y: s32)
    {
        if not .isValid() or not destination.isValid()
        {
            Swag.panic("cannot crop an invalid image", #curlocation)
        }

        let sourceStride = cast(u64, .rowStride)
        let rowBytes     = cast(u64, destination.rowStride)
        let target       = destination.storedRows()

        // The crop coordinates start at the top, while stored rows start at the bottom.
        let bottom = cast(u64, .height - y - destination.height)
        let left   = cast(u64, x) * .bytesPerPixel
        let source = .pixels.toSlice()[bottom * sourceStride + left to]
        parallel for |source, target, sourceStride, rowBytes| row in target.count()
        {
            Slice.copy(target[row], source[row * sourceStride to][until rowBytes])
        }
    }

    // Crops the image in place to a rectangle given in top-left pixel coordinates.
    //
    // Coordinates are clamped to the image, and the clamped rectangle must keep at least one
    // pixel.
    public mtd crop(x, y, w, h: s32)
        where ends .pixels
        where ends .workingBuffer
    {
        let bounds = .cropBounds(x, y, w, h)
        Swag.assert(bounds.width > 0 and bounds.height > 0)

        var result = .takeWorkingImage(bounds.width, bounds.height, .pixelFormat)
        .doCrop(ref result, bounds.x, bounds.y)
        .applyWorkingImage(ref result)
    }

    // Crops the image in place to `cropRect`, clamped as by the pixel-coordinate overload.
    public mtd crop(cropRect: Math.Rectangle)
        where ends .pixels
        where ends .workingBuffer
    {
        .crop(cast(s32, cropRect.x), cast(s32, cropRect.y), cast(s32, cropRect.width), cast(s32, cropRect.height))
    }

    // Returns a copy cropped to a rectangle given in top-left pixel coordinates.
    //
    // Coordinates are clamped as by [[Pixel.Image.crop]].
    public mtd const cropped(x, y, w, h: s32)->Image
    {
        let bounds = .cropBounds(x, y, w, h)
        Swag.assert(bounds.width > 0 and bounds.height > 0)

        var result: #returntype = .createSimilar(bounds.width, bounds.height)
        .doCrop(ref result, bounds.x, bounds.y)
        result.metadata = .metadata
        return result
    }

    public mtd const cropped(cropRect: Math.Rectangle)->Image => .cropped(cast(s32, cropRect.x), cast(s32, cropRect.y), cast(s32, cropRect.width), cast(s32, cropRect.height))
}
