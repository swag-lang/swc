// Applies the coverage of a mask's content to the element that names it.

#global namespace Svg

using Core, Core.Math

// Multiplies the alpha of `target` by the alpha or the luminance that `mask` painted.
private func applyMask(target: *Image, mask: *const Image, alphaOnly: bool)
{
    for y in cast(u64, target.height)
    {
        let output = target.pixels.storage() + y * cast(u64, target.rowStride)
        let source = mask.pixels.storage() + y * cast(u64, mask.rowStride)
        for x in cast(u64, target.width)
        {
            let pixel    = cast(*Color, output + x * 4)
            let color    = deref cast(*const Color, source + x * 4)
            var coverage = cast(f32, color.a)
            if not alphaOnly
            {
                coverage *= (0.2126 * color.r + 0.7152 * color.g + 0.0722 * color.b) / 255
            }

            pixel.a = cast(u8, pixel.a * coverage / 255 + 0.5)
        }
    }
}

impl Drawing
{
    // Paints a masked range. Reports false when this painter cannot mask it.
    //
    // Both pictures are sampled on the device grid, one bounded tile at a time, so adjacent
    // tiles and viewports agree at their common edge.
    internal mtd paintSvgMaskScope(painter: *Painter, index: u64, drawingToSurface: Transform2, visible: Rectangle, cancellable: bool)->bool
    {
        const TileSide     = 1024.0_f32
        const SampleBudget = 256.0 * 1024 * 1024
        if drawingToSurface.m12 != 0 or
           drawingToSurface.m21 != 0 or
           drawingToSurface.m11 <= 0 or
           drawingToSurface.m22 <= 0
        {
            return false
        }

        let effectRange = ref .filterScopes[index - 1]
        var output      = drawingToSurface.transformBounds(effectRange.maskBounds)
        if painter.hasClippingRect()
        {
            output.intersect(visible)
        }

        if output.isEmpty()
        {
            return true
        }

        let device = painter.contentScale()
        let left   = Math.floor(output.x * device)
        let top    = Math.floor(output.y * device)
        let right  = Math.ceil(output.right() * device)
        let bottom = Math.ceil(output.bottom() * device)
        if not Math.isFinite(left) or
           not Math.isFinite(top) or
           not Math.isFinite(right) or
           not Math.isFinite(bottom) or
           cast(f64, right - left) * cast(f64, bottom - top) > SampleBudget
        {
            return false
        }

        let content       = ref .filterScopes[effectRange.mask - 1]
        let original      = painter.transform()
        let interpolation = painter.interpolationMode()
        painter.setTransform(Transform2.Identity)
        painter.setInterpolationMode(.Pixel)
        defer
        {
            painter.setInterpolationMode(interpolation)
            painter.setTransform(original)
        }

        // An empty mask hides its element.
        var tileY = content.first == content.end ? bottom : top
        while tileY < bottom
        {
            let height = Math.min(TileSide, bottom - tileY)
            var tileX  = left
            while tileX < right
            {
                if cancellable and Swag.isCancelled()
                {
                    return true
                }

                let width    = Math.min(TileSide, right - tileX)
                var toRaster = drawingToSurface
                toRaster.multiply(Transform2.createScale(device, device, 0, 0))
                toRaster.tx -= tileX
                toRaster.ty -= tileY
                var picture = .rasterizeSvgFilterSource(cast(s32, width), cast(s32, height), toRaster, index)
                let mask    = .rasterizeSvgFilterSource(cast(s32, width), cast(s32, height), toRaster, effectRange.mask)
                if picture.isValid() and mask.isValid()
                {
                    applyMask(ref picture, ref mask, effectRange.isAlphaMask)
                    let texture = painter.renderer().addImage(picture)
                    painter.drawTexture(Rectangle{tileX / device, tileY / device, width / device, height / device}, texture)
                    painter.releaseTexture(texture)
                }

                tileX += TileSide
            }

            tileY += TileSide
        }

        return true
    }
}
