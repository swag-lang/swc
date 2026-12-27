#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

struct LandscapeTile
{
    quads, subsectionQuads, subsections: u32
    heightmap: s32
    bias:      Vector2
}

struct LandscapeReader
{
    images: HashTable!{s32, Pixel.Image}
    bytes:  u64
}

impl LandscapeReader
{
    mtd readMesh(package: *const Package, object: ObjectExport, root: string, material: u32)->Prism.Mesh fail
    {
        let tile   = try readLandscapeTile(package, object)
        let image  = try .heightmap(package, root, tile.heightmap)
        let stride = tile.subsectionQuads + 1
        let side   = tile.quads + 1
        let stored = cast(u64, tile.subsections) * stride
        let u      = tile.bias.x * cast(f32, image.width)
        let v      = tile.bias.y * cast(f32, image.height)
        if not Math.isFinite(u) or
           not Math.isFinite(v) or
           u < 0 or
           v < 0 or
           u > cast(f32, image.width) or
           v > cast(f32, image.height)
        {
            fail InvalidFormatError{"Invalid Unreal landscape heightmap offset."}
        }

        let left = cast(u64, Math.round(u))
        let top  = cast(u64, Math.round(v))
        if left + stored > cast(u64, image.width) or top + stored > cast(u64, image.height)
        {
            fail InvalidFormatError{"Unreal landscape component extends beyond its heightmap."}
        }

        var part: Prism.Primitive
        part.material = material
        part.texCoordSets.resize(1)
        for y in side
        {
            let sy = cast(u64, y) + Math.min(cast(u64, y) / tile.subsectionQuads, tile.subsections - 1)
            for x in side
            {
                let sx     = cast(u64, x) + Math.min(cast(u64, x) / tile.subsectionQuads, tile.subsections - 1)
                let at     = ((cast(u64, image.height) - 1 - top - sy) * cast(u64, image.width) + left + sx) * 4
                let height = (cast(f32, cast(u32, image.pixels[at]) * 256 + image.pixels[at + 1]) - 32768) / 12800
                let nx     = cast(f32, image.pixels[at + 2]) / 127.5 - 1
                let nz     = cast(f32, image.pixels[at + 3]) / 127.5 - 1
                part.positions.add({cast(f32, x) * 0.01, height, cast(f32, y) * 0.01})
                part.normals.add(Vector3{nx, Math.sqrt(Math.max(0, 1 - nx * nx - nz * nz)), nz}.normalized())
                part.texCoordSets[0].add({cast(f32, x) / cast(f32, tile.quads), 1 - cast(f32, y) / cast(f32, tile.quads)})
            }
        }

        try part.appendTerrainGridIndices(tile.quads)
        var mesh: Prism.Mesh
        mesh.name = String.from(package.name(object.nameIndex))
        mesh.primitives.add(#move part)
        return #move mesh
    }

    private mtd heightmap(package: *const Package, root: string, reference: s32)->*const Pixel.Image fail
    {
        if let found = .images.tryFind(reference)
        {
            return ref found.value
        }

        var imported: SourceTexture
        if reference > 0 and cast(u64, reference) <= package.exports.count
        {
            let object = package.exports[cast(u64, reference - 1)]
            if package.className(object) != "Texture2D"
            {
                fail InvalidFormatError{"Unreal landscape heightmap is not a texture."}
            }

            imported = try readTexture(package, object)
        }
        else if reference < 0
        {
            let source = try Package.load(try projectAsset(root, package.importPath(reference)))
            for object in source.exports where source.className(object) == "Texture2D"
            {
                imported = try readTexture(ref source, object)
                break
            }
        }

        let image = ref imported.image
        if not image.isValid() or (image.pixelFormat != .RGBA8 and image.pixelFormat != .BGRA8)
        {
            fail UnsupportedFormatError{"Unreal landscape needs an RGBA8 height and normal map."}
        }

        if image.pixels.count > 256 * 1024 * 1024_u64 - .bytes
        {
            fail OverflowError{"Unreal landscape heightmaps exceed the preview memory limit."}
        }

        .bytes += image.pixels.count
        if image.pixelFormat == .BGRA8
        {
            deref image = image.convertedSamplesTo(.RGBA8)
        }

        let stored = .images.add(reference, #move imported.image)
        return ref stored.value
    }
}

func landscapeMaterialReference(package: *const Package, object: ObjectExport)->s32 fail
{
    if object.outer <= 0 or cast(u64, object.outer) > package.exports.count
    {
        return 0
    }

    let owner = package.exports[cast(u64, object.outer - 1)]
    return try package.objectReference(owner, "LandscapeMaterial")
}

private func readLandscapeTile(package: *const Package, object: ObjectExport)->LandscapeTile fail
{
    var result: LandscapeTile
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property: Property
    while try package.readProperty(ref reader, ref property)
    {
        var field = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "ComponentSizeQuads":
            result.quads = try field.number!{u32}()

        case "SubsectionSizeQuads":
            result.subsectionQuads = try field.number!{u32}()

        case "NumSubsections":
            result.subsections = try field.number!{u32}()

        case "HeightmapTexture":
            result.heightmap = try field.number!{s32}()

        case "HeightmapScaleBias":
            let wide = field.bytes.count == 32
            try field.skip(wide ? 16 : 8)
            result.bias.x = wide ? cast(f32, try field.float64()) : try field.float32()
            result.bias.y = wide ? cast(f32, try field.float64()) : try field.float32()

        default:
            break
        }
    }

    if not result.quads or
       result.quads > 511 or
       not result.subsectionQuads or
       result.subsectionQuads > 255 or
       not result.subsections or
       result.subsections > 2 or
       result.quads != result.subsectionQuads * result.subsections
    {
        fail UnsupportedFormatError{"Unsupported Unreal landscape component dimensions."}
    }

    return result
}
