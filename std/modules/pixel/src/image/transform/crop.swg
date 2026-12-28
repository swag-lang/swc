#global #[Swag.StrictSafety]

using Core

impl Image
{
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
        let cx = Math.clamp(x, 0, .width - 1)
        let cy = Math.clamp(y, 0, .height - 1)
        let cw = Math.min(w, .width - cx)
        let ch = Math.min(h, .height - cy)
        Swag.assert(cw > 0 and ch > 0)

        var result = .takeWorkingImage(cw, ch, .pixelFormat)
        .doCrop(ref result, cx, cy)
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
        let cx = Math.clamp(x, 0, .width - 1)
        let cy = Math.clamp(y, 0, .height - 1)
        let cw = Math.min(w, .width - cx)
        let ch = Math.min(h, .height - cy)
        Swag.assert(cw > 0 and ch > 0)

        var result: #returntype = .createSimilar(cw, ch)
        .doCrop(ref result, cx, cy)
        result.metadata = .metadata
        return result
    }

    public mtd const cropped(cropRect: Math.Rectangle)->Image => .cropped(cast(s32, cropRect.x), cast(s32, cropRect.y), cast(s32, cropRect.width), cast(s32, cropRect.height))
}
