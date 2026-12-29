#global #[Swag.StrictSafety]
#global public

using Core

impl Painter
{
    // Draws a texture stretched over a destination rectangle.
    //
    // `color` tints the texture; the default white leaves it unchanged. The overloads without a
    // size draw at the texture's own size, or at the size of `srcRect`.
    mtd drawTexture(x, y, width, height: f32, texture: Texture, color: Color = Color.fromArgb(Argb.White))
        where ends .commandBuffer
        where ends .gradientStops
        where ends .sharedLinePath
        where ends .vertexBuffer
    {
        if width == 0 or height == 0 or .isInvisible(color)
        {
            return
        }

        let brush = Brush{color: color, type: .Texture, texture: texture, uvMode: .Fill}
        .fillRect(x, y, width, height, brush)
    }

    mtd drawTexture(rect: Math.Rectangle, texture: Texture, color: Color = Color.fromArgb(Argb.White))
        where ends .commandBuffer
        where ends .gradientStops
        where ends .sharedLinePath
        where ends .vertexBuffer
    {
        .drawTexture(rect.x, rect.y, rect.width, rect.height, texture, color)
    }

    mtd drawTexture(x, y: f32, texture: Texture, color: Color = Color.fromArgb(Argb.White))
        where ends .commandBuffer
        where ends .gradientStops
        where ends .sharedLinePath
        where ends .vertexBuffer
    {
        if .isInvisible(color)
        {
            return
        }

        let brush = Brush{color: color, type: .Texture, texture: texture, uvMode: .Fill}
        .fillRect(x, y, cast(f32, texture.width), cast(f32, texture.height), brush)
    }

    // Draws the `srcRect` texel rectangle of a texture stretched over a destination rectangle.
    mtd drawTexture(x, y, width, height: f32, srcRect: Math.Rectangle, texture: Texture, color: Color = Color.fromArgb(Argb.White))
        where ends .commandBuffer
        where ends .gradientStops
        where ends .sharedLinePath
        where ends .vertexBuffer
    {
        if srcRect.isEmpty() or width == 0 or height == 0 or .isInvisible(color)
        {
            return
        }

        let brush = Brush{color: color, type: .Texture, texture: texture, uvMode: .FillSubRect, uvRect: srcRect}
        .fillRect(x, y, width, height, brush)
    }

    mtd drawTexture(dstRect, srcRect: Math.Rectangle, texture: Texture, color: Color = Color.fromArgb(Argb.White))
        where ends .commandBuffer
        where ends .gradientStops
        where ends .sharedLinePath
        where ends .vertexBuffer
    {
        .drawTexture(dstRect.x, dstRect.y, dstRect.width, dstRect.height, srcRect, texture, color)
    }

    mtd drawTexture(x, y: f32, srcRect: Math.Rectangle, texture: Texture, color: Color = Color.fromArgb(Argb.White))
        where ends .commandBuffer
        where ends .gradientStops
        where ends .sharedLinePath
        where ends .vertexBuffer
    {
        if srcRect.isEmpty() or .isInvisible(color)
        {
            return
        }

        let brush = Brush{color: color, type: .Texture, texture: texture, uvMode: .FillSubRect, uvRect: srcRect}
        .fillRect(x, y, srcRect.width, srcRect.height, brush)
    }
}
