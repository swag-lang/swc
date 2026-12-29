#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

impl IRenderer for RenderCpu
{
    mtd impl createContext(width, height: s32, _: maybe *RenderContext = null)->RenderContext fail
    {
        Swag.assert(width > 0 and height > 0, "renderer context dimensions must be positive")
        return RenderContext{null, width, height}
    }

    mtd impl deleteContext(context: *RenderContext)
    {
        deref context = {}
    }

    mtd impl fontCache()->*FontCache => ref .fonts

    mtd impl init() {}

    mtd impl setCurrentContext(rc: RenderContext)
    {
        RenderCpu.begin(me, rc.width, rc.height)
    }

    mtd impl begin(rc: RenderContext)
    {
        RenderCpu.begin(me, rc.width, rc.height)
    }

    mtd impl end()
        where ends .textures
    {
        .endImpl()
    }

    mtd impl clear()
    {
        .clearImpl()
    }

    mtd impl targetSize()->struct { width, height: s32 } => .targetSizeImpl()

    mtd impl setScissorRect(rect: Math.Rectangle)
    {
        .setScissorRectImpl(rect)
    }

    mtd impl resetScissorRect()
    {
        .resetScissorRectImpl()
    }

    mtd impl draw(painter: *Painter) fail
        where ends me
    {
        try .drawImpl(painter)
        painter.markSubmitted()
    }

    mtd impl bindRenderTarget(target: *RenderTarget, _: maybe *Math.Rectangle = null)
        where me keeps target
        where ends .stackRT
    {
        .bindRenderTargetImpl(target)
    }

    mtd impl readRenderTarget(target: *const RenderTarget, x, y, width, height: s32)->Image => .readRenderTargetImpl(target, x, y, width, height)

    mtd impl unbindRenderTargetToImage(x, y, width, height: s32)->Image => .unbindRenderTargetToImageImpl(x, y, width, height)

    mtd impl unbindRenderTarget()
    {
        .unbindRenderTargetImpl()
    }

    mtd impl createRenderTarget(width, height: s32)->RenderTarget
        where ends .textures
    {
        return .createRenderTargetImpl(width, height)
    }

    mtd impl deleteRenderTarget(target: *RenderTarget)
        where ends .textures
    {
        .deleteRenderTargetImpl(target)
    }

    mtd impl addImage(view: *const YuvPlanarView)->Texture
        where ends .textures
    {
        return .addImageImpl(view)
    }
    mtd impl addImage(view: *const HdrPlanarView)->Texture
        where ends .hdrDisplay.tables.bytes
        where ends .hdrDisplay.tables.curve
        where ends .hdrDisplay.tables.gain
        where ends .hdrDisplay.tables.slope
        where ends .textures
    {
        return .addImageImpl(view)
    }

    mtd impl updateTexture(texture: Texture, view: *const YuvPlanarView)->bool => .updatePlanarImpl(texture, view)
    mtd impl updateTexture(texture: Texture, view: *const HdrPlanarView)->bool
        where ends .hdrDisplay.tables.bytes
        where ends .hdrDisplay.tables.curve
        where ends .hdrDisplay.tables.gain
        where ends .hdrDisplay.tables.slope
    {
        return .updateHdrImpl(texture, view)
    }

    mtd impl addImage(image: Image)->Texture
        where ends .textures
    {
        return .addImageImpl(ref image)
    }

    mtd impl updateTexture(texture: Texture, pixels: [..] const u8)->bool => .updateTextureImpl(texture, pixels)

    mtd impl readTexturePixels(texture: Texture, pixelFormat: PixelFormat)->Array!{u8} => .readTexturePixelsImpl(texture, pixelFormat)

    mtd impl removeTexture(texture: *Texture)
        where ends .textures
    {
        .removeTextureImpl(texture)
    }

    mtd impl translateTransform(x, y: f32)
    {
        .translateTransformImpl(x, y)
    }

    mtd impl rotateTransform(angle: Math.Angle)
    {
        .rotateTransformImpl(angle)
    }

    mtd impl rotateTransform(angle: Math.Angle, centerX, centerY: f32)
    {
        .rotateTransformImpl(angle, centerX, centerY)
    }

    mtd impl scaleTransform(x, y: f32)
    {
        .scaleTransformImpl(x, y)
    }

    mtd impl scaleTransform(scale: f32)
    {
        .scaleTransformImpl(scale)
    }

    mtd impl resetTransform()
    {
        .resetTransformImpl()
    }

    mtd impl acquireRenderTarget(width, height: s32)->*RenderTarget
        where ends .textures
    {
        return .acquireRenderTargetImpl(width, height)
    }

    mtd impl releaseRenderTarget(target: maybe *RenderTarget)
        where ends target
        where ends .stackReleasedRT
        where .stackReleasedRT keeps target
    {
        #[Swag.Trusted("A pooled target is an allocation of its own, never inside the array that keeps the released ones")]
        {
            .releaseRenderTargetImpl(target)
        }
    }
}

impl RenderCpu
{
    // Registers a read-only image for CPU sampling without a pixel copy.
    //
    // Keep the image and its pixels stable until the texture is removed. The
    // renderer never edits or frees a borrowed image and refuses texture
    // updates to it. Premultiplied and linear inputs use an owned conversion, as with
    // [[Pixel.IRenderer.addImage]].
    mtd addBorrowedImage(image: *const Image)->Texture
        where me keeps image
        where ends .textures
    {
        if image.alphaMode == .Premultiplied or image.colorEncoding == .Linear
        {
            return .addImageImpl(image)
        }

        if not image.isValid() or not .ensureGeneration()
        {
            return {}
        }

        var result: #returntype
        result.attach(cast(TextureHandle, .nextHandle), image.pixelFormat, image.width, image.height, .generation)
        .nextHandle += 1
        var storage = CpuTexture{handle: result.handle, borrowed: image, uniformRgb: CpuTexture.borrowedUniformRgb(image)}
        .textures.add(#move storage)
        return result
    }
}
