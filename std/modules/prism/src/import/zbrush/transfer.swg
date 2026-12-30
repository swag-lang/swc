#global namespace ZBrush

using Core

private const ListName     = "GoZ_ObjectList.txt"
private const MaxListBytes = 1024_u64 * 1024

// Whether `path` names the object list of a GoZ transfer.
func isTransferList(path: string)->bool
{
    var start = path.count
    while start and path[start - 1] != '/' and path[start - 1] != '\\'
    {
        start -= 1
    }

    return Latin1.compare(path[start until], ListName, ignoreCase: true) == 0
}

// Reads every mesh that a GoZ object list names into one scene, one root node per object.
//
// Each line is the path of a transfer file without its `.GoZ` extension, usually one of the
// exporting machine. A part is looked for below the directory of the list, as `findReference` does,
// and its maps below its own. The vertices of the parts are in the space they share.
func loadTransfer(bytes: [..] const u8, directory: string, options: ImportOptions)->Scene fail
{
    if bytes.count > MaxListBytes
    {
        fail limitError("GoZ object list exceeds the limit of %", Format.byteSize(MaxListBytes))
    }

    var files = Obj.FileLocator{baseDirectory: String.from(directory)}
    var scene: Scene
    var loadedBytes = cast(u64, bytes.count)
    var vertices    = 0_u64
    var indices     = 0_u64
    var known: HashTable!{String, bool}
    var start = 0_u64
    for end in bytes.count + 1 where end == bytes.count or bytes[end] == '\n'
    {
        try checkImportCancellation("GoZ")
        var line = bytes[start until end]
        start = end + 1
        if line.count >= 3 and line[0] == 0xEF and line[1] == 0xBB and line[2] == 0xBF
        {
            line = line[3 until]
        }

        while line.count and line[line.count - 1] <= ' '
        {
            line = line[until line.count - 1]
        }

        while line.count and line[0] <= ' '
        {
            line = line[1 until]
        }

        if not line.count
        {
            continue
        }

        var name = Utf8.isValid(line) ? String.from(cast(string, line)) : Text.decode(line, .Windows1252)
        if Latin1.compare(Path.lowercaseExtension(name.toString()).toString(), ".goz", ignoreCase: true) != 0
        {
            name += ".GoZ"
        }

        files.sawAmbiguity = false
        let found = findReference(ref files, name.toString())
        if found.isEmpty()
        {
            scene.noteIgnored(Format.toString("GoZ object '%' that %",
                                              name,
                                              files.sawAmbiguity ? "matches several files that differ in case only" : "cannot be found"))
            continue
        }

        if known.contains(found)
        {
            scene.noteIgnored(Format.toString("GoZ object '%' listed more than once", name))
            continue
        }

        known.add(found, true)
        if scene.nodes.count >= options.maxNodes
        {
            fail limitError("GoZ scene exceeds the limit of % nodes", options.maxNodes)
        }

        let path   = files.fullPath(found.toString())
        let part   = try File.readAllBytes(path.toString(), options.maxInputBytes - loadedBytes)
        loadedBytes += part.count
        if part.count < Signature.count or part[until Signature.count] != cast([..] const u8, Signature)
        {
            fail invalidError("GoZ object '%' has an invalid binary header", name)
        }

        // The budgets cover the whole transfer.
        var remaining = options
        remaining.maxVertices = options.maxVertices - vertices
        remaining.maxIndices  = options.maxIndices - indices

        // Some maps add no file to defer, and the lists of the scene follow its images.
        if options.deferImageFiles
        {
            scene.imageFiles.resize(scene.images.count)
        }

        if options.textureCompression != .None
        {
            scene.compressedImages.resize(scene.images.count)
        }

        let document = try Document.read(part[Signature.count until])
        var builder  = MeshBuilder{document: ref document, options: remaining}
        try builder.addTo(ref scene, Path.directoryName(path.toString()) orelse directory, ref loadedBytes)
        for ref primitive in scene.meshes.backPtr().primitives
        {
            vertices += primitive.positions.count
            indices  += primitive.indices.count
        }
    }

    if scene.nodes.isEmpty()
    {
        fail invalidError("GoZ object list names no file of its directory")
    }

    return scene
}
