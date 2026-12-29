#global #[Swag.StrictSafety]
#global public
#global namespace Testing
#global if #os == Swag.TargetOs.Windows

using Core, Pixel, Win32

// Checks that the most recent GPU frame was presented to Windows.
//
// Call on the window thread between event-loop frames. Returns false until the native
// drawable or composition swap chain has presented. Fails if rendering failed or the
// surface has no native GPU renderer. Inspect the desktop separately to check visible colors.
func verifyNativePresentation(surface: *Surface)->bool fail
{
    let renderer = surface.app.renderer
    if not (renderer is RenderGpu)
    {
        fail Errors.InvalidFormatError{Errors.mkString("presentation verification needs a native GPU surface")}
    }

    if not surface.renderFailure.isEmpty()
    {
        fail Errors.InvalidFormatError{Errors.mkString(surface.renderFailure.toString())}
    }

    if not surface.presentedFrame
    {
        return false
    }

    #[Swag.Trusted("The call takes nothing, and only waits for the next composition of the desktop")]
    {
        return DwmFlush() >= 0
    }
}
