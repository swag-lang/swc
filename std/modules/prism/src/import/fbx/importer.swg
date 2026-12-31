#global public
#global namespace Fbx

using Core, Core.Math

/*
Imports Autodesk FBX scenes, the built-in [[Prism.ISceneImporter]] for `.fbx` files.

Binary files, of either byte order, and ASCII files of versions 6.0 to 7.7 are read; an older
version reports `UnsupportedFormatError`. The two containers are told apart by content.

The importer reads the model hierarchy, with the pivots, offsets, extra rotations and rotation
orders of its transforms; polygon meshes with normals, tangents, colors and up to eight texture
coordinate sets; Lambert, Phong and common physically based materials; textures embedded in the
file or stored next to it; skins with up to sixteen joints per vertex; blend shapes, with their
shapes in between; cameras; and point, directional, spot and area lights. A mesh without normals takes
those of its smoothing groups or smooth edges. Of the levels of detail of a group, those the file
shows stay visible, or the first one.

A blend shape channel gives one morph target per shape, and its percentage weighs the two shapes
around it. Each animation stack becomes one clip that blends its layers by their weights, with curves
sampled where they are not straight and repeated outside their keys as the file says. The curves of
visibility, materials, lights and cameras animate the converted values of the scene, such as the
roughness a highlight becomes. NURBS surfaces become polygons, by the steps the file gives, with
coordinates along both directions; their trims, skins and blend shapes are left out. Line geometry
becomes lines of the mesh, and [[Prism.Scene.skippedPrimitives]] counts the NURBS curves left out.

No file states the size of an area light: its face, or the diameter of its sphere, is one unit of
the file, multiplied by the scale of its model. It lights a far surface in front of it like a point
light of the same intensity.

[[Prism.Scene.ignoredExtensions]] names what the scene cannot hold: volume lights, patches, the
textures laid over a first one, and those that feed a property no texture of a scene stands for,
such as `FBX DisplacementColor map`. It also names constraints, `LookAtProperty` targets, deformers
other than skins and blend shapes, the deformers of NURBS surfaces, and each texture that cannot be
read.

The scene is converted to meters and to a right-handed space with Y up by a root node, present
when the file uses another unit or other axes.

A cycle between models, an identifier used twice, or an index out of range reports
`InvalidFormatError`; a file beyond an [[Prism.ImportOptions]] limit reports `OverflowError`. A
connection to an object the file does not hold is ignored. A texture that is missing, unreadable or
outside the directory of the document leaves the material its scalar values. Curves whose
repetitions add more than four million keys to a scene report `OverflowError` too.
*/
struct Importer {}

impl ISceneImporter for Importer
{
    mtd impl format()->SceneFormat => {"Autodesk FBX", ".fbx"}

    mtd impl matches(head: [..] const u8)->bool => isBinary(head) or isAscii(head)

    mtd impl load(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
    {
        if bytes.count > options.maxInputBytes
        {
            fail limitError("FBX input exceeds the limit of %", Format.byteSize(options.maxInputBytes))
        }

        // Vertices are numbered with 32 bits, one value being reserved.
        let maxVertices = Math.min(options.maxVertices, cast(u64, Swag.U32.Max - 1))
        var scene       = try readScene(bytes, baseDirectory, options)

        // Loading textures stops early when cancelled, leaving the materials incomplete.
        try checkImportCancellation("FBX")
        scene.generateTangents()
        if scene.vertexCount() > maxVertices
        {
            fail limitError("FBX tangents exceed the limit of % output vertices", maxVertices)
        }

        return scene
    }
}

// Reads the document and builds its scene without tangents. The document is released on return,
// before they are generated.
private func readScene(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
{
    var document: Document
    if isBinary(bytes)
    {
        try parseBinary(bytes, ref document)
    }
    else
    {
        try parseAscii(bytes, ref document)
    }

    var graph = ObjectGraph{document: ref document}
    try graph.build()
    return try buildScene(ref graph, baseDirectory, options, bytes.count)
}

private func buildScene(graph: *const ObjectGraph, baseDirectory: maybe string, options: ImportOptions, loadedBytes: u64)->Scene fail
{
    // Vertices are numbered with 32 bits, one value being reserved.
    var limits = options
    limits.maxVertices = Math.min(options.maxVertices, cast(u64, Swag.U32.Max - 1))
    limits.maxIndices  = Math.min(options.maxIndices, cast(u64, Swag.U32.Max - 1))

    var scene:   Scene
    var decodes: ImageDecodes
    let images = ImageStore{graph: graph,
                            scene: ref scene,
                            baseDirectory: baseDirectory,
                            options: limits,
                            loadedBytes: loadedBytes,
                            decodes: ref decodes}
    var builder = SceneBuilder{graph: graph,
                               options: limits,
                               scene: ref scene,
                               space: SceneSpace.read(graph.document),
                               materials: {graph: graph, scene: ref scene, images: images},
                               budget: {limits.maxVertices, limits.maxIndices, limits.maxVertices}}
    try builder.run()
    if builder.models.isEmpty()
    {
        fail invalidError("FBX document contains no models")
    }

    if scene.meshes.isEmpty()
    {
        for ref object, index in graph.objects where object.kind == .Geometry
        {
            let class = graph.classOf(cast(u32, index))
            if class != "Mesh" and class != "NurbsSurface" and class != "Shape"
            {
                fail unsupportedError("FBX document holds only % geometry, which is not read", class)
            }
        }
    }

    scene.animations = try buildAnimations(ref builder)

    return scene
}
