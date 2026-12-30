#global namespace Usd

using Core

// Extension of a package, whose files are named as in `model.usdz[textures/wood.png]`.
private const PackageExtension = ".usdz"

// Packages can hold packages. A path names a file through this many at most.
private const MaxPackageNesting = 16_u32

// Reports whether an asset path is absolute or names something else than a file, such as a URL.
func isExternalAsset(path: string)->bool
{
    if path.count == 0 or path[0] == '/' or path[0] == '\\'
    {
        return path.count != 0
    }

    for character in path
    {
        switch character
        {
        case ':': return true
        case '/', '\\', '[': return false
        default:  continue
        }
    }

    return false
}

// Returns the relative path `path` with `/` separators and without `.`, nor `..` except at its start.
private func normalizeAsset(path: string)->String
{
    var parts: Array!{string}
    var start = 0_u64
    for index in path.count + 1
    {
        if index != path.count and path[index] != '/' and path[index] != '\\'
        {
            continue
        }

        let part = path[start until index]
        start = index + 1
        if part == ".." and not parts.isEmpty() and parts.back() != ".."
        {
            parts.removeBack()
        }
        else if part.count != 0 and part != "."
        {
            parts.add(part)
        }
    }

    var result: #returntype
    for part, index in parts
    {
        if index != 0
        {
            result += "/"
        }

        result += part
    }

    return result
}

// A path split at the brackets of `outer.usdz[inner]`. A plain path is all in `outer`.
//
// Brackets are ordinary characters of a file name anywhere else.
private struct AssetPath
{
    outer:    string
    inner:    string
    isMember: bool     // Whether the path names a file of the package `outer`.
}

private func splitAsset(path: string)->AssetPath
{
    if Utf8.endsWith(path, "]")
    {
        for index in path.count where path[index] == '['
        {
            if Path.hasExtension(path[until index], PackageExtension)
            {
                return {path[until index], path[index + 1 until path.count - 1], true}
            }
        }
    }

    return {path, "", false}
}

// Returns the path, relative to the document, of the asset that the layer `anchor` names `path`.
//
// `anchor` is the identifier of the layer, itself relative to the document. Inside a package the
// asset is one of its files. An absolute path or a URL is returned as it is, for the source to
// refuse.
func anchorAsset(anchor, path: string)->String
{
    if path.count == 0 or isExternalAsset(path)
    {
        return path
    }

    let layer = splitAsset(anchor)
    if layer.isMember
    {
        return String.join(layer.outer, "[", anchorAsset(layer.inner, path), "]")
    }

    var directory = ""
    if not isExternalAsset(anchor)
    {
        for index in anchor.count where anchor[index] == '/' or anchor[index] == '\\'
        {
            directory = anchor[to index]
        }
    }

    let asset = splitAsset(path)
    let outer = normalizeAsset(String.join(directory, asset.outer))
    return asset.isMember ? String.join(outer, "[", asset.inner, "]") : outer
}

// Returns the file of `package` that the relative path `path` names, or an empty string.
//
// A path that is not relative to its layer is searched from the root of the package too.
private func findMember(package: *const Package, path: string)->String
{
    var member = normalizeAsset(path)
    while not package.lookup.contains(member)
    {
        let separator = Utf8.indexOf(member, '/')
        if separator == Swag.U64.Max or member.startsWith("..")
        {
            return {}
        }

        member.remove(0, separator + 1)
    }

    return member
}

// Returns the canonical spelling of the path `path` of the package `package`, empty when it names no file.
private func memberName(package: *const Package, path: string, depth: u32)->String
{
    if depth == MaxPackageNesting
    {
        return {}
    }

    let asset  = splitAsset(path)
    let member = findMember(package, asset.outer)
    if member.isEmpty() or not asset.isMember
    {
        return member
    }

    let content = unwrap package.find(member)
    let inner   = catch Package.open(content) orelse {}
    let name    = memberName(ref inner, asset.inner, depth + 1)
    return name.isEmpty() ? name : String.join(member, "[", name, "]")
}

// Returns the content of the file `path` of the package `package`, which can name nested packages.
//
// `name` is the path of the package, for messages.
private func readMember(package: *const Package, path, name: string, depth: u32)->Array!{u8} fail
{
    if depth == MaxPackageNesting
    {
        fail limitError("USD package \"%\" is nested in too many others", name)
    }

    let asset  = splitAsset(path)
    let member = findMember(package, asset.outer)
    if member.isEmpty()
    {
        fail invalidError("USD package \"%\" has no file \"%\"", name, path)
    }

    let found = try package.read(member)
    var result: #returntype
    if asset.isMember
    {
        let inner = try Package.open(unwrap found)
        result = try readMember(ref inner, asset.inner, asset.outer, depth + 1)
    }
    else
    {
        result.add(unwrap found)
    }

    return result
}

// A package kept open by the source that read it.
private struct OpenPackage
{
    path:    String
    bytes:   Array!{u8}
    package: Package     // Borrows `bytes`.
}

// Serves the files of one directory and below, and the files of the packages it holds.
#[Swag.NoCopy]
struct FileSource
{
    directory:    String
    hasDirectory: bool
    maxBytes:     u64     // Budget of the whole import.
    readBytes:    u64     // Part of it already used.
    packages:     Array!{OpenPackage}
}

impl FileSource
{
    // Serves the files of `directory`, or none at all when it is null.
    //
    // `readBytes` counts the bytes the import has read before, the document first of all.
    func create(directory: maybe string, maxBytes, readBytes: u64)->FileSource
    {
        return {directory: directory orelse "",
                hasDirectory: directory != null,
                maxBytes: maxBytes,
                readBytes: readBytes}
    }

    // Reads the file `path` of the directory within what is left of the budget.
    private mtd readFile(path: string)->Array!{u8} fail
    {
        var relative: String
        if isExternalAsset(path) or
           not Path.resolveContained(ref relative, path) or
           relative.isEmpty()
        {
            fail unsupportedError("USD asset \"%\" is not a file in the directory of the document", path)
        }

        if not .hasDirectory
        {
            fail unsupportedError("USD asset \"%\" is an external file, but the document has no directory", path)
        }

        let remaining = .maxBytes - Math.min(.maxBytes, .readBytes)
        let file      = Path.combine(.directory, relative)
        let bytes     = catch File.readAllBytes(file, remaining) as e
        {
            if e is Errors.OverflowError
            {
                fail limitError("USD input exceeds the limit of %", Format.byteSize(.maxBytes))
            }

            fail invalidError("USD asset \"%\" cannot be read: %", path, Errors.message(e))
        }

        .readBytes += bytes.count
        return bytes
    }

    // Returns the index of the open package `path`, reading it the first time.
    private mtd openPackage(path: string)->u64 fail
    {
        let name = normalizeAsset(path)
        for ref open, index in .packages where open.path == name
        {
            return index
        }

        var open: OpenPackage
        open.path    = name
        open.bytes   = try .readFile(path)
        open.package = try Package.open(open.bytes.toSlice())
        .packages.add(#move open)
        return .packages.count - 1
    }
}

impl IAssetSource for FileSource
{
    mtd impl read(path: string)->Array!{u8} fail
    {
        let asset = splitAsset(path)
        if not asset.isMember
        {
            return try .readFile(path)
        }

        let index = try .openPackage(asset.outer)
        return try readMember(ref .packages[index].package, asset.inner, asset.outer, 0)
    }
}

impl IAssetNaming for FileSource
{
    mtd impl resolveName(path: string)->String
    {
        let asset = splitAsset(path)
        if not asset.isMember
        {
            return path
        }

        // What cannot be opened keeps its path, and `read` says why.
        let index = catch .openPackage(asset.outer) orelse Swag.U64.Max
        if index == Swag.U64.Max
        {
            return path
        }

        let name = memberName(ref .packages[index].package, asset.inner, 0)
        return name.isEmpty() ? String.from(path) : String.join(.packages[index].path, "[", name, "]")
    }
}

impl IReadAhead for FileSource
{
    // A package stays open once read, so its files are not read ahead.
    mtd impl readAhead(path: string)->Array!{u8} fail
    {
        if splitAsset(path).isMember
        {
            fail unsupportedError("USD asset \"%\" cannot be read ahead", path)
        }

        let before = .readBytes
        defer .readBytes = before
        return try .readFile(path)
    }

    mtd impl useAhead(size: u64) fail
    {
        if size > .maxBytes - Math.min(.maxBytes, .readBytes)
        {
            fail limitError("USD input exceeds the limit of %", Format.byteSize(.maxBytes))
        }

        .readBytes += size
    }
}

// Serves the files of one package held in memory, for a document that is a package.
//
// The root layer of the document is `package.defaultLayer()`, whose path is also the identifier
// that [[Usd.compose]] needs to find the files next to it.
#[Swag.NoCopy]
struct PackageSource
{
    package: Package
}

impl PackageSource
{
    // Opens the package `bytes`, which must outlive the source.
    func open(bytes: [..] const u8)->PackageSource fail => {package: try Package.open(bytes)}
}

impl PackageSource
{
    private mtd readAsset(path: string)->Array!{u8} fail
    {
        if isExternalAsset(path)
        {
            fail unsupportedError("USD asset \"%\" is not a file of the package", path)
        }

        return try readMember(ref .package, path, "document", 0)
    }
}

impl IAssetSource for PackageSource
{
    mtd impl read(path: string)->Array!{u8} fail => try .readAsset(path)
}

impl IAssetNaming for PackageSource
{
    mtd impl resolveName(path: string)->String
    {
        let name = isExternalAsset(path) ? String{} : memberName(ref .package, path, 0)
        return name.isEmpty() ? String.from(path) : name
    }
}

impl IReadAhead for PackageSource
{
    mtd impl readAhead(path: string)->Array!{u8} fail => try .readAsset(path)

    // The package was counted as a whole.
    mtd impl useAhead(_: u64) fail {}
}
