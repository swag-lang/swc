#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows
#global export
#global namespace Ogl

using Win32

const WGL_ACCESS_WRITE_DISCARD_NV = 0x0002_u32

#[Swag.CallingConvention(.C)]
{
    alias WglDxOpenDeviceProc       = func(*void)->HANDLE
    alias WglDxCloseDeviceProc      = func(HANDLE)->BOOL
    alias WglDxRegisterObjectProc   = func(HANDLE, *void, GLuint, GLenum, GLenum)->HANDLE
    alias WglDxUnregisterObjectProc = func(HANDLE, HANDLE)->BOOL
    alias WglDxObjectsProc          = func(HANDLE, GLint, [*] HANDLE)->BOOL
}

// WGL_NV_DX_interop entry points for the current OpenGL context.
struct WglDxInterop
{
    public
    {
        late openDevice:       WglDxOpenDeviceProc
        late closeDevice:      WglDxCloseDeviceProc
        late registerObject:   WglDxRegisterObjectProc
        late unregisterObject: WglDxUnregisterObjectProc
        late lockObjects:      WglDxObjectsProc
        late unlockObjects:    WglDxObjectsProc
    }
}

// Resolves the resource-sharing functions, or fails when the current driver lacks them.
#[Swag.Trusted("The driver gives the address of each function under its name, whose type is the one of its specification")]
func wglDxInterop()->WglDxInterop fail
{
    let openDevice       = cast(maybe WglDxOpenDeviceProc, getExtensionAddress("wglDXOpenDeviceNV".buffer))
    let closeDevice      = cast(maybe WglDxCloseDeviceProc, getExtensionAddress("wglDXCloseDeviceNV".buffer))
    let registerObject   = cast(maybe WglDxRegisterObjectProc, getExtensionAddress("wglDXRegisterObjectNV".buffer))
    let unregisterObject = cast(maybe WglDxUnregisterObjectProc, getExtensionAddress("wglDXUnregisterObjectNV".buffer))
    let lockObjects      = cast(maybe WglDxObjectsProc, getExtensionAddress("wglDXLockObjectsNV".buffer))
    let unlockObjects    = cast(maybe WglDxObjectsProc, getExtensionAddress("wglDXUnlockObjectsNV".buffer))
    if not openDevice or
       not closeDevice or
       not registerObject or
       not unregisterObject or
       not lockObjects or
       not unlockObjects
    {
        try failWinError(ERROR_NOT_SUPPORTED)
    }

    return WglDxInterop{unwrap openDevice, unwrap closeDevice, unwrap registerObject,
                        unwrap unregisterObject, unwrap lockObjects, unwrap unlockObjects}
}
