#global #[Swag.Proven(.BoundCheck)]
#global if #os == Swag.TargetOs.Windows

using Core, Win32, Win32.Gdi32

private var g_SystemFallbackLock: Swag.Mutex
private var g_SystemFallback:     SystemFontFallbackCache

impl FontFamily
{
    internal func classifySystemFontStyle(weight: LONG, italic: bool)->FontFamilyStyle
    {
        if italic
        {
            if weight >= FW_BOLD
            {
                return .BoldItalic
            }

            return .Italic
        }

        if weight != FW_DONTCARE and weight < FW_REGULAR
        {
            return .Light
        }

        if weight >= FW_BOLD
        {
            return .Bold
        }

        if weight >= FW_SEMIBOLD
        {
            return .SemiBold
        }

        return .Regular
    }
}

// Describes one Windows face discovered for a font-family style.
public struct SystemFontFaceInfo
{
    public
    {
        name: String       // Windows face name.
        face: LOGFONTW     // Native descriptor returned by GDI.
    }
}

// Describes a Windows font family and the native faces available for its style slots.
public struct SystemFontFamilyInfo
{
    public
    {
        name:  String     // Family name.
        faces: [FontFamilyStyle.count] SystemFontFaceInfo     // Face descriptor indexed by [[Pixel.FontFamilyStyle]].
    }
}

// Preferred families answer ordinary misses without enumerating every installed style.
// The process cache is protected by g_SystemFallbackLock; isolated caches need no shared state.
struct SystemFontFallbackCache
{
    faces:          HashTable!{u64, maybe *TypeFace}
    families:       Array!{SystemFontFamilyInfo}
    preferredReady: bool
    complete:       bool
}

impl SystemFontFallbackCache
{
    mtd find(c: rune, style: FontFamilyStyle)->maybe *TypeFace
    {
        if not isFontFallbackRune(c)
        {
            return null
        }

        let key = cast(u64, c) * FontFamilyStyle.count + cast(u64, style)
        if let found = .faces.tryFind(key)
        {
            return found.value
        }

        if not .preferredReady
        {
            // Start with general text and symbol families, then let every installed family
            // participate. A machine's optional script fonts do not need a hard-coded entry.
            for name in ["Segoe UI", "Segoe UI Symbol", "Cambria Math", "Segoe UI Emoji"]
            {
                let family = FontFamily.findSystemFont(name)
                if not family.name.isEmpty()
                {
                    .families.add(family)
                }
            }

            .preferredReady = true
        }

        var result = .findFace(c, style)
        if not result and not .complete
        {
            let first     = .families.count
            let installed = FontFamily.enumerateSystemFonts()
            for family in installed
            {
                .families.add(family)
            }

            .complete = true
            result    = .findFace(c, style, first)
        }

        .faces.add(key, result)
        return result
    }

    private mtd findFace(c: rune, style: FontFamilyStyle, first: u64 = 0)->maybe *TypeFace
    {
        for family in .families.toSlice()[first to]
        {
            let face = catch FontFamily.createTypeFace(family, style) orelse null
            if face and face.face.hasChar(c)
            {
                return face
            }
        }

        return null
    }
}

impl FontFamily
{
    // Keep discovery and misses shared across renderer caches. TrueType answers character
    // coverage; Windows supplies family names and font data only when they are needed.
    internal func findSystemFallback(c: rune, bold, italic: bool)->maybe *TypeFace
    {
        if not hasSystemFontAccess()
        {
            return null
        }

        var style = FontFamilyStyle.Regular
        if bold
        {
            if italic
            {
                style = FontFamilyStyle.BoldItalic
            }
            else
            {
                style = FontFamilyStyle.Bold
            }
        }
        else if italic
        {
            style = FontFamilyStyle.Italic
        }

        Sync.scopedLock(ref g_SystemFallbackLock)
        return g_SystemFallback.find(c, style)
    }

    #[Swag.CallingConvention(.C)]
    func enumSubFamily(fa: *const LOGFONTW, _: *const TEXTMETRICW, _: DWORD, lParam: LPARAM)->BOOL
    {
        let len = Utf16.lengthUntilZero(fa.lfFaceName)
        if not len
        {
            return TRUE
        }

        let x = Utf8.fromUtf16(Swag.makeSlice(ref fa.lfFaceName[0], len))

        let ret   = cast(*SystemFontFamilyInfo, cast #bit (u64, lParam))
        let style = classifySystemFontStyle(fa.lfWeight, fa.lfItalic != 0)
        let idx   = cast(u64, style)
        ret.faces[idx].name = x
        ret.faces[idx].face = deref fa
        return TRUE
    }

    #[Swag.CallingConvention(.C)]
    func enumFamily(fa: *const LOGFONTW, _: *const TEXTMETRICW, fontType: DWORD, lParam: LPARAM)->BOOL
    {
        if fontType & TRUETYPE_FONTTYPE
        {
            let len = Utf16.lengthUntilZero(fa.lfFaceName)
            if not len
            {
                return TRUE
            }

            let x = Utf8.fromUtf16(Swag.makeSlice(ref fa.lfFaceName[0], len))

            // Ignore vertical aliases, which Windows prefixes with `@`.
            if x[0] == '@'
            {
                return TRUE
            }

            // Already here ?
            let ret = cast(*Array!{SystemFontFamilyInfo}, cast #bit (u64, lParam))
            for here in deref ret
            {
                if here.name == x
                {
                    return TRUE
                }
            }

            var v: SystemFontFamilyInfo
            v.name = x

            let hdc = GetDC(null)
            defer ReleaseDC(null, hdc)
            EnumFontFamiliesExW(hdc, fa, ref enumSubFamily, cast #bit (LPARAM, cast(u64, ref v)), 0)

            ret.add(v)
        }

        return TRUE
    }

    internal func systemTypeFaceNative(fontFamily: string, style: FontFamilyStyle)->maybe *TypeFace fail
    {
        let family = findSystemFont(fontFamily)
        return try createTypeFace(family, style)
    }

    internal func systemFontNamesNative()->Array!{String}
    {
        var result: #returntype
        for family in enumerateSystemFonts()
        {
            result.add(family.name)
        }

        return result
    }

    // Returns the font families currently available from Windows.
    //
    // Without [[Pixel.FontFamily.hasSystemFontAccess]] the array is empty.
    public func enumerateSystemFonts()->Array!{SystemFontFamilyInfo}
    {
        var result: #returntype
        if not hasSystemFontAccess()
        {
            return result
        }

        let hdc = GetDC(null)
        defer ReleaseDC(null, hdc)

        var logFont: LOGFONTW
        logFont.lfCharSet = DEFAULT_CHARSET
        EnumFontFamiliesExW(hdc, ref logFont, ref enumFamily, cast #bit (LPARAM, cast(u64, ref result)), 0)

        result.sort(func(a, b) => a.name <=> b.name)
        return result
    }

    // Finds a Windows font family by name.
    //
    // Returns an empty descriptor when no matching family exists, as every family does without
    // [[Pixel.FontFamily.hasSystemFontAccess]].
    public func findSystemFont(fontFamily: string)->SystemFontFamilyInfo
    {
        if not hasSystemFontAccess()
        {
            return {}
        }

        let hdc = GetDC(null)
        defer ReleaseDC(null, hdc)

        var arr: Array!{SystemFontFamilyInfo}
        let v = Utf16.toZeroTerminated(fontFamily)
        EnumFontFamiliesW(hdc, v.buffer, ref enumFamily, cast #bit (LPARAM, cast(u64, ref arr)))

        if arr.isEmpty()
        {
            return {}
        }

        return arr[0]
    }

    // Creates a cached typeface for the requested descriptor and style.
    //
    // Falls back to the closest available style and returns `null` when the
    // descriptor contains no usable face. Invalid style values fail.
    public func createTypeFace(fontFamily: SystemFontFamilyInfo, style: FontFamilyStyle)->maybe *TypeFace fail
    {
        if cast(u64, style) >= FontFamilyStyle.count
        {
            fail Errors.BadParameterError{}
        }

        var logFont = fontFamily.faces[cast(u64, style)]
        if style == .Regular
        {
            if logFont.name.isEmpty()
            {
                logFont = fontFamily.faces[cast(u64, FontFamilyStyle.Bold)]
            }
        }
        else if style == .Bold
        {
            if logFont.name.isEmpty()
            {
                logFont = fontFamily.faces[cast(u64, FontFamilyStyle.Regular)]
            }
        }
        else if style == .Italic
        {
            if logFont.name.isEmpty()
            {
                logFont = fontFamily.faces[cast(u64, FontFamilyStyle.BoldItalic)]
            }

            if logFont.name.isEmpty()
            {
                logFont = fontFamily.faces[cast(u64, FontFamilyStyle.Regular)]
            }

            if logFont.name.isEmpty()
            {
                logFont = fontFamily.faces[cast(u64, FontFamilyStyle.Bold)]
            }
        }
        else if style == .BoldItalic
        {
            if logFont.name.isEmpty()
            {
                logFont = fontFamily.faces[cast(u64, FontFamilyStyle.Italic)]
            }

            if logFont.name.isEmpty()
            {
                logFont = fontFamily.faces[cast(u64, FontFamilyStyle.Bold)]
            }

            if logFont.name.isEmpty()
            {
                logFont = fontFamily.faces[cast(u64, FontFamilyStyle.Regular)]
            }
        }
        else if style == .Light
        {
            if logFont.name.isEmpty()
            {
                logFont = fontFamily.faces[cast(u64, FontFamilyStyle.Regular)]
            }
        }
        else if style == .SemiBold
        {
            if logFont.name.isEmpty()
            {
                logFont = fontFamily.faces[cast(u64, FontFamilyStyle.Bold)]
            }

            if logFont.name.isEmpty()
            {
                logFont = fontFamily.faces[cast(u64, FontFamilyStyle.Regular)]
            }
        }

        if logFont.name.isEmpty()
        {
            for i in FontFamilyStyle.count
            {
                logFont = fontFamily.faces[i]
                if not logFont.name.isEmpty()
                {
                    break
                }
            }

            if logFont.name.isEmpty()
            {
                return null
            }
        }

        let hf = try CreateFontIndirectW(logFont.face)
        defer catch DeleteObject(cast(HGDIOBJ, hf))

        let fontName = Format.toString("%_%", logFont.name, cast(u32, style))
        let typeFace = try TypeFace.createFromHfont(fontName, hf)

        if (style == .Italic or style == .BoldItalic) and not typeFace.isItalic()
        {
            typeFace.forceItalic = true
        }

        if (style == .Bold or style == .BoldItalic) and not typeFace.isBold()
        {
            typeFace.forceBold = true
        }

        return typeFace
    }
}
