#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux

using Core

// Whether the fonts installed on the machine answer lookups in this process.
// Names what `g_SystemFontAccess` holds.
private namespace SystemFontAccess
{
    const Undecided = 0_u32     // Decided at the first lookup from how the process was started.
    const Allowed   = 1_u32
    const Refused   = 2_u32
}

private var g_SystemFontAccess: Swag.AtomicValue!{u32}

// Describes one installed font face with owned names and file metadata.
public struct SystemFontFaceInfo
{
    public
    {
        name: String           // Typographic style name of the selected face.
        face: FontFileFace     // Owned file path, collection index, and style metadata.
    }
}

// Describes an installed font family and the closest installed face for each style.
//
// Descriptors own their metadata independently of the process-wide discovery snapshot.
// Several style slots may refer to the same physical face when a family has fewer styles.
public struct SystemFontFamilyInfo
{
    public
    {
        name:  String     // Typographic family name, or empty for an unsuccessful lookup.
        faces: [FontFamilyStyle.count] SystemFontFaceInfo     // Faces indexed by [[Pixel.FontFamilyStyle]].
    }
}

private var g_InstalledFontsLock:  Swag.Mutex
private var g_InstalledFonts:      InstalledFonts
private var g_InstalledFontsReady: bool

public impl FontFamily
{
    // Reports whether the fonts installed on the machine answer lookups in this process.
    //
    // They do in an application. A test run, started with the `swag.test` argument, begins
    // without them: what a test draws must not depend on the machine it runs on, so every
    // system lookup then answers as if no font were installed, including the glyph fallback of
    // [[Pixel.FontCache]]. Typefaces loaded from files or memory are never affected.
    func hasSystemFontAccess()->bool
    {
        if g_SystemFontAccess.load() == SystemFontAccess.Undecided
        {
            // A choice that another thread makes meanwhile stays.
            let access = Env.hasArgument("swag.test") ? SystemFontAccess.Refused : SystemFontAccess.Allowed
            discard g_SystemFontAccess.compareExchange(SystemFontAccess.Undecided, access)
        }

        return g_SystemFontAccess.load() == SystemFontAccess.Allowed
    }

    // Chooses whether the fonts installed on the machine answer lookups in this process.
    //
    // Only a test of the system font boundary itself turns them on, and turns them off again
    // when it ends. Typefaces already returned stay valid; lookups cached by a caller before
    // the change keep their earlier answer.
    //
    // ```swag
    // Pixel.FontFamily.setSystemFontAccess(true)
    // defer Pixel.FontFamily.setSystemFontAccess(false)
    // let names = Pixel.FontFamily.enumerateSystemFontNames()
    // ```
    func setSystemFontAccess(allowed: bool)
    {
        g_SystemFontAccess.store(allowed ? SystemFontAccess.Allowed : SystemFontAccess.Refused)
    }

    // Loads the closest installed face for a family name and style, or returns `null` if absent.
    //
    // Available on Windows and Linux. Missing bold or italic traits are synthesized on a
    // separate cached typeface; an ordinary file load and other styles remain unchanged.
    // Accepts typographic, legacy and localized family names, and on Windows the names that system
    // substitutes, such as `MS Shell Dlg`.
    // The result belongs to Pixel until module shutdown; never delete it. File, font, or
    // native loading failures are reported through `fail`. Invalid style values also fail.
    // Without [[Pixel.FontFamily.hasSystemFontAccess]] every family is absent.
    //
    // ```swag
    // var cache: Pixel.FontCache
    // if let face = try Pixel.FontFamily.createTypeFace("Example Sans", .Bold)
    // {
    //     let font = cache.createFont(face, 20)
    // }
    // ```
    func createTypeFace(fontFamily: string, style: FontFamilyStyle)->maybe *const TypeFace fail
    {
        if cast(u64, style) >= FontFamilyStyle.count
        {
            fail Errors.BadParameterError{}
        }

        if not hasSystemFontAccess()
        {
            return null
        }

        return try systemTypeFaceNative(fontFamily, style)
    }

    // Returns owned installed-family names without native font descriptors.
    //
    // Available on Windows and Linux. Names are the typographic ones, sorted by
    // their UTF-8 bytes. The array and strings belong to the caller; an empty array means no
    // installed families were discovered. The installed files are listed once per process. Without
    // [[Pixel.FontFamily.hasSystemFontAccess]] the array is empty.
    //
    // ```swag
    // for name in Pixel.FontFamily.enumerateSystemFontNames()
    // {
    //     Swag.print(name.toString(), "\n")
    // }
    // ```
    func enumerateSystemFontNames()->Array!{String}
    {
        if not hasSystemFontAccess()
        {
            return {}
        }

        var result = systemFontNamesNative()
        result.sort(func(a, b) => a <=> b)
        return result
    }
}

impl FontFamily
{
    // Caller holds g_InstalledFontsLock for both discovery and subsequent access.
    private func ensureInstalledFonts()
    {
        if not g_InstalledFontsReady
        {
            Memory.useProcessAllocator()
            g_InstalledFonts.setFiles(installedFontFiles(), InstalledFallbackFamilies)
            g_InstalledFontsReady = true
        }
    }

    // Returns owned descriptors for the installed font families in case-insensitive order.
    //
    // The installed files are those of [[Pixel.FontCatalog.loadSystem]], listed once per process:
    // a font installed or removed later is seen by the next process. Unreadable trees and
    // unsupported files are skipped; no readable faces produces an empty array. Each slot
    // selects the closest installed slant, width, and weight using [[Pixel.FontCatalog.findFace]].
    // Fontconfig aliases are not resolved.
    // Without [[Pixel.FontFamily.hasSystemFontAccess]] the array is empty.
    public func enumerateSystemFonts()->Array!{SystemFontFamilyInfo}
    {
        if not hasSystemFontAccess()
        {
            return {}
        }

        Sync.scopedLock(ref g_InstalledFontsLock)
        ensureInstalledFonts()
        g_InstalledFonts.readAll()
        var result: #returntype
        for ref face in g_InstalledFonts.catalog.toSlice()
        {
            if result.isEmpty() or Utf8.compare(result.back().name.toString(), face.metadata.typographicFamilyName.toString(), .UnicodeNoCase) != 0
            {
                result.add(SystemFontFamilyInfo{name: face.metadata.typographicFamilyName})
            }

            let family = result.backPtr()
            for i in FontFamilyStyle.count
            {
                let slot  = ref family.faces[i]
                let style = FontFamilyStyleValues[i]
                if slot.face.path.isEmpty() or fontCatalogStyleScore(face, style) < fontCatalogStyleScore(ref slot.face, style)
                {
                    slot.name = face.metadata.typographicStyleName
                    slot.face = deref face
                }
            }
        }

        return result
    }

    // Finds an installed family by typographic, legacy or localized name, ignoring case.
    //
    // On Windows, a name the system substitutes, such as `MS Shell Dlg`, answers with the family it
    // stands for. Uses the same discovery snapshot as [[Pixel.FontFamily.enumerateSystemFonts]]. Returns
    // an empty descriptor when absent, as every family is without
    // [[Pixel.FontFamily.hasSystemFontAccess]]; otherwise each slot owns its closest installed face.
    public func findSystemFont(fontFamily: string)->SystemFontFamilyInfo
    {
        if not hasSystemFontAccess()
        {
            return {}
        }

        Sync.scopedLock(ref g_InstalledFontsLock)
        ensureInstalledFonts()
        let family = g_InstalledFonts.resolveFamily(fontFamily)
        var result: #returntype
        for i in FontFamilyStyle.count
        {
            if let face = g_InstalledFonts.catalog.findFace(family.toString(), FontFamilyStyleValues[i])
            {
                if result.name.isEmpty()
                {
                    result.name = face.metadata.typographicFamilyName
                }

                result.faces[i] = SystemFontFaceInfo{face.metadata.typographicStyleName, deref face}
            }
        }

        return result
    }

    // Loads a process-cached typeface from an owned installed-family descriptor.
    //
    // Selects the requested slot, or the closest available face when that slot is empty.
    // Returns `null` for an empty descriptor. File and font decoding errors fail. Missing bold
    // and italic traits are synthesized without changing other cached styles. Never delete
    // the returned pointer; it remains valid until module shutdown. Invalid style values fail.
    public func createTypeFace(fontFamily: SystemFontFamilyInfo, style: FontFamilyStyle)->maybe *const TypeFace fail
    {
        if cast(u64, style) >= FontFamilyStyle.count
        {
            fail Errors.BadParameterError{}
        }

        var selected = fontFamily.faces[cast(u64, style)].face
        if selected.path.isEmpty()
        {
            var score = 0xFFFFFFFF_u32
            for ref slot in fontFamily.faces
            {
                if slot.face.path.isEmpty()
                {
                    continue
                }

                let candidate = fontCatalogStyleScore(ref slot.face, style)
                if candidate < score
                {
                    selected = slot.face
                    score    = candidate
                }
            }
        }

        if selected.path.isEmpty()
        {
            return null
        }

        return try TypeFace.loadStyledAt(selected.path.toString(), selected.faceIndex, style)
    }

    internal func systemTypeFaceNative(fontFamily: string, style: FontFamilyStyle)->maybe *const TypeFace fail
    {
        Sync.scopedLock(ref g_InstalledFontsLock)
        ensureInstalledFonts()
        let family = g_InstalledFonts.resolveFamily(fontFamily)
        let face   = g_InstalledFonts.catalog.findFace(family.toString(), style)
        if not face
        {
            return null
        }

        return try TypeFace.loadStyledAt(face.path.toString(), face.faceIndex, style)
    }

    internal func systemFontNamesNative()->Array!{String}
    {
        Sync.scopedLock(ref g_InstalledFontsLock)
        ensureInstalledFonts()
        g_InstalledFonts.readAll()
        return g_InstalledFonts.catalog.familyNames()
    }

    internal func findSystemFallback(c: rune, bold, italic: bool)->maybe *const TypeFace
    {
        if not isFontFallbackRune(c) or not hasSystemFontAccess()
        {
            return null
        }

        Sync.scopedLock(ref g_InstalledFontsLock)
        ensureInstalledFonts()
        let style = bold ? (italic ? FontFamilyStyle.BoldItalic : .Bold) : (italic ? FontFamilyStyle.Italic : .Regular)
        return g_InstalledFonts.findFallback(c, style)
    }
}
