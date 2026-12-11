#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// A test format whose files start with `TRI!` and describe one triangle.
struct TriangleImporter {}

impl ISceneImporter for TriangleImporter
{
    mtd impl format()->SceneFormat => {"Triangle test format", ".tri"}

    mtd impl matches(head: [..] const u8)->bool => Utf8.startsWith(head, "TRI!")

    mtd impl load(_: [..] const u8, _: maybe string, _: ImportOptions)->Scene fail
    {
        let corners:   [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
        let indices:   [3] u32     = [0, 1, 2]
        var primitive: Primitive
        primitive.positions.add(corners)
        primitive.indices.add(indices)

        var mesh: Mesh
        mesh.primitives.add(#move primitive)

        var node: Node
        node.mesh = 0

        var result: #returntype
        result.meshes.add(#move mesh)
        result.nodes.add(#move node)
        result.roots.add(0)
        return result
    }
}

#test
{
    Swag.require(Scene.canLoad("model.glb"))
    Swag.require(Scene.canLoad("MODEL.GLTF"))
    Swag.require(not Scene.canLoad("model.tri"))
    Swag.require(not Scene.canLoad(""))

    Scene.registerImporter!{TriangleImporter}()
    Scene.registerImporter!{TriangleImporter}()
    Swag.require(Scene.canLoad("model.tri"))

    let formats = Scene.importableFormats()
    Swag.require(formats.count == 2)
    Swag.require(formats[0].matches("cube.glb"))
    Swag.require(formats[1].name == "Triangle test format")

    // The registry selects the custom importer by signature, whatever the extension.
    let scene = expect Scene.load(testFixturePath("triangle.tri"))
    Swag.require(scene.triangleCount() == 1)
    let renamed = expect Scene.decode("TRI!", "triangle.gltf")
    Swag.require(renamed.meshes.count == 1)

    var error: Swag.Error
    discard catch Scene.decode("unknown content", "model.unknown") into error
    Swag.require(Errors.message(error.value()) == "no matching 3D scene importer")
}
