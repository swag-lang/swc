#global if #os == Swag.TargetOs.Windows
#global internal

using Core, Win32

private const COMPOSITIONOBJECT_ALL_ACCESS = 0x3_u32

private func checkComposition(status: HRESULT, operation: string) fail
{
    if status < 0
    {
        fail Swag.SystemError{Errors.mkString(Format.toString("% returned HRESULT %", operation, cast #bit (u32, status)))}
    }
}

private func compositionUnknown!{T}(value: *T)->*IUnknown => cast(*IUnknown, cast(*void, value))

private func queryComposition!{T}(value: *IUnknown, id: GUID, operation: string)->*T fail
{
    var raw: maybe *void
    try checkComposition(value.lpVtbl.QueryInterface(value, ref id, ref raw), operation)
    return cast(*T, unwrap raw)
}

private func releaseComposition!{T}(value: maybe *T)
{
    if let object = value
    {
        let unknown = compositionUnknown(object)
        discard unknown.lpVtbl.Release(unknown)
    }
}

// Holds the D3D11 immediate context and shared fence for one Vulkan adapter.
#[Swag.NoCopy]
struct CompositionStorageDevice
{
    dxgiLibrary:  NativeLibrary
    dcompLibrary: NativeLibrary
    native:       maybe *ID3D11Device
    context:      maybe *ID3D11DeviceContext4
    fence:        maybe *ID3D11Fence
    fenceHandle:  HANDLE
    factory:      maybe *IPresentationFactory
}

impl CompositionStorageDevice
{
    // Opens on the adapter whose LUID Vulkan selected. All operations stay on the owner thread.
    func create(luid: LUID)->CompositionStorageDevice fail
    {
        var result: #returntype
        result.dxgiLibrary  = try NativeLibrary.load("dxgi.dll")
        result.dcompLibrary = try NativeLibrary.load("dcomp.dll")
        let createFactory = result.dcompLibrary.load!{CreatePresentationFactoryFn}("CreatePresentationFactory")
        if not createFactory
        {
            fail missingVulkanRequirement("the Windows 11 composition swapchain API")
        }

        let createDxgi = result.dxgiLibrary.load!{CreateDXGIFactory2Fn}("CreateDXGIFactory2")
        if not createDxgi
        {
            fail missingVulkanRequirement("DXGI adapter lookup through CreateDXGIFactory2")
        }

        let dxgiId = IID_IDXGIFactory4
        var rawDxgi: maybe *void
        try checkComposition(createDxgi(0, ref dxgiId, ref rawDxgi), "CreateDXGIFactory2")
        let dxgi = cast(*IDXGIFactory4, unwrap rawDxgi)
        defer releaseComposition(dxgi)

        let adapterId = IID_IDXGIAdapter1
        var adapter: maybe *void
        try checkComposition(dxgi.lpVtbl.EnumAdapterByLuid(dxgi, luid, ref adapterId, ref adapter), "EnumAdapterByLuid")
        defer if let liveAdapter = adapter
        {
            releaseComposition(cast(*IUnknown, liveAdapter))
        }

        let flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT |
                    D3D11_CREATE_DEVICE_SINGLETHREADED |
                    D3D11_CREATE_DEVICE_PREVENT_INTERNAL_THREADING_OPTIMIZATIONS
        var context: maybe *ID3D11DeviceContext
        try checkComposition(D3D11CreateDevice(adapter,
                                               D3D_DRIVER_TYPE_UNKNOWN,
                                               null,
                                               flags,
                                               null,
                                               0,
                                               D3D11_SDK_VERSION,
                                               ref result.native,
                                               null,
                                               ref context),
                             "D3D11CreateDevice")
        defer releaseComposition(context)
        let native = compositionUnknown(unwrap result.native)

        let presentationId = IID_IPresentationFactory
        var rawPresentation: maybe *void
        try checkComposition(createFactory(native, ref presentationId, ref rawPresentation), "CreatePresentationFactory")
        let presentation = cast(*IPresentationFactory, unwrap rawPresentation)
        result.factory = presentation
        if not presentation.lpVtbl.IsPresentationSupported(presentation)
        {
            fail missingVulkanRequirement("an adapter that supports Windows composition swapchains")
        }

        result.context = try queryComposition!{ID3D11DeviceContext4}(compositionUnknown(unwrap context),
                                                                     IID_ID3D11DeviceContext4, "QueryInterface(ID3D11DeviceContext4)")
        let fenceDevice = try queryComposition!{ID3D11Device5}(native, IID_ID3D11Device5, "QueryInterface(ID3D11Device5)")
        defer releaseComposition(fenceDevice)
        let fenceId = IID_ID3D11Fence
        var rawFence: maybe *void
        try checkComposition(fenceDevice.lpVtbl.CreateFence(fenceDevice, 0, D3D11_FENCE_FLAG_SHARED, ref fenceId, ref rawFence),
                             "ID3D11Device5.CreateFence")
        let fence = cast(*ID3D11Fence, unwrap rawFence)
        result.fence = fence
        try checkComposition(fence.lpVtbl.CreateSharedHandle(fence, null, GENERIC_ALL, null, ref result.fenceHandle),
                             "ID3D11Fence.CreateSharedHandle")
        return result
    }

    mtd opDrop()
    {
        if .fenceHandle
        {
            discard CloseHandle(.fenceHandle)
        }

        releaseComposition(.fence)
        releaseComposition(.context)
        releaseComposition(.factory)
        releaseComposition(.native)
    }
}

// D3D11 storage registered with one presentation manager. Vulkan borrows the NT handle for import.
#[Swag.NoCopy]
struct CompositionStorageBuffer
{
    texture:        maybe *ID3D11Texture2D
    presentation:   maybe *IPresentationBuffer
    memoryHandle:   HANDLE
    availableEvent: HANDLE
    width, height:  u32
}

impl CompositionStorageBuffer
{
    // Available means the compositor is no longer reading the buffer. The Vulkan owner also
    // tracks completion of any submitted graphics work before reusing or dropping it.
    mtd const isAvailable()->bool fail
    {
        return .availableEvent != null and (try WaitForSingleObject(.availableEvent, 0)) == WAIT_OBJECT_0
    }

    mtd opDrop()
    {
        if .availableEvent
        {
            discard CloseHandle(.availableEvent)
        }

        if .memoryHandle
        {
            discard CloseHandle(.memoryHandle)
        }

        releaseComposition(.presentation)
        releaseComposition(.texture)
    }
}

// Owns a presentation manager and visual for one Win32 window. The adapter and HWND stay alive.
#[Swag.NoCopy]
struct CompositionStorageWindow
{
    owner:         maybe *const CompositionStorageDevice
    manager:       maybe *IPresentationManager
    surface:       maybe *IPresentationSurface
    surfaceHandle: HANDLE
    lostEvent:     HANDLE
    compositor:    maybe *IDCompositionDevice
    target:        maybe *IDCompositionTarget
    visual:        maybe *IDCompositionVisual
    content:       maybe *IUnknown
}

impl CompositionStorageWindow
{
    func create(owner: *const CompositionStorageDevice, window: HWND, transparent: bool)->CompositionStorageWindow fail
        where result keeps owner
    {
        let factory = unwrap owner.factory
        var result: #returntype
        result.owner = owner
        try checkComposition(factory.lpVtbl.CreatePresentationManager(factory, ref result.manager),
                             "IPresentationFactory.CreatePresentationManager")
        let manager = unwrap result.manager
        try checkComposition(manager.lpVtbl.GetLostEvent(manager, ref result.lostEvent), "IPresentationManager.GetLostEvent")

        let createHandle = owner.dcompLibrary.load!{DCompositionCreateSurfaceHandleFn}("DCompositionCreateSurfaceHandle")
        if not createHandle
        {
            fail missingVulkanRequirement("the DirectComposition surface handle API")
        }

        try checkComposition(createHandle(COMPOSITIONOBJECT_ALL_ACCESS, null, ref result.surfaceHandle),
                             "DCompositionCreateSurfaceHandle")
        try checkComposition(manager.lpVtbl.CreatePresentationSurface(manager, result.surfaceHandle, ref result.surface),
                             "IPresentationManager.CreatePresentationSurface")

        let surface = unwrap result.surface
        let alpha   = transparent ? DXGI_ALPHA_MODE_PREMULTIPLIED : DXGI_ALPHA_MODE_IGNORE
        try checkComposition(surface.lpVtbl.SetAlphaMode(surface, alpha), "IPresentationSurface.SetAlphaMode")
        try checkComposition(surface.lpVtbl.SetColorSpace(surface, DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709),
                             "IPresentationSurface.SetColorSpace")

        let native = compositionUnknown(unwrap owner.native)
        let dxgi   = try queryComposition!{IDXGIDevice}(native, IID_IDXGIDevice, "QueryInterface(IDXGIDevice)")
        defer releaseComposition(dxgi)
        let compositionId = IID_IDCompositionDevice
        var rawComposition: maybe *void
        try checkComposition(DCompositionCreateDevice(dxgi, ref compositionId, ref rawComposition), "DCompositionCreateDevice")
        let compositor = cast(*IDCompositionDevice, unwrap rawComposition)
        result.compositor = compositor
        try checkComposition(compositor.lpVtbl.CreateTargetForHwnd(compositor, window, 1, ref result.target),
                             "IDCompositionDevice.CreateTargetForHwnd")
        try checkComposition(compositor.lpVtbl.CreateVisual(compositor, ref result.visual), "IDCompositionDevice.CreateVisual")
        try checkComposition(compositor.lpVtbl.CreateSurfaceFromHandle(compositor, result.surfaceHandle, ref result.content),
                             "IDCompositionDevice.CreateSurfaceFromHandle")
        let visual = unwrap result.visual
        try checkComposition(visual.lpVtbl.SetContent(visual, result.content), "IDCompositionVisual.SetContent")
        let target = unwrap result.target
        try checkComposition(target.lpVtbl.SetRoot(target, visual), "IDCompositionTarget.SetRoot")
        try checkComposition(compositor.lpVtbl.Commit(compositor), "IDCompositionDevice.Commit")
        return result
    }

    mtd createBuffer(width, height: u32)->CompositionStorageBuffer fail
    {
        if not width or not height
        {
            fail Errors.BadParameterError{"a presentation buffer needs nonzero dimensions"}
        }

        let owner   = unwrap .owner
        let device  = unwrap owner.native
        let manager = unwrap .manager
        let desc    = D3D11_TEXTURE2D_DESC{Width: width, Height: height, MipLevels: 1, ArraySize: 1,
                                           Format: DXGI_FORMAT_B8G8R8A8_UNORM, SampleDesc: {1, 0},
                                           Usage: D3D11_USAGE_DEFAULT,
                                           BindFlags: D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE,
                                           MiscFlags: D3D11_RESOURCE_MISC_SHARED | D3D11_RESOURCE_MISC_SHARED_NTHANDLE}
        var result: #returntype
        result.width  = width
        result.height = height
        try checkComposition(device.lpVtbl.CreateTexture2D(device, ref desc, null, ref result.texture),
                             "ID3D11Device.CreateTexture2D (composition buffer)")
        let texture  = compositionUnknown(unwrap result.texture)
        let resource = try queryComposition!{IDXGIResource1}(texture, IID_IDXGIResource1, "QueryInterface(IDXGIResource1)")
        defer releaseComposition(resource)
        try checkComposition(resource.lpVtbl.CreateSharedHandle(resource, null, GENERIC_ALL, null, ref result.memoryHandle),
                             "IDXGIResource1.CreateSharedHandle (composition buffer)")
        try checkComposition(manager.lpVtbl.AddBufferFromResource(manager, texture, ref result.presentation),
                             "IPresentationManager.AddBufferFromResource")
        let presentation = unwrap result.presentation
        try checkComposition(presentation.lpVtbl.GetAvailableEvent(presentation, ref result.availableEvent),
                             "IPresentationBuffer.GetAvailableEvent")
        return result
    }

    mtd const isLost()->bool fail
    {
        return .lostEvent != null and (try WaitForSingleObject(.lostEvent, 0)) == WAIT_OBJECT_0
    }

    // Submits after the rendering fence value was signaled by an already queued Vulkan submission.
    mtd present(buffer: *const CompositionStorageBuffer, value: u64) fail
    {
        let owner   = unwrap .owner
        let context = unwrap owner.context
        let fence   = unwrap owner.fence
        let surface = unwrap .surface
        let manager = unwrap .manager
        try checkComposition(context.lpVtbl.Wait(context, fence, value), "ID3D11DeviceContext4.Wait (composition buffer)")
        try checkComposition(surface.lpVtbl.SetBuffer(surface, unwrap buffer.presentation), "IPresentationSurface.SetBuffer")

        // A surface shows no pixel of its buffer until it is told which ones.
        let source = RECT{left: 0, top: 0, right: cast(s32, buffer.width), bottom: cast(s32, buffer.height)}
        try checkComposition(surface.lpVtbl.SetSourceRect(surface, ref source), "IPresentationSurface.SetSourceRect")
        try checkComposition(manager.lpVtbl.Present(manager), "IPresentationManager.Present")
    }

    mtd close()
    {
        if let visual = .visual
        {
            discard visual.lpVtbl.SetContent(visual, null)
        }

        if let target = .target
        {
            discard target.lpVtbl.SetRoot(target, null)
        }

        if let compositor = .compositor
        {
            discard compositor.lpVtbl.Commit(compositor)
        }

        releaseComposition(.content)
        releaseComposition(.visual)
        releaseComposition(.target)
        releaseComposition(.compositor)
        releaseComposition(.surface)
        releaseComposition(.manager)
        if .lostEvent
        {
            discard CloseHandle(.lostEvent)
        }

        if .surfaceHandle
        {
            discard CloseHandle(.surfaceHandle)
        }

        .owner         = null
        .manager       = null
        .surface       = null
        .surfaceHandle = null
        .lostEvent     = null
        .compositor    = null
        .target        = null
        .visual        = null
        .content       = null
    }

    mtd opDrop() => .close()
}
