using Core, TrueType

// One file-backed face in a [[Pixel.FontCatalog]].
//
// Owns its path and metadata; it does not retain file bytes or a loaded typeface.
public struct FontFileFace
{
    public
    {
        path:      String           // Absolute source path, without resolving symbolic links.
        faceIndex: u32              // Zero-based index within the file or collection.
        metadata:  FaceMetadata     // Owned names and normalized style properties.
    }
}

public impl FontFileFace
{
    // Loads this exact face into Pixel's process-wide typeface cache.
    //
    // The returned pointer remains valid until module shutdown and must not be deleted.
    // Reports file or font errors when the face has not already been cached.
    mtd const load()->*TypeFace fail => try TypeFace.loadAt(.path.toString(), .faceIndex)
}

// An owned snapshot of font-file metadata, independent of native font enumeration.
//
// Add files with [[Pixel.FontCatalog.addFile]], list families with
// [[Pixel.FontCatalog.familyNames]], then select a face with [[Pixel.FontCatalog.findFace]].
// File contents are read only when adding a new path; clear and rebuild to refresh the snapshot.
// Families use typographic names when present; legacy names remain available for lookup.
//
// ```swag
// var catalog: Pixel.FontCatalog
// discard try catalog.addFile("fonts/family.ttc")
// if let face = catalog.findFace("Example Sans", .Bold)
// {
//     let typeFace = try face.load()
// }
// ```
#[Swag.Opaque]
public struct FontCatalog
{
    private entries: Array!{FontFileFace}
}

private func compareFontCatalogFaces(a, b: FontFileFace)->s32
{
    let family = Utf8.compare(a.metadata.typographicFamilyName.toString(), b.metadata.typographicFamilyName.toString(), .UnicodeNoCase)
    if family != 0
    {
        return family
    }

    let spelling = a.metadata.typographicFamilyName <=> b.metadata.typographicFamilyName
    if spelling != 0
    {
        return spelling
    }

    let path = a.path <=> b.path
    if path != 0
    {
        return path
    }

    return a.faceIndex <=> b.faceIndex
}

internal func fontCatalogStyleScore(face: *const FontFileFace, style: FontFamilyStyle)->u32
{
    let italic     = (face.metadata.style & .Italic) != 0
    let wantItalic = style == .Italic or style == .BoldItalic
    var weight     = cast(s32, face.metadata.weight)
    if (face.metadata.style & .Bold) != 0
    {
        weight = Math.max(weight, 700)
    }

    var desired: s32
    switch style
    {
    case .Regular, .Italic:  desired = 400
    case .Bold, .BoldItalic: desired = 700
    case .Light:             desired = 300
    case .SemiBold:          desired = 600
    }

    let slant = italic == wantItalic ? 0_u32 : 1000000_u32
    let width = cast(u32, Math.abs(cast(s32, face.metadata.widthClass) - 5))
    return slant + width * 10000 + cast(u32, Math.abs(weight - desired))
}

public impl FontCatalog
{
    // Adds every face of an sfnt font or collection and returns the number added.
    //
    // Uses an absolute path and the target's path equality rules to suppress repeated paths;
    // returns zero for an existing path, without rereading it. Symbolic-link aliases remain
    // distinct. All metadata is parsed before the catalog changes: file or metadata errors
    // leave it intact. Adding a file invalidates previously borrowed face pointers and slices.
    mtd addFile(path: string)->u32 fail
    {
        let count = try .appendFileFaces(path)
        if count
        {
            .entries.sort(ref compareFontCatalogFaces)
        }

        return count
    }

    private mtd appendFileFaces(path: string)->u32 fail
    {
        let absolute = try Path.absolute(path)
        for ref entry in .entries where Path.equals(entry.path.toString(), absolute.toString())
        {
            return 0
        }

        let bytes = try File.readAllBytes(absolute.toString())
        let count = try Face.countFaces(bytes.toSlice())
        var pending: Array!{FontFileFace}
        for index in count
        {
            let metadata = try Face.metadataAt(bytes.toSlice(), index)
            pending.add({path: absolute, faceIndex: index, metadata: metadata})
        }

        .entries.add(pending.toSlice())
        return count
    }

    // Adds supported font files from a directory tree and returns the number of faces added.
    //
    // Searches `.ttf`, `.otf`, `.ttc`, and `.otc` files, ignoring extension case. Does not follow
    // child directory symbolic links. Unreadable or malformed font files are skipped independently;
    // use [[Pixel.FontCatalog.addFile]] when each file's failure must be reported. A directory
    // enumeration failure leaves this catalog unchanged. Repeated paths add no duplicate faces.
    mtd addDirectory(path: string)->u64 fail
    {
        let entries = try Directory.enumerate(path, {recurse: true, wantDirectories: false})
        var added   = 0_u64
        for ref entry in entries
        {
            let extension = Path.lowercaseExtension(entry.fullName)
            if extension != ".ttf" and
               extension != ".otf" and
               extension != ".ttc" and
               extension != ".otc"
            {
                continue
            }

            added += catch .appendFileFaces(entry.fullName) { continue }
        }

        if added
        {
            .entries.sort(ref compareFontCatalogFaces)
        }

        return added
    }

    // Removes all metadata and invalidates previously borrowed face pointers and slices.
    mtd clear() => .entries.clear()

    // Borrows all faces, sorted by family name, path, and collection index.
    //
    // The slice remains valid until this catalog is mutated or destroyed.
    mtd const toSlice()->[..] const FontFileFace => .entries.toSlice()

    // Returns owned family names in Unicode case-insensitive order.
    //
    // Case variants form one family; its bytewise-smallest spelling is returned.
    // Names are not Unicode-normalized, and the returned array outlives the catalog.
    mtd const familyNames()->Array!{String}
    {
        var result: #returntype
        for ref face in .entries
        {
            if not result.isEmpty() and
               Utf8.compare(result.back().toString(), face.metadata.typographicFamilyName.toString(), .UnicodeNoCase) == 0
            {
                continue
            }

            result.add(face.metadata.typographicFamilyName)
        }

        return result
    }

    // Borrows the closest available face of a family, or returns `null` if it is absent.
    //
    // Matches typographic family names with Unicode simple case folding. If no such family
    // exists, searches legacy family names instead. Prefers the requested slant, then
    // normal width, then the nearest weight (300 light, 400 regular, 600 semibold, 700 bold).
    // Ties follow the catalog's stable ordering, independently of insertion order. No synthetic
    // style is applied. The pointer remains valid until this catalog is mutated or destroyed.
    mtd const findFace(family: string, style = FontFamilyStyle.Regular)->maybe *const FontFileFace
    {
        var useTypographicName = false
        for ref face in .entries
        {
            if Utf8.compare(face.metadata.typographicFamilyName.toString(), family, .UnicodeNoCase) == 0
            {
                useTypographicName = true
                break
            }
        }

        var result: maybe *const FontFileFace
        var score = 0xFFFFFFFF_u32
        for ref face in .entries
        {
            let name = useTypographicName ? face.metadata.typographicFamilyName.toString() : face.metadata.familyName.toString()
            if Utf8.compare(name, family, .UnicodeNoCase) != 0
            {
                continue
            }

            let candidate = fontCatalogStyleScore(face, style)
            if candidate < score
            {
                result = face
                score  = candidate
            }
        }

        return result
    }
}
