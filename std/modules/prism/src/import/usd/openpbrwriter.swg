#global namespace Usd

using Core, Core.Math

// Writes the layers that `UsdPreviewSurface` lacks as an OpenPBR surface of MaterialX.
//
// A [[Prism.Material]] and OpenPBR agree on the base, its metalness and roughness, the coat, the
// emission and the thin film. The rest is translated:
//
// - Sheen is the fuzz layer at full weight, whose color is the one of the sheen.
// - A wall without thickness is thin-walled. The base color tints the light it transmits.
// - A volume absorbs light over the transmission depth. OpenPBR has a single transmission color, so
//   the one of a volume that the base color tints too includes that tint over its thickness.
// - Diffuse transmission is the subsurface layer of a thin wall that scatters everything across.
// - Dispersion is 20 over the Abbe number.
// - Anisotropy changes the roughness with it: see [[AnisotropicLobe]].
//
// OpenPBR has no occlusion, which stays in the preview surface alone, and its specular weight dims
// metals too. Its fuzz is another model than the sheen of glTF.
struct OpenPbrWriter
{
    writer:   *SceneWriter
    source:   *const Material
    material: u32     // Prim of the material.
    surface:  u32     // Prim of the surface shader.
    images:   [TextureSlotCount] String     // Output of the image node of each slot, once written.
}

// Reports whether `material` has a look that needs an OpenPBR surface. `isTinted` says that vertex
// colors tint a base color which is not plain white.
func needsOpenPbr(material: Material, isTinted: bool)->bool
{
    const Layers = MaterialFeatures.Specular |
                   .Sheen |
                   .Transmission |
                   .Iridescence |
                   .Anisotropy |
                   .DiffuseTransmission |
                   .Subsurface
    if material.unlit
    {
        return false
    }

    let hasCoatNormal = material.clearcoat.factor > 0 and material.texture(.ClearcoatNormal).isPresent()
    return isTinted or hasCoatNormal or (material.features() & Layers) != .None
}

impl SceneWriter
{
    // Reports whether the clip shows a layer of `source` that needs an OpenPBR surface.
    mtd const animatesLayers(source: Material)->bool
    {
        if source.unlit
        {
            return false
        }

        for path in [AnimationPath.Specular, .SpecularColor, .SheenColor, .Transmission, .Iridescence, .AnisotropyStrength, .DiffuseTransmission]
        {
            if .animates(path)
            {
                return true
            }
        }

        return .animates(.Clearcoat) and source.texture(.ClearcoatNormal).isPresent()
    }

    // Reports whether a number of the OpenPBR surface of `source` is not in proportion to an
    // animated property.
    mtd const bendsOpenPbr(source: Material)->bool
    {
        // The width of an anisotropic lobe, the tint of a volume, and the two parts of a dispersion.
        let volume      = source.volume
        let isStretched = source.anisotropy.strength > 0 and .animates(.Roughness)
        let isVolume    = volume.thickness > 0 or .animates(.Thickness)
        let isAbsorbing = isVolume and (Math.isFinite(volume.attenuationDistance) or .animates(.AttenuationDistance))
        return isStretched or
               .animates(.AnisotropyStrength) or
               .animates(.Dispersion) or
               (isAbsorbing and
                (.animates(.BaseColor) or
                 .animates(.Thickness) or
                 .animates(.AttenuationDistance) or
                 .animates(.AttenuationColor)))
    }

    // Writes the OpenPBR surface of `source` in the prim `material`.
    mtd writeOpenPbr(material: u32, source: Material, isTinted: bool) fail
    {
        let surface = .addShader(material, "OpenPbr", "ND_open_pbr_surface_surfaceshader")
        .layer.prims[surface].author("outputs:out", "token", Value{})
        let output = Format.toString("%.outputs:out", .layer.pathOf(surface))
        .layer.prims[material].connect("outputs:mtlx:surface", "token", output)

        var writer = OpenPbrWriter{writer: me, source: ref source, material: material, surface: surface}
        try writer.write(isTinted)
    }
}

private impl OpenPbrWriter
{
    mtd write(isTinted: bool) fail
    {
        try .writeBase(isTinted)
        try .writeLobe()
        try .writeCoat()
        try .writeEmission()
        try .writeTransmission()
        .writeSubsurface()

        let sheen = .source.sheen
        if sheen.color != Vector3.Zero or .writer.animates(.SheenColor)
        {
            let color = try .colorOf(.SheenColor, sheen.color)
            .setNumber("fuzz_weight", 1)
            .setColor("fuzz_color", sheen.color, color)
            .setNumber("fuzz_roughness", sheen.roughness, try .scalarOf(.SheenRoughness, 3, sheen.roughness))
        }

        let film = .source.iridescence
        if film.factor > 0 or .writer.animates(.Iridescence)
        {
            // Micrometers here, nanometers in the scene.
            let thinnest = film.thicknessMinimum / 1000
            let thickest = film.thicknessMaximum / 1000
            let texture  = try .scalarOf(.IridescenceThickness, 1, thickest - thinnest, thinnest)
            .setNumber("thin_film_weight", film.factor, try .scalarOf(.Iridescence, 0, film.factor))
            .setNumber("thin_film_thickness", thickest, texture)
            .setNumber("thin_film_ior", film.ior)
        }
    }

    // Writes the base color, its coverage, the metalness and the normal.
    mtd writeBase(isTinted: bool) fail
    {
        let factor = .source.baseColor
        let color  = Vector3{factor.x, factor.y, factor.z}
        var base   = try .colorOf(.BaseColor, color)
        if isTinted
        {
            // Primitives without vertex colors are left as they are.
            let reader = .addNode("VertexColor", "ND_geompropvalue_color3", "color3f")
            let prim   = ref .writer.layer.prims[reader]
            prim.author("inputs:geomprop", "string", Value.ofString(.String, "displayColor"))
            prim.author("inputs:default", "color3f", scalarValue!{Vector3}(.Vec3f, {1, 1, 1}))

            let product = .addNode("TintedBaseColor", "ND_multiply_color3", "color3f")
            .setInput(product, "in1", "color3f", .outputOf(reader))
            if base.isEmpty()
            {
                .writer.layer.prims[product].author("inputs:in2", "color3f", scalarValue!{Vector3}(.Vec3f, color))
            }
            else
            {
                .setInput(product, "in2", "color3f", base)
            }

            base = .outputOf(product)
        }

        .setColor("base_color", color, base)
        .setNumber("base_metalness", .source.metallic, try .scalarOf(.MetallicRoughness, 2, .source.metallic))
        try .writeNormal("geometry_normal", .Normal, .source.normalScale)

        if .source.alphaMode == .Opaque
        {
            return
        }

        var opacity = try .scalarOf(.BaseColor, 3, factor.w)
        let mask    = try .scalarOf(.Opacity, 0, opacity.isEmpty() ? factor.w : 1)
        if opacity.isEmpty()
        {
            opacity = mask
        }
        else if mask.count
        {
            let product = .addNode("MaskedOpacity", "ND_multiply_float", "float")
            .setInput(product, "in1", "float", opacity)
            .setInput(product, "in2", "float", mask)
            opacity = .outputOf(product)
        }

        if .source.alphaMode == .Mask and (.source.alphaCutoff > 0 or .writer.animates(.AlphaCutoff))
        {
            let test = .addNode("Coverage", "ND_ifgreatereq_float", "float")
            .setNumberOf(test, "value1", factor.w, opacity)
            .setNumberOf(test, "value2", .writer.cutoffOf(deref .source))
            .setNumberOf(test, "in1", 1)
            .setNumberOf(test, "in2", 0)
            opacity = .outputOf(test)
        }

        .setNumber("geometry_opacity", factor.w, opacity)
    }

    // Writes the specular lobe: its strength, color, roughness and anisotropy.
    mtd writeLobe() fail
    {
        let specular  = .source.specular
        let roughness = try .scalarOf(.MetallicRoughness, 1, .source.roughness)
        .setNumber("specular_ior", .source.ior)
        .setNumber("specular_weight", specular.factor, try .scalarOf(.Specular, 3, specular.factor))
        .setColor("specular_color", specular.color, try .colorOf(.SpecularColor, specular.color))

        let strength = .source.anisotropy.strength
        if strength <= 0 and not .writer.animates(.AnisotropyStrength)
        {
            .setNumber("specular_roughness", .source.roughness, roughness)
            return
        }

        let map         = try .imageOf(.Anisotropy)
        let hasTextures = roughness.count > 0 or map.count > 0
        let lobe        = AnisotropicLobe{.source.roughness, strength}.toOpenPbr(hasTextures)
        let texture     = try .scalarOf(.Anisotropy, 2, lobe.anisotropy)
        .setNumber("specular_roughness", lobe.roughness, roughness)
        .setNumber("specular_roughness_anisotropy", lobe.anisotropy, texture)
        if map.count
        {
            // The direction of each texel has no input: the custom attribute keeps it.
            let vector = .convertImage(.Anisotropy, map)
            .writer.layer.prims[.material].connect(AnisotropyAttribute, "float3", vector)
            .writer.layer.prims[.material].properties.backPtr().custom = true
        }

        let rotation = .source.anisotropy.rotation
        if rotation.radians != 0 or .writer.animates(.AnisotropyRotation)
        {
            // Turn the tangent around the normal. The node turns clockwise.
            let tangent = .addNode("SurfaceTangent", "ND_tangent_vector3", "float3")
            let normal  = .addNode("SurfaceNormal", "ND_normal_vector3", "float3")
            let turned  = .addNode("TurnedTangent", "ND_rotate3d_vector3", "float3")
            .writer.layer.prims[tangent].author("inputs:space", "string", Value.ofString(.String, "world"))
            .writer.layer.prims[normal].author("inputs:space", "string", Value.ofString(.String, "world"))
            .setInput(turned, "in", "float3", .outputOf(tangent))
            .setInput(turned, "axis", "float3", .outputOf(normal))
            .setNumberOf(turned, "amount", -rotation.toDegrees())
            .setInput(.surface, "geometry_tangent", "float3", .outputOf(turned))
        }
    }

    mtd writeCoat() fail
    {
        let coat = .source.clearcoat
        if coat.factor <= 0 and not .writer.animates(.Clearcoat)
        {
            return
        }

        // The coat of glTF has the index of glass and does not darken what it covers.
        .setNumber("coat_weight", coat.factor, try .scalarOf(.Clearcoat, 0, coat.factor))
        .setNumber("coat_roughness", coat.roughness, try .scalarOf(.ClearcoatRoughness, 1, coat.roughness))
        .setNumber("coat_ior", 1.5)
        .setNumber("coat_darkening", 0)
        try .writeNormal("geometry_coat_normal", .ClearcoatNormal, coat.normalScale)
    }

    mtd writeEmission() fail
    {
        let color     = .source.emissive
        let isColored = color != Vector3.Zero or .writer.animates(.Emissive)
        if isColored and (.source.emissiveStrength > 0 or .writer.animates(.EmissiveStrength))
        {
            .setNumber("emission_luminance", .source.emissiveStrength)
            .setColor("emission_color", color, try .colorOf(.Emissive, color))
        }
    }

    // Writes a solid scattering layer when the OpenPBR slot is available.
    mtd writeSubsurface()
    {
        let scatter = .source.subsurface
        if not (.source.features() & .Subsurface) or
           .source.diffuseTransmission.factor > 0 or
           .writer.animates(.DiffuseTransmission) or
           .source.volume.thickness > 0 or
           .writer.animates(.Thickness)
        {
            return
        }

        let surface = ref .writer.layer.prims[.surface]
        surface.author("inputs:geometry_thin_walled", "bool", scalarValue!{bool}(.Bool, false))
        let radius = Math.max(scatter.radius.x, Math.max(scatter.radius.y, scatter.radius.z))
        .setNumber("subsurface_weight", scatter.factor)
        .setNumber("subsurface_radius", cast(f32, cast(f64, radius) / .writer.options.metersPerUnit))
        .setColor("subsurface_radius_scale", scatter.radius / radius)
        let base = .source.baseColor
        .setColor("subsurface_color", scatter.useBaseColor ? Vector3{base.x, base.y, base.z} : scatter.color)
        if scatter.useBaseColor
        {
            .setCustom(SubsurfaceBaseAttribute, "bool", scalarValue!{bool}(.Bool, true))
        }
    }

    // Writes the light that goes through: refracted, absorbed, dispersed or scattered.
    mtd writeTransmission() fail
    {
        let scatter = .source.diffuseTransmission
        let volume  = .source.volume
        let isThin  = volume.thickness <= 0 and not .writer.animates(.Thickness)
        let isClear = .source.transmission > 0 or .writer.animates(.Transmission)
        let isMilky = scatter.factor > 0 or .writer.animates(.DiffuseTransmission)
        if not isClear and not isMilky
        {
            return
        }

        let surface = ref .writer.layer.prims[.surface]
        if not (.source.features() & .Subsurface) or isMilky or not isThin
        {
            surface.author("inputs:geometry_thin_walled", "bool", scalarValue!{bool}(.Bool, isThin))
        }

        if isClear
        {
            .setNumber("transmission_weight", .source.transmission, try .scalarOf(.Transmission, 0, .source.transmission))
            try .writeTransmissionColor()

            // The scale is at most one.
            if .source.dispersion > 0 or .writer.animates(.Dispersion)
            {
                let excess = Math.max(.source.dispersion, 1)
                .setNumber("transmission_dispersion_scale", .source.dispersion / excess)
                .setNumber("transmission_dispersion_abbe_number", 20 / excess)
            }
        }

        if isMilky
        {
            .setNumber("subsurface_weight", scatter.factor, try .scalarOf(.DiffuseTransmission, 3, scatter.factor))
            .setColor("subsurface_color", scatter.color, try .colorOf(.DiffuseTransmissionColor, scatter.color))
            .setNumber("subsurface_scatter_anisotropy", 1)
        }

        if not isThin
        {
            .setCustom(ThicknessAttribute, "float", scalarValue!{f32}(.Float, volume.thickness), try .scalarOf(.Thickness, 1, volume.thickness))
            if volume.refractionPlane
            {
                .setCustom(RefractionPlaneAttribute, "bool", scalarValue!{bool}(.Bool, true))
            }
        }
    }

    // Writes the color of transmitted light: the tint of the surface, or the absorption of the
    // volume when it has some.
    mtd writeTransmissionColor() fail
    {
        let volume      = .source.volume
        let isLimited   = Math.isFinite(volume.attenuationDistance) and volume.attenuationDistance > 0
        let isAbsorbing = (volume.thickness > 0 or .writer.animates(.Thickness)) and
                          (isLimited or .writer.animates(.AttenuationDistance))
        let tint    = Vector3{.source.baseColor.x, .source.baseColor.y, .source.baseColor.z}
        let texture = try .colorOf(.BaseColor, tint)
        if not isAbsorbing
        {
            .setColor("transmission_color", tint, texture)
            return
        }

        // Light crosses the thickness, so the tint becomes the absorption that gives it there.
        var color = volume.attenuationColor
        if texture.isEmpty() and
           tint != (Vector3{1, 1, 1}) and
           isLimited and
           volume.thickness > 0
        {
            let crossings = volume.attenuationDistance / volume.thickness
            color.x *= Math.pow(Math.saturate(tint.x), crossings)
            color.y *= Math.pow(Math.saturate(tint.y), crossings)
            color.z *= Math.pow(Math.saturate(tint.z), crossings)
        }

        .setNumber("transmission_depth", isLimited ? volume.attenuationDistance : 0)
        .setColor("transmission_color", color)
        .setCustom(AttenuationColorAttribute, "color3f", scalarValue!{Vector3}(.Vec3f, volume.attenuationColor))
    }

    mtd writeNormal(name: string, slot: TextureSlot, scale: f32) fail
    {
        let image = try .imageOf(slot)
        if image.isEmpty()
        {
            return
        }

        let vector = .convertImage(slot, image)
        let node   = .addNode(Format.toString("%Map", slotName(slot)), "ND_normalmap_float", "float3")
        .setInput(node, "in", "float3", vector)
        .setNumberOf(node, "scale", scale)
        .setInput(.surface, name, "float3", .outputOf(node))
    }
}

// Nodes. A connection is the path of the output it reads, empty for a constant.
private impl OpenPbrWriter
{
    // Adds a node with one output of type `typeName`, and returns its prim.
    mtd addNode(name, id, typeName: string)->u32
    {
        let result = .writer.addShader(.material, Format.toString("Mtlx%", name), id)
        .writer.layer.prims[result].author("outputs:out", typeName, Value{})
        return result
    }

    mtd const outputOf(node: u32)->String => Format.toString("%.outputs:out", .writer.layer.pathOf(node))

    mtd setInput(node: u32, name, typeName: string, source: string)
    {
        .writer.layer.prims[node].connect(Format.toString("inputs:%", name), typeName, source)
    }

    mtd setNumberOf(node: u32, name: string, value: f32, source = "")
    {
        if source.count
        {
            .setInput(node, name, "float", source)
            return
        }

        .writer.layer.prims[node].author(Format.toString("inputs:%", name), "float", scalarValue!{f32}(.Float, value))
    }

    mtd setNumber(name: string, value: f32, source = "")
    {
        .setNumberOf(.surface, name, value, source)
    }

    mtd setColor(name: string, value: Vector3, source = "")
    {
        if source.count
        {
            .setInput(.surface, name, "color3f", source)
            return
        }

        .writer.layer.prims[.surface].author(Format.toString("inputs:%", name), "color3f", scalarValue!{Vector3}(.Vec3f, value))
    }

    // Appends a custom attribute to the material.
    mtd setCustom(name, typeName: string, value: Value, source = "")
    {
        let prim = ref .writer.layer.prims[.material]
        if source.count
        {
            prim.connect(name, typeName, source)
        }
        else
        {
            prim.author(name, typeName, value)
        }

        prim.properties.backPtr().custom = true
    }

    // Returns the output of the image node of `slot`, four channels wide, written on its first use.
    // It is empty when the slot has no image.
    mtd imageOf(slot: TextureSlot)->String fail
    {
        let known     = ref .images[cast(u32, slot)]
        let reference = .source.texture(slot)
        let file      = try .writer.textureFile(reference)
        if known.count or file.isEmpty()
        {
            return deref known
        }

        // Floating-point images hold linear light; the others store colors in sRGB.
        let isColor     = holdsColor(slot)
        let coordinates = .coordinatesOf(reference, slotName(slot), .writer.animatesCoordinates(slot))
        let node        = .addNode(slotName(slot), isColor ? "ND_image_color4" : "ND_image_vector4", isColor ? "color4f" : "float4")
        let prim        = ref .writer.layer.prims[node]
        let asset       = prim.author("inputs:file", "asset", Value.ofString(.AssetPath, Format.toString("./%", file)))
        if isColor
        {
            asset.addMetadata("colorSpace", Value.ofToken(file.endsWith(".exr") ? "lin_rec709" : "srgb_texture"))
        }

        let sampler = .writer.scene.samplerOf(reference)
        prim.author("inputs:uaddressmode", "string", Value.ofString(.String, addressMode(sampler.wrapS)))
        prim.author("inputs:vaddressmode", "string", Value.ofString(.String, addressMode(sampler.wrapT)))
        prim.connect("inputs:texcoord", "float2", coordinates)
        .images[cast(u32, slot)] = .outputOf(node)
        return .images[cast(u32, slot)]
    }

    // Returns the output that holds the coordinates `reference` reads. `isMoving` keeps a transform
    // that is the identity at rest.
    mtd coordinatesOf(reference: TextureRef, textureName: string, isMoving: bool)->String
    {
        let set    = texCoordName(reference.texCoord)
        let name   = Format.toString("MtlxTexCoord_%", set)
        var reader = NoPrim
        for child in .writer.layer.prims[.material].children where .writer.layer.prims[child].name == name
        {
            reader = child
        }

        if reader == NoPrim
        {
            reader = .addNode(Format.toString("TexCoord_%", set), "ND_geompropvalue_vector2", "float2")
            .writer.layer.prims[reader].author("inputs:geomprop", "string", Value.ofString(.String, set))
        }

        if reference.transform.isIdentity() and not isMoving
        {
            return .outputOf(reader)
        }

        var source = reader
        if reference.transform.skew != 0
        {
            source = .addNode(Format.toString("%Turn", textureName), "ND_UsdTransform2d", "float2")
            .setInput(source, "in", "float2", .outputOf(reader))
            .writer.layer.prims[source].authorTurn(reference.transform)
        }

        let node = .addNode(Format.toString("%Transform", textureName), "ND_UsdTransform2d", "float2")
        .setInput(node, "in", "float2", .outputOf(source))
        .writer.layer.prims[node].authorTransform(reference.transform)
        return .outputOf(node)
    }

    // Drops the alpha of the image node output `image` of `slot`. A slot is converted once.
    mtd convertImage(slot: TextureSlot, image: string)->String
    {
        let isColor = holdsColor(slot)
        let node    = .addNode(Format.toString("%Rgb", slotName(slot)),
                               isColor ? "ND_convert_color4_color3" : "ND_convert_vector4_vector3",
                               isColor ? "color3f" : "float3")
        .setInput(node, "in", isColor ? "color4f" : "float4", image)
        return .outputOf(node)
    }

    // Returns the output that multiplies the color of `slot` by `factor`, empty without an image.
    // The base color is asked for twice, and written once.
    mtd colorOf(slot: TextureSlot, factor: Vector3)->String fail
    {
        let image = try .imageOf(slot)
        if image.isEmpty()
        {
            return {}
        }

        let isScaled = factor != Vector3{1, 1, 1} or .writer.isAnimated()
        let suffix   = isScaled ? "Scaled" : "Rgb"
        let name     = String.join("Mtlx", slotName(slot), suffix)
        for child in .writer.layer.prims[.material].children where .writer.layer.prims[child].name == name
        {
            return .outputOf(child)
        }

        let color = .convertImage(slot, image)
        if not isScaled
        {
            return color
        }

        let node = .addNode(Format.toString("%Scaled", slotName(slot)), "ND_multiply_color3", "color3f")
        .setInput(node, "in1", "color3f", color)
        .writer.layer.prims[node].author("inputs:in2", "color3f", scalarValue!{Vector3}(.Vec3f, factor))
        return .outputOf(node)
    }

    // Returns the output that gives `channel` of the image of `slot`, multiplied by `factor` then
    // offset by `added`, empty without an image.
    mtd scalarOf(slot: TextureSlot, channel: u32, factor: f32, added = 0_f32)->String fail
    {
        const Channels = ["R", "G", "B", "A"]
        let image = try .imageOf(slot)
        if image.isEmpty()
        {
            return {}
        }

        let isColor = holdsColor(slot)
        let name    = Format.toString("%_%", slotName(slot), Channels[channel])
        let extract = .addNode(name, isColor ? "ND_extract_color4" : "ND_extract_vector4", "float")
        .setInput(extract, "in", isColor ? "color4f" : "float4", image)
        .writer.layer.prims[extract].author("inputs:index", "int", scalarValue!{s32}(.Int, cast(s32, channel)))

        var result = .outputOf(extract)
        if factor != 1 or .writer.isAnimated()
        {
            let product = .addNode(Format.toString("%_Scaled", name), "ND_multiply_float", "float")
            .setInput(product, "in1", "float", result)
            .setNumberOf(product, "in2", factor)
            result = .outputOf(product)
        }

        if added != 0 or (slot == .IridescenceThickness and .writer.isAnimated())
        {
            let sum = .addNode(Format.toString("%_Offset", name), "ND_add_float", "float")
            .setInput(sum, "in1", "float", result)
            .setNumberOf(sum, "in2", added)
            result = .outputOf(sum)
        }

        return result
    }
}

private func slotName(slot: TextureSlot)->String
{
    var kind = slot
    return Reflection.enumName(TextureSlot, ref kind, fullyQualified: false)
}

private func addressMode(wrap: TextureWrap)->string
{
    switch wrap
    {
    case .Repeat:         return "periodic"
    case .ClampToEdge:    return "clamp"
    case .MirroredRepeat: return "mirror"
    }
}
