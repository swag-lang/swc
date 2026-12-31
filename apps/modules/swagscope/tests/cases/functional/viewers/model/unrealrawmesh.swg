#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Viewers.Model.Unreal

func rawMeshPackage(faceMaterial: bool)->Package
{
    var package = Package{editorVersion: 24}
    package.names.add(String.from("None"))
    package.names.add(String.from("OldMesh"))

    var mesh: Array!{u8}
    var payload = ByteStream.openWrite(ref mesh)
    payload.writeLittleEndian(1_u32)     // RawMesh version.
    payload.writeLittleEndian(0_u32)     // Licensee version.
    payload.writeLittleEndian(faceMaterial ? 1_u32 : 0_u32)
    if faceMaterial
    {
        payload.writeLittleEndian(0_u32)     // One face in material slot zero.
    }

    for value in [1_u32, 1, 3]     // One smoothing mask followed by three positions.
    {
        payload.writeLittleEndian(value)
    }

    for value in [0_f32, 0, 0, 100, 0, 0, 0, 0, 200]
    {
        payload.writeLittleEndian(value)
    }

    for value in [3_u32, 0, 1, 2, 0, 0, 3]     // Position indices, empty X/Y tangents, and three normals.
    {
        payload.writeLittleEndian(value)
    }

    for _ in 3
    {
        for value in [0_f32, 1, 0]
        {
            payload.writeLittleEndian(value)
        }
    }

    payload.writeLittleEndian(3_u32)
    for value in [0_f32, 0, 1, 0, 0, 1]
    {
        payload.writeLittleEndian(value)
    }

    for _ in 7
    {
        payload.writeLittleEndian(0_u32)     // Unused UV channels.
    }

    payload.writeLittleEndian(3_u32)
    for color in [0xffff0000_u32, 0xff00ff00, 0xff0000ff]
    {
        payload.writeLittleEndian(color)     // BGRA vertex colors.
    }

    payload.writeLittleEndian(0_u32)     // No import material index remapping.

    var stream = ByteStream.openWrite(ref package.data)
    stream.writeLittleEndian(0_u64)     // Property terminator.
    stream.writeLittleEndian(0_u32)     // Object GUID flag.
    stream.writeLittleEndian(0_u16)     // Strip flags.
    for _ in 10
    {
        stream.writeLittleEndian(0_u32)     // Editor mesh header through the socket array count.
    }

    stream.writeLittleEndian(1_u32)     // The bulk payload follows the export table's data.
    stream.writeLittleEndian(cast(u32, mesh.count))
    stream.writeLittleEndian(cast(u32, mesh.count))
    stream.writeLittleEndian(0_u64)
    package.bulkStart = package.data.count
    package.exports.add({nameIndex: 1, size: package.bulkStart})
    package.data.add(mesh.toSlice())
    return #move package
}

#test
{
    var package    = rawMeshPackage(true)
    let imported   = expect readMesh(ref package, 0)
    let primitive  = ref imported.mesh.primitives[0]
    Swag.require(primitive.triangleCount() == 1 and primitive.normals.count == 3)
    Swag.require(primitive.positions[2].distanceTo({0, 2, 0}) < 1e-5)
    Swag.require(primitive.normals[0].distanceTo({0, 0, 1}) < 1e-5)
    Swag.require(primitive.texCoordSets.count == 1 and primitive.texCoordSets[0][1].x == 1)
    Swag.require(primitive.colors[0] == Vector4{1, 0, 0, 1})

    let noMaterial = rawMeshPackage(false)
    let plain      = expect readMesh(ref noMaterial, 0)
    Swag.require(plain.mesh.primitives[0].triangleCount() == 1)

    package.data.resize(package.data.count - 1)
    var rejected = false
    catch
    {
        discard try readMesh(ref package, 0)
    }
    {
        rejected = true
    }

    Swag.require(rejected)
}
