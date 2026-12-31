#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math

const RenderingVersion426 = 44

struct LightmapLayoutSettings
{
    coordinate:        s32
    version:           s32     = -1
    source:            s32
    destination:       s32     = 1
    resolution:        u32     = 64
    generate:          bool
    removeDegenerates: bool    = true
    recomputeNormals:  bool    = true
    lods:              u32
    fullPrecision:     bool
    savedDensity:      f32
    buildScale:        Vector3 = Vector3.One
}

func readLightmapLayoutSettings(package: *const Package, object: ObjectExport)->LightmapLayoutSettings fail
{
    var settings: LightmapLayoutSettings
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property: Property
    while try package.readProperty(ref reader, ref property)
    {
        var value = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "LightMapCoordinateIndex":
            settings.coordinate = try value.number!{s32}()

        case "LightmapUVVersion":
            settings.version = try value.number!{s32}()

        case "LightmapUVDensity":
            settings.savedDensity = try value.float32()

        case "SourceModels":
            settings.lods = try package.beginStructArray(ref value)
            if settings.lods
            {
                try readLodLightmapSettings(package, ref value, ref settings)
            }

        default:
            break
        }
    }

    return settings
}

private func readLodLightmapSettings(package: *const Package, reader: *Archive, settings: *LightmapLayoutSettings) fail
{
    settings.generate = true     // Default of the source model's mesh build settings.
    var property: Property
    while try package.readProperty(reader, ref property)
    {
        if package.name(property.nameIndex) != "BuildSettings"
        {
            continue
        }

        var build = Archive{bytes: property.data}
        while try package.readProperty(ref build, ref property)
        {
            var value = Archive{bytes: property.data}
            switch package.name(property.nameIndex)
            {
            case "bRecomputeNormals":     settings.recomputeNormals = property.truth
            case "bRemoveDegenerates":    settings.removeDegenerates = property.truth
            case "bUseFullPrecisionUVs":  settings.fullPrecision = property.truth
            case "BuildScale3D":          settings.buildScale = try readVector(ref value)
            case "bGenerateLightmapUVs":  settings.generate = property.truth
            case "SrcLightmapIndex":      settings.source = try value.number!{s32}()
            case "DstLightmapIndex":      settings.destination = try value.number!{s32}()
            case "MinLightmapResolution": settings.resolution = try value.number!{u32}()
            default: break
            }
        }

        return
    }
}
