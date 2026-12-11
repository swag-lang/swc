#global public
#global namespace Gltf

using Core

/*
Imports glTF 2.0 scenes, the built-in [[Prism.ISceneImporter]] for `.gltf` and `.glb` files.

A `.gltf` document is JSON whose buffers and images are `data:` URIs or files next to it. A `.glb`
file packs the same JSON and one binary chunk in a single container. The two are told apart by
content.

The importer reads the default scene, else the first scene, else every root node: the node
hierarchy with its transforms, triangle meshes with positions, normals and the first texture
coordinate set, metallic-roughness materials and their base color images, decoded with
[[Pixel.Image.decode]]. Primitives that are not triangle lists are skipped, as are extensions the
document only uses. A required extension or a sparse accessor reports `UnsupportedFormatError`;
an index or a byte range that does not hold, a cycle in the node graph, or a node with two parents
reports `InvalidFormatError`; a document beyond an [[Prism.ImportOptions]] limit reports
`OverflowError`. Every message names the faulty element, as in
`glTF accessor 3 reads past the end of buffer view 1`.

External files must name files inside the base directory: a URI with a scheme, a root or a `..`
segment is refused.
*/
struct Importer {}

impl ISceneImporter for Importer
{
    mtd impl format()->SceneFormat => {"glTF 2.0 - GL Transmission Format", ".gltf;.glb"}

    // A GLB container starts with its magic word. A JSON document opens an object and names
    // its `asset` early: exporters write it first, but only the head is searched.
    mtd impl matches(head: [..] const u8)->bool
    {
        if isGlb(head)
        {
            return true
        }

        for c, index in head where not Latin1.isSpace(c)
        {
            return c == '{' and Utf8.contains(head[index until head.count], "\"asset\"")
        }

        return false
    }

    mtd impl load(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
    {
        if bytes.count > options.maxInputBytes
        {
            fail limitError("glTF input exceeds the limit of % bytes", options.maxInputBytes)
        }

        var json = bytes
        var binaryChunk: maybe [..] const u8
        if isGlb(bytes)
        {
            let chunks = try readGlb(bytes)
            json        = chunks.json
            binaryChunk = chunks.binary
        }

        var decoder: Serialization.Decoder!{Serialization.Read.Json}
        let decoded = catch decoder.readAll!{Document}(json) as e
        {
            fail invalidError("glTF JSON is malformed: %", Errors.message(e))
        }

        with var parser: Parser
        {
            .document      = #move deref decoded
            .options       = options
            .baseDirectory = baseDirectory
            .binaryChunk   = binaryChunk
            .loadedBytes   = bytes.count
        }

        Memory.delete(decoded)
        return try parser.run()
    }
}
