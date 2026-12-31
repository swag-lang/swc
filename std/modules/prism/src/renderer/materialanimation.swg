#global internal

using Core, Core.Math

// A scene material that a clip animates, as the renderer draws it.
struct AnimatedMaterial
{
    index:   u32          // Index in `Renderer.materials`.
    rest:    Material     // Its values in the scene.
    reach:   Material     // Values that turn on everything the clips can turn on: they choose its shaders.
    current: Material     // Values the material table holds.
    filters: bool         // Whether the clips can make it filter the light of its shadows.
}

// Returns the materials that the clips of `scene` animate.
//
// Shaders are chosen from the features of a material, which its values decide: a clearcoat that
// starts at zero has none at rest. The animated properties therefore take values in `reach` that
// have every feature a clip can give, so that a playback never needs another shader. A feature
// whose value is zero shades as one that is absent.
func findAnimatedMaterials(scene: *const Scene)->Array!{AnimatedMaterial}
{
    var result: #returntype
    var known:  HashTable!{u32, u32}
    for clip in scene.animations
    {
        for channel in clip.channels where channel.path.target() == .Material
        {
            if not known.contains(channel.target)
            {
                discard known.add(channel.target, cast(u32, result.count))
                var rest: Material = scene.materials[channel.target]
                rest.name.clear()
                result.add(AnimatedMaterial{index: channel.target, rest: rest, reach: rest, current: rest})
            }

            let entry   = known.tryFind(channel.target)
            let numbers = materialNumbers(ref result[entry!.value].reach, channel.path, channel.slot, channel.parameterIndex)
            for component in channel.path.components()
            {
                numbers[component] = reachedNumber(channel.path, channel.slot)
            }
        }
    }

    for ref material in result
    {
        let reach = ref material.reach
        material.filters = not reach.unlit and (reach.transmission > 0 or filtersDiffuseLight(reach)) or reach.alphaMode == .Blend
    }

    return result
}

// Returns a value of property `path` away from every value that a shader could do without.
private func reachedNumber(path: AnimationPath, slot: TextureSlot)->f32
{
    // Textures that share a lookup only do while their transforms stay equal.
    return path == .TextureOffset ? cast(f32, slot) + 1.25 : 0.375
}

// The foliage lobe describes light scattered toward the eye at an opaque
// surface. Only a transmitting sheet filters rays continuing past it.
private func filtersDiffuseLight(material: *const Material)->bool
    => material.diffuseTransmission.model == .Split and material.diffuseTransmission.factor > 0

// Reports whether shadow maps filter light through a surface of `material` instead of stopping it.
func filtersLight(material: *const Material)->bool
{
    if material.shadowless
    {
        return false
    }

    let transparent      = material.alphaMode == .Blend or (not material.unlit and material.transmission > 0)
    let thinTransmission = not transparent and
                           not material.unlit and
                           filtersDiffuseLight(material) and
                           material.diffuseTransmission.color != Vector3{} and
                           (material.metallic < 1 or material.texture(.MetallicRoughness).isPresent())
    return (material.alphaMode == .Blend and material.baseColor.w > 0) or
           thinTransmission or
           RayScene.isThinGlass(deref material) or
           RayScene.isClearShell(deref material)
}

// Reports whether a surface of `material` lets light through without filtering it in shadow maps.
func castsNoShadow(material: *const Material)->bool
{
    return material.shadowless or ((material.alphaMode == .Blend or (not material.unlit and material.transmission > 0)) and not filtersLight(material))
}

impl Renderer
{
    // Returns the entry of material `index` in `animatedMaterials`, or null when no clip changes it.
    mtd const animatedMaterial(index: u32)->maybe *const AnimatedMaterial
    {
        for ref material in .animatedMaterials where material.index == index
        {
            return material
        }

        return null
    }

    // Gives the materials that clips animate the values they have in `world`, in the material table
    // and in what the preparation of draws reads. A world that never posed them draws the authored
    // ones.
    //
    // The first job that prepares the draws of a frame calls it: the passes of the frame before no
    // longer read what it changes, and the table goes to the buffer of the frame's slot.
    mtd applyWorldMaterials(world: *const RenderWorld)
        where .animatedMaterials keeps world
    {
        if .materialRevision == world.materialRevision or .animatedMaterials.isEmpty()
        {
            return
        }

        .materialRevision = world.materialRevision
        for ref material, entry in .animatedMaterials
        {
            let value = world.material(material.index, entry) orelse ref material.rest
            if sameMaterial(ref material.current, value)
            {
                continue
            }

            material.current = deref value

            // The renderer sets the texture entries, the maps that views override and the scale of
            // streamed normals, whatever the values of the material are.
            let record = ref .materialTable[material.index]
            var next   = Shading.MaterialConstants.from(material.current)
            next.shaderMaps        = record.shaderMaps
            next.maps              = record.maps
            next.terrainLayers     = record.terrainLayers
            next.terrainParameters = record.terrainParameters
            next.wetnessResponse   = record.wetnessResponse
            next.emissive.w        = record.emissive.w
            next.imagePublication = record.imagePublication
            next.virtualBaseColor = record.virtualBaseColor
            next.virtualFeedbackBase = record.virtualFeedbackBase
            for slot in Shading.FirstShaderTexture
            {
                next.mappings[slot * 2 + 1].w = record.mappings[slot * 2 + 1].w
            }

            deref record = next
            .markMaterial(material.index)
            let gpu = ref .materials[material.index]
            gpu.filtersLight  = filtersLight(ref material.current)
            gpu.castsNoShadow = castsNoShadow(ref material.current)
        }
    }
}
