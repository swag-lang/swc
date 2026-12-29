#global #[Swag.StrictSafety]
#global export

const IID_IDXGIAdapter1        = GUID{0x29038F61, 0x3839, 0x4626, [0x91, 0xFD, 0x08, 0x68, 0x79, 0x01, 0x1A, 0x05]}
const IID_IDXGIFactory4        = GUID{0x1BC6EA02, 0xEF36, 0x464F, [0xBF, 0x0C, 0x21, 0xCA, 0x39, 0xE5, 0x16, 0x8A]}
const IID_IDXGIResource1       = GUID{0x30961379, 0x4609, 0x4A41, [0x99, 0x8E, 0x54, 0xFE, 0x56, 0x7E, 0xE0, 0xC1]}
const IID_ID3D11Device5        = GUID{0x8FFDE202, 0xA0E7, 0x45DF, [0x9E, 0x01, 0xE8, 0x37, 0x80, 0x1B, 0x5E, 0xA0]}
const IID_ID3D11DeviceContext4 = GUID{0x917600DA, 0xF58C, 0x4C33, [0x98, 0xD8, 0x3E, 0x15, 0xB3, 0x90, 0xFA, 0x24]}
const IID_ID3D11Fence          = GUID{0xAFFDE9D1, 0x1DF7, 0x4BB7, [0x8A, 0x34, 0x0F, 0x46, 0x25, 0x1D, 0xAB, 0x80]}
const IID_IPresentationFactory = GUID{0x8FB37B58, 0x1D74, 0x4F64, [0xA4, 0x9C, 0x1F, 0x97, 0xA8, 0x0A, 0x2E, 0xC0]}

const D3D_DRIVER_TYPE_UNKNOWN                 = 0_u32
const D3D11_CREATE_DEVICE_SINGLETHREADED      = 0x1_u32
const D3D11_CREATE_DEVICE_PREVENT_INTERNAL_THREADING_OPTIMIZATIONS = 0x8_u32
const D3D11_USAGE_DEFAULT                     = 0_u32
const D3D11_BIND_SHADER_RESOURCE              = 0x8_u32
const D3D11_BIND_RENDER_TARGET                = 0x20_u32
const D3D11_RESOURCE_MISC_SHARED              = 0x2_u32
const D3D11_RESOURCE_MISC_SHARED_NTHANDLE     = 0x800_u32
const D3D11_FENCE_FLAG_SHARED                 = 0x2_u32
const DXGI_ALPHA_MODE_IGNORE                  = 3_u32
const DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709 = 0_u32

struct LUID
{
    public LowPart:  u32
    public HighPart: s32
}

struct IDXGIFactory4
{
    #[Swag.View]
    public lpVtbl: *IDXGIFactory4Vtbl
}

#[Swag.CallingConvention(.C)]
struct IDXGIFactory4Vtbl
{
    public
    {
        inherited:         [26] *void
        EnumAdapterByLuid: func(*IDXGIFactory4, LUID, *const GUID, *maybe *void)->HRESULT
    }
}

struct IDXGIResource1
{
    #[Swag.View]
    public lpVtbl: *IDXGIResource1Vtbl
}

#[Swag.CallingConvention(.C)]
struct IDXGIResource1Vtbl
{
    public
    {
        beforeShare:        [13] *void
        CreateSharedHandle: func(*IDXGIResource1, maybe *const SECURITY_ATTRIBUTES, u32, LPCWSTR, *HANDLE)->HRESULT
    }
}

struct ID3D11Device5
{
    #[Swag.View]
    public lpVtbl: *ID3D11Device5Vtbl
}

#[Swag.CallingConvention(.C)]
struct ID3D11Device5Vtbl
{
    public
    {
        beforeFence:     [67] *void
        OpenSharedFence: func(*ID3D11Device5, HANDLE, *const GUID, *maybe *void)->HRESULT
        CreateFence:     func(*ID3D11Device5, u64, u32, *const GUID, *maybe *void)->HRESULT
    }
}

struct ID3D11DeviceContext4
{
    #[Swag.View]
    public lpVtbl: *ID3D11DeviceContext4Vtbl
}

#[Swag.CallingConvention(.C)]
struct ID3D11DeviceContext4Vtbl
{
    public
    {
        beforeFence: [147] *void
        Signal:      func(*ID3D11DeviceContext4, *ID3D11Fence, u64)->HRESULT
        Wait:        func(*ID3D11DeviceContext4, *ID3D11Fence, u64)->HRESULT
    }
}

struct ID3D11Fence
{
    #[Swag.View]
    public lpVtbl: *ID3D11FenceVtbl
}

#[Swag.CallingConvention(.C)]
struct ID3D11FenceVtbl
{
    public
    {
        inherited:            [7] *void
        CreateSharedHandle:   func(*ID3D11Fence, maybe *const SECURITY_ATTRIBUTES, u32, LPCWSTR, *HANDLE)->HRESULT
        GetCompletedValue:    func(*ID3D11Fence)->u64
        SetEventOnCompletion: func(*ID3D11Fence, u64, HANDLE)->HRESULT
    }
}

struct IPresentationFactory
{
    #[Swag.View]
    public lpVtbl: *IPresentationFactoryVtbl
}

#[Swag.CallingConvention(.C)]
struct IPresentationFactoryVtbl
{
    public
    {
        inherited: [3] *void
        IsPresentationSupported:   func(*IPresentationFactory)->u8
        IsPresentationSupportedWithIndependentFlip: func(*IPresentationFactory)->u8
        CreatePresentationManager: func(*IPresentationFactory, *maybe *IPresentationManager)->HRESULT
    }
}

struct IPresentationManager
{
    #[Swag.View]
    public lpVtbl: *IPresentationManagerVtbl
}

#[Swag.CallingConvention(.C)]
struct IPresentationManagerVtbl
{
    public
    {
        inherited:                 [3] *void
        AddBufferFromResource:     func(*IPresentationManager, *IUnknown, *maybe *IPresentationBuffer)->HRESULT
        CreatePresentationSurface: func(*IPresentationManager, HANDLE, *maybe *IPresentationSurface)->HRESULT
        GetNextPresentId:          func(*IPresentationManager)->u64
        beforePresent:             [3] *void
        Present:                   func(*IPresentationManager)->HRESULT
        GetPresentRetiringFence:   func(*IPresentationManager, *const GUID, *maybe *void)->HRESULT
        CancelPresentsFrom:        func(*IPresentationManager, u64)->HRESULT
        GetLostEvent:              func(*IPresentationManager, *HANDLE)->HRESULT
    }
}

struct IPresentationSurface
{
    #[Swag.View]
    public lpVtbl: *IPresentationSurfaceVtbl
}

#[Swag.CallingConvention(.C)]
struct IPresentationSurfaceVtbl
{
    public
    {
        inherited:     [4] *void
        SetBuffer:     func(*IPresentationSurface, *IPresentationBuffer)->HRESULT
        SetColorSpace: func(*IPresentationSurface, u32)->HRESULT
        SetAlphaMode:  func(*IPresentationSurface, u32)->HRESULT
        SetSourceRect: func(*IPresentationSurface, *const RECT)->HRESULT
    }
}

struct IPresentationBuffer
{
    #[Swag.View]
    public lpVtbl: *IPresentationBufferVtbl
}

#[Swag.CallingConvention(.C)]
struct IPresentationBufferVtbl
{
    public
    {
        inherited:         [3] *void
        GetAvailableEvent: func(*IPresentationBuffer, *HANDLE)->HRESULT
        IsAvailable:       func(*IPresentationBuffer, *u8)->HRESULT
    }
}

#[Swag.CallingConvention(.C)]
alias CreateDXGIFactory2Fn              = func(u32, *const GUID, *maybe *void)->HRESULT

#[Swag.CallingConvention(.C)]
alias CreatePresentationFactoryFn       = func(*IUnknown, *const GUID, *maybe *void)->HRESULT

#[Swag.CallingConvention(.C)]
alias DCompositionCreateSurfaceHandleFn = func(u32, maybe *const SECURITY_ATTRIBUTES, *HANDLE)->HRESULT

#assert(#sizeof(LUID) == 8)
#assert(#offsetof(IDXGIFactory4Vtbl.EnumAdapterByLuid) == 26 * #sizeof(*void))
#assert(#offsetof(IDXGIResource1Vtbl.CreateSharedHandle) == 13 * #sizeof(*void))
#assert(#offsetof(ID3D11Device5Vtbl.CreateFence) == 68 * #sizeof(*void))
#assert(#offsetof(ID3D11DeviceContext4Vtbl.Wait) == 148 * #sizeof(*void))
#assert(#offsetof(ID3D11FenceVtbl.CreateSharedHandle) == 7 * #sizeof(*void))
#assert(#offsetof(IPresentationFactoryVtbl.CreatePresentationManager) == 5 * #sizeof(*void))
#assert(#offsetof(IPresentationManagerVtbl.GetLostEvent) == 12 * #sizeof(*void))
#assert(#offsetof(IPresentationSurfaceVtbl.SetSourceRect) == 7 * #sizeof(*void))
#assert(#offsetof(IPresentationBufferVtbl.GetAvailableEvent) == 3 * #sizeof(*void))
