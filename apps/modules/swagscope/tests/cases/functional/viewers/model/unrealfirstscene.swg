#global private

using Core, Viewers.Model.Unreal

// Returns an editor package that places the engine cube at `place` centimeters, or nothing when it is
// negative. `kind` names the class of the component that places it.
func cubeActor(place: f32, kind = "StaticMeshComponent")->Array!{u8}
{
    let names: [?] string = ["None", kind, "/Engine/BasicShapes/Cube", "Cube", "StaticMesh", "ObjectProperty",
                   "RelativeLocation", "StructProperty", "Vector"]
    var body: Array!{u8}
    for word in [4_u32, 0, 5, 0, 4, 0]     // StaticMesh, an object reference of four bytes.
    {
        body.addLittleEndian(word)
    }

    body.add(0)
    body.addLittleEndian(-3_s32)
    for word in [6_u32, 0, 7, 0, 12, 0, 8, 0, 0, 0, 0, 0]     // RelativeLocation, a vector of twelve bytes.
    {
        body.addLittleEndian(word)
    }

    body.add(0)
    for value in [place, 0, 0]
    {
        body.addLittleEndian(cast #bit (u32, value))
    }

    body.addLittleEndian(0_u64)     // Property terminator.

    var bytes: Array!{u8}
    for field in [PackageSignature, 0xFFFF_FFF9_u32, 864, 522, 0, 0, 0, 0, 0]
    {
        bytes.addLittleEndian(field)
    }

    bytes.addLittleEndian(cast(u32, names.count))
    let nameOffset = bytes.count
    bytes.resize(bytes.count + 16)     // Name offset, localization ID and gatherable text.
    bytes.addLittleEndian(place < 0 ? 0_u32 : 1)
    let exportOffset = bytes.count
    bytes.resize(bytes.count + 4)
    bytes.addLittleEndian(3_u32)
    let importOffset = bytes.count
    bytes.resize(bytes.count + 4 + 20 + 16 + 16)     // Import offset, tables, package GUID and persistent GUID.
    bytes.resize(bytes.count + 4 + 28 + 20)          // Generations, engine versions, compression and registry.
    bytes.addLittleEndian(1_u64 << 20)

    Math.writeLittleEndian(bytes.toSlice(), nameOffset, cast(u32, bytes.count))
    for name in names
    {
        bytes.addLittleEndian(cast(u32, name.count + 1))
        bytes.add(cast([..] const u8, name))
        bytes.add(0)
        bytes.addLittleEndian(0_u32)     // Name hashes.
    }

    // The class, then the package of the mesh and the mesh itself.
    Math.writeLittleEndian(bytes.toSlice(), importOffset, cast(u32, bytes.count))
    const Outers = [0_s32, 0, -2]
    for outer, index in Outers
    {
        bytes.resize(bytes.count + 16)     // Class package and class name.
        bytes.addLittleEndian(outer)
        bytes.addLittleEndian(cast(u32, index + 1))
        bytes.resize(bytes.count + 4 + 8)     // Instance number and package name.
    }

    Math.writeLittleEndian(bytes.toSlice(), exportOffset, cast(u32, bytes.count))
    bytes.addLittleEndian(-1_s32)
    bytes.resize(bytes.count + 12)     // Super, template and outer indices.
    bytes.addLittleEndian(3_u32)
    bytes.resize(bytes.count + 8)     // Instance number and flags.
    bytes.addLittleEndian(body.count)
    let start = bytes.count
    bytes.resize(bytes.count + 8 + 12 + 16 + 12 + 20)
    Math.writeLittleEndian(bytes.toSlice(), start, bytes.count)
    bytes.add(body.toSlice())
    return #move bytes
}

struct FirstActors
{
    scene: OpenedScene
    calls: u32
}

// Loads `map` and keeps the first scene that the import hands over.
func loadFirst(map: string, first: *FirstActors)->OpenedScene
{
    return expect load(map, null, func|first|(opened)
    {
        first.scene = #move deref opened
        first.calls += 1
    })
}

// A map of many actors first hands over the scene of its first window, which changes nothing of the
// complete scene. A smaller map only returns its complete scene.
#test
{
    let root = Gui.Testing.tempFilePath("scope-ue-first-", "")
    defer catch Directory.delete(root, recurse: true)
    let actors = Path.combine(root, "Content", "__ExternalActors__", "Maps", "Large")
    let map    = Path.combine(root, "Content", "Maps", "Large.umap")
    expect Directory.create(Path.combine(root, "Content", "Maps"), recurse: true)
    expect Directory.create(actors, recurse: true)
    expect File.writeAllBytes(Path.combine(root, "Example.uproject"), cast([..] const u8, "{}"))
    expect File.writeAllBytes(map, cubeActor(-1).toSlice())
    for index in FirstSceneActors
    {
        let name = Format.toString("%.uasset", 10_000 + index)
        expect File.writeAllBytes(Path.combine(actors, name), cubeActor(cast(f32, index) * 100).toSlice())
    }

    var first: FirstActors
    let complete = loadFirst(map, ref first)
    let whole    = expect load(map)
    Swag.require(first.calls == 1 and first.scene.report.externalActors == ActorWindow)
    Swag.require(first.scene.scene.nodes.count == ActorWindow and first.scene.scene.roots.count == ActorWindow)
    Swag.require(complete.scene.nodes.count == FirstSceneActors and whole.scene.nodes.count == FirstSceneActors)
    Swag.require(complete.scene.meshes.count == whole.scene.meshes.count and complete.report.issues.count == whole.report.issues.count)
    for index in FirstSceneActors
    {
        let node = ref complete.scene.nodes[index]
        Swag.require(node.translation == whole.scene.nodes[index].translation and node.mesh == whole.scene.nodes[index].mesh)
        Swag.require(Math.abs(node.translation.x - cast(f32, index)) < 0.001 and node.mesh != Prism.NoMesh)
        if index < ActorWindow
        {
            let early = ref first.scene.scene.nodes[index]
            Swag.require(early.translation == node.translation and early.mesh == node.mesh)
        }
    }

    // One actor less, and the map is shown at once.
    expect File.delete(Path.combine(actors, "10000.uasset"))
    var none: FirstActors
    let smaller = loadFirst(map, ref none)
    Swag.require(none.calls == 0 and smaller.scene.nodes.count == FirstSceneActors - 1)
}

// A component the import cannot place is counted apart from the curves and surfaces left out.
#test
{
    let root = Gui.Testing.tempFilePath("scope-ue-omitted-", "")
    defer catch Directory.delete(root, recurse: true)
    let actors = Path.combine(root, "Content", "__ExternalActors__", "Maps", "Omitted")
    let map    = Path.combine(root, "Content", "Maps", "Omitted.umap")
    expect Directory.create(Path.combine(root, "Content", "Maps"), recurse: true)
    expect Directory.create(actors, recurse: true)
    expect File.writeAllBytes(Path.combine(root, "Example.uproject"), cast([..] const u8, "{}"))
    expect File.writeAllBytes(map, cubeActor(-1).toSlice())
    expect File.writeAllBytes(Path.combine(actors, "1.uasset"), cubeActor(0).toSlice())
    expect File.writeAllBytes(Path.combine(actors, "2.uasset"), cubeActor(100, "DecalComponent").toSlice())

    let opened = expect load(map)
    Swag.require(opened.omittedComponents == 1 and opened.scene.skippedPrimitives == 0)
}
