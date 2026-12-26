#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

// EGL 1.4 and EXT_platform_base/XCB entry points follow the Khronos EGL registry.
//
// Native calls retain their EGLBoolean/error-code contract; Core/Ogl own their resources.
alias EGLDisplay = maybe *void
alias EGLConfig  = maybe *void
alias EGLContext = maybe *void
alias EGLSurface = maybe *void
alias EGLBoolean = u32
alias EGLenum    = u32
alias EGLint     = s32

const EGL_DRAW = 0x3059_s32
const EGL_READ = 0x305A_s32

const EGL_NONE                            = 0x3038_s32
const EGL_EXTENSIONS                      = 0x3055_s32
const EGL_SURFACE_TYPE                    = 0x3033_s32
const EGL_PBUFFER_BIT                     = 0x0001_s32
const EGL_WIDTH                           = 0x3057_s32
const EGL_HEIGHT                          = 0x3056_s32
const EGL_PLATFORM_SURFACELESS_MESA       = 0x31DD_u32
const EGL_WINDOW_BIT                      = 0x0004_s32
const EGL_RENDERABLE_TYPE                 = 0x3040_s32
const EGL_OPENGL_BIT                      = 0x0008_s32
const EGL_OPENGL_API                      = 0x30A2_u32
const EGL_RED_SIZE                        = 0x3024_s32
const EGL_GREEN_SIZE                      = 0x3023_s32
const EGL_BLUE_SIZE                       = 0x3022_s32
const EGL_ALPHA_SIZE                      = 0x3021_s32
const EGL_STENCIL_SIZE                    = 0x3026_s32
const EGL_NATIVE_VISUAL_ID                = 0x302E_s32
const EGL_CONTEXT_MAJOR_VERSION_KHR       = 0x3098_s32
const EGL_CONTEXT_MINOR_VERSION_KHR       = 0x30FB_s32
const EGL_CONTEXT_OPENGL_PROFILE_MASK_KHR = 0x30FD_s32
const EGL_CONTEXT_OPENGL_COMPATIBILITY_PROFILE_BIT_KHR = 0x0002_s32
const EGL_PLATFORM_XCB_EXT                = 0x31DC_u32
const EGL_PLATFORM_XCB_SCREEN_EXT         = 0x31DE_s32

#[Swag.CallingConvention(.C)]
alias eglGetPlatformDisplayEXT_fn = func(EGLenum, maybe *void, maybe *const EGLint)->EGLDisplay
#[Swag.CallingConvention(.C)]
alias eglCreatePlatformWindowSurfaceEXT_fn = func(EGLDisplay, EGLConfig, maybe *void, maybe *const EGLint)->EGLSurface

#[Swag.CallingConvention(.C)]
alias eglGetError_fn              = func()->EGLint
#[Swag.CallingConvention(.C)]
alias eglQueryString_fn           = func(display: EGLDisplay, name: EGLint)->maybe [*] const u8
#[Swag.CallingConvention(.C)]
alias eglGetProcAddress_fn        = func(name: [*] const u8)->maybe *const void
#[Swag.CallingConvention(.C)]
alias eglInitialize_fn            = func(display: EGLDisplay, major: maybe *EGLint, minor: maybe *EGLint)->EGLBoolean
#[Swag.CallingConvention(.C)]
alias eglTerminate_fn             = func(display: EGLDisplay)->EGLBoolean
#[Swag.CallingConvention(.C)]
alias eglBindAPI_fn               = func(api: EGLenum)->EGLBoolean
#[Swag.CallingConvention(.C)]
alias eglQueryAPI_fn              = func()->EGLenum
#[Swag.CallingConvention(.C)]
alias eglChooseConfig_fn          = func(display: EGLDisplay, attributes: maybe *const EGLint, configs: maybe *EGLConfig, size: EGLint, count: *EGLint)->EGLBoolean
#[Swag.CallingConvention(.C)]
alias eglGetConfigAttrib_fn       = func(display: EGLDisplay, config: EGLConfig, attribute: EGLint, value: *EGLint)->EGLBoolean
#[Swag.CallingConvention(.C)]
alias eglCreatePbufferSurface_fn  = func(display: EGLDisplay, config: EGLConfig, attributes: maybe *const EGLint)->EGLSurface
#[Swag.CallingConvention(.C)]
alias eglCreateContext_fn         = func(display: EGLDisplay, config: EGLConfig, shared: EGLContext, attributes: maybe *const EGLint)->EGLContext
#[Swag.CallingConvention(.C)]
alias eglDestroyContext_fn        = func(display: EGLDisplay, context: EGLContext)->EGLBoolean
#[Swag.CallingConvention(.C)]
alias eglDestroySurface_fn        = func(display: EGLDisplay, surface: EGLSurface)->EGLBoolean
#[Swag.CallingConvention(.C)]
alias eglMakeCurrent_fn           = func(display: EGLDisplay, draw: EGLSurface, read: EGLSurface, context: EGLContext)->EGLBoolean
#[Swag.CallingConvention(.C)]
alias eglGetCurrentContext_fn     = func()->EGLContext
#[Swag.CallingConvention(.C)]
alias eglGetCurrentDisplay_fn     = func()->EGLDisplay
#[Swag.CallingConvention(.C)]
alias eglGetCurrentSurface_fn     = func(which: EGLint)->EGLSurface
#[Swag.CallingConvention(.C)]
alias eglSwapBuffers_fn           = func(display: EGLDisplay, surface: EGLSurface)->EGLBoolean
#[Swag.CallingConvention(.C)]
alias eglSwapInterval_fn          = func(display: EGLDisplay, interval: EGLint)->EGLBoolean
