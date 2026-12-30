#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#test
{
    let root = makeTempImagePath("-fallback")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    let primaryPath  = Path.combine(root, "a-primary.ttf")
    let symbolsPath  = Path.combine(root, "b-symbols.ttf")
    let primaryBytes = expect makeFallbackTestBytes(false)
    let symbolsBytes = expect makeFallbackTestBytes(true)
    discard expect File.writeAllBytes(primaryPath, primaryBytes.toSlice())
    discard expect File.writeAllBytes(symbolsPath, symbolsBytes.toSlice())

    // Its metadata is valid, but loading its outlines fails. It sorts before the usable faces.
    var invalid = primaryBytes
    let tables  = cast(u32, invalid[4]) << 8 | invalid[5]
    for table in tables
    {
        let offset = 12_u64 + table * 16
        let tag    = cast(u32, invalid[offset]) << 24 | cast(u32, invalid[offset + 1]) << 16 |
                     cast(u32, invalid[offset + 2]) << 8 | invalid[offset + 3]
        if tag == 0x676C7966 or tag == 0x6C6F6361
        {
            for byte in 4_u32
            {
                invalid[offset + byte] = 0
            }
        }
    }

    let invalidPath = Path.combine(root, "0-invalid.ttf")
    discard expect File.writeAllBytes(invalidPath, invalid.toSlice())
    var files: Array!{InstalledFontFile}
    for path in [invalidPath, primaryPath, symbolsPath]
    {
        files.add({path: path})
    }

    var cache: InstalledFonts
    cache.setFiles(files, ["Missing family", "Segoe UI"])
    for c in [0_rune, '\t'_rune, '\n'_rune, '\u009F'_rune, '\U0010FFFF'_rune]
    {
        Swag.require(cache.findFallback(c, .Regular) == null)
    }

    Swag.require(cache.faces.count == 0)
    let primary = cache.findFallback('A', .Regular)
    Swag.require(primary == (expect TypeFace.load(primaryPath)))
    let symbols = cache.findFallback('\u2192', .Regular)
    Swag.require(symbols == (expect TypeFace.load(symbolsPath)) and symbols != primary)
    Swag.require(cache.findFallback('\u2192', .Regular) == symbols and cache.faces.count == 2)
    Swag.require(cache.findFallback('\u0905', .Regular) == null and cache.faces.count == 3)
    Swag.require(cache.findFallback('\u0905', .Regular) == null and cache.faces.count == 3)
    files.clear()
    files.add({path: symbolsPath})
    var noPreferred: Array!{string}
    cache.setFiles(files, noPreferred.toSlice())
    Swag.require(cache.faces.count == 0 and cache.findFallback('A', .Regular) == symbols)
}

// Titles name the faces of a file: a lookup reads only the files that may hold the family.
#test
{
    Swag.require(installedTitleMayName("Cambria & Cambria Math", "cambria math"))
    Swag.require(installedTitleMayName("Segoe UI Bold Italic", "Segoe UI"))
    Swag.require(not installedTitleMayName("Segoe UI Bold", "Segoe UI Bold Italic"))
    Swag.require(not installedTitleMayName("Microsoft Segoe UI", "Segoe UI"))

    let regular = makeNamedFontFile("Lazy Sans", "Regular", "Lazy Sans", "Regular", 400)
    defer discard catch File.delete(regular)
    let light = makeNamedFontFile("Lazy Sans Light", "Regular", "Lazy Sans", "Light", 300)
    defer discard catch File.delete(light)
    let other = makeNamedFontFile("Other", "Regular", "Other", "Regular", 400, "別名")
    defer discard catch File.delete(other)
    var files: Array!{InstalledFontFile}
    files.add({path: regular, title: "Lazy Sans"})
    files.add({path: light, title: "Lazy Sans Light"})
    files.add({path: other, title: "Other"})
    files.add({path: "/missing-swag-installed-font.ttf", title: "Lazy Sans Bold"})

    var fonts: InstalledFonts
    fonts.setFiles(files, ["Lazy Sans"])
    let control = fonts.findFallback('\n'_rune, .Regular)
    Swag.require(control == null and fonts.pending.count == 4 and fonts.faces.count == 0)
    let face = fonts.findFallback('A'_rune, .Regular)
    Swag.require(face == (expect TypeFace.load(regular)))
    Swag.require(fonts.pending.count == 1 and fonts.catalog.toSlice().count == 2)
    Swag.require(fonts.resolveFamily("lazy sans light") == "lazy sans light" and fonts.pending.count == 1)
    Swag.require((unwrap fonts.catalog.findFace("Lazy Sans", .Light)).path == light)

    // A name no title shows reads everything once.
    Swag.require(fonts.resolveFamily("別名") == "別名" and fonts.pending.isEmpty())
    Swag.require(fonts.resolveFamily("Pixel missing family 6e2cbf11").isEmpty() and fonts.resolveFamily("").isEmpty())
}
