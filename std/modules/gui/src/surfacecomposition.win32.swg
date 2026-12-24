#global if #os == Swag.TargetOs.Windows

using Core, Win32, Pixel.Ogl

// Owns the DirectComposition target and registers its back buffer in the surface's WGL context.
#[Swag.NoCopy]
struct SurfaceComposition
{
    interop:       WglDxInterop
    interopDevice: HANDLE
    interopBuffer: HANDLE
    device:        maybe *ID3D11Device
    context:       maybe *ID3D11DeviceContext
    factory:       maybe *IDXGIFactory2
    compositor:    maybe *IDCompositionDevice
    target:        maybe *IDCompositionTarget
    visual:        maybe *IDCompositionVisual
    swapChain:     maybe *IDXGISwapChain1
    backBuffer:    maybe *ID3D11Texture2D
    framebuffer:   GLuint
    renderbuffer:  GLuint
    width:         s32
    height:        s32
    needsCommit:   bool
    failure:       String
}

private func releaseCom!{T}(value: maybe *T)
{
    if value
    {
        let unknown = cast(*IUnknown, cast(*void, value))
        discard unknown.lpVtbl.Release(unknown)
    }
}

impl SurfaceComposition
{
    mtd const isOpen()->bool => .target != null

    mtd open(window: HWND, width, height: s32)->bool
    {
        .failure = "resolve WGL interop"
        .interop = catch wglDxInterop()
        {
            return false
        }

        var ready = false
        defer
        {
            if not ready
            {
                .close()
            }
        }

        .failure = "create D3D11 device"
        if D3D11CreateDevice(null, D3D_DRIVER_TYPE_HARDWARE, null, D3D11_CREATE_DEVICE_BGRA_SUPPORT, null, 0, D3D11_SDK_VERSION, ref .device, null, ref .context) < 0
        {
            return false
        }

        .failure       = "open WGL interop device"
        .interopDevice = .interop.openDevice(cast(*void, unwrap .device))
        if not .interopDevice
        {
            return false
        }

        .failure = "find DXGI factory"
        let unknown  = cast(*IUnknown, cast(*void, .device))
        let deviceId = IID_IDXGIDevice
        var rawDevice: maybe *void
        if unknown.lpVtbl.QueryInterface(unknown, ref deviceId, ref rawDevice) < 0
        {
            return false
        }

        let dxgiDevice = cast(*IDXGIDevice, unwrap rawDevice)
        defer releaseCom(dxgiDevice)
        var adapter: maybe *IDXGIAdapter
        if dxgiDevice.lpVtbl.GetAdapter(dxgiDevice, ref adapter) < 0 or not adapter
        {
            return false
        }

        defer releaseCom(adapter)
        let factoryId = IID_IDXGIFactory2
        var rawFactory: maybe *void
        if adapter.lpVtbl.GetParent(adapter, ref factoryId, ref rawFactory) < 0
        {
            return false
        }

        .factory = cast(*IDXGIFactory2, unwrap rawFactory)
        if not .createSwapChain(width, height)
        {
            return false
        }

        .failure = "create DirectComposition target"
        let compositorId = IID_IDCompositionDevice
        var rawCompositor: maybe *void
        if DCompositionCreateDevice(dxgiDevice, ref compositorId, ref rawCompositor) < 0
        {
            return false
        }

        let compositor = cast(*IDCompositionDevice, unwrap rawCompositor)
        .compositor = compositor
        if compositor.lpVtbl.CreateTargetForHwnd(compositor, window, TRUE, ref .target) < 0 or
           compositor.lpVtbl.CreateVisual(compositor, ref .visual) < 0
        {
            return false
        }

        let visual = unwrap .visual
        let target = unwrap .target
        let chain  = cast(*IUnknown, cast(*void, unwrap .swapChain))
        if visual.lpVtbl.SetContent(visual, chain) < 0 or target.lpVtbl.SetRoot(target, visual) < 0
        {
            return false
        }

        ready        = true
        .needsCommit = true
        .failure.clear()
        return true
    }

    mtd releaseBuffer(glAvailable: bool)
    {
        if .interopBuffer
        {
            discard .interop.unregisterObject(.interopDevice, .interopBuffer)
            .interopBuffer = null
        }

        if glAvailable
        {
            if .framebuffer
            {
                glDeleteFramebuffers(1, ref .framebuffer)
            }

            if .renderbuffer
            {
                glDeleteRenderbuffers(1, ref .renderbuffer)
            }
        }

        .framebuffer  = 0
        .renderbuffer = 0
        releaseCom(.backBuffer)
        .backBuffer = null
    }

    mtd close(glAvailable: bool = true)
    {
        .releaseBuffer(glAvailable)
        if .interopDevice
        {
            discard .interop.closeDevice(.interopDevice)
            .interopDevice = null
        }

        if let target = .target
        {
            discard target.lpVtbl.SetRoot(target, null)
            let compositor = unwrap .compositor
            discard compositor.lpVtbl.Commit(compositor)
        }

        releaseCom(.visual)
        releaseCom(.target)
        releaseCom(.compositor)
        releaseCom(.swapChain)
        releaseCom(.factory)
        releaseCom(.context)
        releaseCom(.device)
        .visual     = null
        .target     = null
        .compositor = null
        .swapChain  = null
        .factory    = null
        .context    = null
        .device     = null
    }

    mtd createSwapChain(width, height: s32)->bool
    {
        with var desc: DXGI_SWAP_CHAIN_DESC1
        {
            .Width       = cast(u32, width)
            .Height      = cast(u32, height)
            .Format      = DXGI_FORMAT_B8G8R8A8_UNORM
            .SampleDesc  = {1, 0}
            .BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT
            .BufferCount = 2
            .Scaling     = DXGI_SCALING_STRETCH
            .SwapEffect  = DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL
            .AlphaMode   = DXGI_ALPHA_MODE_PREMULTIPLIED
        }

        let factory = unwrap .factory
        let device  = cast(*IUnknown, cast(*void, unwrap .device))
        let created = factory.lpVtbl.CreateSwapChainForComposition(factory, device, ref desc, null, ref .swapChain)
        if created < 0
        {
            .failure = Format.toString("create DXGI swap chain failed (%)", created)
            return false
        }

        .width  = width
        .height = height
        return true
    }

    mtd prepareBuffer(width, height: s32)->bool
    {
        let visual = unwrap .visual
        if .width != width or .height != height
        {
            // A registered back buffer can outlive its GL name inside the driver.
            // The compositor retires the previous chain when the new visual commits.
            .releaseBuffer(glAvailable: true)
            releaseCom(.swapChain)
            .swapChain = null
            if not .createSwapChain(width, height)
            {
                return false
            }

            let content  = cast(*IUnknown, cast(*void, unwrap .swapChain))
            let attached = visual.lpVtbl.SetContent(visual, content)
            if attached < 0
            {
                .failure = Format.toString("attach DXGI swap chain failed (%)", attached)
                return false
            }

            .needsCommit = true
        }

        if .backBuffer
        {
            return true
        }

        let chain     = unwrap .swapChain
        let textureId = IID_ID3D11Texture2D
        var rawBuffer: maybe *void
        let acquired  = chain.lpVtbl.GetBuffer(chain, 0, ref textureId, ref rawBuffer)
        if acquired < 0
        {
            .failure = Format.toString("acquire DXGI buffer failed (%)", acquired)
            return false
        }

        let buffer = unwrap rawBuffer
        .backBuffer = cast(*ID3D11Texture2D, buffer)
        glGenRenderbuffers(1, ref .renderbuffer)
        .interopBuffer = .interop.registerObject(.interopDevice, buffer, .renderbuffer, GL_RENDERBUFFER, WGL_ACCESS_WRITE_DISCARD_NV)
        if .interopBuffer
        {
            glGenFramebuffers(1, ref .framebuffer)
        }
        else
        {
            // Some drivers reject sharing particular flip-model buffers. Keep the DXGI buffer
            // for CPU uploads and try WGL registration again when a resize replaces it.
            glDeleteRenderbuffers(1, ref .renderbuffer)
            .renderbuffer = 0
        }

        return true
    }

    mtd present(renderer: Pixel.IRenderer, source: *const Pixel.RenderTarget, width, height: s32)->bool
    {
        if not .prepareBuffer(width, height)
        {
            return false
        }

        if .interopBuffer
        {
            if not .interop.lockObjects(.interopDevice, 1, ref .interopBuffer)
            {
                .failure = Format.toString("lock shared frame failed (%)", GetLastError())
                return false
            }

            let copied = .blit(source, width, height)
            if not .interop.unlockObjects(.interopDevice, 1, ref .interopBuffer)
            {
                .failure = Format.toString("unlock shared frame failed (%)", GetLastError())
                return false
            }

            if not copied
            {
                return false
            }
        }
        else if not .uploadFrame(renderer, source, width, height)
        {
            return false
        }

        let chain  = unwrap .swapChain
        let result = chain.lpVtbl.Present(chain, 0, 0)
        if result < 0
        {
            .failure = Format.toString("DXGI Present failed (%)", result)
            return false
        }

        if .needsCommit
        {
            let compositor = unwrap .compositor
            let committed  = compositor.lpVtbl.Commit(compositor)
            if committed < 0
            {
                .failure = Format.toString("commit composition visual failed (%)", committed)
                return false
            }

            .needsCommit = false
        }

        .failure.clear()
        return true
    }

    private mtd uploadFrame(renderer: Pixel.IRenderer, source: *const Pixel.RenderTarget, width, height: s32)->bool
    {
        var image = renderer.readRenderTarget(source, 0, 0, width, height)
        if not image.isValid()
        {
            .failure = "read OpenGL frame for DXGI upload failed"
            return false
        }

        // OpenGL reads rows from the bottom. DirectComposition expects top-down BGRA pixels.
        image.flip()
        let context = unwrap .context
        let buffer  = cast(*ID3D11Resource, cast(*void, unwrap .backBuffer))
        context.lpVtbl.UpdateSubresource(context, buffer, 0, null, cast(*const void, image.pixels.storage()), cast(u32, image.width * image.bytesPerPixel), 0)
        return true
    }

    mtd const hasPresented()->bool
    {
        if let chain = .swapChain
        {
            var count: u32
            return not .needsCommit and
                   chain.lpVtbl.GetLastPresentCount(chain, ref count) >= 0 and
                   count > 0
        }

        return false
    }

    private mtd blit(source: *const Pixel.RenderTarget, width, height: s32)->bool
    {
        var readFramebuffer, drawFramebuffer: GLint
        glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, ref readFramebuffer)
        glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, ref drawFramebuffer)
        let scissor = glIsEnabled(GL_SCISSOR_TEST) != 0
        defer
        {
            glBindFramebuffer(GL_READ_FRAMEBUFFER, cast(GLuint, readFramebuffer))
            glBindFramebuffer(GL_DRAW_FRAMEBUFFER, cast(GLuint, drawFramebuffer))
            if scissor
            {
                glEnable(GL_SCISSOR_TEST)
            }
        }

        glDisable(GL_SCISSOR_TEST)
        glBindFramebuffer(GL_READ_FRAMEBUFFER, cast(GLuint, source.handle))
        glBindFramebuffer(GL_DRAW_FRAMEBUFFER, .framebuffer)
        glFramebufferRenderbuffer(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, .renderbuffer)
        let status = glCheckFramebufferStatus(GL_DRAW_FRAMEBUFFER)
        if status != GL_FRAMEBUFFER_COMPLETE
        {
            .failure = Format.toString("shared OpenGL framebuffer is incomplete (%)", status)
            return false
        }

        // D3D displays its first row at the top. Flip the retained OpenGL target and crop its
        // high-water allocation to the physical client. Flip-model buffers need the full image.
        let top = source.colorBuffer.height
        glBlitFramebuffer(0, top, width, top - height, 0, 0, width, height, GL_COLOR_BUFFER_BIT, GL_NEAREST)
        let error = glGetError()
        if error != GL_NO_ERROR
        {
            .failure = Format.toString("blit into shared frame failed (%)", error)
        }

        return error == GL_NO_ERROR
    }
}
