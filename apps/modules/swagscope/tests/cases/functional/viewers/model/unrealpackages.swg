#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gui, Viewers.Model.Unreal

#test
{
    let root = Testing.tempFilePath("scope-unreal-engine-", "")
    let game = Path.combine(root, "Room", "Content")
    let engine = Path.combine(root, "Epic Games", "UE_5.9", "Engine")
    let content = Path.combine(engine, "Content")
    expect Directory.create(game, recurse: true)
    defer catch Directory.delete(root, recurse: true)
    expect Directory.create(content, recurse: true)
    expect Directory.create(Path.combine(engine, "Build"))
    let project = Path.combine(root, "Room", "Room.uproject")
    let version = Path.combine(engine, "Build", "Build.version")
    discard expect File.writeAllText(project, "{\"EngineAssociation\":\"5.9\",\"Modules\":[]}")
    discard expect File.writeAllText(version, "{\"MajorVersion\":5,\"MinorVersion\":8}")
    Swag.require((expect installedEngineContent(game, root)).isEmpty())
    discard expect File.writeAllText(version, "{\"MajorVersion\":5,\"MinorVersion\":9,\"PatchVersion\":1}")
    Swag.require((expect installedEngineContent(game, root)) == content)
    discard expect File.writeAllText(Path.combine(root, "Room", "Other.uproject"), "{}")
    Swag.require((expect installedEngineContent(game, root)).isEmpty())
}

#test
{
    let root = Testing.tempFilePath("scope-unreal-mounts-", "")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    discard expect File.writeAllText(Path.combine(root, "Example.uproject"), "{}")

    let plugins = Path.combine(root, "Plugins")
    let first   = Path.combine(plugins, "GameFeatures", "Example")
    let second  = Path.combine(plugins, "Marketplace", "Shared")
    let game    = Path.combine(root, "Content")
    expect Directory.create(Path.combine(game, "Meshes"), recurse: true)
    expect Directory.create(Path.combine(first, "Content", "Maps"), recurse: true)
    expect Directory.create(Path.combine(second, "Content", "Materials"), recurse: true)
    discard expect File.writeAllText(Path.combine(first, "Example.uplugin"), "{}")
    discard expect File.writeAllText(Path.combine(second, "Shared.uplugin"), "{}")

    var mounts = expect ProjectMounts.open(Path.combine(first, "Content", "Maps"), project: false)
    let ownMap = expect projectAsset(ref mounts, "/Example/Maps/Room", extension: "umap")
    let mesh   = expect projectAsset(ref mounts, "/Game/Meshes/Chair")
    let paint  = expect projectAsset(ref mounts, "/Shared/Materials/Paint")
    Swag.require(ownMap == Path.combine(first, "Content", "Maps", "Room.umap"))
    Swag.require(mesh == Path.combine(game, "Meshes", "Chair.uasset"))
    Swag.require(paint == Path.combine(second, "Content", "Materials", "Paint.uasset"))
}

#test
{
    let root = Path.combine("ExampleProject", "Content")
    var mounts = ProjectMounts{game: root}
    let asset = expect projectAsset(ref mounts, "/Game/Geometry/Block")
    Swag.require(asset == Path.combine(root, "Geometry", "Block.uasset"))

    for path in ["/Game/", "/Game/../Sidecar", "/Game/.. /Sidecar", "/Game//Sidecar",
                 "/Game/Folder\\Sidecar", "/Game/C:Sidecar", "/Game/Folder?/Sidecar", "/../Sidecar"]
    {
        var rejected = false
        catch
        {
            discard try projectAsset(ref mounts, path)
        }
        {
            rejected = true
        }

        Swag.require(rejected)
    }
}

#test
{
    let cube  = stockMesh("/Engine/BasicShapes/Cube")
    let plane = stockMesh("/Engine/BasicShapes/Plane")
    let floor = stockMesh("/Engine/MapTemplates/SM_Template_Map_Floor")
    Swag.require(cube.primitives.count == 1 and cube.primitives[0].triangleCount() == 12)
    Swag.require(cube.bounds().min == Vector3{-0.5, -0.5, -0.5})
    Swag.require(cube.bounds().max == Vector3{0.5, 0.5, 0.5})
    Swag.require(plane.primitives[0].normals[0] == Vector3{0, 1, 0})
    Swag.require(floor.bounds().min == Vector3{-5, -0.5, -5})
    Swag.require(floor.bounds().max == Vector3{5, 0, 5})
    for asset, kind in ["/Engine/BasicShapes/Cylinder", "/Engine/BasicShapes/Cone"]
    {
        let mesh = stockMesh(asset)
        let part = ref mesh.primitives[0]
        Swag.require(mesh.bounds().min == Vector3{-0.5, -0.5, -0.5})
        Swag.require(mesh.bounds().max == Vector3{0.5, 0.5, 0.5})
        Swag.require(part.triangleCount() == (kind == 0 ? 128 : 64))
        Swag.require(part.positions.count == part.normals.count and part.positions.count == part.texCoordSets[0].count)
        for corner in part.triangleCount()
        {
            let a = part.indices[corner * 3]
            let b = part.indices[corner * 3 + 1]
            let c = part.indices[corner * 3 + 2]
            let winding = (part.positions[b] - part.positions[a]).cross(part.positions[c] - part.positions[a])
            Swag.require(winding.dot(part.normals[a]) > 0)
        }
    }
    Swag.require(stockMesh("/Game/Cube").primitives.isEmpty())
    Swag.require(stockMesh("/Engine/EngineSky/SM_SkySphere").primitives.isEmpty())
}

#test
{
    var package: Package
    package.path = "Content/Props/Old.uasset"
    for name in ["None", "ObjectRedirector", "Old", "/Game/Meshes/New", "New"]
    {
        package.names.add(String.from(name))
    }

    package.imports.add([{nameIndex: 1}, {nameIndex: 3}, {outer: -2, nameIndex: 4}])
    for version in [0_u32, 1012]
    {
        package.version = version
        package.data.clear()
        if version
        {
            package.data.add(0)     // UObject property serialization flags.
        }

        package.data.addLittleEndian(0_u64)   // Property terminator.
        package.data.addLittleEndian(0_u32)   // No UObject GUID.
        package.data.addLittleEndian(-3_s32)
        package.exports.clear()
        package.exports.add({classIndex: -1, nameIndex: 2, size: package.data.count})
        let destination = expect package.assetRedirect()
        Swag.require(destination == "/Game/Meshes/New")

        // A redirector for a different object in the same file cannot replace the package asset.
        package.path = "Content/Props/Other.uasset"
        let unrelated = expect package.assetRedirect()
        Swag.require(unrelated.isEmpty())
        package.path = "Content/Props/Old.uasset"

        Math.writeLittleEndian(package.data.toSlice(), package.data.count - 4, 0_s32)
        requireError(try package.assetRedirect())
    }
}

func editorPackageWithMeshImport(version: u32, ue5Version = 0_u32)->Array!{u8}
{
    const names = ["/Engine/BasicShapes/Cube", "Cube"]
    var bytes: Array!{u8}
    for field in [PackageSignature, ue5Version ? 0xFFFF_FFF8_u32 : 0xFFFF_FFF9_u32, 864, version]
    {
        bytes.addLittleEndian(field)
    }

    if ue5Version
    {
        bytes.addLittleEndian(ue5Version)
    }

    // Licensee and custom versions, header size, folder name and package flags.
    bytes.resize(bytes.count + 20)
    bytes.addLittleEndian(cast(u32, names.count))
    let nameOffset = bytes.count
    bytes.resize(bytes.count + 16)     // Name offset, localization ID and gatherable text.
    bytes.resize(bytes.count + 8)      // Export count and offset.
    bytes.addLittleEndian(2_u32)
    let importOffset = bytes.count
    bytes.resize(bytes.count + 4)
    bytes.resize(bytes.count + 20)     // Dependency and reference table offsets.
    bytes.resize(bytes.count + 16)     // Package GUID.
    if version >= 518
    {
        bytes.resize(bytes.count + 16)     // Persistent GUID.
        if version < 520
        {
            // UE 4.25 writes an additional owner GUID.
            for value in [31_u32, 41, 59, 26]
            {
                bytes.addLittleEndian(value)
            }
        }
    }

    bytes.resize(bytes.count + 4 + 28)     // Generation count and the two engine versions.
    bytes.resize(bytes.count + 20)         // Compression, package source, cook list and asset registry.
    bytes.addLittleEndian(4096_u64)

    Math.writeLittleEndian(bytes.toSlice(), nameOffset, cast(u32, bytes.count))
    for name in names
    {
        bytes.addLittleEndian(cast(u32, name.count + 1))
        bytes.add(cast([..] const u8, name))
        bytes.add(0)
        bytes.addLittleEndian(0_u32)     // Name hashes.
    }

    Math.writeLittleEndian(bytes.toSlice(), importOffset, cast(u32, bytes.count))
    for index in names.count
    {
        bytes.resize(bytes.count + 16)     // Class package and class name.
        bytes.addLittleEndian(-cast(s32, index))
        bytes.addLittleEndian(cast(u32, index))
        bytes.addLittleEndian(0_u32)     // Name instance number.
        if version >= 520
        {
            bytes.addLittleEndian(0_u64)     // Non-outer package name.
        }

        if ue5Version >= 1003
        {
            bytes.addLittleEndian(0_u32)     // Optional import flag.
        }
    }

    return #move bytes
}

#test
{
    let package = expect Package.decode(editorPackageWithMeshImport(522, ue5Version: 1003))
    Swag.require(package.version == 1003 and package.bulkStart == 4096)
    Swag.require(package.importPath(-2) == "/Engine/BasicShapes/Cube")
}

#test
{
    for version in [522_u32, 520, 519, 518, 517, 516]
    {
        let package = expect Package.decode(editorPackageWithMeshImport(version))
        Swag.require(package.bulkStart == 4096)
        Swag.require(package.imports.count == 2)
        Swag.require(package.className({classIndex: -2}) == "Cube")
        Swag.require(package.importPath(-2) == "/Engine/BasicShapes/Cube")
    }
}

#test
{
    var payload: Array!{u8}
    let elements = [3_u32, 0b111,     // Vertices.
                    3, 0b111, 0, 1, 2,     // Vertex instances.
                    4, 0b1101, 0, 1, 1, 2, 2, 0,     // Three live edges across four slots.
                    1, 0b1, 1, 0, 0,       // Polygon with one triangle.
                    1, 0b1,                // Polygon group.
                    3, 1, 9]               // One vertex attribute with a nine-byte name.
    for field in elements
    {
        payload.addLittleEndian(field)
    }

    payload.add(cast([..] const u8, "Position"))
    payload.add(0)
    for field in [1_u32, 3, 1, 12, 3]     // Vector3, three elements, one channel, stride and size.
    {
        payload.addLittleEndian(field)
    }

    for value in [0_f32, 0, 0, 100, 0, 0, 0, 100, 0]
    {
        payload.addLittleEndian(cast #bit(u32, value))
    }

    payload.resize(payload.count + 16)     // Default position and attribute flags.
    for field in [3_u32, 0, 4, 0, 1, 0, 1, 0,     // Four empty attribute sets.
                  1, 0b1, 0, 1, 2, 0]     // Triangle and its polygon.
    {
        payload.addLittleEndian(field)
    }

    var package: Package
    package.names.add(String.from("None"))
    package.names.add(String.from("Triangle"))

    // Property terminator, GUID flag, strip and cook flags, references, CRC, GUID and sockets.
    package.data.resize(54)
    package.data.addLittleEndian(1_u32)     // LOD 0 source mesh is present.
    package.data.addLittleEndian(0_u32)     // Inline, uncompressed bulk payload.
    package.data.addLittleEndian(cast(u32, payload.count))
    package.data.addLittleEndian(cast(u32, payload.count))
    package.data.addLittleEndian(0_u64)
    package.data.add(payload.toSlice())
    package.exports.add({nameIndex: 1, size: package.data.count})

    let mesh = expect readMesh(ref package, 0)
    Swag.require(mesh.mesh.primitives.count == 1)
    Swag.require(mesh.mesh.primitives[0].triangleCount() == 1)
    Swag.require(mesh.mesh.bounds().max == Vector3{1, 0, 1})
}

#test
{
    // Wide images use independent vertical strips, rounded up to 64 bytes. The last one has
    // only one row band, while the first one restarts its predictor at row 64.
    const Stride = 1025 * 4_u64
    const Height = 128_u32
    const Rightmost = 1024 * 4_u64
    var source, target: Array!{u8}
    source.resize(Stride * Height)
    target.resize(Stride * Height)
    source[0] = 250
    source[Stride] = 10
    source[Stride * 64] = 31
    source[Stride * 65] = 3
    source[Rightmost] = 18
    source[Stride * 64 + Rightmost] = 20
    copyUnrealDeltaRows(source.toSlice(), target.toSlice(), Stride, Height, 4, 1)
    Swag.require(target[Stride * 127] == 250 and target[Stride * 126] == 4)
    Swag.require(target[Stride * 63] == 31 and target[Stride * 62] == 34)
    Swag.require(target[Stride * 63 + Rightmost] == 38)
    copyUnrealTextureRows(source.toSlice(), target.toSlice(), Stride, Height)
    Swag.require(target[Stride * 126] == 10 and target[Stride * 63 + Rightmost] == 20)
}

#test
{
    // Samples of two and four bytes carry a bias.
    let words: [2] u16 = [500, 0x8081]
    var wide:  [2] u16
    copyUnrealDeltaRows(Slice.asBytes(words), Slice.asMutableBytes(wide), 2, 2, 2, 2)
    Swag.require(wide[1] == 500 and wide[0] == 501)

    let longs: [2] u32 = [70000, 0x8080807F]
    var wider: [2] u32
    copyUnrealDeltaRows(Slice.asBytes(longs), Slice.asMutableBytes(wider), 4, 2, 4, 4)
    Swag.require(wider[1] == 70000 and wider[0] == 69999)

    // A gray image has one byte per pixel.
    let grays: [2] u8 = [250, 10]
    var gray:  [2] u8
    copyUnrealDeltaRows(grays, gray, 1, 2, 1, 1)
    Swag.require(gray[1] == 250 and gray[0] == 4)
}

#[Swag.TestTag("stress")]
#test
{
    let name = Testing.tempFilePath("scope-unreal-large-", ".uasset")
    defer catch File.delete(name)
    let data = editorPackageWithMeshImport(522)
    const Length = 300 * 1024 * 1024_u64
    scope
    {
        var file = expect File.openWrite(name)
        expect file.writeAll(data.toSlice())
        expect file.resize(Length)
    }

    let package = expect Package.load(name)
    Swag.require(package.bytes().count == Length and package.data.isEmpty())
    Swag.require(package.importPath(-2) == "/Engine/BasicShapes/Cube")
}
