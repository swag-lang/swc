#global namespace Obj

using Core, Core.Math

private func parse(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
{
    if bytes.count > options.maxInputBytes
    {
        fail limitError("OBJ input exceeds the limit of %", Format.byteSize(options.maxInputBytes))
    }

    if options.maxNodes == 0
    {
        fail limitError("OBJ scene exceeds the limit of % nodes", options.maxNodes)
    }

    var document = try Document.read(bytes, baseDirectory, options)
    var scene: Scene
    scene.skippedPrimitives = document.curveCount
    if document.faces.isEmpty() and document.marks.isEmpty()
    {
        try addPointCloud(ref scene, ref document)
        return scene
    }

    document.publishMaterials(ref scene)

    // Loading the maps stops early when cancelled, leaving the materials incomplete.
    try checkImportCancellation("OBJ")
    scope
    {
        var builder = MeshBuilder{document: ref document}
        try builder.build(ref scene)
    }

    if scene.meshes.isEmpty()
    {
        fail invalidError("OBJ document has no face with an area, no point and no line")
    }

    // The primitives own their vertices: the faces need not sit beside the tangent generation.
    document.corners.free()
    document.faces.free()
    document.positions.free()
    document.colors.free()
    document.texCoords.free()
    document.normals.free()
    try addTangents(ref scene, options)
    return scene
}

// Shows a file that draws nothing by all its vertices, as it often describes a scan, or curves,
// which a scene cannot draw.
private func addPointCloud(scene: *Scene, document: *const Document) fail
{
    if document.positions.isEmpty()
    {
        fail invalidError("OBJ document has no face and no vertex")
    }

    var cloud: Primitive
    var mesh:  Mesh
    cloud.positions = document.positions
    cloud.colors    = document.colors
    try addCloud(ref mesh, #move cloud, "OBJ", document.options)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
}

// Generates the tangents the materials read, which can split vertices.
private func addTangents(scene: *Scene, options: ImportOptions) fail
{
    scene.generateTangents()
    var vertices = 0_u64
    for mesh in scene.meshes
    {
        for primitive in mesh.primitives
        {
            vertices += primitive.positions.count
        }
    }

    if vertices > options.maxVertices
    {
        fail limitError("OBJ tangents exceed the limit of % output vertices", options.maxVertices)
    }

    try checkImportCancellation("OBJ")
}

// Imports Wavefront OBJ geometry and its MTL materials.
//
// [[Prism.Scene.ignoredExtensions]] names each material library and texture that cannot be read, each
// material that no library describes, and the texture statements no material holds, such as `disp`.
struct Importer {}

impl ISceneImporter for Importer
{
    mtd impl format()->SceneFormat => {"Wavefront OBJ", ".obj"}

    // Text OBJ has no reliable byte signature; the registry selects it by extension.
    mtd impl matches(_: [..] const u8)->bool => false

    mtd impl load(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
        => try parse(bytes, baseDirectory, options)
}
