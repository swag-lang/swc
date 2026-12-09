#global #[Swag.Proven(.BoundCheck | .Overflow)]
#global if #os == Swag.TargetOs.Windows
#global public

using Swag, Core, Core.Errors, Win32, Win32.Gdi32

impl Image
{
    // Copies pixels from a native Windows bitmap into a new image.
    //
    // The handle remains owned by the caller. Only 24-bit BGR and 32-bit BGRA
    // bitmaps are accepted; other bit depths raise `UnsupportedFormatError`.
    internal func fromBitmapHandle(hbitmap: HBITMAP)->Image fail
    {
        var result: #returntype

        var bitmap: BITMAP
        try GetObjectA(cast(HANDLE, hbitmap), #sizeof(BITMAP), ref bitmap)

        switch bitmap.bmBitsPixel
        {
        case 24: result = create(bitmap.bmWidth, bitmap.bmHeight, PixelFormat.BGR8)
        case 32: result = create(bitmap.bmWidth, bitmap.bmHeight, PixelFormat.BGRA8)
        default: fail UnsupportedFormatError{"unsupported bit depth"}
        }

        let dc = GetDC(null)
        defer ReleaseDC(null, dc)

        with var infos: BITMAPINFO
        {
            .bmiHeader.biSize        = #sizeof(BITMAPINFOHEADER)
            .bmiHeader.biWidth       = bitmap.bmWidth
            .bmiHeader.biHeight      = bitmap.bmHeight
            .bmiHeader.biPlanes      = 1
            .bmiHeader.biBitCount    = bitmap.bmBitsPixel
            .bmiHeader.biCompression = BI_RGB
        }

        try GetDIBits(dc, hbitmap, 0, cast(UINT, bitmap.bmHeight), cast([*] u8, result.pixels.storage()), ref infos, cast(UINT, DIB_RGB_COLORS))

        return result
    }

    // Creates a Windows icon from this image while preserving its logical color channels and alpha.
    mtd toHicon()->HICON fail
    {
        var dib = .convertedTo(.BGRA8)

        var bi: BITMAPINFO
        bi.bmiHeader.biSize        = #sizeof(BITMAPINFOHEADER)
        bi.bmiHeader.biWidth       = dib.width
        bi.bmiHeader.biHeight      = dib.height
        bi.bmiHeader.biPlanes      = 1
        bi.bmiHeader.biBitCount    = dib.bitsPerPixel
        bi.bmiHeader.biCompression = BI_RGB

        var ppvBits: maybe *u8
        let hbmp = try CreateDIBSection(null, ref bi, cast(UINT, DIB_RGB_COLORS), ref ppvBits, null, 0)
        defer #nofail try DeleteObject(cast(HGDIOBJ, hbmp))

        Memory.copy(unwrap ppvBits, dib.pixels.storage(), dib.byteCount)

        // CreateIconIndirect requires a non-null mask: for a 32-bit color icon the
        // alpha channel drives transparency, but the AND mask (hbmMask) must still
        // be supplied or the call fails and returns null. Reusing the color bitmap
        // as the mask is the standard trick for alpha icons.
        var ii: ICONINFO
        ii.fIcon    = TRUE
        ii.hbmMask  = hbmp
        ii.hbmColor = hbmp
        return try CreateIconIndirect(ref ii)
    }

    // Creates an image from a Windows icon handle.
    func from(hicon: HICON)->Image fail
    {
        var result: #returntype
        var ii:     ICONINFO

        try GetIconInfo(hicon, ref ii)
        result = try fromBitmapHandle(ii.hbmColor)

        if ii.hbmMask != null
        {
            try DeleteObject(cast(HGDIOBJ, ii.hbmMask))
        }

        if ii.hbmColor != null
        {
            try DeleteObject(cast(HGDIOBJ, ii.hbmColor))
        }

        return result
    }

    // Creates an image from a Windows bitmap handle.
    func from(hbitmap: HBITMAP)->Image fail => try fromBitmapHandle(hbitmap)
}
