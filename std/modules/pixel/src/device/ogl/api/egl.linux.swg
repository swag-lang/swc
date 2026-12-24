#global if #os == Swag.TargetOs.Linux
#global namespace Ogl

using Core, Linux

// libEGL.so.1 is loaded with the first context, so that a program starts on a host without it.
private
{
    var g_EglLock:                 Swag.Mutex
    var g_EglLoaded:               bool
    var g_eglGetError:             maybe eglGetError_fn
    var g_eglQueryString:          maybe eglQueryString_fn
    var g_eglGetProcAddress:       maybe eglGetProcAddress_fn
    var g_eglInitialize:           maybe eglInitialize_fn
    var g_eglTerminate:            maybe eglTerminate_fn
    var g_eglBindAPI:              maybe eglBindAPI_fn
    var g_eglQueryAPI:             maybe eglQueryAPI_fn
    var g_eglChooseConfig:         maybe eglChooseConfig_fn
    var g_eglGetConfigAttrib:      maybe eglGetConfigAttrib_fn
    var g_eglCreatePbufferSurface: maybe eglCreatePbufferSurface_fn
    var g_eglCreateContext:        maybe eglCreateContext_fn
    var g_eglDestroyContext:       maybe eglDestroyContext_fn
    var g_eglDestroySurface:       maybe eglDestroySurface_fn
    var g_eglMakeCurrent:          maybe eglMakeCurrent_fn
    var g_eglGetCurrentContext:    maybe eglGetCurrentContext_fn
    var g_eglGetCurrentDisplay:    maybe eglGetCurrentDisplay_fn
    var g_eglGetCurrentSurface:    maybe eglGetCurrentSurface_fn
    var g_eglSwapBuffers:          maybe eglSwapBuffers_fn
    var g_eglSwapInterval:         maybe eglSwapInterval_fn
}

// Loads libEGL.so.1 and resolves the functions below, and returns whether all of them are available.
//
// Call it before any other EGL function: they panic until it has succeeded. Later calls only return
// the answer, from any thread. The library stays loaded until the process ends, because its drivers
// keep per-thread state.
func loadEgl()->bool
{
    g_EglLock.lock()
    defer g_EglLock.unlock()
    if g_EglLoaded
    {
        return true
    }

    let library = dlopen("libEGL.so.1".buffer, RTLD_NOW | RTLD_LOCAL)
    if not library
    {
        return false
    }

    g_eglGetError             = cast(maybe eglGetError_fn, dlsym(library, "eglGetError".buffer))
    g_eglQueryString          = cast(maybe eglQueryString_fn, dlsym(library, "eglQueryString".buffer))
    g_eglGetProcAddress       = cast(maybe eglGetProcAddress_fn, dlsym(library, "eglGetProcAddress".buffer))
    g_eglInitialize           = cast(maybe eglInitialize_fn, dlsym(library, "eglInitialize".buffer))
    g_eglTerminate            = cast(maybe eglTerminate_fn, dlsym(library, "eglTerminate".buffer))
    g_eglBindAPI              = cast(maybe eglBindAPI_fn, dlsym(library, "eglBindAPI".buffer))
    g_eglQueryAPI             = cast(maybe eglQueryAPI_fn, dlsym(library, "eglQueryAPI".buffer))
    g_eglChooseConfig         = cast(maybe eglChooseConfig_fn, dlsym(library, "eglChooseConfig".buffer))
    g_eglGetConfigAttrib      = cast(maybe eglGetConfigAttrib_fn, dlsym(library, "eglGetConfigAttrib".buffer))
    g_eglCreatePbufferSurface = cast(maybe eglCreatePbufferSurface_fn, dlsym(library, "eglCreatePbufferSurface".buffer))
    g_eglCreateContext        = cast(maybe eglCreateContext_fn, dlsym(library, "eglCreateContext".buffer))
    g_eglDestroyContext       = cast(maybe eglDestroyContext_fn, dlsym(library, "eglDestroyContext".buffer))
    g_eglDestroySurface       = cast(maybe eglDestroySurface_fn, dlsym(library, "eglDestroySurface".buffer))
    g_eglMakeCurrent          = cast(maybe eglMakeCurrent_fn, dlsym(library, "eglMakeCurrent".buffer))
    g_eglGetCurrentContext    = cast(maybe eglGetCurrentContext_fn, dlsym(library, "eglGetCurrentContext".buffer))
    g_eglGetCurrentDisplay    = cast(maybe eglGetCurrentDisplay_fn, dlsym(library, "eglGetCurrentDisplay".buffer))
    g_eglGetCurrentSurface    = cast(maybe eglGetCurrentSurface_fn, dlsym(library, "eglGetCurrentSurface".buffer))
    g_eglSwapBuffers          = cast(maybe eglSwapBuffers_fn, dlsym(library, "eglSwapBuffers".buffer))
    g_eglSwapInterval         = cast(maybe eglSwapInterval_fn, dlsym(library, "eglSwapInterval".buffer))
    g_EglLoaded               = g_eglGetError != null and
                                g_eglQueryString != null and
                                g_eglGetProcAddress != null and
                                g_eglInitialize != null and
                                g_eglTerminate != null and
                                g_eglBindAPI != null and
                                g_eglQueryAPI != null and
                                g_eglChooseConfig != null and
                                g_eglGetConfigAttrib != null and
                                g_eglCreatePbufferSurface != null and
                                g_eglCreateContext != null and
                                g_eglDestroyContext != null and
                                g_eglDestroySurface != null and
                                g_eglMakeCurrent != null and
                                g_eglGetCurrentContext != null and
                                g_eglGetCurrentDisplay != null and
                                g_eglGetCurrentSurface != null and
                                g_eglSwapBuffers != null and
                                g_eglSwapInterval != null
    return g_EglLoaded
}

func eglGetError()->EGLint                                                                                        => (unwrap g_eglGetError)()
func eglQueryString(display: EGLDisplay, name: EGLint)->maybe [*] const u8                                        => (unwrap g_eglQueryString)(display, name)
func eglGetProcAddress(name: [*] const u8)->maybe *const void                                                     => (unwrap g_eglGetProcAddress)(name)
func eglInitialize(display: EGLDisplay, major: maybe *EGLint, minor: maybe *EGLint)->EGLBoolean                   => (unwrap g_eglInitialize)(display, major, minor)
func eglTerminate(display: EGLDisplay)->EGLBoolean                                                                => (unwrap g_eglTerminate)(display)
func eglBindAPI(api: EGLenum)->EGLBoolean                                                                         => (unwrap g_eglBindAPI)(api)
func eglQueryAPI()->EGLenum                                                                                       => (unwrap g_eglQueryAPI)()
func eglChooseConfig(display: EGLDisplay, attributes: maybe *const EGLint, configs: maybe *EGLConfig, size: EGLint, count: *EGLint)->EGLBoolean => (unwrap g_eglChooseConfig)(display, attributes, configs, size, count)
func eglGetConfigAttrib(display: EGLDisplay, config: EGLConfig, attribute: EGLint, value: *EGLint)->EGLBoolean    => (unwrap g_eglGetConfigAttrib)(display, config, attribute, value)
func eglCreatePbufferSurface(display: EGLDisplay, config: EGLConfig, attributes: maybe *const EGLint)->EGLSurface
    where result from nothing => (unwrap g_eglCreatePbufferSurface)(display, config, attributes)
func eglCreateContext(display: EGLDisplay, config: EGLConfig, shared: EGLContext, attributes: maybe *const EGLint)->EGLContext
    where result from nothing => (unwrap g_eglCreateContext)(display, config, shared, attributes)
func eglDestroyContext(display: EGLDisplay, context: EGLContext)->EGLBoolean                                      => (unwrap g_eglDestroyContext)(display, context)
func eglDestroySurface(display: EGLDisplay, surface: EGLSurface)->EGLBoolean                                      => (unwrap g_eglDestroySurface)(display, surface)
func eglMakeCurrent(display: EGLDisplay, draw: EGLSurface, read: EGLSurface, context: EGLContext)->EGLBoolean     => (unwrap g_eglMakeCurrent)(display, draw, read, context)
func eglGetCurrentContext()->EGLContext                                                                           => (unwrap g_eglGetCurrentContext)()
func eglGetCurrentDisplay()->EGLDisplay                                                                           => (unwrap g_eglGetCurrentDisplay)()
func eglGetCurrentSurface(which: EGLint)->EGLSurface                                                              => (unwrap g_eglGetCurrentSurface)(which)
func eglSwapBuffers(display: EGLDisplay, surface: EGLSurface)->EGLBoolean                                         => (unwrap g_eglSwapBuffers)(display, surface)
func eglSwapInterval(display: EGLDisplay, interval: EGLint)->EGLBoolean                                           => (unwrap g_eglSwapInterval)(display, interval)
