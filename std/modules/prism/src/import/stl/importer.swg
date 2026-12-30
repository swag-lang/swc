#global namespace Stl

using Core, Core.Math

// Bytes read to tell a text file from a binary one.
private const TextHeadBytes = 4096_u64

func invalidError(format: string, values: ...)->Errors.InvalidFormatError
    where result from nothing
        => Errors.InvalidFormatError{Errors.mkString(Format.toString(format, values))}

func limitError(format: string, values: ...)->Errors.OverflowError
    where result from nothing
        => Errors.OverflowError{Errors.mkString(Format.toString(format, values))}

// Reports whether `head` holds only text: no control byte but white space. Bytes above ASCII are
// accepted, since solid names come in any encoding. The facet count of a binary file always holds
// a zero byte below 16 million facets, whatever its header says.
private func isText(head: [..] const u8)->bool
{
    for c in head where c < ' ' and (c < '\t' or c > '\r')
    {
        return false
    }

    return true
}

private func parse(bytes: [..] const u8, options: ImportOptions)->Scene fail
{
    if bytes.count > options.maxInputBytes
    {
        fail limitError("STL input exceeds the limit of %", Format.byteSize(options.maxInputBytes))
    }

    // Some binary headers begin with `solid`, so a size that agrees with the declared facet count
    // decides before the text does.
    if isBinaryOfDeclaredSize(bytes)
    {
        return try parseBinary(bytes, options)
    }

    // Padding after the end of a short text would read as binary content.
    var end = bytes.count
    while end > 0 and bytes[end - 1] <= ' '
    {
        end -= 1
    }

    let head = bytes[until Math.min(end, TextHeadBytes)]
    if isText(head)
    {
        var reader  = Reader.open(head)
        let keyword = reader.keyword()
        if keyword == .Solid or keyword == .Facet
        {
            return try parseText(bytes, options)
        }

        fail invalidError("STL file is neither a binary STL of the declared size nor a text STL")
    }

    return try parseBinary(bytes, options)
}

// Imports binary and ASCII STL triangle meshes.
//
// Every facet gives three vertices of its own that share the facet normal. Each `solid` of a text
// file becomes one mesh placed by one node, both named after it. The facet colors that VisCAM,
// SolidView and Magics store in binary files become vertex colors. The `color` lines some exporters
// write in text files are not read, and [[Prism.Scene.ignoredExtensions]] says so.
struct Importer {}

impl ISceneImporter for Importer
{
    mtd impl format()->SceneFormat => {"STL - Stereolithography", ".stl"}

    // Claims a text STL whose first solid starts with a facet. Binary STL has no signature: the
    // registry selects it by extension.
    mtd impl matches(head: [..] const u8)->bool
    {
        if not isText(head)
        {
            return false
        }

        var reader = Reader.open(head)
        if reader.keyword() != .Solid
        {
            return false
        }

        discard reader.takeName()
        reader.advance()
        if reader.keyword() != .Facet
        {
            return false
        }

        reader.advance()
        return reader.keyword() == .Normal or reader.keyword() == .Outer
    }

    mtd impl load(bytes: [..] const u8, _: maybe string, options: ImportOptions)->Scene fail
        => try parse(bytes, options)
}
