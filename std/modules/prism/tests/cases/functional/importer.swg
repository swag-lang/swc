#global private

using Core, Core.Math, Prism.Vulkan

// Returns a scene of `count` nodes that each place one triangle.
func triangles(count: u32)->Scene
{
    let corners:   [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    let indices:   [3] u32     = [0, 1, 2]
    var primitive: Primitive
    primitive.positions.add(corners)
    primitive.indices.add(indices)

    var mesh: Mesh
    mesh.primitives.add(#move primitive)

    var result: #returntype
    result.meshes.add(#move mesh)
    for index in count
    {
        result.nodes.add(Node{mesh: 0})
        result.roots.add(index)
    }

    return result
}

// A test format whose files start with `TRI!` and describe one triangle.
struct TriangleImporter {}

impl ISceneImporter for TriangleImporter
{
    mtd impl format()->SceneFormat => {"Triangle test format", ".tri"}

    mtd impl matches(head: [..] const u8)->bool => Utf8.startsWith(head, "TRI!")

    mtd impl load(_: [..] const u8, _: maybe string, _: ImportOptions)->Scene fail => triangles(1)
}

// A second test format with the same signature, whose files describe two triangles.
struct TwinImporter {}

impl ISceneImporter for TwinImporter
{
    mtd impl format()->SceneFormat => {"Twin triangle test format", ".twin"}

    mtd impl matches(head: [..] const u8)->bool => Utf8.startsWith(head, "TRI!")

    mtd impl load(_: [..] const u8, _: maybe string, _: ImportOptions)->Scene fail => triangles(2)
}

#test
{
    Swag.require(Scene.canLoad("model.glb"))
    Swag.require(Scene.canLoad("MODEL.GLTF"))
    Swag.require(Scene.canLoad("model.OBJ"))
    Swag.require(not Scene.canLoad("model.tri"))
    Swag.require(not Scene.canLoad(""))

    let initialCount = Scene.importableFormats().count
    Scene.registerImporter!{TriangleImporter}()
    Scene.registerImporter!{TriangleImporter}()
    Swag.require(Scene.canLoad("model.tri"))

    let formats = Scene.importableFormats()
    Swag.require(formats.count == initialCount + 1)
    Swag.require(formats[0].matches("cube.glb"))
    Swag.require(formats.back().name == "Triangle test format")

    // The registry selects the custom importer by signature, whatever the extension.
    let scene = expect Scene.load(testFixturePath("triangle.tri"))
    Swag.require(scene.triangleCount() == 1)
    let renamed = expect Scene.decode("TRI!", "triangle.gltf")
    Swag.require(renamed.meshes.count == 1)

    requireError(try Scene.decode("unknown content", "model.unknown"), message: "no matching 3D scene importer")

    // Content that no signature claims falls back to the importer of its extension.
    let fallback = expect Scene.decode("no signature", "model.tri")
    Swag.require(fallback.triangleCount() == 1)
    Swag.require(Utf8.startsWith(decodeNamedFailure("no signature", "model.gltf"), "glTF JSON is malformed: "))

    // A signature wins over the extension of another importer.
    let glb  = expect File.readAllBytes(testFixturePath("cube.glb"))
    let cube = expect Scene.decode(glb.toSlice(), "cube.tri")
    Swag.require(cube.triangleCount() == 12)

    // When two signatures match, the extension chooses between them, and nothing else can.
    Scene.registerImporter!{TwinImporter}()
    Swag.require(formats.count == initialCount + 1 and Scene.importableFormats().count == initialCount + 2)
    let twin = expect Scene.decode("TRI!", "model.twin")
    Swag.require(twin.triangleCount() == 2)
    let single = expect Scene.decode("TRI!", "model.tri")
    Swag.require(single.triangleCount() == 1)
    Swag.require(decodeNamedFailure("TRI!", "model.gltf") == "3D scene signature matches multiple registered importers")
    Swag.require(decodeNamedFailure("TRI!", "") == "3D scene signature matches multiple registered importers")
}

// Returns the message of the failure that decoding `content` named `fileName` reports.
func decodeNamedFailure(content: string, fileName: string)->String
{
    var error: Swag.Error
    discard catch Scene.decode(content, fileName) into error
    Swag.require(error.value() != null)
    return Errors.message(error.value())
}

// Only an extension of a registered format, matched without case, claims a file name.
#test
{
    Swag.require(Scene.canLoad("archive.tar.GLB"))
    Swag.require(Scene.canLoad("models/robot.gltf"))
    Swag.require(Scene.canLoad("avatar.vrm"))
    Swag.require(Scene.canLoad("sculpt.GOZ"))
    Swag.require(Scene.canLoad("model.MA"))
    Swag.require(Scene.canLoad("scene.BLEND"))
    Swag.require(not Scene.canLoad("sculpt.ztl"))
    Swag.require(not Scene.canLoad("project.zpr"))
    Swag.require(not Scene.canLoad("model.mb"))
    Swag.require(not Scene.canLoad("model.glb.bak"))
    Swag.require(not Scene.canLoad("model."))
    Swag.require(not Scene.canLoad("glb"))
    Swag.require(not Scene.canLoad("models.glb/robot"))

    let format = SceneFormat{"Test", ".gltf;.glb"}
    Swag.require(format.matchesExtension(".gltf") and format.matchesExtension(".glb"))
    Swag.require(not format.matchesExtension("glb"))
    Swag.require(not format.matchesExtension(".gl"))
    Swag.require(not format.matchesExtension(".gltf;"))
    Swag.require(not format.matchesExtension(""))
    Swag.require(not SceneFormat{"None", ""}.matchesExtension(".glb"))
    Swag.require(format.matches("Robot.GLTF") and not format.matches(""))

    let builtin = Scene.importableFormats()[0]
    Swag.require(builtin.name == "glTF 2.0 - GL Transmission Format" and builtin.extensions == ".gltf;.glb;.vrm")
}

// A file larger than the input limit is refused before it is read.
#test
{
    requireError(try Scene.load(testFixturePath("cube.gltf"), {maxInputBytes: 64}), Errors.OverflowError)
}

// One triangle in Wavefront OBJ.
const TriangleObj = "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n"

// Imports the glTF, GLB and OBJ fixtures, read whole or by range, and a file whose importer never
// looks at the cancellation. Returns how many fail with [[Prism.ImportCancelledError]].
func cancelledImports()->u32
{
    var result   = 0_u32
    let gltf     = testFixturePath("cube.gltf")
    let glb      = testFixturePath("cube.glb")
    let deferred = ImportOptions{deferMeshBuffers: true, deferImageFiles: true}
    for attempt in 5
    {
        var error: Swag.Error
        switch attempt
        {
        case 0:  discard catch Scene.load(gltf) into error
        case 1:  discard catch Scene.load(glb) into error
        case 2:  discard catch Scene.load(glb, deferred) into error
        case 3:  discard catch Scene.decode("TRI!", "triangle.tri") into error
        default: discard catch Scene.decode(TriangleObj, "triangle.obj") into error
        }

        if error.value() is ImportCancelledError
        {
            result += 1
        }
    }

    return result
}

// An import run by a cancelled task fails with `ImportCancelledError` whatever the format, and
// the same imports succeed when nothing cancels them.
#test
{
    if not Swag.workerCount()
    {
        reportSkippedCase()
        return
    }

    Scene.registerImporter!{TriangleImporter}()
    Swag.require(cancelledImports() == 0)
    Swag.require((expect Scene.decode(TriangleObj, "triangle.obj")).triangleCount() == 1)

    var started: Swag.AtomicFlag
    var task:    Swag.Task!{u32}
    task.submit(func|ref started|()->u32
    {
        discard started.raise()
        while not Swag.isCancelled()
        {
            Threading.Thread.sleep(1_ms)
        }

        return cancelledImports()
    })

    Threading.waitUntil("the cancellation worker starts", func|ref started|()->bool => started.isRaised())
    task.cancel()
    Swag.require((expect task.take()) == 5)
}
