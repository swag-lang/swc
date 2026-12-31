#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math

func projectRayVisibility(root: string)->Prism.RayVisibility
{
    let folder = Path.directoryName(root) orelse ""
    if not folder.count { return {} }
    let path = Path.combine(folder, "Config/DefaultEngine.ini")
    let source = catch File.readAllText(path) { return {} }
    return rayVisibilitySettings(source.toString())
}

// Only import an explicit per-instance policy that the renderer can express.
// In mode 3 either the distance or the apparent radius can exclude an instance.
func rayVisibilitySettings(source: string)->Prism.RayVisibility
{
    var enabled, section: bool
    var individual = true
    var boxes = true
    var groups = false
    var distance, angle: f32
    for raw in Tokenize.split(source, '\n'_u8)
    {
        let line = Latin1.trim(raw)
        if not line.count or line[0] == ';'_u8
        {
            continue
        }

        if line[0] == '['_u8
        {
            section = Latin1.compare(line, "[/Script/Engine.RendererSettings]", ignoreCase: true) == 0 or
                      Latin1.compare(line, "[ConsoleVariables]", ignoreCase: true) == 0
            continue
        }

        if not section
        {
            continue
        }

        let pair = Tokenize.split(line, '='_u8)
        if pair.count != 2
        {
            continue
        }

        let key = Latin1.trim(pair[0])
        let value = Latin1.trim(pair[1])
        if Latin1.compare(key, "r.RayTracing.Culling", ignoreCase: true) == 0 { enabled = value == "3" }
        else if Latin1.compare(key, "r.RayTracing.Culling.Radius", ignoreCase: true) == 0 { distance = catch StrConv.toF32(value) orelse 0 }
        else if Latin1.compare(key, "r.RayTracing.Culling.Angle", ignoreCase: true) == 0 { angle = catch StrConv.toF32(value) orelse 0 }
        else if Latin1.compare(key, "r.RayTracing.Culling.PerInstance", ignoreCase: true) == 0 { individual = value == "1" }
        else if Latin1.compare(key, "r.RayTracing.Culling.UseDistanceToBox", ignoreCase: true) == 0 { boxes = value == "1" }
        else if Latin1.compare(key, "r.RayTracing.Culling.UseGroupIds", ignoreCase: true) == 0 { groups = value != "0" }
    }

    if not enabled or not individual or not boxes or groups or not Math.isFinite(distance) or not Math.isFinite(angle) or
       distance <= 0 or angle < 0 or angle >= 90
    {
        return {}
    }

    return {distance: distance * 0.01, minRadiusDegrees: angle}
}

struct SpatialGrid
{
    name: String
    cellMeters: f32
    rangeMeters: f32
    hasHlodLayer: bool
}

struct PartitionSettings
{
    present: bool
    streamingSpecified: bool
    streamingEnabled: bool
    grids: Array!{SpatialGrid}
}

impl PartitionSettings
{
    // A partitioned editor level can explicitly disable runtime streaming.
    // Keep an omitted property distinct from a serialized false value.
    func read(package: *const Package)->PartitionSettings fail
    {
        var result: #returntype
        for object in package.exports where package.className(object) == "WorldPartition"
        {
            result.present = true
            var reader = try package.objectData(object)
            try package.beginObjectProperties(ref reader)
            var property: Property
            var hash: s32
            while try package.readProperty(ref reader, ref property)
            {
                let name = package.name(property.nameIndex)
                let kind = package.name(property.typeIndex)
                if name == "bEnableStreaming" and kind == "BoolProperty"
                {
                    result.streamingSpecified = true
                    result.streamingEnabled = property.truth
                }
                else if name == "RuntimeHash" and kind == "ObjectProperty"
                {
                    var field = Archive{bytes: property.data}
                    hash = try field.number!{s32}()
                }
            }

            // Older array tags include a separate inner struct header.
            if package.version >= 1012 and hash > 0 and cast(u64, hash) <= package.exports.count
            {
                let spatial = package.exports[hash - 1]
                if package.className(spatial) == "WorldPartitionRuntimeSpatialHash"
                {
                    reader = try package.objectData(spatial)
                    try package.beginObjectProperties(ref reader)
                    while try package.readProperty(ref reader, ref property)
                    {
                        if package.name(property.nameIndex) == "Grids" and package.name(property.typeIndex) == "ArrayProperty"
                        {
                            var field = Archive{bytes: property.data}
                            let count = try field.elements(8)
                            for _ in count
                            {
                                result.grids.add(try readGrid(package, ref field))
                            }
                        }
                    }
                }
            }

            break
        }

        return result
    }

    private func readGrid(package: *const Package, reader: *Archive)->SpatialGrid fail
    {
        var result: #returntype
        var property: Property
        while try package.readProperty(reader, ref property)
        {
            var field = Archive{bytes: property.data}
            let kind = package.name(property.typeIndex)
            switch package.name(property.nameIndex)
            {
            case "GridName":
                if kind == "NameProperty" { result.name = String.from(package.name(try package.readName(ref field))) }
            case "CellSize":
                if kind == "IntProperty" { result.cellMeters = cast(f32, try field.number!{s32}()) * 0.01 }
            case "LoadingRange":
                if kind == "FloatProperty"
                {
                    let range = try field.float32()
                    if Math.isFinite(range) { result.rangeMeters = range * 0.01 }
                }
            case "HLODLayer":
                if kind == "ObjectProperty" { result.hasHlodLayer = (try field.number!{s32}()) != 0 }
            default: break
            }
        }

        return result
    }
}
