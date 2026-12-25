#global if #os == Swag.TargetOs.Windows

using Swag

#foreignlib("runtimeobject")

using Core, Core.Errors, Pixel, Win32

// Windows Graphics Capture ABI. Only the methods used by the window source are named.
private struct WindowCaptureSize { width, height: s32 }
private struct CaptureItemInterop { vtable: *CaptureItemInteropMethods }
private struct CaptureItem { vtable: *CaptureItemMethods }
private struct CapturePoolFactory { vtable: *CapturePoolFactoryMethods }
private struct CapturePool { vtable: *CapturePoolMethods }
private struct CaptureSession { vtable: *CaptureSessionMethods }
private struct CaptureCursor { vtable: *CaptureCursorMethods }
private struct CaptureFrame { vtable: *CaptureFrameMethods }
private struct CaptureDxgiAccess { vtable: *CaptureDxgiAccessMethods }
private struct CaptureClosable { vtable: *CaptureClosableMethods }

#[Swag.CallingConvention(.C)]
private struct CaptureItemInteropMethods
{
    unknown:         [3] *void
    createForWindow: func(*CaptureItemInterop, HWND, *const GUID, *LPVOID)->HRESULT
}

#[Swag.CallingConvention(.C)]
private struct CaptureItemMethods
{
    beforeSize: [7] *void
    size:       func(*CaptureItem, *WindowCaptureSize)->HRESULT
}

#[Swag.CallingConvention(.C)]
private struct CapturePoolFactoryMethods
{
    inspectable:        [6] *void
    createFreeThreaded: func(*CapturePoolFactory, LPVOID, u32, s32, WindowCaptureSize, *LPVOID)->HRESULT
}

#[Swag.CallingConvention(.C)]
private struct CapturePoolMethods
{
    beforeNext:    [7] *void
    next:          func(*CapturePool, *LPVOID)->HRESULT
    events:        [2] *void
    createSession: func(*CapturePool, *CaptureItem, *LPVOID)->HRESULT
}

#[Swag.CallingConvention(.C)]
private struct CaptureSessionMethods
{
    inspectable: [6] *void
    start:       func(*CaptureSession)->HRESULT
}

#[Swag.CallingConvention(.C)]
private struct CaptureCursorMethods
{
    beforeSet:  [7] *void
    setEnabled: func(*CaptureCursor, u8)->HRESULT
}

#[Swag.CallingConvention(.C)]
private struct CaptureFrameMethods
{
    inspectable: [6] *void
    surface:     func(*CaptureFrame, *LPVOID)->HRESULT
    time:        *void
    contentSize: func(*CaptureFrame, *WindowCaptureSize)->HRESULT
}

#[Swag.CallingConvention(.C)]
private struct CaptureDxgiAccessMethods
{
    unknown:      [3] *void
    getInterface: func(*CaptureDxgiAccess, *const GUID, *LPVOID)->HRESULT
}

#[Swag.CallingConvention(.C)]
private struct CaptureClosableMethods
{
    inspectable: [6] *void
    close:       func(*CaptureClosable)->HRESULT
}

private const ItemInteropId = GUID{0x3628E81B, 0x3CAC, 0x4C60, [0xB7, 0xF4, 0x23, 0xCE, 0x0E, 0x0C, 0x33, 0x56]}
private const ItemId        = GUID{0x79C3F95B, 0x31F7, 0x4EC2, [0xA4, 0x64, 0x63, 0x2E, 0xF5, 0xD3, 0x07, 0x60]}
private const PoolFactoryId = GUID{0x589B103F, 0x6BBC, 0x5DF5, [0xA9, 0x91, 0x02, 0xE2, 0x8B, 0x3B, 0x66, 0xD5]}
private const CursorId      = GUID{0x2C39AE40, 0x7D2E, 0x5044, [0x80, 0x4E, 0x8B, 0x67, 0x99, 0xD4, 0xCF, 0x9E]}
private const DxgiAccessId  = GUID{0xA9B3D012, 0x3DF2, 0x4EE3, [0xB8, 0xD1, 0x86, 0x95, 0xF4, 0x57, 0xD3, 0xC1]}
private const ClosableId    = GUID{0x30D5A829, 0x7FA4, 0x4026, [0x83, 0xBB, 0xD7, 0x5B, 0xAE, 0x4E, 0xA9, 0x9E]}

#[Foreign("combase", link: "runtimeobject", callconv: Swag.CallConv.C)]
private
{
    func RoInitialize(initType: u32)->HRESULT
    func RoUninitialize()
    func WindowsCreateString(text: [*] const u16, length: u32, result: *LPVOID)->HRESULT
    func WindowsDeleteString(text: LPVOID)->HRESULT
    func RoGetActivationFactory(className: LPVOID, id: *const GUID, result: *LPVOID)->HRESULT
}

#[Foreign("d3d11", callconv: Swag.CallConv.C)]
private func CreateDirect3D11DeviceFromDXGIDevice(device: *IDXGIDevice, result: *LPVOID)->HRESULT

private func captureResult(status: HRESULT, message: string) fail
{
    if status < 0
    {
        fail SystemError{Errors.mkString(message), errorID: cast(u64, cast #bit(u32, status))}
    }
}

private func captureRelease(raw: maybe *void)
{
    if raw
    {
        let object = cast(*IUnknown, raw)
        discard object.lpVtbl.Release(object)
    }
}

private func captureQuery(raw: *void, id: GUID)->LPVOID fail
{
    let object = cast(*IUnknown, raw)
    var result: LPVOID
    try captureResult(object.lpVtbl.QueryInterface(object, ref id, ref result), "cannot query the window capture interface")
    return result
}

private func captureClose(raw: maybe *void)
{
    if raw
    {
        let close = catch captureQuery(raw, ClosableId) orelse null
        if close
        {
            let object = cast(*CaptureClosable, close)
            discard object.vtable.close(object)
            captureRelease(object)
        }

        captureRelease(raw)
    }
}

private func captureFactory(name: string, id: GUID)->LPVOID fail
{
    var wide: Array!{u16}
    for character in name
    {
        wide.add(cast(u16, character))
    }

    var className: LPVOID
    try captureResult(WindowsCreateString(wide.toSlice().buffer, cast(u32, wide.count), ref className), "cannot name the window capture class")
    defer discard WindowsDeleteString(className)
    var factory: LPVOID
    try captureResult(RoGetActivationFactory(className, ref id, ref factory), "cannot open Windows Graphics Capture")
    return factory
}

// Captures the compositor surface of one HWND, independently of other windows over it.
#[Swag.NoCopy]
struct WindowFrameSource
{
    size:          WindowCaptureSize
    initialized:   bool
    hasFrame:      bool
    device:        maybe *ID3D11Device
    context:       maybe *ID3D11DeviceContext
    staging:       [3] maybe *ID3D11Texture2D
    first, queued: u32
    pool:          maybe *CapturePool
    session:       maybe *CaptureSession
}

impl WindowFrameSource
{
    func open(window: u64, cursor: bool)->WindowFrameSource fail
    {
        var result: #returntype
        try captureResult(RoInitialize(1), "cannot initialize Windows Graphics Capture")
        result.initialized = true
        let interop = cast(*CaptureItemInterop, unwrap try captureFactory("Windows.Graphics.Capture.GraphicsCaptureItem", ItemInteropId))
        defer captureRelease(interop)
        var itemPointer: LPVOID
        let itemId = ItemId
        try captureResult(interop.vtable.createForWindow(interop, cast(HWND, window), ref itemId, ref itemPointer), "cannot capture the requested window")
        let item = cast(*CaptureItem, unwrap itemPointer)
        defer captureRelease(item)
        try captureResult(item.vtable.size(item, ref result.size), "cannot read the size of the capture window")
        try captureResult(D3D11CreateDevice(null,
                                            D3D_DRIVER_TYPE_HARDWARE,
                                            null,
                                            D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                                            null,
                                            0,
                                            D3D11_SDK_VERSION,
                                            ref result.device,
                                            null,
                                            ref result.context),
                          "cannot create the window capture device")
        let dxgi = cast(*IDXGIDevice, unwrap try captureQuery(unwrap result.device, IID_IDXGIDevice))
        defer captureRelease(dxgi)
        var direct3DDevice: LPVOID
        try captureResult(CreateDirect3D11DeviceFromDXGIDevice(dxgi, ref direct3DDevice), "cannot share the window capture device")
        defer captureRelease(direct3DDevice)
        let factory = cast(*CapturePoolFactory, unwrap try captureFactory("Windows.Graphics.Capture.Direct3D11CaptureFramePool", PoolFactoryId))
        defer captureRelease(factory)
        var poolPointer: LPVOID
        try captureResult(factory.vtable.createFreeThreaded(factory, direct3DDevice, DXGI_FORMAT_B8G8R8A8_UNORM, 2, result.size, ref poolPointer),
                          "cannot create the window frame pool")
        let pool = cast(*CapturePool, unwrap poolPointer)
        result.pool = pool
        var sessionPointer: LPVOID
        try captureResult(pool.vtable.createSession(pool, item, ref sessionPointer), "cannot create the window capture session")
        let session = cast(*CaptureSession, unwrap sessionPointer)
        result.session = session
        let control = cast(*CaptureCursor, unwrap try captureQuery(session, CursorId))
        defer captureRelease(control)
        try captureResult(control.vtable.setEnabled(control, cursor ? 1 : 0), "cannot configure the capture cursor")
        try captureResult(session.vtable.start(session), "cannot start capturing the window")
        return result
    }

    mtd opDrop()
    {
        captureClose(.session)
        captureClose(.pool)
        for texture in .staging
        {
            captureRelease(texture)
        }

        captureRelease(.context)
        captureRelease(.device)
        if .initialized
        {
            RoUninitialize()
        }
    }

    mtd grab(target: *Image, width, height: s32)->bool fail
    {
        let start = Time.monotonicMicroseconds()
        while true
        {
            let ready = try .readPicture(target, width, height)
            if .queued < .staging.count
            {
                try .queuePicture(width, height)
            }

            if ready or .hasFrame
            {
                return ready
            }

            if Time.monotonicMicroseconds() - start >= 2_000_000
            {
                fail SystemError{"the window did not present a frame within two seconds"}
            }

            Threading.Thread.sleep(1_ms)
        }
    }

    // Queue the GPU copy without waiting for it on the capture thread.
    private mtd queuePicture(width, height: s32) fail
    {
        let pool = unwrap .pool
        var framePointer: LPVOID
        try captureResult(pool.vtable.next(pool, ref framePointer), "cannot get the next window frame")
        if not framePointer
        {
            return
        }

        let frame = cast(*CaptureFrame, framePointer)
        defer captureClose(frame)
        var content: WindowCaptureSize
        try captureResult(frame.vtable.contentSize(frame, ref content), "cannot read the captured frame size")
        if content.width != .size.width or content.height != .size.height
        {
            fail SystemError{"capture window changed size while recording"}
        }

        var surface: LPVOID
        try captureResult(frame.vtable.surface(frame, ref surface), "cannot get the captured window image")
        defer captureRelease(surface)
        let access = cast(*CaptureDxgiAccess, unwrap try captureQuery(unwrap surface, DxgiAccessId))
        defer captureRelease(access)
        var texture: LPVOID
        let textureId = IID_ID3D11Texture2D
        try captureResult(access.vtable.getInterface(access, ref textureId, ref texture), "cannot get the captured texture")
        defer captureRelease(texture)
        let slot = (.first + .queued) % .staging.count
        if not .staging[slot]
        {
            let device = unwrap .device
            let desc   = D3D11_TEXTURE2D_DESC{cast(u32, width), cast(u32, height), 1, 1, DXGI_FORMAT_B8G8R8A8_UNORM,
                                              {1, 0}, D3D11_USAGE_STAGING, 0, D3D11_CPU_ACCESS_READ, 0}
            try captureResult(device.lpVtbl.CreateTexture2D(device, ref desc, null, ref .staging[slot]), "cannot allocate the window readback texture")
        }

        let context = unwrap .context
        let staging = cast(*ID3D11Resource, cast(*void, unwrap .staging[slot]))
        let region  = D3D11_BOX{0, 0, 0, cast(u32, width), cast(u32, height), 1}
        context.lpVtbl.CopySubresourceRegion(context, staging, 0, 0, 0, 0, cast(*ID3D11Resource, unwrap texture), 0, ref region)
        context.lpVtbl.Flush(context)
        .queued += 1
    }

    private mtd readPicture(target: *Image, width, height: s32)->bool fail
    {
        if not .queued
        {
            return false
        }

        let context = unwrap .context
        let staging = cast(*ID3D11Resource, cast(*void, unwrap .staging[.first]))
        var mapped: D3D11_MAPPED_SUBRESOURCE
        let status  = context.lpVtbl.Map(context, staging, 0, D3D11_MAP_READ, D3D11_MAP_FLAG_DO_NOT_WAIT, ref mapped)
        if status == DXGI_ERROR_WAS_STILL_DRAWING
        {
            return false
        }

        try captureResult(status, "cannot read the window texture")
        defer context.lpVtbl.Unmap(context, staging, 0)
        if target.width != width or target.height != height or target.pixelFormat != .BGRA8
        {
            deref target = Image.create(width, height, .BGRA8)
        }

        let stride = cast(u64, width) * 4
        let src    = cast([*] const u8, unwrap mapped.pData)
        let dst    = cast([*] u8, target.pixels.storage()) + cast(u64, height - 1) * stride
        for row in cast(u64, height)
        {
            Memory.copy(dst - row * stride, src + row * mapped.RowPitch, stride)
        }

        .first    = (.first + 1) % cast(u32, .staging.count)
        .queued   -= 1
        .hasFrame = true
        return true
    }
}
