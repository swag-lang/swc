#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux

using Core

// One font file installed on the machine, before anything is read from it.
struct InstalledFontFile
{
    path:  String     // Absolute path.
    title: String     // Full names of its faces joined by ` & `, or empty when the system does not list them.
}

// The installed fonts of the machine, read on demand, and the faces that cover missing characters.
//
// The platform supplies the files, the preferred families and the family substitutions. A titled file is
// read only when its title may name the wanted family, so an ordinary lookup opens a few files.
struct InstalledFonts
{
    pending:   Array!{InstalledFontFile}            // Files the catalog has not read.
    catalog:   FontCatalog                          // Faces of the files already read.
    preferred: Array!{String}                       // Families that answer a missing character first.
    faces:     HashTable!{u64, maybe *const TypeFace}     // Answers by character and style, misses included.
}

// Reports whether one of the full names in 'title' starts with a family name, as those of its faces do.
func installedTitleMayName(title, family: string)->bool
{
    for name in Tokenize.split(title, " & ")
    {
        if Utf8.startsWith(name, family, .UnicodeNoCase)
        {
            return true
        }
    }

    return false
}

impl InstalledFonts
{
    mtd setFiles(files: Array!{InstalledFontFile}, preferred: [..] const string)
    {
        .pending = files
        .catalog.clear()
        .preferred.clear()
        .faces.clear()
        for name in preferred
        {
            .preferred.add(String.from(name))
        }
    }

    // Reads the files that may hold 'family', or every file when it is empty. A file that cannot be read is
    // skipped for good.
    private mtd readFiles(family: string = "")
    {
        var added = 0_u32
        var index = 0_u64
        while index < .pending.count
        {
            let title = .pending[index].title.toString()
            if family.count and title.count and not installedTitleMayName(title, family)
            {
                index += 1
                continue
            }

            added += catch .catalog.appendNewFile(.pending[index].path.toString()) orelse 0
            .pending.removeAt(index)
        }

        if added
        {
            .catalog.sortFaces()
        }
    }

    // Reads every remaining file.
    mtd readAll() => .readFiles()

    // Returns the name under which the catalog holds a family, after reading what it takes to know, or an
    // empty name when the machine does not have it.
    mtd resolveFamily(family: string)->String
    {
        if not family.count
        {
            return {}
        }

        .readFiles(family)
        if .catalog.findFace(family)
        {
            return String.from(family)
        }

        // A name such as `MS Shell Dlg` belongs to no file: the system maps it to an installed family.
        let substitute = installedFontSubstitute(family)
        if not substitute.isEmpty()
        {
            .readFiles(substitute.toString())
            if .catalog.findFace(substitute.toString())
            {
                return substitute
            }
        }

        .readAll()
        if .catalog.findFace(family)
        {
            return String.from(family)
        }

        return {}
    }

    // Returns the first installed face that covers a character, or `null`.
    mtd findFallback(c: rune, style: FontFamilyStyle)->maybe *const TypeFace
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

        let result = .searchFallback(c, style)
        .faces.add(key, result)
        return result
    }

    private mtd searchFallback(c: rune, style: FontFamilyStyle)->maybe *const TypeFace
    {
        for ref family in .preferred
        {
            .readFiles(family.toString())
            if let face = .findFamily(family.toString(), c, style)
            {
                return face
            }
        }

        .readAll()
        let families = .catalog.familyNames()
        for ref family in families where not .preferred.contains(deref family)
        {
            if let face = .findFamily(family.toString(), c, style)
            {
                return face
            }
        }

        return null
    }

    private mtd findFamily(family: string, c: rune, style: FontFamilyStyle)->maybe *const TypeFace
    {
        let closest = .catalog.findFace(family, style)
        if not closest
        {
            return null
        }

        var first: maybe *const TypeFace
        catch { first = try closest.load() }
        if first and first.face.hasChar(c)
        {
            return first
        }

        // A different style in this family may cover a rune missing from its closest face.
        var result: maybe *const TypeFace
        var score = 0xFFFFFFFF_u32
        for ref candidate in .catalog.toSlice()
        {
            if candidate == closest or
               Utf8.compare(candidate.metadata.typographicFamilyName.toString(),
                            closest.metadata.typographicFamilyName.toString(),
                            .UnicodeNoCase) != 0
            {
                continue
            }

            let candidateScore = fontCatalogStyleScore(candidate, style)
            if candidateScore >= score
            {
                continue
            }

            let loaded = catch candidate.load() { continue }
            if loaded.face.hasChar(c)
            {
                result = loaded
                score  = candidateScore
            }
        }

        return result
    }
}

public impl FontCatalog
{
    // Reads every font installed on Windows or Linux into a fresh catalog.
    //
    // Windows supplies the files its registry declares for the machine and for the user, or those of
    // its font directory when it declares none. Linux searches `/usr/local/share/fonts`,
    // `/usr/share/fonts`, the user's XDG data directory followed by `fonts`, and `$HOME/.fonts` when
    // HOME is absolute. The XDG base follows [[Core.Env.realSpecialDirectory]] with `UserAppData`,
    // including its fallback rules. Fontconfig is not consulted.
    // Missing or unreadable directory trees and invalid font files are skipped. An empty
    // catalog means no readable supported faces were found. No process-wide snapshot is
    // retained; callers may keep their result.
    //
    // ```swag
    // let catalog = Pixel.FontCatalog.loadSystem()
    // let families = catalog.familyNames()
    // ```
    func loadSystem()->FontCatalog
    {
        var fonts: InstalledFonts
        fonts.setFiles(installedFontFiles(), InstalledFallbackFamilies)
        fonts.readAll()
        return fonts.catalog
    }
}
