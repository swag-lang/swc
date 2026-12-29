#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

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

private struct MeshShadowmap
{
    atlas:     s32
    lights:    [4] Guid128
    channels:  [4] bool
    penumbra:  Vector4
    transform: Prism.TextureTransform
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
    mesh:           HashTable!{Guid128, MeshLightmap}
    captures:       HashTable!{Guid128, BuiltCapture}
    atlases:        HashTable!{s32, Array!{LightmapPlacement}}
    bytes:          u64
    shadows:        HashTable!{Guid128, MeshShadowmap}
    lightChannels:  HashTable!{Guid128, u32}
    shadowTextures: HashTable!{s32, u32}
    volume:         Prism.BakedLightVolume
}

func readMapBuiltLighting(scene: *Prism.Scene, mounts: *ProjectMounts, map: *const Package, nodes: [..] const s32, uvSets: [..] const s32, lights: *const HashTable!{Guid128, u32}) fail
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

    let package = try Package.load(try projectAsset(mounts, asset.toString()))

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
        try lighting.attachToScene(scene, map, nodes, uvSets, ref package, lights)
        if scene.bakedLightVolume.indirection.isEmpty()
        {
            scene.bakedLightVolume = #move lighting.volume
        }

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
        for _ in meshCount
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
                try .readShadowmap(reader, id)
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

        // Skip the legacy sparse light samples without allocating copies.
        let lightVolumeCount = try reader.count(MaximumBuildEntries)
        for _ in lightVolumeCount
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
        for _ in volumetricCount
        {
            try reader.skip(16)
            if try reader.number!{u32}()
            {
                let budget = .volume.indirection.isEmpty() ? MaximumBakedBytes - .bytes : 0
                var volume = try readBuiltLightVolume(reader, budget)
                if not volume.indirection.isEmpty()
                {
                    .bytes  += volume.byteCount()
                    .volume = #move volume
                }
            }
        }

        let lightCount = try reader.count(MaximumBuildEntries)
        for _ in lightCount
        {
            let id      = Guid128.fromBytes(try reader.read(16))
            let channel = try reader.number!{u32}()
            if channel < 4
            {
                .lightChannels[id] = channel
            }

            try reader.skip(72)     // Static shadow depth matrix and sample dimensions.
            try skipArray(reader, 2)
        }

        let captureCount = try reader.count(MaximumBuildEntries)
        for _ in captureCount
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

    mtd readShadowmap(reader: *Archive, id: Guid128) fail
    {
        let count = try reader.count(MaximumBuildEntries)
        let guids = try reader.read(cast(u64, count) * 16)
        var result: MeshShadowmap
        result.atlas = try reader.number!{s32}()
        let scale  = Vector2{try reader.float32(), try reader.float32()}
        let offset = Vector2{try reader.float32(), try reader.float32()}
        for ref channel in result.channels
        {
            deref channel = (try reader.number!{u32}()) != 0
        }

        result.penumbra = try readVector4(reader)
        if not count or
           count > result.lights.count or
           result.atlas <= 0 or
           not result.penumbra.isFinite() or
           not scale.isFinite() or
           not offset.isFinite() or
           scale.x <= 0 or
           scale.y <= 0 or
           offset.x < 0 or
           offset.y < 0 or
           offset.x + scale.x > 1 or
           offset.y + scale.y > 1
        {
            return
        }

        for i in count
        {
            result.lights[i] = Guid128.fromBytes(guids[i * 16 until (i + 1) * 16])
        }

        result.transform = {scale: scale, offset: offset}
        .shadows[id]     = result
    }

    mtd attachToScene(scene: *Prism.Scene, map: *const Package, nodes: [..] const s32, uvSets: [..] const s32, package: *const Package, lights: *const HashTable!{Guid128, u32}) fail
    {
        var shadowPlacements: Array!{struct {node: u32, id: Guid128}}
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
                        if .shadows.contains(id)
                        {
                            shadowPlacements.add({node, id})
                        }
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

        for placement in shadowPlacements where scene.nodes[placement.node].bakedIrradiance != Prism.NoBakedIrradiance
        {
            try checkCancellation()
            catch .placeShadowmap(scene, package, placement.node, .shadows[placement.id], lights)
            {
                try checkCancellation()
            }
        }
    }

    mtd placeShadowmap(scene: *Prism.Scene, package: *const Package, node: u32, source: MeshShadowmap, lights: *const HashTable!{Guid128, u32}) fail
    {
        var binding: Prism.BakedShadowMap
        binding.transform       = source.transform
        binding.inversePenumbra = source.penumbra
        let widths = [source.penumbra.x, source.penumbra.y, source.penumbra.z, source.penumbra.w]
        for id in source.lights where id != (Guid128{})
        {
            let channel = .lightChannels.tryFind(id)?.value orelse 4
            let light   = lights.tryFind(id)?.value orelse Prism.NoLight
            if channel < 4 and
               source.channels[channel] and
               widths[channel] > 0 and
               light < scene.lights.count and
               light < 0xFF_FFFF
            {
                if binding.lightKeys[channel] != 0
                {
                    return
                }

                binding.lightKeys[channel] = light + 1
            }
        }

        if binding.lightKeys == [0_u32, 0, 0, 0]
        {
            return
        }

        binding.texture = try .shadowTexture(scene, package, source.atlas)
        if binding.texture == Prism.NoTexture
        {
            return
        }

        for key in binding.lightKeys where key != 0
        {
            scene.lights[key - 1].bakedShadowKey = key
        }

        scene.bakedIrradiance[scene.nodes[node].bakedIrradiance].shadowMap = cast(u32, scene.bakedShadowMaps.count)
        scene.bakedShadowMaps.add(binding)
    }

    mtd shadowTexture(scene: *Prism.Scene, package: *const Package, atlas: s32)->u32 fail
    {
        if let texture = .shadowTextures.tryFind(atlas)
        {
            return texture.value
        }

        .shadowTextures[atlas] = Prism.NoTexture
        if cast(u64, atlas) > package.exports.count
        {
            return Prism.NoTexture
        }

        let object = package.exports[cast(u64, atlas - 1)]
        if package.className(object) != "ShadowMapTexture2D"
        {
            return Prism.NoTexture
        }

        var source = try readTexture(package, object, (MaximumBakedBytes - .bytes) / 4)
        if source.image.pixelFormat != .RGBA8
        {
            source.image = source.image.convertedSamplesTo(.RGBA8)
        }

        .bytes += source.image.pixels.count
        let texture = cast(u32, scene.textures.count)
        scene.textures.add({name: String.from(package.name(object.nameIndex)), image: cast(u32, scene.images.count)})
        scene.images.add(#move source.image)
        .shadowTextures[atlas] = texture
        return texture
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
                var parent = component.parent
                for _ in 128 where parent > 0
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
                    parent = attached.parent
                }

                // The authored radius and optical offset are in world units.
                let origin = center + offset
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

                // Unreal fades sphere captures over the outer 40 percent of their radius.
                scene.reflectionCaptures.add({cube: capture.cube, origin, sphere: {center, radius},
                                              intensity: capture.brightness, fadeDistance: radius * 0.4})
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
        if not primitive.deferred.isEmpty()
        {
            if not primitive.deferred.hasTexCoords(uv)
            {
                return false
            }
        }
        else if primitive.texCoords(uv).count != primitive.positions.count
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
    try reader.skip(cast(u64, try reader.count(cast(u32, MaximumLightingArrayBytes / stride))) * stride)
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
                    var coord: struct {x: u64, y: u64}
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
