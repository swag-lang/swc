#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Resizes the image to fit inside the requested dimensions while preserving its aspect ratio.
    //
    // The result is the largest integer-sized image that fits inside the box; it is not padded to
    // the requested dimensions.
    mtd fitInside(width, height: s32, mode = ResizeMode.Bicubic)
        where ends .pixels
        where ends .workingBuffer
    {
        Swag.assert(width > 0 and height > 0)
        let extent = fitImageExtent(.aspectRatio(), width, height, false)
        let scaled = cast(s32, extent.scaled)
        .resize(extent.scaleWidth ? scaled : width, extent.scaleWidth ? height : scaled, mode)
    }

    // Returns a copy resized to fit inside the requested dimensions, as by [[Pixel.Image.fitInside]].
    mtd const fittedInside(width, height: s32, mode = ResizeMode.Bicubic)->Image
    {
        var result: #returntype = me
        result.fitInside(width, height, mode)
        return result
    }

    // Resizes and center-crops the image to cover the requested dimensions.
    //
    // The aspect ratio is preserved during scaling. The result has exactly
    // `width` by `height` pixels.
    mtd cover(width, height: s32, mode = ResizeMode.Bicubic)
        where ends .pixels
        where lends me
        where ends .workingBuffer
    {
        Swag.assert(width > 0 and height > 0)
        let extent = fitImageExtent(.aspectRatio(), width, height, true)
        let scaled = cast(s32, extent.scaled)
        .resize(extent.scaleWidth ? scaled : width, extent.scaleWidth ? height : scaled, mode)

        let cropX = (.width - width) / 2
        let cropY = (.height - height) / 2
        .crop(cropX, cropY, width, height)
    }

    // Returns a resized and center-cropped copy that covers the requested dimensions.
    mtd const covered(width, height: s32, mode = ResizeMode.Bicubic)->Image
    {
        var result: #returntype = me
        result.cover(width, height, mode)
        return result
    }
}

internal func fitImageExtent(imageAspect: f32, width, height: s32, cover: bool)->struct { scaled: f32, scaleWidth: bool }
{
    let targetAspect = width / cast(f32, height)
    let scaleWidth = (imageAspect > targetAspect) == cover
    let extent = scaleWidth ? height * imageAspect : width / imageAspect
    return {cover ? Math.ceil(extent) : Math.max(1.0, Math.floor(extent)), scaleWidth}
}
