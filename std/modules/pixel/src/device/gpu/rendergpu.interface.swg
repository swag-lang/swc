using Core, Core.Math

private impl RenderGpu
{
    mtd const drawableFor(context: RenderContext)->maybe *GpuDrawable
    {
        for drawable in .contexts
        {
            if cast(*void, drawable) == context.data
            {
                return drawable
            }
        }

        return null
    }

    mtd clearDirect() fail
    {
        let surface = try .resolveTexture(.targetTexture())
        var record  = GpuPaintRecording{surface: surface, scale: 1, mask: .All}
        if .scissorOn
        {
            record.setClip(.scissor)
        }

        try record.clear(me, Color.fromArgb(Argb.Zero))
        record.finishPass()
        if not record.list.isEmpty()
        {
            let device = unwrap .device
            discard try device.submit({lists: [ref record.list]})
        }
    }
}

public impl IRenderer for RenderGpu
{
    mtd const impl needsNativeWindow()->bool => false

    mtd impl createContext(renderHandle: maybe *const void, width, height: s32, shared: maybe *RenderContext = null)->RenderContext fail
    {
        if renderHandle or (shared and not .drawableFor(deref shared))
        {
            fail RenderResourceError{"offscreen renderer needs an offscreen drawable from this device"}
        }

        let target   = try .createTarget(width, height)
        let drawable = Memory.new!{GpuDrawable}()
        drawable.target = target
        .contexts.add(drawable)
        return RenderContext{null, drawable, width, height}
    }

    mtd impl deleteContext(context: *RenderContext)
    {
        if let drawable = .drawableFor(deref context)
        {
            if .active == drawable
            {
                .active = null
            }

            .destroyTexture(drawable.target.colorBuffer, true)
            for registered, index in .contexts where registered == drawable
            {
                .contexts.removeAt(index)
                break
            }

            Memory.delete(drawable)
        }

        deref context = {}
    }

    mtd impl fontCache()->*FontCache => ref .fonts

    mtd impl init() {}

    mtd impl setCurrentContext(context: RenderContext)
    {
        let drawable = .drawableFor(context)
        Swag.assert(drawable != null, "drawable does not belong to this renderer")
        Swag.assert(.targetStack.count == 0, "unbind render targets before changing drawables")
        .active = drawable
    }

    mtd impl begin(context: RenderContext)
    {
        .setCurrentContext(context)
        .world.setIdentity()
        .scissorOn = false
    }

    mtd impl end()
    {
        for index in reversed(.pooled.count)
        {
            let entry = ref .pooled[index]
            if entry.returned
            {
                if entry.recent
                {
                    entry.recent = false
                }
                else
                {
                    .destroyTexture(entry.target.colorBuffer, true)
                    Memory.delete(entry.target)
                    .pooled.removeAt(index)
                }
            }
        }
    }

    mtd impl clear() => expect .clearDirect()

    mtd impl targetSize()->{width, height: s32}
    {
        let target = .targetTexture()
        return {target.width, target.height}
    }

    mtd impl setScissorRect(rect: Math.Rectangle)
    {
        .scissor   = rect
        .scissorOn = true
    }

    mtd impl resetScissorRect() { .scissorOn = false }

    mtd impl draw(painter: *Painter) fail => try .drawPainter(painter)

    mtd impl bindRenderTarget(target: *RenderTarget, _: maybe *Math.Rectangle = null)
    {
        .targetStack.add(deref target)
    }

    mtd impl unbindRenderTarget()
    {
        Swag.assert(.targetStack.count > 0, "render target stack is empty")
        discard .targetStack.popBack()
    }

    mtd impl readRenderTarget(target: *const RenderTarget, x, y, width, height: s32)->Image
    {
        if width <= 0 or height <= 0
        {
            return {}
        }

        let image = catch .readPackedTexture(target.colorBuffer) orelse {}
        if not image.isValid()
        {
            return {}
        }

        if x == 0 and y == 0 and width == image.width and height == image.height
        {
            return image.convertedTo(.BGRA8)
        }

        return image.cropped(x, y, width, height).convertedTo(.BGRA8)
    }

    mtd impl unbindRenderTargetToImage(x, y, width, height: s32)->Image
    {
        Swag.assert(.targetStack.count > 0, "render target stack is empty")
        let target = .targetStack.popBack()
        return .readRenderTarget(ref target, x, y, width, height)
    }

    mtd impl createRenderTarget(width, height: s32)->RenderTarget => catch .createTarget(width, height) orelse {}

    mtd impl deleteRenderTarget(target: *RenderTarget)
    {
        .destroyTexture(target.colorBuffer, true)
        target.clear()
    }

    mtd impl addImage(image: Image)->Texture => catch .addPackedTexture(image) orelse {}

    mtd impl importExternalImage(image: ExternalImage)->Texture fail
    {
        var owned = image
        owned.close()
        fail RenderResourceError{"textures on this device are imported by their GPU handle"}
    }

    mtd impl acquireExternalImage(_: Texture, _: bool = false) fail
    {
        fail RenderResourceError{"external image synchronization is unavailable"}
    }

    mtd impl releaseExternalImage(_: Texture) fail
    {
        fail RenderResourceError{"external image synchronization is unavailable"}
    }

    mtd impl addImage(view: *const YuvPlanarView)->Texture => catch .addYuvTexture(view) orelse {}
    mtd impl addImage(view: *const HdrPlanarView)->Texture => catch .addHdrTexture(view) orelse {}

    mtd impl updateTexture(texture: Texture, pixels: *const u8)->bool
    {
        var error: Swag.Error
        if texture.pixelFormat.isPacked()
        {
            catch .updatePackedTexture(texture, pixels) into error
        }
        else
        {
            catch .updateYuvBytes(texture, pixels) into error
        }

        return error.isEmpty()
    }

    mtd impl updateTexture(texture: Texture, view: *const YuvPlanarView)->bool
    {
        var error: Swag.Error
        catch .updateYuvTexture(texture, view) into error
        return error.isEmpty()
    }

    mtd impl updateTexture(texture: Texture, view: *const HdrPlanarView)->bool
    {
        var error: Swag.Error
        catch .updateHdrTexture(texture, view) into error
        return error.isEmpty()
    }

    mtd impl readTexturePixels(texture: Texture, pixelFormat: PixelFormat)->Array!{u8}
    {
        let image = catch .readPackedTexture(texture) orelse {}
        if not image.isValid() or not pixelFormat.isPacked()
        {
            return {}
        }

        let converted = image.convertedTo(pixelFormat)
        return converted.pixels
    }

    mtd impl removeTexture(texture: *Texture)
    {
        .destroyTexture(deref texture, false)
        texture.clear()
    }

    mtd impl translateTransform(x, y: f32)      => .world.multiply(Transform2.createTranslation(x, y))
    mtd impl rotateTransform(angle: Math.Angle) => .world.multiply(Transform2.createRotation(angle.radians, 0, 0))
    mtd impl rotateTransform(angle: Math.Angle, centerX, centerY: f32) => .world.multiply(Transform2.createRotation(angle.radians, centerX, centerY))
    mtd impl scaleTransform(x, y: f32)          => .world.multiply(Transform2.createScale(x, y, 0, 0))
    mtd impl scaleTransform(scale: f32)         => .world.multiply(Transform2.createScale(scale, scale, 0, 0))
    mtd impl resetTransform() => .world.setIdentity()

    mtd impl acquireRenderTarget(width, height: s32)->*RenderTarget
    {
        Swag.assert(width > 0 and height > 0)
        let bucketWidth  = cast(s32, RenderTarget.pooledExtent(width))
        let bucketHeight = cast(s32, RenderTarget.pooledExtent(height))
        for ref entry in .pooled where entry.returned
        {
            let target = entry.target
            if target.colorBuffer.width == bucketWidth and target.colorBuffer.height == bucketHeight
            {
                entry.returned = false
                return target
            }
        }

        let target = Memory.new!{RenderTarget}()
        deref target = catch .createTarget(bucketWidth, bucketHeight) orelse {}
        .pooled.add({target: target})
        return target
    }

    mtd impl releaseRenderTarget(target: maybe *RenderTarget) => .returnPooledTarget(target)
}

internal impl RenderGpu
{
    mtd returnPooledTarget(target: maybe *RenderTarget)
    {
        for ref entry in .pooled where entry.target == target
        {
            .forgetTargetClip(cast(u64, entry.target.colorBuffer.handle))
            entry.returned = true
            entry.recent   = true
            return
        }
    }
}
