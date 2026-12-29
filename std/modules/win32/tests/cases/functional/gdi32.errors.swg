#global if #os == Swag.TargetOs.Windows
#global private
#global #[Swag.StrictSafety]

using Swag, Win32.Gdi32

// A missing font table returns GDI_ERROR without necessarily setting a last-error code.
#[Swag.Trusted("A null buffer of no byte: the system writes nothing")]
#test
{
    let dc = expect CreateCompatibleDC(null)
    defer catch DeleteDC(dc)
    SetLastError(0)
    var missingTableOutcome: Swag.Error
    discard catch GetFontData(dc, 0x3F3F3F3F, 0, null, 0) into missingTableOutcome
    let missingTable = missingTableOutcome.value()
    Swag.require((missingTable is SystemError))
}
