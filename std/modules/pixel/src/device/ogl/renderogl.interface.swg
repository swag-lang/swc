#global public

using Core, Core.Math

// Platform context operations. Each backend supplies the implementation used by RenderOgl.
#[Swag.Opaque]
internal struct NativeRenderOgl
{
    notifiesReset: bool     // Whether the shared context reports that the driver reset the device.
}

// Describes a platform rendering context and drawable.
#[Swag.Opaque]
internal struct OglContext
{
    public
    {
        hDC:        maybe *const void     // Platform device context.
        hRC:        maybe *const void     // OpenGL rendering context.
        hWnd:       maybe *const void     // Associated drawable, or `null` for an externally supplied context.
        width:      s32                   // Drawable width, in pixels.
        height:     s32                   // Drawable height, in pixels.
        ownsDC:     bool                  // Whether dropping the context must release `hDC`.
        ownsRC:     bool                  // Whether dropping the context must delete `hRC`.
        ownsWindow: bool                  // Whether an off-screen context host belongs to this context.
    }
}

internal impl NativeRenderOgl
{
    mtd setCurrentContext(rc: OglContext) => expect .makeCurrent(rc)
}

internal impl RenderOgl
{
    mtd registerContext(ogl: OglContext, renderHandle: maybe *const void)->RenderContext
        where result from renderHandle
        where ends .contexts
    {
        let storage = Memory.new!{OglContext}()
        deref storage = ogl
        .contextCount += 1
        .contexts.add(storage)
        return RenderContext{renderHandle, storage, ogl.width, ogl.height}
    }
}

impl IRenderer for RenderOgl
{
    mtd const impl needsNativeWindow()->bool => not .offscreen

    mtd impl createContext(renderHandle: maybe *const void, width, height: s32, shared: maybe *RenderContext = null)->RenderContext fail
        where me keeps renderHandle
    {
        Swag.assert(.offscreen or renderHandle != null, "window-backed OpenGL contexts need a platform drawable")
        Swag.assert(width > 0 and height > 0, "renderer context dimensions must be positive")

        if shared
        {
            let sharedOgl = oglContext(deref shared)
            Swag.assert(.nativeContext == sharedOgl.hRC, "shared context belongs to another renderer")
        }

        var generation: TextureGeneration
        if not .nativeContext
        {
            generation = try TextureGeneration.claim()
            defer #fail generation.release()
        }

        let sharedRC = .nativeContext
        var ogl      = try .native.createWindowContext(.offscreen ? null : renderHandle, width, height, sharedRC)
        if not .nativeContext
        {
            .nativeContext = ogl.hRC
            .generation    = generation
            ogl.ownsRC     = false
        }

        return .registerContext(ogl, renderHandle)
    }

    mtd impl deleteContext(context: *RenderContext)
        where ends context.data
    {
        if not context.data
        {
            deref context = {}
            return
        }

        let ogl = oglContext(deref context)
        Swag.assert(.contextCount > 0)
        .contextCount -= 1
        for registered, index in .contexts where registered == ogl
        {
            .contexts.removeAt(index)
            break
        }

        if not .contextCount and .exportGeneration.tag and not .exportGeneration.isCurrent()
        {
            .forgetDeviceResources()
        }
        else if not .contextCount and not .deviceLost
        {
            .native.setCurrentContext(deref ogl)
            .releaseTextureSamplers()
            .releaseFontTextures()
            .releaseClipMasks()
            if .exportGeneration.tag
            {
                .releasePeerResources()
            }

            // The last native context is about to go away. Planar chroma names belong to it,
            // and a later context may reuse those names for unrelated textures.
            .chromaPlanes.clear()
            .topDownTextures.clear()
            .gradientTextureCapacity = 0
            .gradientUploadValid     = false
        }

        .native.dropContext(deref ogl)
        Memory.delete(ogl)

        if not .contextCount
        {
            .native.deleteContextHandle(.nativeContext)
            .nativeContext = null
            .deviceLost    = false
            .generation.release()
            .exportGeneration = {}
        }

        deref context = {}
    }

    mtd impl fontCache()->*FontCache => ref .fonts

    mtd impl init()
    {
        .initImpl()
    }

    mtd impl setCurrentContext(rc: RenderContext)
        where me keeps rc
    {
        .setCurrentContextImpl(rc)
    }

    mtd impl begin(rc: RenderContext)
        where me keeps rc
    {
        .beginImpl(rc)
    }

    mtd impl end()
    {
        .endImpl()
    }

    mtd impl clear()
    {
        .clearImpl()
    }

    mtd impl targetSize()->{ width, height: s32 } => .targetSizeImpl()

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

    mtd impl bindRenderTarget(target: *RenderTarget, vp: maybe *Math.Rectangle = null)
        where me keeps target
    {
        .bindRenderTargetImpl(target, vp)
    }

    mtd impl readRenderTarget(target: *const RenderTarget, x, y, width, height: s32)->Image => .readRenderTargetImpl(target, x, y, width, height)

    mtd impl unbindRenderTargetToImage(x, y, width, height: s32)->Image => .unbindRenderTargetToImageImpl(x, y, width, height)

    mtd impl unbindRenderTarget()
    {
        .unbindRenderTargetImpl()
    }

    mtd impl createRenderTarget(width, height: s32)->RenderTarget => .createRenderTargetImpl(width, height)

    mtd impl deleteRenderTarget(target: *RenderTarget)
    {
        .deleteRenderTargetImpl(target)
    }

    mtd impl addImage(image: Image)->Texture => .addImageImpl(ref image)

    mtd impl importExternalImage(image: ExternalImage)->Texture fail => try .importExternalImageImpl(image)

    mtd impl acquireExternalImage(texture: Texture, hold: bool = false) fail => try .acquireExternalImageImpl(texture, hold)
    mtd impl releaseExternalImage(texture: Texture) fail => try .releaseExternalImageImpl(texture)

    mtd impl addImage(view: *const YuvPlanarView)->Texture => .addImageImpl(view)
    mtd impl addImage(view: *const HdrPlanarView)->Texture => .addImageImpl(view)

    mtd impl updateTexture(texture: Texture, view: *const YuvPlanarView)->bool => .updatePlanarImpl(texture, view)
    mtd impl updateTexture(texture: Texture, view: *const HdrPlanarView)->bool => .updateHdrImpl(texture, view)

    mtd impl updateTexture(texture: Texture, pixels: *const u8)->bool => .updateTextureImpl(texture, pixels)

    mtd impl readTexturePixels(texture: Texture, pixelFormat: PixelFormat)->Array!{u8} => .readTexturePixelsImpl(texture, pixelFormat)

    mtd impl removeTexture(texture: *Texture)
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

    mtd impl acquireRenderTarget(width, height: s32)->*RenderTarget => .acquireRenderTargetImpl(width, height)

    mtd impl releaseRenderTarget(target: maybe *RenderTarget)
        where ends target
    {
        .releaseRenderTargetImpl(target)
    }
}

impl ICompressedTextureRenderer for RenderOgl
{
    mtd impl addCompressedImage(source: *const CompressedTextureSource)->Texture => .addCompressedImageImpl(source)
}
