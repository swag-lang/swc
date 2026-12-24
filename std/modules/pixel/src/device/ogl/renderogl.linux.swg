#global public
#global if #os == Swag.TargetOs.Linux

using Core, Linux, Ogl

// Closes an exported Vulkan file descriptor that OpenGL did not take ownership of.
internal func closeExternalHandle(kind: ExternalImageHandleType, handle: maybe *void)
{
    if handle and kind == .OpaqueFileDescriptor
    {
        discard Linux.close(cast(s32, cast(u64, handle) - 1))
    }
}

private func xcbSurface(rc: OglContext)->*Ogl.Platform.Xcb.Surface => cast #unconst (*Ogl.Platform.Xcb.Surface, unwrap rc.hDC)

internal impl NativeRenderOgl
{
    mtd createWindowContext(renderHandle: maybe *const void, width, height: s32, mainRC: maybe *const void = null)->OglContext fail
        where result from renderHandle or mainRC
        where ends mainRC
    {
        var context: *Ogl.Platform.Xcb.Context
        if mainRC
        {
            context = cast #unconst (*Ogl.Platform.Xcb.Context, mainRC)
        }
        else
        {
            context = Memory.new!{Ogl.Platform.Xcb.Context}()
        }

        defer #fail if not mainRC
        {
            Memory.delete(context)
        }

        let surface = Memory.new!{Ogl.Platform.Xcb.Surface}()
        defer #fail Memory.delete(surface)
        if renderHandle
        {
            let drawable = deref cast(*const Env.XcbDrawable, renderHandle)
            if mainRC
            {
                deref surface = try context.createSurface(drawable)
            }
            else
            {
                deref context = try Ogl.Platform.Xcb.createContextForDrawable(drawable)
                deref surface = try context.takeSurface()
            }
        }
        else if mainRC
        {
            deref surface = try context.createPbufferSurface(width, height)
        }
        else
        {
            deref context = try Ogl.Platform.Egl.createOffscreenContext(width, height)
            deref surface = try context.takeSurface()
        }

        return {hDC: surface, hRC: context, hWnd: renderHandle, width: width, height: height, ownsDC: true, ownsRC: mainRC == null}
    }

    mtd dropContext(rc: OglContext)
    {
        if rc.ownsDC
        {
            Memory.delete(xcbSurface(rc))
        }

        if rc.ownsRC
        {
            .deleteContextHandle(rc.hRC)
        }
    }

    mtd deleteContextHandle(handle: maybe *const void)
        where ends handle
    {
        if handle
        {
            Memory.delete(cast #unconst (*Ogl.Platform.Xcb.Context, handle))
        }
    }

    // EGL contexts here are not created to report device resets, so the renderer never asks for
    // a replacement; see [[Pixel.RenderOgl.recoverLostDevice]].
    mtd replaceLostContext(_: [..] const (*OglContext), _: maybe *const void)->maybe *const void fail
    {
        fail RenderResourceError{"OpenGL device reset recovery is not available with EGL"}
    }

    mtd makeCurrent(rc: OglContext) fail => try xcbSurface(rc).makeCurrent()
    mtd swapBuffers(rc: OglContext) { expect xcbSurface(rc).swapBuffers() }
    mtd applyPresentPolicy() { expect Ogl.Platform.Xcb.setSwapInterval(1) }

    mtd resizeWindowBackBuffer(context: *OglContext, width, height: s32) fail
    {
        if context.width == width and context.height == height
        {
            return
        }

        // Mesa's XCB EGL window surface retains its original back-buffer size. Replace
        // the drawable after xcb_configure_window and keep the shared GL context.
        let nativeContext = cast #unconst (*Ogl.Platform.Xcb.Context, unwrap context.hRC)
        let drawable      = deref cast(*const Env.XcbDrawable, unwrap context.hWnd)
        let surface       = xcbSurface(deref context)
        surface.destroy()
        deref surface = try nativeContext.createSurface(drawable)
        try surface.makeCurrent()
        context.width  = width
        context.height = height
    }
}
