#global namespace Usd

using Core, Core.Math

// Writes materials as `UsdPreviewSurface` networks.
//
// The surface has a base color, metalness, roughness, a normal, occlusion, emission, opacity, an
// index of refraction and a clear coat. A transmitting surface without a transmission texture
// becomes a transparent one. The other layers of a [[Prism.Material]] are in the OpenPBR network
// written beside it, for the materials that have some.
impl SceneWriter
{
    // Writes every material under the scope `scopeName`, and the textures they read.
    mtd writeMaterials(scopeName: string) fail
    {
        if .scene.materials.isEmpty()
        {
            return
        }

        .findColored()
        .texturePaths.resize(.scene.images.count)
        let materials = .layer.addPrim(.root, scopeName, "Scope")
        for ref material, index in .scene.materials
        {
            try checkExportCancellation()
            let prim = .addPrim(materials, material.name, "Material", "Material")
            .materialPaths.add(.layer.pathOf(prim))
            try .writeSurface(prim, material, .colored[index])
            if needsOpenPbr(material, .tinted[index] and not .colored[index])
            {
                try .writeOpenPbr(prim, material, .tinted[index])
            }
        }
    }

    // Finds the materials that vertex colors tint, and those among them whose diffuse color can be
    // the vertex color: a preview surface cannot multiply the two, so the base color must be plain
    // white, and every primitive must have vertex colors.
    private mtd findColored()
    {
        for ref material in .scene.materials
        {
            let color = material.baseColor
            .colored.add(color.x == 1 and
                         color.y == 1 and
                         color.z == 1 and
                         not .hasImage(material.texture(.BaseColor)))
        }

        .tinted.resize(.scene.materials.count)
        .tinted.fill(false)
        for ref mesh in .scene.meshes
        {
            for ref primitive in mesh.primitives
            {
                .noteColors(primitive.material, not primitive.colors.isEmpty())
                for ref mapping in primitive.variants
                {
                    .noteColors(mapping.material, not primitive.colors.isEmpty())
                }
            }
        }

        for index in .colored.count
        {
            .colored[index] = .colored[index] and .tinted[index]
        }
    }

    private mtd noteColors(material: u32, hasColors: bool)
    {
        if material == NoMaterial
        {
            return
        }

        if hasColors
        {
            .tinted[material] = true
        }
        else
        {
            .colored[material] = false
        }
    }

    private mtd writeSurface(material: u32, source: Material, isColored: bool) fail
    {
        let path   = .layer.pathOf(material)
        let shader = .addShader(material, "Surface", "UsdPreviewSurface")
        .layer.prims[shader].author("outputs:surface", "token", Value{})
        .layer.prims[material].connect("outputs:surface", "token", Format.toString("%/Surface.outputs:surface", path))
        if source.unlit
        {
            try .writeUnlit(material, shader, source, isColored)
            return
        }

        // Base color, then what its alpha does.
        let color = source.baseColor
        let base  = try .writeTexture(material, source, .BaseColor, scale: color)
        if isColored
        {
            .connectVertexColor(material, shader, "inputs:diffuseColor")
        }
        else
        {
            .writeInput(shader, "inputs:diffuseColor", {color.x, color.y, color.z}, base, "rgb")
        }

        .writeOpacity(shader, source, base)

        // Metalness, roughness, occlusion and normals.
        let surface = try .writeTexture(material, source, .MetallicRoughness, scale: {1, source.roughness, source.metallic, 1})
        .writeInput(shader, "inputs:metallic", source.metallic, surface, "b")
        .writeInput(shader, "inputs:roughness", source.roughness, surface, "g")

        let strength  = source.occlusionStrength
        let occlusion = try .writeTexture(material, source, .Occlusion, scale: {strength, strength, strength, 1}, bias: {1 - strength, 1 - strength, 1 - strength, 0})
        if not occlusion.isEmpty()
        {
            .writeInput(shader, "inputs:occlusion", 1, occlusion, "r")
        }

        let slope  = source.normalScale
        let normal = try .writeTexture(material, source, .Normal, scale: {2 * slope, 2 * slope, 2, 1}, bias: {-slope, -slope, -1, 0})
        if not normal.isEmpty()
        {
            .layer.prims[shader].connect("inputs:normal", "normal3f", Format.toString("%.outputs:rgb", normal))
        }

        // Emission, refraction and coat.
        let glow = source.emissive * source.emissiveStrength
        var emissive: String
        if glow != Vector3.Zero
        {
            emissive = try .writeTexture(material, source, .Emissive, scale: {glow.x, glow.y, glow.z, 1})
        }

        .writeInput(shader, "inputs:emissiveColor", glow, emissive, "rgb")
        .writeInput(shader, "inputs:ior", source.ior, "", "")
        if source.clearcoat.factor > 0
        {
            let coat      = source.clearcoat
            let intensity = try .writeTexture(material, source, .Clearcoat, scale: {coat.factor, 1, 1, 1})
            let roughness = try .writeTexture(material, source, .ClearcoatRoughness, scale: {1, coat.roughness, 1, 1})
            .writeInput(shader, "inputs:clearcoat", coat.factor, intensity, "r")
            .writeInput(shader, "inputs:clearcoatRoughness", coat.roughness, roughness, "g")
        }
    }

    // Writes the base color as emission over a black surface that reflects nothing.
    private mtd writeUnlit(material, shader: u32, source: Material, isColored: bool) fail
    {
        let color = source.baseColor
        let base  = try .writeTexture(material, source, .BaseColor, scale: color)
        .writeInput(shader, "inputs:diffuseColor", Vector3.Zero, "", "")
        .writeInput(shader, "inputs:metallic", 0, "", "")
        .writeInput(shader, "inputs:roughness", 1, "", "")
        .writeInput(shader, "inputs:ior", 1, "", "")
        if isColored
        {
            .connectVertexColor(material, shader, "inputs:emissiveColor")
        }
        else
        {
            .writeInput(shader, "inputs:emissiveColor", {color.x, color.y, color.z}, base, "rgb")
        }

        .writeOpacity(shader, source, base)
    }

    // Writes how the alpha of the base color, from the texture prim `base` if there is one, and
    // the transmission cover the background.
    private mtd writeOpacity(shader: u32, source: Material, base: string)
    {
        let isMasked = source.alphaMode == .Mask and source.alphaCutoff > 0
        if isMasked
        {
            .writeInput(shader, "inputs:opacity", source.baseColor.w, base, "a")
            .writeInput(shader, "inputs:opacityThreshold", source.alphaCutoff, "", "")
            return
        }

        if source.alphaMode == .Blend
        {
            .writeInput(shader, "inputs:opacity", source.baseColor.w, base, "a")
            return
        }

        // Metals transmit nothing. The other inputs stay at their defaults for an opaque surface.
        if source.transmission > 0 and
           not .hasImage(source.texture(.Transmission)) and
           not source.unlit
        {
            .writeInput(shader, "inputs:opacity", 1 - source.transmission * (1 - source.metallic), "", "")
        }
    }

    // Writes a number input: `value`, or `channel` of the texture prim `texture` when it is not
    // empty, which already applies the factor.
    private mtd writeInput(shader: u32, name: string, value: f32, texture, channel: string)
    {
        let prim = ref .layer.prims[shader]
        if texture.count
        {
            prim.connect(name, "float", Format.toString("%.outputs:%", texture, channel))
        }
        else
        {
            prim.author(name, "float", scalarValue!{f32}(.Float, value))
        }
    }

    private mtd writeInput(shader: u32, name: string, value: Vector3, texture, channel: string)
    {
        let prim = ref .layer.prims[shader]
        if texture.count
        {
            prim.connect(name, "color3f", Format.toString("%.outputs:%", texture, channel))
        }
        else
        {
            prim.author(name, "color3f", scalarValue!{Vector3}(.Vec3f, value))
        }
    }

    private mtd connectVertexColor(material, shader: u32, input: string)
    {
        let reader = .addShader(material, "VertexColor", "UsdPrimvarReader_float3")
        let prim   = ref .layer.prims[reader]
        prim.author("inputs:varname", "string", Value.ofString(.String, "displayColor"))
        prim.author("outputs:result", "float3", Value{})
        let source = Format.toString("%.outputs:result", .layer.pathOf(reader))
        .layer.prims[shader].connect(input, "color3f", source)
    }

    mtd addShader(material: u32, name, id: string)->u32
    {
        let result = .layer.addPrim(material, name, "Shader")
        .layer.prims[result].authorToken("info:id", id, uniform: true)
        return result
    }

    // Writes the texture that `slot` reads as a shader prim named after the slot, with the
    // coordinates it reads, and returns its path. Returns an empty string when the slot has no
    // image.
    //
    // The shader outputs `sample * scale + bias`.
    private mtd writeTexture(material: u32, source: Material, slot: TextureSlot, scale: Vector4, bias: Vector4 = {})->String fail
    {
        let reference = source.texture(slot)
        let file      = try .textureFile(reference)
        if file.isEmpty()
        {
            return {}
        }

        var kind        = slot
        let name        = Reflection.enumName(TextureSlot, ref kind, fullyQualified: false)
        let coordinates = .writeTexCoord(material, reference, name)
        let shader      = .addShader(material, name, "UsdUVTexture")
        let prim        = ref .layer.prims[shader]

        // Floating-point images hold linear light; the others store colors in sRGB.
        let isEncoded = holdsColor(slot) and not file.endsWith(".exr")
        let sampler   = .scene.samplerOf(reference)
        prim.author("inputs:file", "asset", Value.ofString(.AssetPath, Format.toString("./%", file)))
        prim.authorToken("inputs:sourceColorSpace", isEncoded ? "sRGB" : "raw")
        prim.authorToken("inputs:wrapS", wrapToken(sampler.wrapS))
        prim.authorToken("inputs:wrapT", wrapToken(sampler.wrapT))
        prim.connect("inputs:st", "float2", coordinates)
        if scale != Vector4{1, 1, 1, 1}
        {
            prim.author("inputs:scale", "float4", scalarValue!{Vector4}(.Vec4f, scale))
        }

        if bias != Vector4{}
        {
            prim.author("inputs:bias", "float4", scalarValue!{Vector4}(.Vec4f, bias))
        }

        prim.author("outputs:rgb", "float3", Value{})
        for channel in ["r", "g", "b", "a"]
        {
            prim.author(Format.toString("outputs:%", channel), "float", Value{})
        }

        return .layer.pathOf(shader)
    }

    // Writes the prims that read the coordinates of `reference`, and returns the attribute that
    // holds them. Textures of one material share the reader of a coordinate set.
    private mtd writeTexCoord(material: u32, reference: TextureRef, textureName: string)->String
    {
        let set    = texCoordName(reference.texCoord)
        let name   = Format.toString("TexCoord_%", set)
        var reader = NoPrim
        for child in .layer.prims[material].children where .layer.prims[child].name == name
        {
            reader = child
        }

        if reader == NoPrim
        {
            reader = .addShader(material, name, "UsdPrimvarReader_float2")
            let prim = ref .layer.prims[reader]
            prim.author("inputs:varname", "string", Value.ofString(.String, set))
            prim.author("outputs:result", "float2", Value{})
        }

        let result = Format.toString("%.outputs:result", .layer.pathOf(reader))
        if reference.transform.isIdentity()
        {
            return result
        }

        let shader = .addShader(material, Format.toString("%Transform", textureName), "UsdTransform2d")
        let prim   = ref .layer.prims[shader]
        prim.connect("inputs:in", "float2", result)
        prim.authorTransform(reference.transform)
        prim.author("outputs:result", "float2", Value{})
        return Format.toString("%.outputs:result", .layer.pathOf(shader))
    }

    // Returns the file of the image that `reference` reads, written on its first use, or an empty
    // string when it reads none.
    mtd textureFile(reference: TextureRef)->String fail
    {
        let image = .scene.imageOf(reference)
        if image == NoImage
        {
            return {}
        }

        if .texturePaths[image].isEmpty()
        {
            .texturePaths[image] = try .addTextureFile(image, .scene.textures[reference.texture].name)
        }

        return .texturePaths[image]
    }

    // Reports whether `reference` reads an image that the scene has.
    mtd const hasImage(reference: TextureRef)->bool
    {
        let image = .scene.imageOf(reference)
        return image != NoImage and (.scene.images[image].isValid() or .isStored(image))
    }
}

// Reports whether the texels of `slot` are colors, which images store in sRGB.
func holdsColor(slot: TextureSlot)->bool
{
    return slot == .BaseColor or
           slot == .Emissive or
           slot == .SheenColor or
           slot == .SpecularColor or
           slot == .DiffuseTransmissionColor
}

private func wrapToken(wrap: TextureWrap)->string
{
    switch wrap
    {
    case .Repeat:         return "repeat"
    case .ClampToEdge:    return "clamp"
    case .MirroredRepeat: return "mirror"
    }
}

impl Prim
{
    // Appends the inputs of a `UsdTransform2d`, or of its MaterialX twin.
    //
    // The transform maps coordinates whose V points down. Between two flips of V, it keeps its
    // scale, turns the other way round, and moves the origin from the top to the bottom.
    mtd authorTransform(transform: TextureTransform)
    {
        let scale       = transform.scale
        let cosine      = transform.rotation.cos()
        let sine        = transform.rotation.sin()
        let translation = Vector2{transform.offset.x + sine * scale.y, 1 - transform.offset.y - cosine * scale.y}
        .author("inputs:rotation", "float", scalarValue!{f32}(.Float, transform.rotation.toDegrees()))
        .author("inputs:scale", "float2", scalarValue!{Vector2}(.Vec2f, scale))
        .author("inputs:translation", "float2", scalarValue!{Vector2}(.Vec2f, translation))
    }
}
