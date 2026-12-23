#global if #os == Swag.TargetOs.Windows
#global private

using Core, Win32, Win32.Gdi32

// Every title Windows declares must lead to its file: a family missed there reads the whole machine.
#[Swag.TestTag("integration.fonts")]
#test
{
    let files = installedFontFiles()
    Swag.require(not files.isEmpty())
    let catalog = FontCatalog.loadSystem()
    let names   = catalog.familyNames()
    Swag.require(not names.isEmpty())
    var missed = 0_u32
    for ref name in names
    {
        var fonts: InstalledFonts
        fonts.setFiles(files, InstalledFallbackFamilies)
        Swag.require(fonts.resolveFamily(name.toString()) == deref name, name.toString())
        if fonts.pending.isEmpty() and files.count > 1
        {
            Swag.print("no title names ", name.toString(), "\n")
            missed += 1
        }
    }

    Swag.require(missed * 10 <= names.count)
}

// Collects the scalable families GDI enumerates, which other Windows applications offer.
#[Swag.CallingConvention(.C)]
func collectGdiFamily(font: *const LOGFONTW, _: *const TEXTMETRICW, fontType: DWORD, param: LPARAM)->BOOL
{
    let name = Utf8.fromUtf16(font.lfFaceName[until Utf16.lengthUntilZero(font.lfFaceName)])
    if (fontType & TRUETYPE_FONTTYPE) != 0 and not name.isEmpty() and name[0] != '@'
    {
        let families = cast(*Array!{String}, cast #bit (u64, param))
        if not families.contains(name)
        {
            families.add(name)
        }
    }

    return TRUE
}

// Every family another application offers must be found by the name it shows there.
#[Swag.TestTag("integration.fonts")]
#test
{
    var families: Array!{String}
    let hdc = GetDC(null)
    defer ReleaseDC(null, hdc)
    var all: LOGFONTW
    all.lfCharSet = DEFAULT_CHARSET
    EnumFontFamiliesExW(hdc, ref all, ref collectGdiFamily, cast #bit (LPARAM, cast(u64, ref families)), 0)
    Swag.require(not families.isEmpty())

    var fonts: InstalledFonts
    var watch: Time.Stopwatch
    watch.start()
    fonts.setFiles(installedFontFiles(), InstalledFallbackFamilies)
    let listed = watch.elapsedMicroseconds()
    fonts.readAll()
    Swag.print("installed fonts: ",
               fonts.catalog.toSlice().count,
               " faces, ",
               families.count,
               " GDI families, ",
               listed,
               " us to list, ",
               watch.elapsedMicroseconds(),
               " us to list and read\n")
    var missing: String
    for ref family in families where fonts.resolveFamily(family.toString()).isEmpty()
    {
        missing += family.toString()
        missing += "; "
    }

    Swag.require(missing.isEmpty(), missing.toString())
}

// Windows maps names such as this one to an installed family.
#[Swag.TestTag("integration.fonts")]
#test
{
    FontFamily.setSystemFontAccess(true)
    defer FontFamily.setSystemFontAccess(false)
    let substitute = installedFontSubstitute("MS Shell Dlg")
    Swag.require(not substitute.isEmpty() and installedFontSubstitute("Pixel missing family 6e2cbf11").isEmpty())
    let family = FontFamily.findSystemFont("MS Shell Dlg")
    Swag.require(family.name == FontFamily.findSystemFont(substitute.toString()).name)
}
