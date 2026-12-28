#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Errors

func landscapeObjectKey(package: *const Package, reference: s32)->String
{
    return reference < 0 ? package.importPath(reference) : Format.toString("%#%", package.path, reference)
}

func loadLandscapeSurfaces(mounts: *ProjectMounts, package: *const Package, reference: s32)->HashTable!{String, SurfaceSource} fail
{
    if reference > 0 and cast(u64, reference) <= package.exports.count
    {
        return try readLandscapeSurfaces(mounts, package, package.exports[cast(u64, reference - 1)])
    }

    if reference < 0
    {
        let source = try Package.load(try projectAsset(mounts, package.importPath(reference)))
        for object in source.exports where isSurfaceClass(source.className(object))
        {
            return try readLandscapeSurfaces(mounts, ref source, object)
        }
    }

    return {}
}

func loadLandscapeLayerName(mounts: *ProjectMounts, package: *const Package, reference: s32)->String fail
{
    if reference > 0 and cast(u64, reference) <= package.exports.count
    {
        return try landscapeLayerName(package, package.exports[cast(u64, reference - 1)])
    }

    if reference < 0
    {
        let source = try Package.load(try projectAsset(mounts, package.importPath(reference)))
        for object in source.exports where source.className(object) == "LandscapeLayerInfoObject"
        {
            return try landscapeLayerName(ref source, object)
        }
    }

    fail UnsupportedFormatError{"The Unreal landscape layer has no supported layer information."}
}

private func landscapeLayerName(package: *const Package, object: ObjectExport)->String fail
{
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property: Property
    while try package.readProperty(ref reader, ref property)
    {
        if package.name(property.nameIndex) == "LayerName"
        {
            var name = Archive{bytes: property.data}
            return String.toLower(try package.readNumberedName(ref name), .Unicode)
        }
    }

    fail UnsupportedFormatError{"The Unreal landscape layer has no name."}
}
