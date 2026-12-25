#global export
#global if #os == Swag.TargetOs.Windows
#global namespace Ogl

using Win32, Win32.Gdi32

#foreignlib("opengl32")
using Swag, Core, Win32, Win32.Gdi32

alias HGLRC = maybe *const void
#[Swag.CallingConvention(.C)]
alias WglSwapIntervalProc = func(s32)->BOOL

// Rejects the non-null sentinel values used by wglGetProcAddress for unsupported entry points.
internal func isValidWglProcAddress(address: maybe *const void)->bool
{
    if not address
    {
        return false
    }

    let value = cast(u64, address)
    return value != 1 and value != 2 and value != 3 and value != 0xFFFFFFFFFFFFFFFF
}

internal func getExtensionAddress(name: LPCSTR)->maybe *const void
{
    let address = wglGetProcAddress(name)
    return isValidWglProcAddress(address) ? address : null
}

// Sets how many display refreshes a `SwapBuffers` waits for, and reports whether it was accepted.
//
// `WGL_EXT_swap_control` is resolved against the context current on the calling thread, so this
// answers `false` before there is one and on a driver that does not publish the extension. One
// paces every present on the display, zero paces none of them. An application that never states
// an interval inherits whatever the driver and its control panel decided, which is why the two
// machines showing the same program never presented at the same cadence.
public func wglSwapIntervalEXT(interval: s32)->bool
{
    let entry = cast(maybe WglSwapIntervalProc, getExtensionAddress(("wglSwapIntervalEXT").buffer))
    if not entry
    {
        return false
    }

    return entry(interval) != 0
}

#[Swag.CallingConvention(.C)]
alias WglGetExtensionsStringProc  = func(HDC)->maybe *const u8
#[Swag.CallingConvention(.C)]
alias WglCreateContextAttribsProc = func(HDC, HGLRC, *const s32)->HGLRC

// `WGL_ARB_create_context` and `WGL_ARB_create_context_robustness` attribute names and values.
const WGL_CONTEXT_FLAGS_ARB             = 0x2094
const WGL_CONTEXT_ROBUST_ACCESS_BIT_ARB = 0x00000004
const WGL_CONTEXT_RESET_NOTIFICATION_STRATEGY_ARB = 0x8256
const WGL_LOSE_CONTEXT_ON_RESET_ARB     = 0x8252

// Returns the WGL extension names published for `hDc`, separated by spaces.
//
// `WGL_ARB_extensions_string` is resolved against the context current on the calling thread, so
// this answers `null` before there is one and on a driver that does not publish the extension.
public func wglGetExtensionsStringARB(hDc: HDC)->maybe string
{
    let entry = cast(maybe WglGetExtensionsStringProc, getExtensionAddress(("wglGetExtensionsStringARB").buffer))
    if not entry
    {
        return null
    }

    let names = entry(hDc)
    if not names
    {
        return null
    }

    return cast(string, cast(const cstring, names))
}

// Creates a context for `hDc` described by the zero-terminated attribute list `attribs`.
//
// `WGL_ARB_create_context` is resolved against the context current on the calling thread, so a
// context must be current first. Returns `null` when the driver does not publish the extension
// or refuses the attributes; `GetLastError` then tells why. `shareContext` may be `null`.
#[Swag.Trusted("The driver makes the context, which shows none of the arguments")]
public func wglCreateContextAttribsARB(hDc: HDC, shareContext: HGLRC, attribs: [..] const s32)->HGLRC
    where result from nothing
{
    Swag.assert(attribs.count != 0 and attribs[attribs.count - 1] == 0, "the attribute list must end with zero")
    let entry = cast(maybe WglCreateContextAttribsProc, getExtensionAddress(("wglCreateContextAttribsARB").buffer))
    if not entry
    {
        return null
    }

    return entry(hDc, shareContext, ref attribs[0])
}

#[Foreign("opengl32", callconv: Swag.CallConv.C)]
{
    func wglGetProcAddress(arg1: LPCSTR)->maybe *const void
}

internal namespace PrivOgl
{
    #[Foreign("opengl32", callconv: Swag.CallConv.C)]
    {
        func wglCreateContext(hDc: HDC)->HGLRC
        func wglDeleteContext(hRc: HGLRC)->BOOL
        func wglGetCurrentContext()->HGLRC
        func wglGetCurrentDC()->HDC
        func wglMakeCurrent(hDc: HDC, hRc: HGLRC)->BOOL
        func wglShareLists(hRc0, hRc1: HGLRC)->BOOL
    }
}

#[Inline]
{
    func wglCreateContext(hDc: HDC)->HGLRC fail
    {
        let res = PrivOgl.wglCreateContext(hDc)
        if not res
        {
            try failWinError(GetLastError())
        }

        return res
    }

    func wglDeleteContext(hRc: HGLRC) fail
    {
        if not PrivOgl.wglDeleteContext(hRc)
        {
            try failWinError(GetLastError())
        }
    }

    func wglGetCurrentContext()->HGLRC => PrivOgl.wglGetCurrentContext()
    func wglGetCurrentDC()->HDC        => PrivOgl.wglGetCurrentDC()

    func wglMakeCurrent(hDc: HDC, hRc: HGLRC) fail
    {
        if not PrivOgl.wglMakeCurrent(hDc, hRc)
        {
            try failWinError(GetLastError())
        }
    }

    func wglShareLists(hRc0, hRc1: HGLRC) fail
    {
        if not PrivOgl.wglShareLists(hRc0, hRc1)
        {
            try failWinError(GetLastError())
        }
    }
}

namespace Platform.Win32
{
    // Owns a Windows OpenGL context and the window device context paired with it.
    //
    // The context borrows its [[Core.Env.Window]], which must remain alive until this value is
    // destroyed.
    //
    // Create this value with [[Pixel.Ogl.Platform.Win32.createContext]]. It releases any remaining
    // native resources when it leaves scope; call [[Pixel.Ogl.Platform.Win32.Context.destroy]] to
    // release them earlier.
    #[Swag.NoCopy]
    #[Swag.Opaque]
    public struct Context
    {
        public
        {
            hDC:    HDC
            hRC:    HGLRC
            window: maybe *Env.Window
        }
    }

    // Creates an OpenGL context for `window`.
    //
    // `colorBits` selects the requested color-buffer depth. When `makeCurrent`
    // is true, the new context becomes current on the calling thread before the
    // function returns. Failure releases every partially acquired native handle.
    public func createContext(window: *Env.Window, colorBits: u8 = 32, makeCurrent = true)->Context fail
    {
        var result: #returntype
        result.window = window
        result.hDC    = window.acquireWin32DeviceContext()
        defer #fail result.destroy()

        var pfd: PIXELFORMATDESCRIPTOR
        pfd.nSize      = #sizeof(pfd)
        pfd.nVersion   = 1
        pfd.dwFlags    = PFD_DRAW_TO_WINDOW | PFD_SUPPORT_OPENGL | PFD_DOUBLEBUFFER
        pfd.iPixelType = PFD_TYPE_RGBA
        pfd.cColorBits = colorBits

        let pf = try ChoosePixelFormat(result.hDC, ref pfd)
        try SetPixelFormat(result.hDC, pf, ref pfd)
        try DescribePixelFormat(result.hDC, pf, cast(u32, #sizeof(PIXELFORMATDESCRIPTOR)), ref pfd)

        result.hRC = try wglCreateContext(result.hDC)
        if makeCurrent
        {
            try result.makeCurrent()
        }

        return result
    }

    public impl Context
    {
        // Releases any remaining native resources when this value leaves scope.
        mtd opDrop()
        {
            .destroy()
        }

        // Returns whether this value owns a native rendering context.
        mtd const isValid()->bool => .hRC != null

        // Makes this context current on the calling thread.
        mtd makeCurrent() fail
        {
            try wglMakeCurrent(.hDC, .hRC)
        }

        // Clears the current OpenGL context from the calling thread.
        mtd clearCurrent() fail
        {
            try wglMakeCurrent(null, null)
        }

        // Presents the back buffer for this context's window.
        mtd swapBuffers()
        {
            expect SwapBuffers(.hDC)
        }

        // Releases the rendering context and its acquired device context.
        //
        // Repeated calls are harmless. Destroying a context that is not current
        // does not disturb another context currently bound to the thread.
        mtd destroy()
        {
            if .hRC
            {
                if wglGetCurrentContext() == .hRC
                {
                    catch .clearCurrent()
                }

                catch wglDeleteContext(.hRC)
            }

            if .window and .hDC
            {
                .window.releaseWin32DeviceContext(.hDC)
            }

            Swag.init(me, 1)
        }
    }
}
