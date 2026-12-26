#global #[Swag.StrictSafety]

using Core

private func allPackedAlphaOpaque(pixels: [..] const u8)->bool
{
    using Math.Simd
    let count = pixels.count
    if pixels[3] != 255 or pixels[count - 1] != 255
    {
        return false
    }

    const Alpha = splatWide(0xFF000000_u32)
    var index: u64
    while count - index >= 32
    {
        if not allTrue((Slice.loadAt!{U32x8}(pixels, index) & Alpha) == Alpha)
        {
            return false
        }

        index += 32
    }

    // The caller supplies at least eight pixels, so this rereads only valid lanes.
    if index != count and not allTrue((Slice.loadAt!{U32x8}(pixels, count - 32) & Alpha) == Alpha)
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
        where lends me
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
            if count >= 1024 and allPackedAlphaOpaque(.pixels.toSlice()[until count * 4])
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
                let batches = Swag.partsOf(.pixels.toSlice()[until count * 4], length * 4)
                parallel for |batches| batch in batches.count()
                {
                    let target = batches[batch]
                    PackedPixel.writeStraightAlpha8(target.buffer, target.buffer, target.count / 4, false)
                }
            }
            else
            {
                PackedPixel.writeStraightAlpha8(pixels, pixels, count, false)
            }

            .alphaMode = newMode
            return
        }

        let image   = .geometry()
        let oldMode = .alphaMode
        let rows    = .storedRows()
        parallel for |const image, rows, oldMode, newMode| row in rows.count()
        {
            let pixels = rows[row].buffer
            for x in image.width
            {
                let pixel = pixels + cast(u64, x) * image.bytesPerPixel
                writeLogicalPixelValue(pixel, image.pixelFormat, newMode, readLogicalPixelValue(pixel, image.pixelFormat, oldMode))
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
