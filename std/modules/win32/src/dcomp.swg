#global #[Swag.StrictSafety, Swag.NeverLocks]
#global export

#foreignlib("dcomp")

// DirectComposition declarations from dcomp.h, in SDK vtable order.
const IID_IDCompositionDevice = GUID{0xC37EA93A, 0xE7AA, 0x450D,
                                     [0xB1, 0x6F, 0x97, 0x46, 0xCB, 0x04, 0x07, 0xF3]}

struct IDCompositionDevice
{
    #[Swag.View]
    public lpVtbl: *IDCompositionDeviceVtbl
}

struct IDCompositionTarget
{
    #[Swag.View]
    public lpVtbl: *IDCompositionTargetVtbl
}

struct IDCompositionVisual
{
    #[Swag.View]
    public lpVtbl: *IDCompositionVisualVtbl
}

#[Swag.CallingConvention(.C)]
struct IDCompositionDeviceVtbl
{
    public
    {
        inherited:               [3] *void
        Commit:                  func(*IDCompositionDevice)->HRESULT
        beforeTarget:            [2] *void
        CreateTargetForHwnd:     func(*IDCompositionDevice, HWND, BOOL, maybe **IDCompositionTarget)->HRESULT
        CreateVisual:            func(*IDCompositionDevice, maybe **IDCompositionVisual)->HRESULT
        beforeSurfaceFromHandle: [2] *void
        CreateSurfaceFromHandle: func(*IDCompositionDevice, HANDLE, *maybe *IUnknown)->HRESULT
    }
}

#[Swag.CallingConvention(.C)]
struct IDCompositionTargetVtbl
{
    public
    {
        inherited: [3] *void
        SetRoot:   func(*IDCompositionTarget, maybe *IDCompositionVisual)->HRESULT
    }
}

#[Swag.CallingConvention(.C)]
struct IDCompositionVisualVtbl
{
    public
    {
        beforeContent: [15] *void
        SetContent:    func(*IDCompositionVisual, maybe *IUnknown)->HRESULT
    }
}

#assert(#offsetof(IDCompositionDeviceVtbl.CreateTargetForHwnd) == 6 * #sizeof(*void))
#assert(#offsetof(IDCompositionDeviceVtbl.CreateSurfaceFromHandle) == 10 * #sizeof(*void))
#assert(#offsetof(IDCompositionVisualVtbl.SetContent) == 15 * #sizeof(*void))

#[Foreign("dcomp", callconv: Swag.CallConv.C)]
{
    func DCompositionCreateDevice(dxgiDevice: maybe *IDXGIDevice, iid: *const GUID, dcompositionDevice: *maybe *void)->HRESULT
}
