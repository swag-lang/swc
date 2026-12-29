#global #[Swag.StrictSafety]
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
        #[Swag.Trusted("The system writes at most the size of the record that it is given")]
        {
            try GetObjectA(cast(HANDLE, hbitmap), #sizeof(BITMAP), ref bitmap)
        }

        switch bitmap.bmBitsPixel
        {
        case 24: result = create(bitmap.bmWidth, bitmap.bmHeight, PixelFormat.BGR8)
        case 32: result = create(bitmap.bmWidth, bitmap.bmHeight, PixelFormat.BGRA8)
        default: fail UnsupportedFormatError{"unsupported bit depth"}
        }

        with var infos: BITMAPINFO
        {
            .bmiHeader.biSize        = #sizeof(BITMAPINFOHEADER)
            .bmiHeader.biWidth       = bitmap.bmWidth
            .bmiHeader.biHeight      = bitmap.bmHeight
            .bmiHeader.biPlanes      = 1
            .bmiHeader.biBitCount    = bitmap.bmBitsPixel
            .bmiHeader.biCompression = BI_RGB
        }

        // A row of a Windows bitmap ends at a multiple of 4 bytes. A row of an image has no padding.
        let stride = (cast(u64, result.rowStride) + 3) / 4 * 4
        var rows: Array!{u8}
        rows.resize(stride * cast(u64, result.height))
        #[Swag.Trusted("The system writes one row of this stride for each line of the bitmap, which 'rows' holds")]
        {
            let dc = GetDC(null)
            defer ReleaseDC(null, dc)
            try GetDIBits(dc, hbitmap, 0, cast(UINT, bitmap.bmHeight), rows.storage(), ref infos, cast(UINT, DIB_RGB_COLORS))
        }

        let pixels = result.pixels.toSlice()
        let length = cast(u64, result.rowStride)
        for y in cast(u64, result.height)
        {
            Slice.copy(pixels[y * length until (y + 1) * length], rows.toSlice()[y * stride until y * stride + length])
        }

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
        var hbmp:    HBITMAP
        #[Swag.Trusted("The system gives one address, that of a new block with one 32 bit word for each pixel")]
        {
            hbmp = try CreateDIBSection(null, ref bi, cast(UINT, DIB_RGB_COLORS), ref ppvBits, null, 0)
        }

        defer
        {
            #[Swag.Trusted("The bitmap was made above, and the icon has its own copy of it")]
            {
                catch DeleteObject(cast(HGDIOBJ, hbmp)) {}
            }
        }

        #[Swag.Trusted("The section has the width, the height and the 4 bytes for a pixel of 'dib'")]
        {
            Memory.copy(unwrap ppvBits, dib.pixels.storage(), dib.byteCount)
        }

        // CreateIconIndirect requires a non-null mask: for a 32-bit color icon the
        // alpha channel drives transparency, but the AND mask (hbmMask) must still
        // be supplied or the call fails and returns null. Reusing the color bitmap
        // as the mask is the standard trick for alpha icons.
        var ii: ICONINFO
        ii.fIcon    = TRUE
        ii.hbmMask  = hbmp
        ii.hbmColor = hbmp
        #[Swag.Trusted("The system copies the record and its bitmaps, and keeps no address")]
        {
            return try CreateIconIndirect(ref ii)
        }
    }

    // Creates an image from a Windows icon handle.
    func from(hicon: HICON)->Image fail
    {
        var result: #returntype
        var ii:     ICONINFO

        #[Swag.Trusted("The system writes one record, with two new bitmaps")]
        {
            try GetIconInfo(hicon, ref ii)
        }

        result = try fromBitmapHandle(ii.hbmColor)

        #[Swag.Trusted("The two bitmaps were made for this function, which deletes each one once")]
        {
            if ii.hbmMask != null
            {
                try DeleteObject(cast(HGDIOBJ, ii.hbmMask))
            }

            if ii.hbmColor != null
            {
                try DeleteObject(cast(HGDIOBJ, ii.hbmColor))
            }
        }

        return result
    }

    // Creates an image from a Windows bitmap handle.
    func from(hbitmap: HBITMAP)->Image fail => try fromBitmapHandle(hbitmap)
}
