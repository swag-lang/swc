#global #[Swag.StrictSafety]
#global private

using Core, Viewers.Model.Unreal

#test
{
    let text = "[/Script/Engine.RendererSettings]\nr.RayTracing.Culling=3\nr.RayTracing.Culling.Radius=2500\nr.RayTracing.Culling.Angle=1.5\n"
    let settings = rayVisibilitySettings(text)
    Swag.require(settings.distance == 25 and settings.minRadiusDegrees == 1.5)
    Swag.require(rayVisibilitySettings(Format.toString("%[ConsoleVariables]\nr.RayTracing.Culling=2", text).toString()).distance == 0)
    Swag.require(rayVisibilitySettings(Format.toString("%r.RayTracing.Culling.PerInstance=0", text).toString()).distance == 0)
    Swag.require(rayVisibilitySettings("[Other]\nr.RayTracing.Culling=3\nr.RayTracing.Culling.Radius=200").distance == 0)
}

// The project gives the local exposure of every view.
#test
{
    let look = configuredLook("[/Script/Engine.RendererSettings]\nr.DefaultFeature.LocalExposure.HighlightContrastScale=0.8\r\nr.DefaultFeature.LocalExposure.ShadowContrastScale=0.6\n")
    Swag.require(look.localContrast.x == 0.6 and look.localContrast.y == 0.8 and look.localContrast.z == 1)
    Swag.require(configuredLook("").localContrast.x == 1)
}

// Local lights trace their shadows when the project has both the lights and the traced scene for it.
#test
{
    Swag.require(configuredTracedShadows("r.RayTracing=True\r\nr.MegaLights.EnableForProject=True\n"))
    Swag.require(not configuredTracedShadows("r.MegaLights.EnableForProject=True\n"))
    Swag.require(not configuredTracedShadows("r.RayTracing=True\nr.MegaLights.EnableForProject=1\nr.MegaLights.DefaultShadowMethod=1\n"))
}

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
