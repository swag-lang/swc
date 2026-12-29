#global #[Swag.StrictSafety, Swag.NeverLocks]
#global export
#global if #os == Swag.TargetOs.Windows
#global namespace Gdi32

struct DOCINFOW
{
    public
    {
        cbSize: INT
        #[Swag.View]
        lpszDocName: LPCWSTR
        #[Swag.View]
        lpszOutput: LPCWSTR
        #[Swag.View]
        lpszDatatype: LPCWSTR
        fwType:       DWORD
    }
}

#[Swag.Foreign("Gdi32", callconv: Swag.CallConv.C), Swag.Discardable]
{
    func CreateDCW(driver, device, port: LPCWSTR, mode: maybe *const DEVMODEW)->HDC
        where result from nothing
    func StartDocW(dc: HDC, info: *const DOCINFOW)->s32
    func EndDoc(dc: HDC)->s32
    func AbortDoc(dc: HDC)->s32
    func StartPage(dc: HDC)->s32
    func EndPage(dc: HDC)->s32
    func StretchDIBits(dc: HDC, xDest, yDest, destWidth, destHeight, xSrc, ySrc, srcWidth, srcHeight: s32, bits: LPCVOID, info: *const BITMAPINFO, usage: UINT, rop: DWORD)->s32
}
