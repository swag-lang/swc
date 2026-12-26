#global #[Swag.StrictSafety, Swag.NeverLocks]
#global export

using Swag

// DXGI 1.2 declarations from dxgi.h and dxgi1_2.h.
const DXGI_FORMAT_B8G8R8A8_UNORM       = 87_u32
const DXGI_USAGE_RENDER_TARGET_OUTPUT  = 0x20_u32
const DXGI_SCALING_STRETCH             = 0_u32
const DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL = 3_u32
const DXGI_ALPHA_MODE_PREMULTIPLIED    = 1_u32
const DXGI_ERROR_NOT_FOUND             = cast #bit (HRESULT, 0x887A_0002)
const DXGI_ERROR_WAS_STILL_DRAWING     = cast #bit (HRESULT, 0x887A_000A)
const DXGI_ERROR_ACCESS_LOST           = cast #bit (HRESULT, 0x887A_0026)
const DXGI_ERROR_WAIT_TIMEOUT          = cast #bit (HRESULT, 0x887A_0027)

const IID_IDXGIDevice = GUID{0x54EC77FA, 0x1377, 0x44E6,
                             [0x8C, 0x32, 0x88, 0xFD, 0x5F, 0x44, 0xC8, 0x4C]}
const IID_IDXGIOutput1 = GUID{0x00CDDEA8, 0x939B, 0x4B83,
                              [0xA3, 0x40, 0xA6, 0x85, 0x22, 0x66, 0x66, 0xCC]}
const IID_IDXGIFactory2 = GUID{0x50C83A1C, 0xE072, 0x4C48,
                               [0x87, 0xB0, 0x36, 0x30, 0xFA, 0x36, 0xA6, 0xD0]}

struct DXGI_SWAP_CHAIN_DESC1
{
    public
    {
        Width:       u32
        Height:      u32
        Format:      u32
        Stereo:      BOOL
        SampleDesc:  DXGI_SAMPLE_DESC
        BufferUsage: u32
        BufferCount: u32
        Scaling:     u32
        SwapEffect:  u32
        AlphaMode:   u32
        Flags:       u32
    }
}

struct DXGI_OUTPUT_DESC
{
    public
    {
        DeviceName:         [32] WCHAR
        DesktopCoordinates: RECT
        AttachedToDesktop:  BOOL
        Rotation:           u32
        Monitor:            HANDLE
    }
}

struct DXGI_OUTDUPL_POINTER_POSITION
{
    public
    {
        Position: POINT
        Visible:  BOOL
    }
}

struct DXGI_OUTDUPL_FRAME_INFO
{
    public
    {
        LastPresentTime:           LARGE_INTEGER
        LastMouseUpdateTime:       LARGE_INTEGER
        AccumulatedFrames:         u32
        RectsCoalesced:            BOOL
        ProtectedContentMaskedOut: BOOL
        PointerPosition:           DXGI_OUTDUPL_POINTER_POSITION
        TotalMetadataBufferSize:   u32
        PointerShapeBufferSize:    u32
    }
}

struct DXGI_OUTDUPL_MOVE_RECT
{
    public
    {
        SourcePoint:     POINT
        DestinationRect: RECT
    }
}

struct IDXGIDevice
{
    #[Swag.View]
    public lpVtbl: *IDXGIDeviceVtbl
}

struct IDXGIAdapter
{
    #[Swag.View]
    public lpVtbl: *IDXGIAdapterVtbl
}

struct IDXGIOutput
{
    #[Swag.View]
    public lpVtbl: *IDXGIOutputVtbl
}

struct IDXGIOutput1
{
    #[Swag.View]
    public lpVtbl: *IDXGIOutput1Vtbl
}

struct IDXGIOutputDuplication
{
    #[Swag.View]
    public lpVtbl: *IDXGIOutputDuplicationVtbl
}

struct IDXGIResource
{
    #[Swag.View]
    public lpVtbl: *IUnknownVtbl
}

struct IDXGIFactory2
{
    #[Swag.View]
    public lpVtbl: *IDXGIFactory2Vtbl
}

struct IDXGISwapChain1
{
    #[Swag.View]
    public lpVtbl: *IDXGISwapChain1Vtbl
}

#[Swag.CallingConvention(.C)]
struct IDXGIDeviceVtbl
{
    public
    {
        inherited:  [7] *void
        GetAdapter: func(*IDXGIDevice, maybe **IDXGIAdapter)->HRESULT
    }
}

#[Swag.CallingConvention(.C)]
struct IDXGIAdapterVtbl
{
    public
    {
        inherited:   [6] *void
        GetParent:   func(*IDXGIAdapter, *const GUID, *maybe *void)->HRESULT
        EnumOutputs: func(*IDXGIAdapter, u32, maybe **IDXGIOutput)->HRESULT
    }
}

#[Swag.CallingConvention(.C)]
struct IDXGIFactory2Vtbl
{
    public
    {
        inherited: [24] *void
        CreateSwapChainForComposition: func(*IDXGIFactory2, *IUnknown, *const DXGI_SWAP_CHAIN_DESC1,
                                            maybe *IDXGIOutput, maybe **IDXGISwapChain1)->HRESULT
    }
}

#[Swag.CallingConvention(.C)]
struct IDXGISwapChain1Vtbl
{
    public
    {
        inherited:           [8] *void
        Present:             func(*IDXGISwapChain1, u32, u32)->HRESULT
        GetBuffer:           func(*IDXGISwapChain1, u32, *const GUID, *maybe *void)->HRESULT
        beforeCount:         [7] *void
        GetLastPresentCount: func(*IDXGISwapChain1, *u32)->HRESULT
    }
}

#[Swag.CallingConvention(.C)]
struct IDXGIOutputVtbl
{
    public
    {
        inherited: [7] *void
        GetDesc:   func(*IDXGIOutput, *DXGI_OUTPUT_DESC)->HRESULT
    }
}

#[Swag.CallingConvention(.C)]
struct IDXGIOutput1Vtbl
{
    public
    {
        inherited:       [22] *void
        DuplicateOutput: func(*IDXGIOutput1, *IUnknown, maybe **IDXGIOutputDuplication)->HRESULT
    }
}

#[Swag.CallingConvention(.C)]
struct IDXGIOutputDuplicationVtbl
{
    public
    {
        inherited:        [8] *void
        AcquireNextFrame: func(*IDXGIOutputDuplication, u32, *DXGI_OUTDUPL_FRAME_INFO,
                               maybe **IDXGIResource)->HRESULT
        GetFrameDirtyRects: func(*IDXGIOutputDuplication, u32, *RECT, *u32)->HRESULT
        GetFrameMoveRects:  func(*IDXGIOutputDuplication, u32, *DXGI_OUTDUPL_MOVE_RECT,
                                 *u32)->HRESULT
        other:        [3] *void
        ReleaseFrame: func(*IDXGIOutputDuplication)->HRESULT
    }
}

#assert(#sizeof(DXGI_OUTPUT_DESC) == 96)
#assert(#sizeof(DXGI_OUTDUPL_FRAME_INFO) == 48)
#assert(#sizeof(DXGI_OUTDUPL_MOVE_RECT) == 24)
#assert(#offsetof(IDXGIDeviceVtbl.GetAdapter) == 7 * #sizeof(*void))
#assert(#offsetof(IDXGIAdapterVtbl.EnumOutputs) == 7 * #sizeof(*void))
#assert(#sizeof(DXGI_SWAP_CHAIN_DESC1) == 48)
#assert(#offsetof(IDXGIFactory2Vtbl.CreateSwapChainForComposition) == 24 * #sizeof(*void))
#assert(#offsetof(IDXGISwapChain1Vtbl.Present) == 8 * #sizeof(*void))
#assert(#offsetof(IDXGISwapChain1Vtbl.GetLastPresentCount) == 17 * #sizeof(*void))
#assert(#offsetof(IDXGIOutput1Vtbl.DuplicateOutput) == 22 * #sizeof(*void))
#assert(#offsetof(IDXGIOutputDuplicationVtbl.AcquireNextFrame) == 8 * #sizeof(*void))
#assert(#offsetof(IDXGIOutputDuplicationVtbl.GetFrameDirtyRects) == 9 * #sizeof(*void))
#assert(#offsetof(IDXGIOutputDuplicationVtbl.GetFrameMoveRects) == 10 * #sizeof(*void))
