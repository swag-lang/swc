#global public
#global namespace Testing
#global if #os == Swag.TargetOs.Windows

using Core, Pixel, Win32

// Checks that the most recent OpenGL frame was presented to Windows.
//
// Call on the window thread between event-loop frames. Returns false until the native
// drawable or composition swap chain has presented. Fails if rendering failed or the
// surface has no OpenGL renderer. Inspect the desktop separately to check visible colors.
func verifyNativePresentation(surface: *Surface)->bool fail
{
    if not (surface.app.renderer is RenderOgl)
    {
        fail Errors.InvalidFormatError{Errors.mkString("presentation verification needs an OpenGL surface")}
    }

    if not surface.renderFailure.isEmpty()
    {
        fail Errors.InvalidFormatError{Errors.mkString(surface.renderFailure.toString())}
    }

    if not surface.presentedFrame
    {
        return false
    }

    return (surface.directPresentation or surface.composition.hasPresented()) and DwmFlush() >= 0
}
