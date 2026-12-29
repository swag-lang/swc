#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math

private struct LightVolumeLayer
{
    bytes:  [..] const u8 = []
    format: String
}

private func readLightVolumeLayer(reader: *Archive)->LightVolumeLayer fail
{
    let bytes = try reader.read(try reader.count(cast(u32, MaximumLightingArrayBytes)))
    return {bytes, format: try reader.text()}
}

// Reads the persistent UE4.26 lightmap volume; streamed sublevels have no full grid.
func readBuiltLightVolume(reader: *Archive, budget: u64)->Prism.BakedLightVolume fail
{
    let minimum = Vector3{try reader.float32(), try reader.float32(), try reader.float32()}
    let maximum = Vector3{try reader.float32(), try reader.float32(), try reader.float32()}
    let valid   = try reader.number!{u8}()
    var volume: Prism.BakedLightVolume
    volume.bounds = {min: minimum * 0.01, max: maximum * 0.01}
    for ref axis in volume.gridSize
    {
        deref axis = try reader.number!{u32}()
    }

    let grid = try readLightVolumeLayer(reader)
    volume.brickSize = try reader.number!{u32}()
    for ref axis in volume.atlasSize
    {
        deref axis = try reader.number!{u32}()
    }

    let ambient = try readLightVolumeLayer(reader)
    var layers  = [LightVolumeLayer{}, {}, {}, {}, {}, {}]
    var total   = grid.bytes.count + ambient.bytes.count
    for ref layer in layers
    {
        deref layer = try readLightVolumeLayer(reader)
        total       += layer.bytes.count
    }

    for _ in 4
    {
        discard try readLightVolumeLayer(reader)     // Sky, directional visibility and two mobile layers.
    }

    let positions = try reader.count(cast(u32, MaximumLightingArrayBytes / 12))
    try reader.skip(cast(u64, positions) * 12)
    let originals = try reader.count(cast(u32, MaximumLightingArrayBytes / 4))
    try reader.skip(cast(u64, originals) * 4)
    if not valid or
       positions or
       originals or
       total > budget or
       grid.format != "PF_R8G8B8A8_UINT" or
       ambient.format != "PF_FloatR11G11B10"
    {
        return {}
    }

    for ref layer in layers
    {
        if layer.format != "PF_R8G8B8A8" and layer.format != "PF_B8G8R8A8" or layer.bytes.count % 4 != 0
        {
            return {}
        }
    }

    // Keep the brick coordinates and spherical harmonics in Unreal's axes.
    with ref volume.worldToVolume
    {
        .m[1, 1] = 0
        .m[2, 2] = 0
        .m[1, 2] = 1
        .m[2, 1] = 1
    }

    volume.indirection.add(grid.bytes)
    volume.ambient.add(ambient.bytes)
    for ref layer, index in layers
    {
        let destination = ref volume.coefficients[index]
        destination.add(layer.bytes)
        if layer.format == "PF_B8G8R8A8"
        {
            for pixel in destination.count / 4
            {
                swap(ref destination[pixel * 4], ref destination[pixel * 4 + 2])
            }
        }
    }

    if not volume.isValid()
    {
        return {}
    }

    return #move volume
}
