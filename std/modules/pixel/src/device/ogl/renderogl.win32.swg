#global if #os == Swag.TargetOs.Windows

using Swag, Core, Win32, Win32.Gdi32, Ogl

private const ResetNotificationAttributes: [5] s32 = [WGL_CONTEXT_FLAGS_ARB, WGL_CONTEXT_ROBUST_ACCESS_BIT_ARB,
                                                      WGL_CONTEXT_RESET_NOTIFICATION_STRATEGY_ARB, WGL_LOSE_CONTEXT_ON_RESET_ARB, 0]

internal impl NativeRenderOgl
{
    // Creates a rendering context for a window handle.
    //
    // When `mainRC` is provided, it is borrowed instead of creating a new context.
    mtd createWindowContext(hWnd: maybe *const void, width, height: s32, mainRC: maybe *const void = null)->OglContext fail
        where result from hWnd or mainRC
    {
        var nativeWindow = cast(HWND, hWnd)
        let ownsWindow   = not nativeWindow or
                           (GetWindowLongPtrW(nativeWindow, GWL_EXSTYLE) &
                            (WS_EX_LAYERED | WS_EX_NOREDIRECTIONBITMAP)) != 0
        if ownsWindow
        {
            // Composited windows and offscreen rendering use a fixed, private drawable.
            // Its fixed size keeps capture dimensions independent of desktop geometry.
            let className = Utf16.toZeroTerminated("STATIC")
            let hostName  = Utf16.toZeroTerminated("Swag OpenGL context")
            nativeWindow = CreateWindowExW(0, className.buffer, hostName.buffer, WS_POPUP, 0, 0, 1, 1, null, null, GetModuleHandleW(null), null)
            if not nativeWindow
            {
                try failWinError(GetLastError())
            }
        }

        defer #fail if ownsWindow
        {
            catch DestroyWindow(nativeWindow)
        }

        let dc = GetDC(nativeWindow)
        defer #fail ReleaseDC(nativeWindow, dc)
        var result = try .createContextForDeviceContext(cast(maybe *const void, dc), width, height, mainRC)
        result.hWnd       = cast(maybe *const void, nativeWindow)
        result.ownsDC     = true
        result.ownsWindow = ownsWindow
        return result
    }

    // Creates a rendering context for an environment window.
    mtd createContext(window: *Env.Window, width, height: s32, mainRC: HGLRC = null)->OglContext fail
        where result from window or mainRC => try .createWindowContext(window.nativeRenderHandle(), width, height, cast(maybe *const void, mainRC))

    // Creates a rendering context for an existing device context.
    //
    // The device context remains caller-owned. A supplied `mainRC` is borrowed.
    mtd createDeviceContext(hdc: HDC, width, height: s32, mainRC: HGLRC = null)->OglContext fail
        where result from hdc or mainRC => try .createContextForDeviceContext(cast(maybe *const void, hdc), width, height, cast(maybe *const void, mainRC))

    // Establishes the pixel format and the rendering context of a device context.
    //
    // 'HWND' and 'HDC' are the same handle type, so the two public overloads above cannot be
    // told apart at a call site. Everything that needs this work calls it here by its own name
    // instead of picking between them.
    private mtd createContextForDeviceContext(hdc: maybe *const void, width, height: s32, mainRC: maybe *const void)->OglContext fail
    {
        var result: #returntype
        result.hDC    = hdc
        result.width  = width
        result.height = height

        // Double buffering is not an option here: without it rendering lands straight in the
        // compositor's redirection surface, which can be sampled mid-frame — and with paint-on-
        // dirty a torn frame stays on screen until the next invalidation, so the same window
        // came up clean or half-drawn depending on the launch. Composition support keeps the
        // swap DWM-friendly on every driver.
        var pfd: PIXELFORMATDESCRIPTOR
        pfd.nSize        = #sizeof(pfd)
        pfd.nVersion     = 1
        pfd.dwFlags      = PFD_DRAW_TO_WINDOW | PFD_SUPPORT_OPENGL | PFD_DOUBLEBUFFER | PFD_SUPPORT_COMPOSITION
        pfd.iPixelType   = PFD_TYPE_RGBA
        pfd.cStencilBits = 8
        pfd.cColorBits   = 24
        pfd.cAlphaBits   = 8
        let nativeDC = cast(HDC, hdc)
        let pf       = try ChoosePixelFormat(nativeDC, ref pfd)
        try SetPixelFormat(nativeDC, pf, ref pfd)

        result.hRC    = mainRC orelse cast(maybe *const void, try .createSharedContext(nativeDC))
        result.ownsRC = mainRC == null

        return result
    }

    // The driver's bootstrap context temporarily releases the owner from this thread.
    // Restore the owner's drawable before either renderer records or submits another frame.
    mtd createPeerContext(owner: *const OglContext, reportsReset: bool)->HGLRC fail
    {
        let previousDC      = wglGetCurrentDC()
        let previousContext = wglGetCurrentContext()
        let dc              = cast(HDC, owner.hDC)
        let shared          = cast(HGLRC, owner.hRC)
        if reportsReset and previousContext == shared
        {
            let context = Ogl.wglCreateContextAttribsARB(dc, shared, ResetNotificationAttributes)
            if context
            {
                .notifiesReset = true
                return context
            }
        }

        defer #fail catch wglMakeCurrent(previousDC, previousContext)
        let context = try .createSharedContext(dc, shared)
        defer #fail catch wglDeleteContext(context)
        try wglMakeCurrent(previousDC, previousContext)
        return context
    }

    // Creates the context every drawable of the renderer shares, reporting device resets when the
    // driver can.
    //
    // A context made by `wglCreateContext` goes on answering after the driver reset the device:
    // it has lost every resource and draws nothing, without one call failing, so the windows it
    // presents show stale pixels for good. A robust context that is lost on reset says so
    // instead, which is what lets the renderer rebuild. The entry point that creates one is only
    // reachable through a current context, and that legacy context stays the fallback.
    private mtd createSharedContext(hdc: HDC, shareGroup: HGLRC = null)->HGLRC fail
    {
        let legacy = try Ogl.wglCreateContext(hdc)
        defer #fail catch Ogl.wglDeleteContext(legacy)
        try Ogl.wglMakeCurrent(hdc, legacy)
        defer catch Ogl.wglMakeCurrent(null, null)

        .notifiesReset = false
        let names = Ogl.wglGetExtensionsStringARB(hdc)
        if names
        {
            for name in Tokenize.split(names, ' '_u8) where name == "WGL_ARB_create_context_robustness"
            {
                let robust = Ogl.wglCreateContextAttribsARB(hdc, shareGroup, ResetNotificationAttributes)
                if not robust
                {
                    break
                }

                catch Ogl.wglMakeCurrent(null, null)
                catch Ogl.wglDeleteContext(legacy)
                .notifiesReset = true
                return robust
            }
        }

        if shareGroup
        {
            try Ogl.wglMakeCurrent(null, null)
            try Ogl.wglShareLists(shareGroup, legacy)
        }

        return legacy
    }

    // Replaces the lost shared context of `contexts` and returns the new one.
    //
    // Makes the replacement current before publishing it to the drawables.
    mtd replaceLostContext(contexts: [..] const (*OglContext), lost: maybe *const void)->maybe *const void fail
    {
        let dc = cast(HDC, contexts[0].hDC)
        let previousNotifiesReset = .notifiesReset
        defer #fail .notifiesReset = previousNotifiesReset
        let replacement = try .createSharedContext(dc)
        defer #fail catch Ogl.wglDeleteContext(replacement)
        try Ogl.wglMakeCurrent(dc, replacement)
        catch Ogl.wglDeleteContext(cast(HGLRC, lost))
        for index in contexts.count
        {
            contexts[index].hRC = cast(maybe *const void, replacement)
        }

        return cast(maybe *const void, replacement)
    }

    // Releases native resources owned by `rc`.
    mtd dropContext(rc: OglContext)
    {
        catch wglMakeCurrent(null, null)
        if rc.ownsRC
        {
            catch wglDeleteContext(cast(HGLRC, rc.hRC))
        }

        if rc.ownsDC
        {
            ReleaseDC(cast(HWND, rc.hWnd), cast(HDC, rc.hDC))
        }

        if rc.ownsWindow
        {
            catch DestroyWindow(cast(HWND, rc.hWnd))
        }
    }

    // Deletes a renderer-owned shared OpenGL context after its last drawable is gone.
    mtd deleteContextHandle(hRC: maybe *const void)
    {
        catch wglDeleteContext(cast(HGLRC, hRC))
    }

    // Makes `rc` current on the calling thread.
    mtd makeCurrent(rc: OglContext) fail
    {
        let dc      = cast(HDC, rc.hDC)
        let context = cast(HGLRC, rc.hRC)
        if wglGetCurrentContext() == context and wglGetCurrentDC() == dc
        {
            return
        }

        try wglMakeCurrent(dc, context)
    }

    // Presents the current back buffer for `rc`.
    mtd swapBuffers(rc: OglContext)
    {
        if rc.ownsWindow
        {
            return
        }

        expect SwapBuffers(cast(HDC, rc.hDC))
    }

    // USER32 resizes the buffer associated with the window's device context.
    mtd resizeWindowBackBuffer(_: *OglContext, _: s32, _: s32) fail {}

    // States the presentation cadence of the context that has just become current.
    //
    // Keep the same display pacing through normal painting and native placements.
    mtd applyPresentPolicy()
    {
        discard Ogl.wglSwapIntervalEXT(1)
    }
}
