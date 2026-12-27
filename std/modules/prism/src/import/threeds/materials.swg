#global namespace ThreeDs

using Core, Core.Math

// Converts the materials of a file as its meshes use them.
struct MaterialLibrary
{
    document: *const Document
    scene:    *Scene
    files:    Obj.FileLocator
    images:   Obj.MapImages
    hasFiles: bool     // Whether the file has a directory to find its images in.
    known:    HashTable!{string, u32}     // Scene material of each name.
}

impl MaterialLibrary
{
    // Returns the scene material named `name`, or `NoMaterial` when the file does not have it.
    mtd resolve(name: string)->u32
    {
        if let entry = .known.tryFind(name)
        {
            return entry.value
        }

        for ref entry in .document.materials where entry.name == name
        {
            let result = cast(u32, .scene.materials.count)
            .scene.materials.add(.convert(entry))
            .known.add(entry.name.toString(), result)
            return result
        }

        .known.add(name, NoMaterial)
        return NoMaterial
    }

    // Converts a material the way the other importers convert a Phong one.
    private mtd convert(entry: *const MaterialEntry)->Material
    {
        var result: #returntype
        let base    = .loadBase(entry)
        let color   = base.isPresent() ? Vector3{1, 1, 1} : entry.diffuse
        let opacity = .load(ref entry.opacityMap, .Opacity)
        result.name        = entry.name
        result.metallic    = entry.isMetal ? 1 : 0
        result.doubleSided = entry.isTwoSided
        result.baseColor   = {color.x, color.y, color.z, opacity.isPresent() ? 1 : 1 - entry.transparency}
        result.alphaMode   = opacity.isPresent() or entry.transparency > 0 ? .Blend : .Opaque
        result.setTexture(.BaseColor, base)
        result.setTexture(.Opacity, opacity)

        // The width of a highlight is a power of two of its Phong exponent, up to 1024.
        result.roughness = Obj.roughnessFromShininess(Math.pow(2_f32, entry.shininess * 10))
        if entry.shininessMap.isUsed() and .hasFiles
        {
            let map    = mapOf(ref entry.shininessMap, .Shininess)
            let sheen  = .images.loadGlossiness(.scene, ref .files, ref map, entry.shininess, entry.shininessMap.amount)
            let placed = .wrappedAs(ref entry.shininessMap, sheen)
            if placed.isPresent()
            {
                result.roughness = 1
                result.setTexture(.MetallicRoughness, placed)
            }
        }

        if not entry.isMetal
        {
            let shine = .load(ref entry.specularMap, .SpecularColor)
            result.specular.color = shine.isPresent() ? Vector3{1, 1, 1} * entry.strength : entry.specular * entry.strength
            result.setTexture(.SpecularColor, shine)
        }

        let glow = .load(ref entry.glowMap, .Emissive)
        if glow.isPresent()
        {
            result.emissive = Vector3{1, 1, 1} * entry.glowMap.amount
            result.setTexture(.Emissive, glow)
        }
        else if entry.glow > 0
        {
            // A surface that glows shows its own color.
            result.emissive = color * entry.glow
            result.setTexture(.Emissive, base)
        }

        if entry.reflection.isUsed()
        {
            result.setTexture(.Reflection, .load(ref entry.reflection, .Emissive))
            result.reflectionStrength  = entry.reflection.amount
            result.reflectionSphereMap = true
        }

        let bump = .load(ref entry.bumpMap, .Bump)
        if bump.isPresent()
        {
            result.normalScale = entry.bumpMap.amount
            result.setTexture(.Normal, bump)
        }

        return result
    }

    private mtd load(entry: *const MapEntry, role: Obj.MapRole)->TextureRef
    {
        if entry.name.isEmpty() or not .hasFiles
        {
            return {}
        }

        let map = mapOf(entry, role)
        return .wrappedAs(entry, .images.load(.scene, ref .files, ref map))
    }

    // Loads the image of the color: the first texture alone, or what the second one and the color of
    // the material leave of it.
    private mtd loadBase(entry: *const MaterialEntry)->TextureRef
    {
        let first     = ref entry.diffuseMap
        let second    = ref entry.secondMap
        let hasFirst  = first.isUsed()
        var hasSecond = second.isUsed()
        if hasFirst and hasSecond and not first.isPlacedAs(second)
        {
            .scene.noteIgnored("3DS second texture placed apart from the first")
            hasSecond = false
        }

        if not .hasFiles or not (hasFirst or hasSecond)
        {
            return {}
        }

        if not hasSecond and first.amount == 1
        {
            return .load(first, .BaseColor)
        }

        let bottom = mapOf(first, .BaseColor)
        let top    = mapOf(hasSecond ? second : first, .BaseColor)
        let result = .images.loadLayers(.scene,
                                        ref .files,
                                        entry.diffuse,
                                        hasFirst and hasSecond ? ref bottom : null,
                                        first.amount,
                                        ref top,
                                        hasSecond ? second.amount : first.amount)
        return .wrappedAs(hasSecond ? second : first, result)
    }

    private mtd wrappedAs(entry: *const MapEntry, texture: TextureRef)->TextureRef
    {
        return entry.mirrors and not entry.clamps ? .images.wrapped(.scene, texture, .MirroredRepeat, .MirroredRepeat) : texture
    }
}

impl MapEntry
{
    // Whether the map names an image and shows some of it.
    mtd const isUsed()->bool => not .name.isEmpty() and .amount > 0

    mtd const isPlacedAs(other: MapEntry)->bool
        => .scale == other.scale and
           .offset == other.offset and
           .rotation == other.rotation and
           .clamps == other.clamps and
           .mirrors == other.mirrors
}

private func mapOf(entry: *const MapEntry, role: Obj.MapRole)->Obj.MaterialMap
{
    with var result: #returntype
    {
        .role      = role
        .name      = entry.name
        .clamp     = entry.clamps
        .channel   = role == .Opacity ? .Luminance : .Default
        .transform = placementOf(entry)
    }

    return result
}

// Returns the transform that repeats, turns around its center, then moves an image, V pointing down.
private func placementOf(entry: *const MapEntry)->TextureTransform
{
    let angle  = Math.toRadians(entry.rotation)
    let cosine = Math.cos(angle)
    let sine   = Math.sin(angle)
    let center = Vector2{entry.scale.x, entry.scale.y} / 2
    let turned = Vector2{cosine * center.x + sine * center.y, cosine * center.y - sine * center.x}
    var result: #returntype
    result.scale    = entry.scale
    result.rotation = Angle.fromRadians(angle)

    // The scale keeps the lower left corner of the image in place.
    result.offset = {center.x - turned.x + entry.offset.x, center.y - turned.y + 1 - entry.scale.y - entry.offset.y}
    return result
}
