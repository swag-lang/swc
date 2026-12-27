#global internal

using Core, Core.Math, Core.Errors

impl Scene
{
    // Reject invalid bindings before replacing the current renderer scene.
    mtd const validateBakedIrradiance() fail
    {
        if .bakedIrradiance.count >= Swag.U32.Max / 16
        {
            fail OverflowError{"Too many baked irradiance bindings."}
        }

        for ref binding in .bakedIrradiance
        {
            let mapping = TextureMapping.of(binding.map)
            if .imageOf(binding.map) >= .images.count or binding.map.texCoord > 3 or
               not Math.isFinite(binding.strength) or binding.strength < 0 or
               not Math.isFinite(mapping.row0.x) or not Math.isFinite(mapping.row0.y) or not Math.isFinite(mapping.row0.z) or
               not Math.isFinite(mapping.row1.x) or not Math.isFinite(mapping.row1.y) or not Math.isFinite(mapping.row1.z)
            {
                fail InvalidFormatError{"Invalid baked irradiance texture, UV set, transform or strength."}
            }

            let direction = ref binding.direction
            if direction.texture != NoTexture and
               (.imageOf({texture: direction.texture}) >= .images.count or not direction.scale.isFinite() or not direction.offset.isFinite())
            {
                fail InvalidFormatError{"Invalid baked irradiance direction texture or coefficients."}
            }
        }

        if .bakedIrradiance.isEmpty()
        {
            return
        }

        var checked: HashSet!{u64}
        for ref node in .nodes where node.bakedIrradiance != NoBakedIrradiance
        {
            if node.bakedIrradiance >= .bakedIrradiance.count or node.mesh >= .meshes.count
            {
                fail InvalidFormatError{"A baked irradiance placement must name an atlas binding and a mesh."}
            }

            let set = .bakedIrradiance[node.bakedIrradiance].map.texCoord
            let key = cast(u64, node.mesh) * 4 + set
            if checked.contains(key)
            {
                continue
            }

            discard checked.add(key)
            for ref primitive in .meshes[node.mesh].primitives
            {
                if primitive.deferred.isEmpty()
                {
                    let coords = primitive.texCoords(set)
                    if not coords.count or coords.count != primitive.positions.count
                    {
                        fail InvalidFormatError{"A baked irradiance placement reads a missing UV set."}
                    }
                }
                else if (set > 0 and primitive.deferred.streamLayout().extraSets < set) or
                        (set == 0 and not primitive.deferred.hlod and primitive.deferred.recipe.primitive.attributes.texCoord(0) == Gltf.Missing)
                {
                    fail InvalidFormatError{"A deferred baked irradiance placement reads a missing UV set."}
                }
            }
        }
    }
}

// A binding has two UV rows and a third record that names a shared atlas descriptor. Publishing
// a new mip changes that descriptor once even if thousands of placements use the atlas.
struct BakedIrradianceTable
{
    buffer: ElementArray = {concurrentRead: true}
    data:   Array!{Vector4}
    atlas:  HashTable!{u64, u32}     // Image index and whether it is read as sRGB, in the low bit.
    dirty:  DirtyRecords
    demand: Array!{BakedIrradianceDemand}
}

struct BakedIrradianceDemand
{
    image:        u32 = NoImage
    coefficients: u32 = NoImage
    set:   u32
    scale: f32
}

impl BakedIrradianceTable
{
    mtd describe(renderer: *const Renderer, scene: *const Scene)
    {
        let count = scene.bakedIrradiance.count
        if not count
        {
            return
        }

        .data.resize(count * Shading.BakedIrradianceStride)
        for ref binding, index in scene.bakedIrradiance
        {
            let image = scene.imageOf(binding.map)
            let record = .registerImage(renderer, image, true)
            let sampler = samplerOf(renderer, scene, binding.map.texture)
            let rows  = TextureMapping.of(binding.map)
            let first = index * Shading.BakedIrradianceStride
            .data[first] = rows.row0
            .data[first + 1] = rows.row1
            .data[first + 2] = {cast #bit(f32, record), cast #bit(f32, sampler), cast #bit(f32, binding.map.texCoord), binding.strength}

            let direction = ref binding.direction
            let coefficients = scene.imageOf({texture: direction.texture})
            if coefficients != NoImage
            {
                let location = .registerImage(renderer, coefficients, false)
                let directionSampler = samplerOf(renderer, scene, direction.texture)
                .data[first + 1].w = cast #bit(f32, cast(u32, .data.count))
                .data.add([direction.scale, direction.offset, {cast #bit(f32, location), cast #bit(f32, directionSampler), 0, 0}])
            }

            if let streaming = renderer.imageStreaming
            {
                let color = streaming.images[image].stage != .Idle ? image : NoImage
                let data = coefficients != NoImage and streaming.images[coefficients].stage != .Idle ? coefficients : NoImage
                if color != NoImage or data != NoImage
                {
                    if .demand.isEmpty()
                    {
                        .demand.resize(count)
                    }

                    let axes = binding.map.transform.axes()
                    let scale = Math.max(axes.u.length(), axes.v.length())
                    .demand[index] = {image: color, coefficients: data, set: binding.map.texCoord, scale: scale}
                }
            }
        }

        .dirty.markAll()
    }

    private func samplerOf(renderer: *const Renderer, scene: *const Scene, texture: u32)->u32
    {
        let sampler = scene.textures[texture].sampler
        return sampler < scene.samplers.count ? renderer.samplerEntries[sampler].index : renderer.clampEntry.index
    }

    private func imageKey(image: u32, color: bool)->u64 => cast(u64, image) * 2 + cast(u64, color)

    private mtd registerImage(renderer: *const Renderer, image: u32, color: bool)->u32
    {
        let key = imageKey(image, color)
        if let found = .atlas.tryFind(key)
        {
            return found.value
        }

        let record = cast(u32, .data.count)
        let entry = color ? renderer.colorEntries[image] : renderer.dataEntries[image]
        let texture = renderer.isImagePlaceholder(entry) ? 0 : entry.index
        .data.add({cast #bit(f32, texture), 0, 0, 0})
        .atlas[key] = record
        return record
    }

    mtd publish(image, texture: u32, color: bool)
    {
        if let found = .atlas.tryFind(imageKey(image, color))
        {
            let entry = ref .data[found.value].x
            if cast #bit(u32, deref entry) != texture
            {
                deref entry = cast #bit(f32, texture)
                .dirty.mark(found.value)
            }
        }
    }

    mtd upload(device: IDevice) fail
    {
        if .dirty.isClean()
        {
            return
        }

        try .dirty.write(device, ref .buffer, .data.toSlice(), 1)
        if .demand.isEmpty()
        {
            .data  = {}
            .atlas = {}
        }
    }

    mtd release(device: IDevice)
    {
        .buffer.release(device)
        deref me = {}
    }
}
