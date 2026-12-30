#global private

using Core, Viewers.Model.Unreal

// A disabled partition retains its runtime spatial grid. Do not infer the
// streaming flag from the presence of the grid or its positive load range.
#test
{
    var package = Package{version: 1013}
    for name in ["None", "WorldPartition", "WorldPartitionRuntimeSpatialHash", "RuntimeHash", "ObjectProperty",
                 "bEnableStreaming", "BoolProperty", "Grids", "ArrayProperty", "CellSize", "IntProperty", "LoadingRange", "FloatProperty"]
    {
        package.names.add(String.from(name))
    }

    package.imports.add({nameIndex: 1})
    package.imports.add({nameIndex: 2})
    func tag(bytes: *Array!{u8}, name, kind, size: u32)
    {
        for word in [name, 0, kind, 0, 0, size]
        {
            bytes.addLittleEndian(word)
        }

        bytes.add(0)
    }

    package.data.add(0)
    tag(ref package.data, 3, 4, 4)
    package.data.addLittleEndian(2_u32)
    tag(ref package.data, 5, 6, 0)
    package.data.addLittleEndian(0_u64)
    let offset = package.data.count
    package.exports.add({classIndex: -1, size: offset})
    package.data.add(0)
    tag(ref package.data, 7, 8, 4 + 29 * 2 + 8)
    package.data.addLittleEndian(1_u32)
    tag(ref package.data, 9, 10, 4)
    package.data.addLittleEndian(3200_u32)
    tag(ref package.data, 11, 12, 4)
    package.data.addLittleEndian(cast #bit(u32, 9600_f32))
    package.data.addLittleEndian(0_u64)
    package.data.addLittleEndian(0_u64)
    package.exports.add({classIndex: -2, offset: offset, size: package.data.count - offset})
    let settings = expect PartitionSettings.read(ref package)
    Swag.require(settings.present and settings.streamingSpecified and not settings.streamingEnabled)
    Swag.require(settings.grids.count == 1 and settings.grids[0].cellMeters == 32 and settings.grids[0].rangeMeters == 96)
}
