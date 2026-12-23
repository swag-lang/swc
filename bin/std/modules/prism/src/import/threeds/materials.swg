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
        let base    = .load(ref entry.diffuseMap, .BaseColor)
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

        with var map: Obj.MaterialMap
        {
            .role      = role
            .name      = entry.name
            .clamp     = entry.clamps
            .channel   = role == .Opacity ? .Luminance : .Default
            .transform = placementOf(entry)
        }

        let result = .images.load(.scene, ref .files, ref map)
        return entry.mirrors and not entry.clamps ? .images.wrapped(.scene, result, .MirroredRepeat, .MirroredRepeat) : result
    }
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
