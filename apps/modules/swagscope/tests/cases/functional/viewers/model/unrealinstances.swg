#global private

using Core, Core.Math, Viewers.Model.Unreal

func foliageComponentPayload(wide: bool)->Package
{
    var result: Package
    result.names.add(String.from("None"))
    var stream = ByteStream.openWrite(ref result.data)
    stream.writeLittleEndian(0_u64)     // None property tag.
    stream.writeLittleEndian(0_u32)     // UObject GUID flag.
    stream.writeLittleEndian(0_u32)     // Static mesh LODs.
    stream.writeLittleEndian(0_u32)     // Cooked flag.
    stream.writeLittleEndian(wide ? 128_u32 : 64_u32)
    stream.writeLittleEndian(2_u32)
    let rows = [0.0_f64, 2, 0, 0, -3, 0, 0, 0, 0, 0, 4, 0, 125, -825, 450, 1]
    for instance in 2
    {
        let mirror = instance != 0
        for value, lane in rows
        {
            let item = mirror and lane < 4 ? -value : value
            if wide
            {
                stream.writeLittleEndian(item)
            }
            else
            {
                stream.writeLittleEndian(cast(f32, item))
            }
        }
    }

    return #move result
}

#test
{
    for wide in [false, true]
    {
        let package   = foliageComponentPayload(wide)
        let instances = expect readMeshInstances(ref package, {size: package.data.count}, 2)
        Swag.require(instances.count == 2)
        let authored = instances[0]
        Swag.require(Math.abs(authored.position.x - 1.25) < 1e-5)
        Swag.require(Math.abs(authored.position.y - 4.5) < 1e-5)
        Swag.require(Math.abs(authored.position.z + 8.25) < 1e-5)
        Swag.require((authored.scale - Vector3{2, 4, 3}).length() < 1e-5)
        Swag.require((authored.transformDirection({1, 0, 0}) - Vector3{0, 0, 2}).length() < 1e-5)
        Swag.require((authored.transformDirection({0, 0, 1}) - Vector3{-3, 0, 0}).length() < 1e-5)
        Swag.require((instances[1].transformDirection({1, 0, 0}) - Vector3{0, 0, -2}).length() < 1e-5)
        Swag.require(instances[1].scale.x < 0)
        var rejected = false
        catch
        {
            discard try readMeshInstances(ref package, {size: package.data.count - 1}, 2)
        }
        {
            rejected = true
        }

        Swag.require(rejected)
    }
}
