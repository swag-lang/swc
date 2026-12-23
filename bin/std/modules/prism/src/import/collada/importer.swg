#global public
#global namespace Collada

using Core, Core.Math

/*
Imports COLLADA scenes, the built-in [[Prism.ISceneImporter]] for `.dae` files.

Documents of versions 1.4 and 1.5 are read, in UTF-8, UTF-16 or UTF-32, or in Latin-1 when their
declaration says so. The namespace of the root element tells them apart from other XML files.

The importer reads the node hierarchy, whose transform elements make one transform, with the nodes
that others instantiate; triangles, polygons with their holes, fans, strips and lines, with normals,
colors and up to eight texture coordinate sets; the common profile of effects, with the textures next
to the document or embedded in it, and the bump maps and double-sided surfaces that exporters add;
skins with up to sixteen joints per vertex; morph targets; cameras; and point, directional and spot
lights. A document without a scene shows every geometry of its libraries.

Each `animation_clip` becomes one clip, and the animations that no clip plays become another. The
curves of transforms, morph weights, colors, lights and cameras are read, stepped, straight or bent,
and sampled where the scene does not follow them along a straight line.

Exporters disagree on the direction of `transparent`: a still surface that would show nothing is
drawn opaque.

[[Prism.Scene.ignoredExtensions]] names what the scene cannot hold: ambient lights, reflective maps,
transparency maps read the other way round, splines, and references to other files.

The scene is converted to meters and to a right-handed space with Y up by a root node, present when
the file uses another unit or another up axis. A light that fades only with the square of the
distance takes the intensity it has at one meter; the others keep the brightness of their color.

An index out of range, a malformed number or a morph target that does not exist reports
`InvalidFormatError`; a file beyond an [[Prism.ImportOptions]] limit reports `OverflowError`. A
reference to an element the document does not hold is ignored, and a texture that is missing,
unreadable or outside the directory of the document leaves the material its scalar values.
*/
struct Importer {}

impl ISceneImporter for Importer
{
    mtd impl format()->SceneFormat => {"COLLADA", ".dae"}

    mtd impl matches(head: [..] const u8)->bool
    {
        let text = Obj.wideTextOf(head)
        return text.isEmpty() ? isCollada(head) : isCollada(text.toString())
    }

    mtd impl load(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
    {
        if bytes.count > options.maxInputBytes
        {
            fail limitError("COLLADA input exceeds the limit of % bytes", options.maxInputBytes)
        }

        let text = textOf(bytes)
        var document: Document
        try document.read(text.isEmpty() ? bytes : text.toString())
        if document.name(document.root()) != "COLLADA"
        {
            fail invalidError("COLLADA document has the root element <%>", shown(document.name(document.root())))
        }

        return try buildScene(ref document, baseDirectory, options, bytes.count)
    }
}

private func isCollada(head: [..] const u8)->bool => Utf8.contains(head, "<COLLADA") or Utf8.contains(head, ":COLLADA")

// Returns the document as UTF-8 when it uses another encoding, or an empty string when its bytes are
// read as they are.
private func textOf(bytes: [..] const u8)->String
{
    const MaxDeclaration = 256_u64
    let head = cast(string, bytes[until Math.min(bytes.count, MaxDeclaration)])
    let end  = Utf8.startsWith(head, "<?xml") ? Utf8.indexOf(head, "?>") : Swag.U64.Max
    if end != Swag.U64.Max
    {
        for name in ["iso-8859-1", "windows-1252"] where Utf8.indexOf(head[until end], name, 0, .Latin1NoCase) != Swag.U64.Max
        {
            return Text.decode(bytes, .Windows1252)
        }
    }

    return Obj.wideTextOf(bytes)
}

private func buildScene(document: *Document, baseDirectory: maybe string, options: ImportOptions, loadedBytes: u64)->Scene fail
{
    // Vertices are numbered with 32 bits, one value being reserved.
    var limits = options
    limits.maxVertices = Math.min(options.maxVertices, cast(u64, Swag.U32.Max - 1))
    limits.maxIndices  = Math.min(options.maxIndices, cast(u64, Swag.U32.Max - 1))

    var scene: Scene
    var budget  = Budget{limits.maxVertices, limits.maxIndices, limits.maxVertices}
    var builder = SceneBuilder{document: document,
                               options: limits,
                               scene: ref scene,
                               space: try DocumentSpace.read(document),
                               budget: ref budget,
                               geometry: {document: document, options: limits, budget: ref budget, scene: ref scene},
                               materials: {document: document,
                                           scene: ref scene,
                                           files: {baseDirectory: baseDirectory orelse ""},
                                           images: {options: limits, loadedBytes: loadedBytes},
                                           hasFiles: baseDirectory != null}}
    var motion = try AnimationSet.read(document)
    builder.animated = motion.owners()
    try builder.run()
    if scene.nodes.isEmpty()
    {
        fail invalidError("COLLADA document contains no nodes")
    }

    try motion.bake(ref builder)

    // Loading textures stops early when cancelled, leaving the materials incomplete.
    try checkImportCancellation("COLLADA")
    scene.generateTangents()
    var vertices = 0_u64
    for ref mesh in scene.meshes
    {
        for ref primitive in mesh.primitives
        {
            vertices += primitive.positions.count
        }
    }

    if vertices > limits.maxVertices
    {
        fail limitError("COLLADA tangents exceed the limit of % output vertices", limits.maxVertices)
    }

    return scene
}
