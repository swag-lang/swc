#global namespace Obj

using Core, Core.Math

private func parse(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
{
    if bytes.count > options.maxInputBytes
    {
        fail limitError("OBJ input exceeds the limit of % bytes", options.maxInputBytes)
    }

    if options.maxNodes == 0
    {
        fail limitError("OBJ scene exceeds the limit of % nodes", options.maxNodes)
    }

    var document = try Document.read(bytes, baseDirectory, options)
    var scene: Scene
    scene.skippedPrimitives = document.curveCount
    if document.faces.isEmpty()
    {
        try addPointCloud(ref scene, ref document)
        return scene
    }

    // Points only show in a file without faces.
    scene.skippedPrimitives += document.pointCount
    document.publishMaterials(ref scene)

    // Loading the maps stops early when cancelled, leaving the materials incomplete.
    try checkImportCancellation("OBJ")
    var builder = MeshBuilder{document: ref document}
    try builder.build(ref scene)
    if scene.meshes.isEmpty()
    {
        fail invalidError("OBJ document has no face with an area")
    }

    try addTangents(ref scene, options)
    return scene
}

// Shows a file without faces by its points, or by all its vertices when it has none, as it often
// describes curves, which a scene cannot draw.
private func addPointCloud(scene: *Scene, document: *const Document) fail
{
    var cloud: Primitive
    if document.points.isEmpty() or document.curveCount
    {
        cloud.positions = document.positions
        cloud.colors    = document.colors
    }
    else
    {
        for index in document.points
        {
            cloud.positions.add(document.positions[index])
            if not document.colors.isEmpty()
            {
                cloud.colors.add(document.colors[index])
            }
        }
    }

    if cloud.positions.isEmpty()
    {
        fail invalidError("OBJ document has no face and no vertex")
    }

    var mesh: Mesh
    mesh.primitives.add(try markPoints(ref cloud, "OBJ", document.options))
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
struct Importer {}

impl ISceneImporter for Importer
{
    mtd impl format()->SceneFormat => {"Wavefront OBJ", ".obj"}

    // Text OBJ has no reliable byte signature; the registry selects it by extension.
    mtd impl matches(_: [..] const u8)->bool => false

    mtd impl load(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
        => try parse(bytes, baseDirectory, options)
}
