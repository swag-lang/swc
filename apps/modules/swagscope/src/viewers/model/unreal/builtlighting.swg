#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

private const RenderingVersion426 = 44
private const MaximumBuildEntries = 65536_u32
private const MaximumBakedBytes   = 64 * 1024 * 1024_u64

private struct MeshLightmap
{
    atlas:          s32
    colorScale:     Vector4
    colorBias:      Vector4
    directionScale: Vector4
    directionBias:  Vector4
    uvScale:        Vector2
    uvBias:         Vector2
}

private struct LightmapPlacement
{
    node: u32
    uv:   u32
    bake: MeshLightmap
}

private struct BuiltCapture
{
    side:       u32
    brightness: f32
    pixels:     [..] const u8
    cube:       u32 = Prism.NoTexture
}

private struct BuiltLighting
{
    mesh:     HashTable!{Guid128, MeshLightmap}
    captures: HashTable!{Guid128, BuiltCapture}
    atlases:  HashTable!{s32, Array!{LightmapPlacement}}
    bytes:    u64
}

func meshLightmapUv(package: *const Package, object: ObjectExport)->s32 fail
{
    if package.version or package.renderingVersion != RenderingVersion426
    {
        return -1
    }

    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property: Property
    var uv        = 0_s32
    var generated = -1_s32
    while try package.readProperty(ref reader, ref property)
    {
        var value = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "LightMapCoordinateIndex": uv = try value.number!{s32}()
        case "SourceModels": generated = try generatedLightmapUv(package, ref value)
        default: break
        }
    }

    return uv == generated ? -1 : uv
}

private func generatedLightmapUv(package: *const Package, lods: *Archive)->s32 fail
{
    if not (try package.beginStructArray(lods, 64))
    {
        return -1
    }

    var property: Property
    while try package.readProperty(lods, ref property)
    {
        if package.name(property.nameIndex) != "BuildSettings"
        {
            continue
        }

        // LOD 0 is built from the editor mesh. The destination can overwrite a stored channel.
        var settings    = Archive{bytes: property.data}
        var generate    = true
        var destination = 1_s32
        while try package.readProperty(ref settings, ref property)
        {
            switch package.name(property.nameIndex)
            {
            case "bGenerateLightmapUVs": generate = property.truth

            case "DstLightmapIndex": var value = Archive{bytes: property.data}
                destination = try value.number!{s32}()

            default: break
            }
        }

        return generate ? destination : -1
    }

    return 1
}

func readMapBuiltLighting(scene: *Prism.Scene, root: string, map: *const Package, nodes: [..] const s32, uvSets: [..] const s32) fail
{
    if map.version or map.renderingVersion != RenderingVersion426
    {
        return
    }

    var reference = 0_s32
    for object in map.exports where map.className(object) == "Level"
    {
        reference = try map.objectReference(object, "MapBuildData")
        if reference < 0
        {
            break
        }
    }

    if reference >= 0
    {
        return
    }

    let asset = map.importPath(reference)
    if not isContentReference(asset.toString())
    {
        return
    }

    let package = try Package.load(try projectAsset(root, asset.toString()))

    // The UE4.26 editor layout has one virtual-texture reference, the mobile light volume
    // layers and a nullable encoded mobile cube reference after each full HDR cube.
    if package.version or
       package.renderingVersion != RenderingVersion426 or
       package.reflectionVersion != 1 or
       package.mobileVersion != 3
    {
        return
    }

    for registry in package.exports where package.className(registry) == "MapBuildDataRegistry"
    {
        var reader = try package.objectData(registry)
        try package.skipObjectProperties(ref reader)
        var lighting: BuiltLighting
        try lighting.readRegistry(ref reader)
        try lighting.attachToScene(scene, map, nodes, uvSets, ref package)
        return
    }
}

private impl BuiltLighting
{
    mtd readRegistry(reader: *Archive) fail
    {
        if (try reader.number!{u16}()) & 2
        {
            return
        }

        let meshCount = try reader.count(MaximumBuildEntries)
        for meshCount
        {
            try checkCancellation()
            let id       = Guid128.fromBytes(try reader.read(16))
            let lightmap = try reader.number!{u32}()
            if lightmap == 2
            {
                try skipArray(reader, 16)     // Contributing static light GUIDs.
                let atlas = try reader.number!{s32}()
                try reader.skip(12)     // LQ atlas, sky occlusion, AO.
                let colorScale     = try readVector4(reader)
                let colorBias      = try readVector4(reader)
                let directionScale = try readVector4(reader)
                let directionBias  = try readVector4(reader)
                try reader.skip(64)     // Two low-quality scale and bias pairs.
                let uvScale = Vector2{try reader.float32(), try reader.float32()}
                let uvBias  = Vector2{try reader.float32(), try reader.float32()}
                try reader.skip(36)     // Shadow channels, penumbra, VT reference.
                if atlas > 0 and
                   colorScale.isFinite() and
                   colorBias.isFinite() and
                   directionScale.isFinite() and
                   directionBias.isFinite() and
                   uvScale.isFinite() and
                   uvBias.isFinite()
                {
                    .mesh[id] = {atlas, colorScale, colorBias, directionScale, directionBias, uvScale, uvBias}
                }
            }
            else if lightmap
            {
                fail UnsupportedFormatError{"Unsupported Unreal built lightmap type."}
            }

            let shadow = try reader.number!{u32}()
            if shadow == 2
            {
                try skipArray(reader, 16)
                try reader.skip(52)     // Texture, UV transform, four flags, penumbra.
            }
            else if shadow
            {
                fail UnsupportedFormatError{"Unsupported Unreal built shadowmap type."}
            }

            try skipArray(reader, 16)     // Irrelevant light GUIDs.
            if (try reader.number!{u32}()) != 16
            {
                fail InvalidFormatError{"Invalid Unreal instance lightmap element size."}
            }

            try skipArray(reader, 16)
        }

        // Skip light volumes and stationary-light shadow depth data without allocating copies.
        let lightVolumeCount = try reader.count(MaximumBuildEntries)
        for lightVolumeCount
        {
            try reader.skip(16)
            if (try reader.number!{u32}()) and (try reader.number!{u32}())
            {
                try reader.skip(29)     // Bounds and sample spacing.
                let coefficients = try reader.count(9)
                let stride       = 24_u64 + coefficients * 12
                try skipArray(reader, stride)
                try skipArray(reader, stride)
            }
        }

        let volumetricCount = try reader.count(MaximumBuildEntries)
        for volumetricCount
        {
            try reader.skip(16)
            if try reader.number!{u32}()
            {
                try reader.skip(37)     // Bounds and indirection dimensions.
                try skipVolumeLayer(reader)
                try reader.skip(16)     // Brick size and dimensions.
                for 11
                {
                    try skipVolumeLayer(reader)
                }

                try skipArray(reader, 12)
                try skipArray(reader, 4)
            }
        }

        let lightCount = try reader.count(MaximumBuildEntries)
        for lightCount
        {
            try reader.skip(92)     // GUID, channel, matrix, sample dimensions.
            try skipArray(reader, 2)
        }

        let captureCount = try reader.count(MaximumBuildEntries)
        for captureCount
        {
            let id   = Guid128.fromBytes(try reader.read(16))
            let side = try reader.number!{u32}()
            discard try reader.float32()     // Average captured brightness.
            let brightness = try reader.float32()
            let pixels     = try reader.read(try reader.count(cast(u32, MaximumBakedBytes)))
            try reader.skip(4)     // Encoded mobile texture reference.
            if side and
               side <= 1024 and
               (side & (side - 1)) == 0 and
               Math.isFinite(brightness) and
               brightness >= 0 and
               pixels.count == cubeByteCount(side)
            {
                .captures[id] = {side, brightness, pixels}
            }
        }
    }

    mtd attachToScene(scene: *Prism.Scene, map: *const Package, nodes: [..] const s32, uvSets: [..] const s32, package: *const Package) fail
    {
        for object, index in map.exports where not (object.flags & 0x30)
        {
            try checkCancellation()
            let kind = map.className(object)
            if kind == "StaticMeshComponent" and nodes[index] >= 0
            {
                let node = cast(u32, nodes[index])
                let mesh = scene.nodes[node].mesh
                if mesh >= uvSets.count or not scene.nodes[node].instances.isEmpty()
                {
                    continue
                }

                let uv = uvSets[mesh]
                if uv < 0 or uv > 3 or not hasUvSet(ref scene.meshes[mesh], cast(u32, uv))
                {
                    continue
                }

                var reader = try map.objectData(object)
                try map.skipObjectProperties(ref reader)
                if (try reader.count(64)) and not ((try reader.number!{u16}()) & 2)
                {
                    let id = Guid128.fromBytes(try reader.read(16))
                    if let found = .mesh.tryFind(id)
                    {
                        if not .atlases.contains(found.value.atlas)
                        {
                            .atlases[found.value.atlas] = {}
                        }

                        .atlases[found.value.atlas].add({node, cast(u32, uv), found.value})
                    }
                }
            }
            else if kind == "SphereReflectionCaptureComponent"
            {
                catch .placeCapture(scene, map, object) {}
            }
        }

        for atlas, placements in .atlases
        {
            try checkCancellation()
            if cast(u64, atlas) <= package.exports.count
            {
                let object = package.exports[cast(u64, atlas - 1)]
                if package.className(object) == "LightMapTexture2D"
                {
                    catch .placeAtlas(scene, package, object, placements.toSlice())
                    {
                        try checkCancellation()
                    }
                }
            }
        }
    }

    mtd placeAtlas(scene: *Prism.Scene, package: *const Package, object: ObjectExport, placements: [..] const LightmapPlacement) fail
    {
        // Decode one source at a time. Two half-height images take the same storage
        // as the combined source atlas and all placements share them.
        var source = try readTexture(package, object, (MaximumBakedBytes - .bytes) / 4)
        if source.image.pixelFormat != .RGBA8
        {
            source.image = source.image.convertedSamplesTo(.RGBA8)
        }

        let width  = source.image.width
        let height = source.image.height / 2
        let bytes  = cast(u64, width) * cast(u64, height) * 8
        if not height or source.image.height % 2 or bytes > MaximumBakedBytes - .bytes
        {
            return
        }

        var color        = Pixel.Image.create(width, height, .RGBA8)
        var coefficients = Pixel.Image.create(width, height, .RGBA8)
        Memory.clear(color.pixels.toSlice().buffer, color.pixels.count)
        Memory.clear(coefficients.pixels.toSlice().buffer, coefficients.pixels.count)
        let colorTexture       = cast(u32, scene.textures.count)
        let coefficientTexture = colorTexture + 1
        let first              = scene.bakedIrradiance.count
        for placement in placements
        {
            try checkCancellation()
            let bake  = ref placement.bake
            let red   = bake.colorBias.x + Math.max(0.0, bake.colorScale.x)
            let green = bake.colorBias.y + Math.max(0.0, bake.colorScale.y)
            let blue  = bake.colorBias.z + Math.max(0.0, bake.colorScale.z)
            let scale = Math.max(1.0, Math.exp2(bake.colorBias.w + Math.max(0.0, bake.colorScale.w)) * Math.max(red, Math.max(green, blue)))
            if not Math.isFinite(scale) or
               scale > 65536 or
               not writeChart(ref source.image, ref color, ref coefficients, bake, scale)
            {
                continue
            }

            scene.nodes[placement.node].bakedIrradiance = cast(u32, scene.bakedIrradiance.count)
            scene.bakedIrradiance.add({
                map: {texture: colorTexture, texCoord: placement.uv, transform: {scale: bake.uvScale, offset: bake.uvBias}},
                strength: scale * Math.ConstF32.Pi,
                direction: {texture: coefficientTexture,
                            scale: {bake.directionScale.z, bake.directionScale.y, bake.directionScale.x, 0},
                            offset: {bake.directionBias.z, bake.directionBias.y, bake.directionBias.x, bake.directionBias.w}}})
        }

        if scene.bakedIrradiance.count == first
        {
            return
        }

        let name = package.name(object.nameIndex)
        scene.textures.add({name: String.from(name), image: cast(u32, scene.images.count)})
        scene.images.add(#move color)
        scene.textures.add({name: Format.toString("% direction", name), image: cast(u32, scene.images.count)})
        scene.images.add(#move coefficients)
        .bytes += bytes
    }

    mtd placeCapture(scene: *Prism.Scene, map: *const Package, object: ObjectExport) fail
    {
        var component: Component
        try readComponent(map, object, ref component)
        if not component.visible
        {
            return
        }

        var reader = try map.objectData(object)
        try map.beginObjectProperties(ref reader)
        var property: Property
        var id:       Guid128
        var radius = 30.0_f32
        var offset:   Vector3
        while try map.readProperty(ref reader, ref property)
        {
            var value = Archive{bytes: property.data}
            switch map.name(property.nameIndex)
            {
            case "MapBuildDataId":
                id = Guid128.fromBytes(try value.read(16))

            case "InfluenceRadius":
                radius = (try value.float32()) * 0.01

            case "CaptureOffset":
                let v = try readVector(ref value)
                offset = {v.x * 0.01, v.z * 0.01, v.y * 0.01}

            default:
                break
            }
        }

        if let found = .captures.tryFind(id)
        {
            let capture = ref found.value
            if Math.isFinite(radius) and
               radius > 0 and
               (capture.cube != Prism.NoTexture or capture.pixels.count <= MaximumBakedBytes - .bytes)
            {
                // Reflection capture positions are relative to the attachment hierarchy.
                var center = component.translation
                var origin = center + offset
                var parent = component.parent
                for 128 where parent > 0
                {
                    if cast(u64, parent) > map.exports.count
                    {
                        return
                    }

                    var attached: Component
                    try readComponent(map, map.exports[cast(u64, parent - 1)], ref attached)
                    if not attached.visible
                    {
                        return
                    }

                    let matrix = Matrix4x4.createTRS(attached.translation, unrealRotation(attached.rotation), attached.scale)
                    center = matrix.transformPoint(center)
                    origin = matrix.transformPoint(origin)
                    parent = attached.parent
                }

                let extent = Vector3{radius, radius, radius}
                let bounds = Gpu.Bounds{min: center - extent, max: center + extent}
                if parent > 0 or
                   not origin.isFinite() or
                   not bounds.size().isFinite() or
                   bounds.min.x >= bounds.max.x or
                   bounds.min.y >= bounds.max.y or
                   bounds.min.z >= bounds.max.z
                {
                    return
                }

                if capture.cube == Prism.NoTexture
                {
                    let cube = try reorientCube(capture.side, capture.pixels)
                    capture.cube = cast(u32, scene.reflectionCubes.count)
                    scene.reflectionCubes.add(#move cube)
                    .bytes += capture.pixels.count
                }

                scene.reflectionCaptures.add({cube: capture.cube, origin, influence: bounds,
                                              intensity: capture.brightness, fadeDistance: radius * 0.2})
            }
        }
    }
}

private func writeChart(source, color, coefficients: *Pixel.Image, bake: *const MeshLightmap, scale: f32)->bool
{
    let width  = color.width
    let height = color.height
    if bake.uvScale.x <= 0 or
       bake.uvScale.y <= 0 or
       bake.uvBias.x < 0 or
       bake.uvBias.y < 0 or
       bake.uvBias.x + bake.uvScale.x > 1 or
       bake.uvBias.y + bake.uvScale.y > 1
    {
        return false
    }

    // Coordinates span one half of the source. Keep a texel of atlas padding on each side.
    let x0    = Math.max(0, cast(s32, Math.round(bake.uvBias.x * width)) - 1)
    let y0    = Math.max(0, cast(s32, Math.round(bake.uvBias.y * height)) - 1)
    let x1    = Math.min(width, cast(s32, Math.round((bake.uvBias.x + bake.uvScale.x) * width)) + 1)
    let y1    = Math.min(height, cast(s32, Math.round((bake.uvBias.y + bake.uvScale.y) * height)) + 1)
    let slice = cast(u64, width) * cast(u64, height) * 4
    for y in y0 until y1
    {
        let row = cast(u64, height - 1 - y) * cast(u64, width)
        for x in x0 until x1
        {
            let out  = (row + cast(u64, x)) * 4
            let lo   = out
            let hi   = out + slice
            let logL = (source.pixels[hi + 3] * (1.0 / 255) +
                        source.pixels[lo + 3] * (1.0 / (255 * 255)) - (0.5 / 255)) * bake.colorScale.w + bake.colorBias.w
            let light = Math.max(0.0, Math.exp2(logL) - 0.01858136) / scale
            let r     = source.pixels[hi] * (1.0 / 255)
            let g     = source.pixels[hi + 1] * (1.0 / 255)
            let b     = source.pixels[hi + 2] * (1.0 / 255)
            color.pixels[out]     = Pixel.linearToSrgbByte(light * (r * r * bake.colorScale.x + bake.colorBias.x))
            color.pixels[out + 1] = Pixel.linearToSrgbByte(light * (g * g * bake.colorScale.y + bake.colorBias.y))
            color.pixels[out + 2] = Pixel.linearToSrgbByte(light * (b * b * bake.colorScale.z + bake.colorBias.z))
            color.pixels[out + 3] = 255

            // Unreal uses normal.yzx in its SH basis. Prism swaps Unreal's Y and Z axes.
            coefficients.pixels[out]     = source.pixels[lo + 2]
            coefficients.pixels[out + 1] = source.pixels[lo + 1]
            coefficients.pixels[out + 2] = source.pixels[lo]
            coefficients.pixels[out + 3] = 255
        }
    }

    return true
}

private func hasUvSet(mesh: *const Prism.Mesh, uv: u32)->bool
{
    for ref primitive in mesh.primitives
    {
        if primitive.texCoords(uv).count != primitive.positions.count
        {
            return false
        }
    }

    return not mesh.primitives.isEmpty()
}

private func readVector4(reader: *Archive)->Vector4 fail
{
    return {try reader.float32(), try reader.float32(), try reader.float32(), try reader.float32()}
}

private func skipArray(reader: *Archive, stride: u64) fail
{
    try reader.skip(cast(u64, try reader.count(cast(u32, MaximumPackageBytes / stride))) * stride)
}

private func skipVolumeLayer(reader: *Archive) fail
{
    try skipArray(reader, 1)
    discard try reader.text()
}

private func cubeByteCount(side: u32)->u64
{
    var bytes = 0_u64
    var edge  = side
    while edge
    {
        bytes += cast(u64, edge) * edge * 6 * 8
        edge  >>= 1
    }

    return bytes
}

private func reorientCube(side: u32, pixels: [..] const u8)->Prism.ReflectionCube fail
{
    const SourceFaces = [0_u32, 1, 4, 5, 2, 3]
    var cube = Prism.ReflectionCube{size: side, levels: 0}
    cube.pixels.resize(pixels.count)
    var start = 0_u64
    var edge  = side
    while edge
    {
        try checkCancellation()
        let stride = cast(u64, edge) * edge * 8
        let last   = edge - 1
        for face in 6
        {
            let source = start + stride * SourceFaces[face]
            let target = start + stride * face
            for y in edge
            {
                for x in edge
                {
                    var coord: {x: u64, y: u64}
                    switch face
                    {
                    case 0:    coord = {x: y, y: x}
                    case 1:    coord = {last - y, last - x}
                    case 2, 4: coord = {x, last - y}
                    default:   coord = {last - x, y}
                    }

                    let from        = source + (coord.y * edge + coord.x) * 8
                    let destination = target + (y * edge + x) * 8
                    Memory.copy(ref cube.pixels[destination], ref pixels[from], 8)
                }
            }
        }

        start       += stride * 6
        cube.levels += 1
        edge        >>= 1
    }

    return #move cube
}
