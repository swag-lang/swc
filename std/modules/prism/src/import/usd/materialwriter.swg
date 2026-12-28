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
    // What the shaders of a material hold besides its properties.
    struct MaterialLook
    {
        isColored: bool     // Whether the diffuse color is the vertex color.
        isTinted:  bool     // Whether vertex colors tint the base color.
        isLayered: bool     // Whether it has an OpenPBR surface too.
    }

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
            .materialChannels = .objects.channelsOf(.Material, cast(u32, index))
            let look = MaterialLook{
                isColored: .colored[index],
                isTinted: .tinted[index],
                isLayered: needsOpenPbr(material, .tinted[index] and not .colored[index]) or
                           .animatesLayers(material) or
                           (.masksAlpha(material) and not material.unlit)}
            try .writeNetworks(prim, material, look)
            try .animateMaterial(prim, material, look)
        }
    }

    // Writes the shaders of `source` under its prim `material`.
    //
    // They are the same prims with the same attributes at every time of the clip, which changes
    // their numbers alone: what an animated property hides at one time is written all the same.
    mtd writeNetworks(material: u32, source: Material, look: MaterialLook) fail
        where ends .layer.prims
    {
        if source.fiber.enabled
        {
            let prim = ref .layer.prims[material]
            prim.author(FiberCuticleAttribute, "float", scalarValue!{f32}(.Float, source.fiber.cuticleTilt.toDegrees()))
            prim.properties.backPtr().custom = true
            if source.fiber.usesReflectance
            {
                prim.author(FiberReflectanceAttribute, "bool", scalarValue!{bool}(.Bool, true))
                prim.properties.backPtr().custom = true
            }
        }

        let iris = source.iris
        if iris.isPresent()
        {
            let prim = ref .layer.prims[material]
            prim.author(IrisCorneaRadiusAttribute, "float", scalarValue!{f32}(.Float, iris.corneaRadius))
            prim.properties.backPtr().custom = true
            prim.author(IrisCorneaCenterAttribute, "float", scalarValue!{f32}(.Float, iris.corneaCenterZ))
            prim.properties.backPtr().custom = true
            prim.author(IrisApertureAttribute, "float", scalarValue!{f32}(.Float, iris.apertureRadius))
            prim.properties.backPtr().custom = true
            prim.author(IrisCausticAttribute, "float", scalarValue!{f32}(.Float, iris.caustic))
            prim.properties.backPtr().custom = true
        }

        try .writeSurface(material, source, look.isColored)
        if look.isLayered
        {
            try .writeOpenPbr(material, source, look.isTinted)
        }
    }

    // Finds the materials that vertex colors tint, and those among them whose diffuse color can be
    // the vertex color: a preview surface cannot multiply the two, so the base color must be plain
    // white, and every primitive must have vertex colors.
    private mtd findColored()
    {
        for ref material, index in .scene.materials
        {
            let color = material.baseColor
            .colored.add(color.x == 1 and
                         color.y == 1 and
                         color.z == 1 and
                         not .objects.tints(cast(u32, index)) and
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

        try .writeOpacity(material, shader, source, base, isMasked: .masksAlpha(source))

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
        if glow != Vector3.Zero or .animates(.Emissive) or .animates(.EmissiveStrength)
        {
            emissive = try .writeTexture(material, source, .Emissive, scale: {glow.x, glow.y, glow.z, 1})
        }

        .writeInput(shader, "inputs:emissiveColor", glow, emissive, "rgb")
        .writeInput(shader, "inputs:ior", source.ior, "", "")
        if source.clearcoat.factor > 0 or .animates(.Clearcoat)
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
        var baked: String
        if .masksAlpha(source)
        {
            baked = try .bakedOpacity(source)
        }

        let base = try .writeTexture(material, source, .BaseColor, scale: color, baked: baked)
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

        try .writeOpacity(material, shader, source, base, isMasked: not baked.isEmpty())
    }

    // Reports whether the opacity of `source` is the product of two textures, the alpha of the base
    // color and the opacity, which a preview surface cannot multiply.
    mtd const masksAlpha(source: Material)->bool
    {
        return multipliesOpacity(deref .scene, source) and
               .hasImage(source.texture(.BaseColor)) and
               .hasImage(source.texture(.Opacity))
    }

    // Writes how the alpha of the base color, from the texture prim `base` if there is one, the
    // opacity texture and the transmission cover the background. `isMasked` tells that the alpha of
    // the base color hides the opacity texture.
    private mtd writeOpacity(material, shader: u32, source: Material, base: string, isMasked: bool) fail
    {
        if source.alphaMode != .Opaque
        {
            let mask = isMasked ? String{} : try .writeTexture(material, source, .Opacity, scale: {source.baseColor.w, 1, 1, 1})
            if mask.isEmpty()
            {
                .writeInput(shader, "inputs:opacity", source.baseColor.w, base, "a")
            }
            else
            {
                .writeInput(shader, "inputs:opacity", source.baseColor.w, mask, "r")
            }

            if source.alphaMode == .Mask and (source.alphaCutoff > 0 or .animates(.AlphaCutoff))
            {
                .writeInput(shader, "inputs:opacityThreshold", .cutoffOf(source), "", "")
            }

            return
        }

        // Metals transmit nothing. The other inputs stay at their defaults for an opaque surface.
        if (source.transmission > 0 or .animates(.Transmission)) and
           not .hasImage(source.texture(.Transmission)) and
           not source.unlit
        {
            .writeInput(shader, "inputs:opacity", 1 - source.transmission * (1 - source.metallic), "", "")
        }
    }

    // Returns the threshold of a masked surface. An animated one that reaches zero would blend.
    mtd const cutoffOf(source: Material)->f32
    {
        return .animates(.AlphaCutoff) ? Math.max(source.alphaCutoff, 1e-4) : source.alphaCutoff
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
        where ends .layer.prims
    {
        let result = .layer.addPrim(material, name, "Shader")
        .layer.prims[result].authorToken("info:id", id, uniform: true)
        return result
    }

    // Writes the texture that `slot` reads as a shader prim named after the slot, with the
    // coordinates it reads, and returns its path. Returns an empty string when the slot has no
    // image. The shader reads the file `baked` instead when there is one.
    //
    // The shader outputs `sample * scale + bias`.
    private mtd writeTexture(material: u32, source: Material, slot: TextureSlot, scale: Vector4, bias: Vector4 = {}, baked: string = "")->String fail
    {
        let reference = source.texture(slot)
        let file      = baked.count ? String.from(baked) : try .textureFile(reference)
        if file.isEmpty()
        {
            return {}
        }

        var kind        = slot
        let name        = Reflection.enumName(TextureSlot, ref kind, fullyQualified: false)
        let coordinates = .writeTexCoord(material, reference, name, .animatesCoordinates(slot))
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
        if scale != (Vector4{1, 1, 1, 1}) or .isAnimated()
        {
            prim.author("inputs:scale", "float4", scalarValue!{Vector4}(.Vec4f, scale))
        }

        if bias != (Vector4{}) or ((slot == .Occlusion or slot == .Normal) and .isAnimated())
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
    // holds them. Textures of one material share the reader of a coordinate set. `isMoving` keeps a
    // transform that is the identity at rest.
    private mtd writeTexCoord(material: u32, reference: TextureRef, textureName: string, isMoving: bool)->String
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

        var result = Format.toString("%.outputs:result", .layer.pathOf(reader))
        if reference.transform.isIdentity() and not isMoving
        {
            return result
        }

        if reference.transform.skew != 0
        {
            let turn = .addShader(material, Format.toString("%Turn", textureName), "UsdTransform2d")
            let node = ref .layer.prims[turn]
            node.connect("inputs:in", "float2", result)
            node.authorTurn(reference.transform)
            node.author("outputs:result", "float2", Value{})
            result = Format.toString("%.outputs:result", .layer.pathOf(turn))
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

// Reports whether `material` shows both the alpha of its base color texture and an opacity texture.
func multipliesOpacity(scene: Scene, material: Material)->bool
{
    if material.alphaMode == .Opaque or not material.texture(.Opacity).isPresent()
    {
        return false
    }

    let image = scene.imageOf(material.texture(.BaseColor))
    return image != NoImage and
           (not scene.images[image].isValid() or scene.images[image].pixelFormat.hasAlpha())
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

// Writes a skewed transform as a turn, a scale and another turn, for coordinates whose V points up:
// a `UsdTransform2d` scales before it turns, and has no skew.
private func unskewed(transform: TextureTransform)->struct {first: Angle, scale: Vector2, second: Angle}
{
    let axes     = transform.axes()
    let evenSum  = (axes.u.x + axes.v.y) / 2
    let evenGap  = (axes.u.x - axes.v.y) / 2
    let crossSum = -(axes.v.x + axes.u.y) / 2
    let crossGap = (axes.u.y - axes.v.x) / 2
    let same     = Math.sqrt(evenSum * evenSum + crossGap * crossGap)
    let mirrored = Math.sqrt(evenGap * evenGap + crossSum * crossSum)
    let sum      = Math.atan2(crossGap, evenSum)
    let gap      = Math.atan2(crossSum, evenGap)
    return {Angle.fromRadians((sum - gap) / 2), {same + mirrored, same - mirrored}, Angle.fromRadians((sum + gap) / 2)}
}

impl Prim
{
    // Appends the inputs of a `UsdTransform2d`, or of its MaterialX twin.
    //
    // The transform maps coordinates whose V points down. Between two flips of V, it keeps its
    // scale, turns the other way round, and moves the origin from the top to the bottom. A skewed
    // one follows the node [[Prism.Usd.Prim.authorTurn]] fills.
    mtd authorTransform(transform: TextureTransform)
        where ends .properties
    {
        let axes  = transform.axes()
        var turn  = transform.rotation
        var scale = transform.scale
        if transform.skew != 0
        {
            let parts = unskewed(transform)
            turn  = parts.second
            scale = parts.scale
        }

        let translation = Vector2{transform.offset.x + axes.u.y, 1 - transform.offset.y - axes.v.y}
        .author("inputs:rotation", "float", scalarValue!{f32}(.Float, turn.toDegrees()))
        .author("inputs:scale", "float2", scalarValue!{Vector2}(.Vec2f, scale))
        .author("inputs:translation", "float2", scalarValue!{Vector2}(.Vec2f, translation))
    }

    // Appends the input of the node that turns the coordinates before a skewed transform.
    mtd authorTurn(transform: TextureTransform)
        where ends .properties
    {
        .author("inputs:rotation", "float", scalarValue!{f32}(.Float, unskewed(transform).first.toDegrees()))
    }
}
