#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

struct LandscapeTile
{
    quads, subsectionQuads, subsections: u32
    heightmap: s32
    collision: s32
    bias:      Vector2
    sectionX, sectionY: s32
    weightScale, weightBias: Vector2
    weightOffset: f32
    weightMaps: Array!{s32}
    weightLayers: Array!{LandscapeWeightmap}
    box: Prism.Bounds     // Holds every vertex; empty when the component does not state it.
}

impl LandscapeTile
{
    mtd const hasPaint()->bool => .weightLayers.count and .weightLayers.count <= 4 and .weightScale.x != 0 and .weightScale.y != 0

    // Moves the texture coordinates of `part` to those the paint layers of the whole landscape share.
    mtd const placePaint(part: *Prism.Primitive)
    {
        for ref uv in part.texCoordSets[0]
        {
            uv.x = cast(f32, .sectionX) + uv.x * .quads
            uv.y = uv.y * .quads - cast(f32, .sectionY) - cast(f32, .quads)
        }
    }
}

// The surface of one component, and why part of it is not what the editor draws.
struct LandscapeMesh
{
    mesh:            Prism.Mesh
    collisionReason: String
    paintReason:     String
}

struct LandscapeReader
{
    images:      HashTable!{s32, Pixel.Image}
    unsupported: HashTable!{s32, String}
    located:     HashTable!{s32, StoredTexture}
    bytes:       u64
}

impl LandscapeReader
{
    mtd readMesh(package: *const Package, object: ObjectExport, mounts: *ProjectMounts, material: u32, paintMaterial: s32, library: *MaterialLibrary, scene: *Prism.Scene)->LandscapeMesh fail
    {
        let tile = try readLandscapeTile(package, object)
        catch
        {
            var streamed = try .streamedMesh(package, ref tile, mounts, material, paintMaterial, library, scene)
            if not streamed.mesh.primitives.isEmpty()
            {
                streamed.mesh.name = String.from(package.name(object.nameIndex))
                return #move streamed
            }
        }
        {
            // Reading the component now finds what replaces the missing part, or reports it.
            try checkCancellation()
        }

        var part: Prism.Primitive
        var collisionReason, paintReason: String
        var collision: LandscapeCollision
        var quads = tile.quads
        catch
        {
            let image = try .image(package, mounts, tile.heightmap)
            part = try landscapeTextureGrid(ref tile, image)
        } as error
        {
            if not (error is UnsupportedFormatError) or tile.collision <= 0
            {
                fail error
            }

            try checkCancellation()
            catch
            {
                collision = try readLandscapeCollision(package, object, ref tile)
                part = try landscapeCollisionGrid(ref collision, ref tile)
                quads = collision.quads
                collisionReason = String.from(Errors.message(error))
            }
            {
                try checkCancellation()
                fail error
            }
        }

        part.material = material
        if paintMaterial and (tile.weightMaps.count or collision.layers.count)
        {
            var paint: LandscapePaint
            var weightFailure: String
            catch
            {
                paint = try .weightPaint(package, mounts, ref tile, quads)
            } as error
            {
                try checkCancellation()
                weightFailure = String.from(Errors.message(error))
                var collisionFailure = String.from("The collision data has no usable dominant layers.")
                catch
                {
                    if not collision.quads
                    {
                        collision = try readLandscapeCollision(package, object, ref tile)
                    }

                    paint = try landscapeDominantPaint(ref collision, quads)
                } as fallbackError
                {
                    try checkCancellation()
                    collisionFailure = String.from(Errors.message(fallbackError))
                }

                if paint.colors.isEmpty()
                {
                    paintReason = Format.toString("Landscape paint was omitted. % %", weightFailure, collisionFailure)
                }
            }

            if not paint.colors.isEmpty()
            {
                catch
                {
                    let palette = try library.landscapeMaterial(scene, mounts, package, paintMaterial, paint.layers)
                    if palette == Prism.NoMaterial
                    {
                        fail UnsupportedFormatError{"The Unreal landscape material has no paint palette."}
                    }

                    part.material = palette
                    tile.placePaint(ref part)
                    if paint.layers[1]
                    {
                        part.colors = #move paint.colors
                    }

                    if not weightFailure.isEmpty()
                    {
                        paintReason = Format.toString("Used authored dominant collision layers. %", weightFailure)
                    }
                } as error
                {
                    try checkCancellation()
                    let materialFailure = Errors.message(error)
                    paintReason = weightFailure.isEmpty() ?
                        Format.toString("Landscape paint was omitted. %", materialFailure) :
                        Format.toString("Landscape paint was omitted. % The dominant collision layers were read. %",
                                        weightFailure, materialFailure)
                }
            }
        }
        var mesh: Prism.Mesh
        mesh.name = String.from(package.name(object.nameIndex))
        mesh.primitives.add(#move part)
        return {mesh: #move mesh, collisionReason: #move collisionReason, paintReason: #move paintReason}
    }

    // Describes the component where its package stores it, or returns no primitive when it has to
    // be read now.
    private mtd streamedMesh(package: *const Package, tile: *const LandscapeTile, mounts: *ProjectMounts, material: u32, paintMaterial: s32, library: *MaterialLibrary, scene: *Prism.Scene)->LandscapeMesh fail
    {
        if tile.box.isEmpty()
        {
            return {}
        }

        var stream = LandscapeStream{height: deref try .locate(package, mounts, tile.heightmap)}
        if not LandscapeStream.accepts(ref stream.height)
        {
            return {}
        }

        var paintReason: String
        var shown = material
        if paintMaterial and tile.weightMaps.count
        {
            if not tile.hasPaint()
            {
                return {}
            }

            var layers: [4] s32
            for entry, index in tile.weightLayers
            {
                if entry.texture >= tile.weightMaps.count or entry.channel >= 4
                {
                    return {}
                }

                layers[index] = entry.layer
            }

            for reference in tile.weightMaps
            {
                let map = try .locate(package, mounts, reference)
                if not LandscapeStream.accepts(map)
                {
                    return {}
                }

                stream.maps.add(deref map)
            }

            catch
            {
                let palette = try library.landscapeMaterial(scene, mounts, package, paintMaterial, layers)
                if palette == Prism.NoMaterial
                {
                    fail UnsupportedFormatError{"The Unreal landscape material has no paint palette."}
                }

                shown          = palette
                stream.painted = true
                stream.colors  = layers[1] != 0
            } as error
            {
                try checkCancellation()
                paintReason = Format.toString("Landscape paint was omitted. %", Errors.message(error))
            }
        }

        var mesh: Prism.Mesh
        mesh.primitives.add({deferred: try stream.describe(tile), material: shown})
        return {mesh: #move mesh, paintReason: #move paintReason}
    }

    private mtd locate(package: *const Package, mounts: *ProjectMounts, reference: s32)->*const StoredTexture fail
    {
        if let found = .located.tryFind(reference)
        {
            return ref found.value
        }

        let stored = .located.add(reference, try locateLandscapeSource(package, mounts, reference))
        return ref stored.value
    }

    private mtd weightPaint(package: *const Package, mounts: *ProjectMounts, tile: *const LandscapeTile, quads: u32)->LandscapePaint fail
    {
        var result: LandscapePaint
        if not tile.hasPaint()
        {
            fail UnsupportedFormatError{"Unsupported Unreal landscape weightmap layout."}
        }

        let side = cast(u64, quads) + 1
        result.colors.resize(side * side)
        for entry, index in tile.weightLayers
        {
            if entry.texture >= tile.weightMaps.count or entry.channel >= 4
            {
                fail InvalidFormatError{"Invalid Unreal landscape weightmap channel."}
            }

            result.layers[index] = entry.layer
            let reference = tile.weightMaps[entry.texture]
            let source = catch .image(package, mounts, reference) as error
            {
                try checkCancellation()
                let texture = reference > 0 and cast(u64, reference) <= package.exports.count ?
                    Format.toString("% [%]", package.name(package.exports[cast(u64, reference - 1)].nameIndex), reference) :
                    landscapeObjectKey(package, reference)
                let reason = Format.toString("Landscape weightmap '%' is unavailable. %", texture, Errors.message(error))
                fail UnsupportedFormatError{Errors.mkString(reason)}
            }
            try addLandscapeWeights(tile, source, quads, entry.channel, index, ref result.colors)
        }

        return #move result
    }

    private mtd image(package: *const Package, mounts: *ProjectMounts, reference: s32)->*const Pixel.Image fail
    {
        if let found = .images.tryFind(reference)
        {
            return ref found.value
        }

        if let prior = .unsupported.tryFind(reference)
        {
            fail UnsupportedFormatError{Errors.mkString(prior.value)}
        }

        var imported: SourceTexture
        catch
        {
            imported = try readLandscapeSource(package, mounts, reference)
        } as error
        {
            if error is UnsupportedFormatError
            {
                .unsupported[reference] = String.from(Errors.message(error))
            }

            fail error
        }

        let image = ref imported.image
        // A tile consumes its samples before requesting the next image. Evict
        // previous tiles instead of dropping the remaining terrain.
        let budget = Hardware.freeMemoryShare(256 * 1024 * 1024)
        if .bytes and image.pixels.count > budget - Math.min(.bytes, budget)
        {
            .images = {}
            .bytes = 0
        }

        .bytes += image.pixels.count
        let stored = .images.add(reference, #move imported.image)
        return ref stored.value
    }
}

private func readLandscapeSource(package: *const Package, mounts: *ProjectMounts, reference: s32)->SourceTexture fail
{
    let stored = try locateLandscapeSource(package, mounts, reference)
    let bytes  = try readPayload(package, stored.payload)
    return {image: try landscapeImage(try decodeTextureSource(ref stored.source, bytes.toSlice())), srgb: stored.srgb, flipGreen: stored.flipGreen}
}

private func locateLandscapeSource(package: *const Package, mounts: *ProjectMounts, reference: s32)->StoredTexture fail
{
    if reference > 0 and cast(u64, reference) <= package.exports.count
    {
        let object = package.exports[cast(u64, reference - 1)]
        if package.className(object) != "Texture2D"
        {
            fail InvalidFormatError{"Unreal landscape image is not a texture."}
        }

        return try locateTexture(package, object)
    }

    if reference < 0
    {
        let path = try projectAsset(mounts, package.importPath(reference))
        if not File.exists(path)
        {
            fail UnsupportedFormatError{"The external Unreal landscape image package is missing."}
        }

        let source = try loadAssetFile(mounts, path)
        for object in source.exports where source.className(object) == "Texture2D"
        {
            return try locateTexture(ref source, object)
        }
    }

    fail UnsupportedFormatError{"Unreal landscape needs an RGBA8 image."}
}

// Returns `image` with the RGBA order the landscape samples expect.
func landscapeImage(image: #move Pixel.Image)->Pixel.Image fail
{
    if not image.isValid() or (image.pixelFormat != .RGBA8 and image.pixelFormat != .BGRA8)
    {
        fail UnsupportedFormatError{"Unreal landscape needs an RGBA8 image."}
    }

    return image.pixelFormat == .BGRA8 ? image.convertedSamplesTo(.RGBA8) : #move image
}

func landscapeTextureGrid(tile: *const LandscapeTile, image: *const Pixel.Image)->Prism.Primitive fail
{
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
        fail InvalidFormatError{"Invalid Unreal landscape image offset."}
    }

    let left = cast(u64, Math.round(u))
    let top  = cast(u64, Math.round(v))
    if left + stored > cast(u64, image.width) or top + stored > cast(u64, image.height)
    {
        fail InvalidFormatError{"Unreal landscape component extends beyond its heightmap."}
    }

    var part: Prism.Primitive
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
    return #move part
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

        case "CollisionComponentRef":
            result.collision = try field.number!{s32}()

        case "SectionBaseX":
            result.sectionX = try field.number!{s32}()

        case "SectionBaseY":
            result.sectionY = try field.number!{s32}()

        case "WeightmapTextures":
            result.weightMaps = catch readLandscapeReferences(ref field) orelse Array!{s32}{}

        case "WeightmapLayerAllocations":
            result.weightLayers = catch readLandscapeWeightmaps(package, ref field) orelse Array!{LandscapeWeightmap}{}

        case "WeightmapSubsectionOffset":
            result.weightOffset = try field.float32()

        case "WeightmapScaleBias":
            let wide = field.bytes.count == 32
            result.weightScale.x = wide ? cast(f32, try field.float64()) : try field.float32()
            result.weightScale.y = wide ? cast(f32, try field.float64()) : try field.float32()
            result.weightBias.x  = wide ? cast(f32, try field.float64()) : try field.float32()
            result.weightBias.y  = wide ? cast(f32, try field.float64()) : try field.float32()

        case "CachedLocalBox":
            result.box = catch readLandscapeBox(ref field) orelse Prism.Bounds{}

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

// Reads the box of the component in its own units: quads across, and centimeters up before the
// scale of the actor.
private func readLandscapeBox(reader: *Archive)->Prism.Bounds fail
{
    let wide = reader.bytes.count >= 49
    var corners: [2] Vector3
    for ref corner in corners
    {
        var values: [3] f32
        for ref value in values
        {
            deref value = wide ? cast(f32, try reader.float64()) : try reader.float32()
        }

        deref corner = Vector3{values[0], values[2], values[1]} * 0.01
    }

    var result: Prism.Bounds
    if (try reader.number!{u8}()) and corners[0].isFinite() and corners[1].isFinite()
    {
        // The editor rounds the heights it measured.
        result.add(corners[0] - Vector3{0.001, 0.001, 0.001})
        result.add(corners[1] + Vector3{0.001, 0.001, 0.001})
    }

    return result
}
