#global private

using Core, Core.Math, Viewers.Model.Unreal

#test
{
    let root = Path.combine("ExampleProject", "Content")
    let asset = expect projectAsset(root, "/Game/Geometry/Block")
    Swag.require(asset == Path.combine(root, "Geometry", "Block.uasset"))

    for path in ["/Game/", "/Game/../Sidecar", "/Game/.. /Sidecar", "/Game//Sidecar",
                 "/Game/Folder\\Sidecar", "/Game/C:Sidecar", "/Game/Folder?/Sidecar", "/../Sidecar"]
    {
        var rejected = false
        catch
        {
            discard try projectAsset(root, path)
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
    Swag.require(stockMesh("/Game/Cube").primitives.isEmpty())
    Swag.require(stockMesh("/Engine/EngineSky/SM_SkySphere").primitives.isEmpty())
}

func editorPackageWithMeshImport(version: u32)->Array!{u8}
{
    const names = ["/Engine/BasicShapes/Cube", "Cube"]
    var bytes: Array!{u8}
    for field in [PackageSignature, 0xFFFF_FFF9_u32, 864, version]
    {
        bytes.addLittleEndian(field)
    }

    // Licensee and custom versions, header size, folder name and package flags.
    bytes.resize(36)
    bytes.addLittleEndian(cast(u32, names.count))
    let nameOffset = bytes.count
    bytes.resize(bytes.count + 16)     // Name offset, localization ID and gatherable text.
    bytes.resize(bytes.count + 8)      // Export count and offset.
    bytes.addLittleEndian(2_u32)
    let importOffset = bytes.count
    bytes.resize(bytes.count + 4)
    bytes.resize(bytes.count + 20)     // Dependency and reference table offsets.
    bytes.resize(bytes.count + 32)     // Package and persistent GUIDs.
    if version < 520
    {
        // UE 4.25 writes an additional owner GUID.
        for value in [31_u32, 41, 59, 26]
        {
            bytes.addLittleEndian(value)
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
    }

    return #move bytes
}

#test
{
    for version in [522_u32, 520, 519, 518]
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
