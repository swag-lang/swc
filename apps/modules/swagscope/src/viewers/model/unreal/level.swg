#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

struct MapLevel
{
    asset:     String
    transform: Transform3 = Transform3.Identity
    parent:    s32 = -1
}

func isStreamingLevel(kind: string)->bool
{
    return kind == "LevelStreamingAlwaysLoaded" or
           kind == "LevelStreamingDynamic" or
           kind == "LevelStreamingKismet"
}

func readMapLevel(package: *const Package, object: ObjectExport, softPaths: [..] const String)->MapLevel fail
{
    var level: MapLevel
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property: Property
    while try package.readProperty(ref reader, ref property)
    {
        let kind  = package.name(property.typeIndex)
        var field = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "WorldAsset":
            if kind == "SoftObjectProperty"
            {
                level.asset = try readLevelAsset(package, ref field, softPaths)
            }

        case "LevelTransform":
            if kind == "StructProperty"
            {
                level.transform = try readTaggedTransform(package, ref field)
            }

        default:
            break
        }
    }

    return #move level
}

private func readLevelAsset(package: *const Package, field: *Archive, softPaths: [..] const String)->String fail
{
    if package.version >= 1008 and field.bytes.count == 4
    {
        let index = try field.number!{s32}()
        if index < 0
        {
            return {}
        }

        if cast(u64, index) >= softPaths.count
        {
            fail InvalidFormatError{"Invalid Unreal sublevel reference."}
        }

        return String.from(softPaths[cast(u64, index)])
    }

    let path = try package.readNumberedName(field)
    if package.version >= 1007
    {
        discard try package.readName(field)
        return path
    }

    // Older soft references combine the long package name and the asset name in one FName.
    let separator = Utf8.indexOf(path, '.'_rune)
    return separator == Swag.U64.Max ? path : String.from(path[until separator])
}

func readTaggedTransform(package: *const Package, reader: *Archive)->Transform3 fail
{
    var result = Transform3.Identity
    var property: Property
    while try package.readProperty(reader, ref property)
    {
        var field = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "Translation":
            let value = try readVector(ref field)
            result.position = {value.x * 0.01, value.z * 0.01, value.y * 0.01}

        case "Rotation":
            result.rotation = try readTaggedRotation(ref field)

        case "Scale3D":
            let value = try readVector(ref field)
            result.scale = {value.x, value.z, value.y}

        default:
            break
        }
    }

    return result
}

private func readTaggedRotation(reader: *Archive)->Quaternion fail
{
    if reader.bytes.count != 16 and reader.bytes.count != 32
    {
        fail UnsupportedFormatError{"Unsupported Unreal quaternion layout."}
    }

    let wide = reader.bytes.count == 32
    var parts: [4] f32
    for ref part in parts
    {
        deref part = wide ? cast(f32, try reader.float64()) : try reader.float32()
        if not Math.isFinite(deref part)
        {
            fail InvalidFormatError{"Non-finite Unreal rotation."}
        }
    }

    // Swapping the Y and Z axes reflects the basis and negates the quaternion's vector part.
    return Quaternion{-parts[0], -parts[2], -parts[1], parts[3]}.normalized()
}
