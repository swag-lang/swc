#global internal

using Core, Core.Math, Swag

internal impl RayScene
{
    private func isMetallicBlend(material: *const TracedMaterial)->bool
    {
        return (material.flags & (BlendedFlag | UnlitFlag)) == BlendedFlag and material.surface.x >= 1
    }

    private const ProbeGlassFlags = ThinGlassFlag | ClosedGlassFlag | ProbeGlassFlag | SpecularTransmissionFlag

    private func hasProbeMaps(material: *const TracedMaterial)->bool
    {
        return material.opacityTexture != 0 or material.terrainLayers[0] != 0 or
               (material.textures[0] | material.textures[1] | material.textures[2] | material.textures[3]) != 0
    }

    private func needsFullProbeSurface(material: *const TracedMaterial)->bool
    {
        const Extra = ShadowFilterFlag | DiffuseTransmissionFlag | Shading.MaterialSpecular
        return (material.flags & Extra) != 0 or hasProbeMaps(material)
    }

    private func needsFullProbe(material: *const TracedMaterial)->bool
    {
        return (material.flags & ProbeGlassFlags) != 0 or needsFullProbeSurface(material)
    }

    private func hasSheetFactors(material: *const TracedMaterial)->bool
    {
        return (material.flags & DiffuseTransmissionFlag) != 0 and
               (material.flags & (ProbeGlassFlags | Shading.MaterialSpecular)) == 0 and
               not hasProbeMaps(material) and (material.transmissionMaps[0] | material.transmissionMaps[2]) == 0
    }

    private func hasGlassFactors(material: *const TracedMaterial)->bool
    {
        return (material.flags & (ThinGlassFlag | ProbeGlassFlag)) != 0 and not needsFullProbeSurface(material)
    }

    mtd replaceTracedMaterial(index: u32, material: TracedMaterial)
        where ends .materialsDirty.indices
    {
        let current = ref .materials[index]
        .metallicBlendMaterials -= cast(u32, isMetallicBlend(current))
        .metallicBlendMaterials += cast(u32, isMetallicBlend(ref material))
        .complexProbeMaterials -= cast(u32, needsFullProbe(current))
        .complexProbeMaterials += cast(u32, needsFullProbe(ref material))
        .factorGlassMaterials -= cast(u32, hasGlassFactors(current))
        .factorGlassMaterials += cast(u32, hasGlassFactors(ref material))
        .factorSheetMaterials -= cast(u32, hasSheetFactors(current))
        .factorSheetMaterials += cast(u32, hasSheetFactors(ref material))
        .hasUnlitSurfaces = .hasUnlitSurfaces or (material.flags & ~current.flags & UnlitFlag) != 0
        .hasLitSurfaces   = .hasLitSurfaces or ((current.flags & UnlitFlag) != 0 and (material.flags & UnlitFlag) == 0)
        deref current = material
        .placementMaterialsKnown = false
        .placementHashKnown = false
        .materialsDirty.mark(index)
    }

    // Reports whether a hit on a surface of material `index` can need a test: always for one that a
    // clip changes, as acceleration structures keep the answer.
    mtd const testsHits(index: u32)->bool
    {
        return index < .materials.count and (.animated[index] or (.materials[index].flags & RayCandidateFlags) != 0)
    }

    // Replaces a single material slot, including when several slots read the same placeholder.
    mtd retexture(index, slot, texture: u32, normalZ: f32 = 0)
        where ends .materialsDirty.indices
    {
        let material = ref .materials[index]
        let neededFullProbe = needsFullProbe(material)
        let hadGlassFactors = hasGlassFactors(material)
        let hadSheetFactors = hasSheetFactors(material)
        switch slot
        {
        case cast(u32, TextureSlot.BaseColor):
            material.textures[0] = texture

        case cast(u32, TextureSlot.MetallicRoughness):
            material.textures[1] = texture

        case cast(u32, TextureSlot.Normal):
            material.textures[2]        = texture
            material.mappings[2].row1.w = normalZ

        case cast(u32, TextureSlot.Emissive):
            material.textures[3] = texture

        case cast(u32, TextureSlot.Reflection):
            material.reflection.row0.w = cast #bit(f32, texture)

        case cast(u32, TextureSlot.Opacity):
            if not (material.flags & AlphaFlags)
            {
                return
            }

            material.opacityTexture = texture

        case cast(u32, TextureSlot.DiffuseTransmission),
             cast(u32, TextureSlot.DiffuseTransmissionColor):
            if not (material.flags & DiffuseTransmissionFlag)
            {
                return
            }

            material.transmissionMaps[slot == cast(u32, TextureSlot.DiffuseTransmission) ? 0 : 2] = texture

        default:
            return
        }

        .complexProbeMaterials -= cast(u32, neededFullProbe)
        .complexProbeMaterials += cast(u32, needsFullProbe(material))
        .factorGlassMaterials -= cast(u32, hadGlassFactors)
        .factorGlassMaterials += cast(u32, hasGlassFactors(material))
        .factorSheetMaterials -= cast(u32, hadSheetFactors)
        .factorSheetMaterials += cast(u32, hasSheetFactors(material))
        .placementMaterialsKnown = false
        .placementHashKnown = false
        .materialsDirty.mark(index)
    }

    // Writes the materials that changed since the last write, each run of them in one write.
    mtd writeMaterials(device: IDevice) fail
        where ends .materialsDirty.runs
    {
        try .materialsDirty.write(device, ref .materialArray, elementsOf(.materials.toSlice()), #sizeof(TracedMaterial) / #sizeof(Vector4))
    }

    // Adds rows for deferred primitives. They have no triangles until their proxy enters.
    mtd appendStreamedCatalog(renderer: *const Renderer, scene: *const Scene, primitiveFirst, materialFirst: u32)
    {
        if not primitiveFirst
        {
            // The empty upload bound a dummy primitive to keep the empty GPU table addressable.
            .primitives.clear()
            .spans.clear()
            .errors.clear()
        }

        for material, index in scene.materials
        {
            .addTracedMaterial(renderer, materialFirst + cast(u32, index), material)
        }

        for primitive in primitiveFirst until renderer.primitives.count
        {
            .addTracedPrimitive({root: .emptyNode, material: renderer.primitives[primitive].material})
            .deformation.add(0)
            .emission.add({})
            .errors.add(0)
            .spans.add({})
        }

        if not scene.materials.isEmpty()
        {
            .materialsDirty.markAll()
        }
    }

    // Changes the material before a new region streams geometry into a cleared proxy row.
    mtd rebindStreamedMaterial(primitive, material: u32)
    {
        .keepFocusPrimitive(primitive)
        .primitives[primitive].material = material
        .primitivesChanged = true
        .noteProbeSurface(material)
    }
}

private impl RayScene
{
    mtd addTracedMaterial(renderer: *const Renderer, index: u32, material: Material)
    {
        .hasBlendedMaterials = .hasBlendedMaterials or material.alphaMode == .Blend
        .animated.add(false)
        .emits.add(lightsScene(material))
        let traced = .tracedMaterial(renderer, index, material)
        .metallicBlendMaterials += cast(u32, isMetallicBlend(ref traced))
        .complexProbeMaterials += cast(u32, needsFullProbe(ref traced))
        .factorGlassMaterials += cast(u32, hasGlassFactors(ref traced))
        .factorSheetMaterials += cast(u32, hasSheetFactors(ref traced))
        .materials.add(traced)
        .placementMaterialsKnown = false
        .placementHashKnown = false
    }

    // Only materials named by primitives affect the probe shader. The unused default
    // material, for example, has nonzero metalness.
    mtd addTracedPrimitive(primitive: TracedPrimitive)
    {
        .noteProbeSurface(primitive.material)
        .primitives.add(primitive)
    }

    // Reports whether every traced primitive uses an unlit material.
    internal mtd const onlyUnlitSurfaces()->bool => .hasUnlitSurfaces and not .hasLitSurfaces and not .animatesMaterials

    // Chooses the shaders that can trace and shade material `index`.
    mtd noteProbeSurface(index: u32)
    {
        let material = ref .materials[index]
        let unlit = (material.flags & UnlitFlag) != 0
        .hasUnlitSurfaces = .hasUnlitSurfaces or unlit
        .hasLitSurfaces   = .hasLitSurfaces or not unlit
        if .animated[index] or (material.flags & (ThinGlassFlag | ProbeGlassFlag)) != 0
        {
            .traceMaterials = .Panes
        }
        else if .traceMaterials == .Plain and (material.flags & (AlphaFlags | ShadowlessFlag | FrontFaceShadowFlag)) != 0
        {
            .traceMaterials = .Cutout
        }

        .advancedProbeSurfaces = .advancedProbeSurfaces or
                                 (material.flags & (RayCandidateFlags |
                                                    DiffuseTransmissionFlag |
                                                    SpecularTransmissionFlag)) != 0 or
                                 .animated[index]
        if material.terrainLayers[0] == 0
        {
            .advancedProbeSurfaces = .advancedProbeSurfaces or material.surface.x != 0
        }
        else
        {
            for layer in material.terrainLayers where layer != 0
            {
                .advancedProbeSurfaces = .advancedProbeSurfaces or
                                         .materials[layer - 1].surface.x != 0 or
                                         .animated[layer - 1]
            }
        }
    }

    mtd tracedMaterial(renderer: *const Renderer, index: u32, material: Material)->TracedMaterial
    {
        var result: #returntype
        result.baseColor   = material.baseColor
        result.emission    = material.emissive * material.emissiveStrength
        result.surface     = {material.metallic, material.roughness, material.normalScale, material.specular.factor}
        result.alphaCutoff = material.alphaCutoff
        result.ior         = material.ior
        // The scalar weight already lives in surface.w. Only a tint or a map needs the
        // extended specular record for a finite nonnegative index of refraction.
        if material.features() & .Specular and
           (material.specular.color != (Vector3{1, 1, 1}) or material.texture(.Specular).isPresent() or
            material.texture(.SpecularColor).isPresent() or material.ior < 0 or not Math.isFinite(material.ior))
        {
            result.flags |= Shading.MaterialSpecular
        }

        if not (material.vertexColorChannels & .Rgb)
        {
            result.flags |= Shading.MaterialIgnoresVertexRgb
        }

        if not (material.vertexColorChannels & .Alpha)
        {
            result.flags |= Shading.MaterialIgnoresVertexAlpha
        }

        if material.unlit
        {
            result.flags |= UnlitFlag
        }

        if material.doubleSided
        {
            result.flags |= DoubleSidedFlag
        }

        if material.alphaMode == .Mask
        {
            result.flags |= MaskedFlag
        }
        else if material.alphaMode == .Blend
        {
            result.flags |= BlendedFlag
        }

        if material.frontFaceShadow and not material.doubleSided
        {
            result.flags |= FrontFaceShadowFlag
        }

        if material.shadowless
        {
            result.flags |= ShadowlessFlag
        }

        if material.visibleEmissionOnly
        {
            result.flags |= VisibleEmissionOnlyFlag
        }

        if result.flags & AlphaFlags
        {
            let map = renderer.materials[index].maps[cast(u32, TextureSlot.Opacity)]
            result.opacityTexture = map.x
            result.opacitySampler = map.y
        }

        if not material.unlit and material.transmission > 0
        {
            result.flags |= SpecularTransmissionFlag
            if isThinGlass(material)
            {
                result.flags |= ThinGlassFlag
            }

            if isClearShell(material)
            {
                result.flags |= ProbeGlassFlag
                if material.volume.attenuationDistance < Swag.F32.Inf
                {
                    let tint = material.volume.attenuationColor
                    result.transmission = {tint.x, tint.y, tint.z, material.volume.thickness / material.volume.attenuationDistance}
                }
            }

            if material.volume.thickness > 0 and
               material.alphaMode == .Opaque and
               material.metallic == 0 and
               material.roughness < GlassRefractionPass.MaxRoughness and
               material.dispersion == 0 and
               not material.texture(.Thickness).isPresent()
            {
                .hasClosedGlass = true
                result.flags |= ClosedGlassFlag
                let color    = material.volume.attenuationColor
                let distance = material.volume.attenuationDistance
                result.volumeAbsorption = {color.x, color.y, color.z, distance < Swag.F32.Inf ? distance : 0}
            }
        }

        if not material.unlit and
           material.alphaMode != .Blend and
           material.transmission == 0 and
           material.diffuseTransmission.factor > 0
        {
            .hasDiffuseSheets = true
            result.flags      |= DiffuseTransmissionFlag
            if filtersLight(ref material)
            {
                result.flags |= ShadowFilterFlag
            }

            let tint = material.diffuseTransmission.color
            result.transmission = {tint.x, tint.y, tint.z, material.diffuseTransmission.factor}
            let slots: [2] TextureSlot = [.DiffuseTransmission, .DiffuseTransmissionColor]
            for slot, i in slots
            {
                let map = renderer.materials[index].maps[cast(u32, slot)]
                result.transmissionMaps[i * 2]     = map.x
                result.transmissionMaps[i * 2 + 1] = map.y
            }
        }

        let slots: [4] TextureSlot = [.BaseColor, .MetallicRoughness, .Normal, .Emissive]
        for slot, i in slots
        {
            let map = renderer.materials[index].maps[cast(u32, slot)]
            result.textures[i] = map.x
            result.samplers[i] = map.y
        }

        let mappedSlots: [7] TextureSlot = [.BaseColor, .MetallicRoughness, .Normal, .Emissive, .Opacity, .DiffuseTransmission, .DiffuseTransmissionColor]
        for slot, i in mappedSlots
        {
            let reference = material.texture(slot)
            if reference.isPresent() and (reference.texCoord != 0 or not reference.transform.isIdentity())
            {
                result.flags       |= TextureMappingFlag << cast(u32, i)
                result.mappings[i] = TextureMapping.of(reference)
            }
        }

        let record = ref renderer.materialTable[index]
        result.mappings[2].row1.w = record.mappings[cast(u32, TextureSlot.Normal) * 2 + 1].w
        result.terrainLayers      = record.terrainLayers
        result.terrainParameters  = {record.terrainParameters.x, record.terrainParameters.y, record.terrainMacro, record.reflectionStrength}
        let reflection = cast(u32, TextureSlot.Reflection)
        let image = material.texture(.Reflection)
        if image.isPresent()
        {
            result.reflection = TextureMapping.of(image)
            result.reflection.row0.w = cast #bit(f32, record.maps[reflection].x)
            result.reflection.row1.w = cast #bit(f32, record.maps[reflection].y)
        }

        return result
    }

    // Returns the share of the radiance of `material` that each triangle of `primitive` emits, the
    // average of its emissive map: empty when it emits nothing.
    mtd const sceneEmission(renderer: *const Renderer, scene: *const Scene, primitive: *const Primitive, material: u32)->Array!{Vector3}
    {
        if .animated[material]
        {
            if let animated = renderer.animatedMaterial(material)
            {
                return emissionOf(scene, primitive, animated.reach)
            }
        }

        return emissionOf(scene, primitive, material < scene.materials.count ? scene.materials[material] : Material{})
    }

    func emissionOf(scene: *const Scene, primitive: *const Primitive, material: Material)->Array!{Vector3}
    {
        var result: #returntype
        if not lightsScene(material)
        {
            return result
        }

        let reference = material.textures[cast(u32, TextureSlot.Emissive)]
        let image     = scene.imageOf(reference)
        var texCoords = primitive.texCoords(Math.min(reference.texCoord, 3))
        if texCoords.count != primitive.positions.count
        {
            texCoords = primitive.texCoords()
        }

        let count = primitive.triangleCount()
        result.resize(count)
        if image >= scene.images.count or
           texCoords.count != primitive.positions.count or
           scene.images[image].width == 0
        {
            for index in result.count
            {
                result[index] = {1, 1, 1}
            }

            return result
        }

        // The average of the map at the corners and the center, decoded from sRGB.
        let map = ref scene.images[image]

        // The coordinate that the sampler reads, from zero to one.
        func wrapped(coordinate: f32, wrap: TextureWrap)->f32
        {
            let tile = coordinate - Math.floor(coordinate)
            switch wrap
            {
            case .ClampToEdge:    return Math.clamp(coordinate, 0, 1)
            case .MirroredRepeat: return Math.floor(coordinate * 0.5) * 2 == Math.floor(coordinate) ? tile : 1 - tile
            default: return tile
            }
        }

        func fetch(map: *const Pixel.Image, sampler: Sampler, uv: Vector2)->Vector3
        {
            let u     = wrapped(uv.x, sampler.wrapS)
            let v     = wrapped(uv.y, sampler.wrapT)
            let x     = Math.min(cast(s32, u * cast(f32, map.width)), map.width - 1)
            let y     = Math.min(cast(s32, v * cast(f32, map.height)), map.height - 1)
            let color = map.pixelColor(x, y)
            return {Gpu.CpuTexel.SrgbToLinear[color.r], Gpu.CpuTexel.SrgbToLinear[color.g], Gpu.CpuTexel.SrgbToLinear[color.b]}
        }

        let mapping = TextureMapping.of(reference)
        let sampler = scene.samplerOf(reference)
        for t in result.count
        {
            let a       = mapping.apply(texCoords[primitive.indices[t * 3]])
            let b       = mapping.apply(texCoords[primitive.indices[t * 3 + 1]])
            let c       = mapping.apply(texCoords[primitive.indices[t * 3 + 2]])
            let sum     = fetch(map, sampler, a) + fetch(map, sampler, b) + fetch(map, sampler, c) + fetch(map, sampler, (a + b + c) * (1 / 3.0))
            let average = sum * 0.25

            // A small floor keeps a triangle whose samples miss a bright detail reachable.
            result[t] = {Math.max(average.x, 0.01), Math.max(average.y, 0.01), Math.max(average.z, 0.01)}
        }

        return result
    }
}
