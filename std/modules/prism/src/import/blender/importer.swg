#global namespace Blender

using Core, Core.Errors

// Reads `.blend` files of Blender 2.48 to 5.3, plain or compressed with gzip or Zstandard, with the
// 12 byte header of 4.x and before or the 17 byte header of 5.0. Records are read through the schema
// each file carries, so a later schema reads while it keeps the names used here.
//
// What the file stores is imported, with the Subdivision Surface modifier and shape keys and armature
// deformation. Loose geometry and curves without a surface become marks. Other generated geometry is
// named in [[Prism.Scene.ignoredExtensions]]: apply the modifier, or convert the object to a mesh
// (Object > Convert > Mesh), then save.
struct Importer {}

impl ISceneImporter for Importer
{
    mtd impl format()->SceneFormat => {"Blender - Blender Scene", ".blend"}

    mtd impl matches(head: [..] const u8)->bool => Utf8.startsWith(head, Signature)

    mtd impl load(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
    {
        if bytes.count > options.maxInputBytes
        {
            fail limitError("Blender input exceeds the byte limit")
        }

        try checkImportCancellation("Blender")
        if bytes.count >= 4 and
           bytes[0] == 0x28 and
           bytes[1] == 0xB5 and
           bytes[2] == 0x2F and
           bytes[3] == 0xFD
        {
            let inflated = try Compress.Zstd.decompress(bytes, options.maxInputBytes)
            return try decode(inflated.toSlice(), bytes.count, baseDirectory, options)
        }

        if bytes.count >= 2 and bytes[0] == 0x1F and bytes[1] == 0x8B
        {
            var gzip: Compress.Gzip
            let inflated = try gzip.decompress(bytes, maxOutputSize: options.maxInputBytes)
            return try decode(inflated.toSlice(), bytes.count, baseDirectory, options)
        }

        return try decode(bytes, bytes.count, baseDirectory, options)
    }
}

private func decode(bytes: [..] const u8, sourceBytes: u64, baseDirectory: maybe string, options: ImportOptions)->Scene fail
{
    var document = Document{reader: {bytes: bytes}}
    try document.read()
    var notices: Scene
    var loadedBytes = sourceBytes
    try document.linkLibraries(baseDirectory, options, ref loadedBytes, ref notices)
    var builder = Builder{document: ref document, options: options, views: {document: ref document},
                          scene: #move notices,
                          animation: {document: ref document, options: options},
                          materialStore: {document: ref document, directory: baseDirectory,
                                          externalImages: {options: options, loadedBytes: loadedBytes}}}
    try builder.build()
    return #move builder.scene
}
