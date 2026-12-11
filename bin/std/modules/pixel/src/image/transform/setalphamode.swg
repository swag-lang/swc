using Core

private func allPackedAlphaOpaque(pixels: [*] const u32, count: u64)->bool
{
    using Math.Simd
    if pixels[0] >> 24 != 255 or pixels[count - 1] >> 24 != 255
    {
        return false
    }

    const Alpha = splatWide(0xFF000000_u32)
    var index: u64
    while count - index >= 8
    {
        if not allTrue((loadWide(pixels + index) & Alpha) == Alpha)
        {
            return false
        }

        index += 8
    }

    // The caller supplies at least eight pixels, so this rereads only valid lanes.
    if index != count and not allTrue((loadWide(pixels + count - 8) & Alpha) == Alpha)
    {
        return false
    }

    return true
}

impl Image
{
    // Converts alpha association in place without changing the pixel format.
    //
    // Straight-to-premultiplied conversion multiplies RGB by alpha. The reverse divides RGB by
    // non-zero alpha and defines fully transparent pixels as black. Floating-point formats retain
    // values outside zero through one; normalized integer formats round to their stored precision.
    public mtd convertAlphaTo(newMode: AlphaMode)
    {
        Swag.assert(.isValid(), "image is invalid")
        Swag.assert(.pixelFormat.hasAlpha(), "alpha association requires an alpha channel")
        if newMode == .alphaMode
        {
            return
        }

        if .alphaMode == .Premultiplied and
           newMode == .Straight and
           (.pixelFormat == .RGBA8 or .pixelFormat == .BGRA8)
        {
            let pixels = .pixels.storage()
            let count  = .byteCount / 4
            if count >= 1024 and allPackedAlphaOpaque(cast([*] const u32, pixels), count)
            {
                .alphaMode = newMode
                return
            }

            const ParallelBytes = 64_u64 * 1024 * 1024
            let workers = .byteCount >= ParallelBytes ? cast(u64, Swag.workerCount()) : 0
            if workers > 1
            {
                // Every batch owns a separate range of pixels in the packed buffer.
                let length  = (count + workers - 1) / workers
                let batches = (count + length - 1) / length
                parallel for |pixels, length, count| batch in batches
                {
                    let start  = batch * length
                    let range  = Math.min(count - start, length)
                    let target = pixels + start * 4
                    PackedPixel.writeStraightAlpha8(target, target, range, false)
                }
            }
            else
            {
                PackedPixel.writeStraightAlpha8(pixels, pixels, count, false)
            }

            .alphaMode = newMode
            return
        }

        var context = {image: me, oldMode: .alphaMode, newMode: newMode}
        parallel for |ref context| parIndex in cast(u64, .height)
        {
            let row    = cast(u32, parIndex)
            let image  = cast(*Image, context.image)
            let pixels = image.pixels.storage() + cast(u64, row) * cast(u64, image.rowStride)
            for x in image.width
            {
                let pixel = pixels + cast(u64, x) * image.bytesPerPixel
                writeLogicalPixelValue(pixel, image.pixelFormat, context.newMode, readLogicalPixelValue(pixel, image.pixelFormat, context.oldMode))
            }
        }

        .alphaMode = newMode
    }

    // Returns a copy with the requested alpha association.
    public mtd const convertedAlphaTo(newMode: AlphaMode)->Image
    {
        var result: #returntype = me
        result.convertAlphaTo(newMode)
        return result
    }
}
