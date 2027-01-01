#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

// Approximate the unavailable Interchange function with an energy-conserving metal/roughness
// conversion. Estimate metalness from the diffuse and specular intensity at normal incidence.
// Depth in meters of a surface of water with nothing behind it.
private const LiquidDepth = 1000_f32

private const InterchangePhongShader = """
    func shadeMaterial(input: *const MaterialShaderInput, surface: *MaterialShaderSurface)
    {
        let diffuse   = clamp(surface.baseColor, splat3(0), splat3(1))
        let specular  = clamp(input.parameters.xyz, splat3(0), splat3(1))
        let dielectric = 0.04_f32
        let strength   = Swag.max(specular.x, Swag.max(specular.y, specular.z))
        let weights: F32x3 = [0.299, 0.587, 0.114]
        let specularIntensity = Swag.sqrt(Swag.vecDot(specular * specular, weights))
        let diffuseIntensity  = Swag.sqrt(Swag.vecDot(diffuse * diffuse, weights))
        let remaining = 1 - strength
        let b = diffuseIntensity * remaining / (1 - dielectric) + specularIntensity - 2 * dielectric
        let c = dielectric - specularIntensity
        let discriminant = Swag.max(b * b - 4 * dielectric * c, 0)
        let metal = specularIntensity < dielectric ? 0_f32 :
                    clamp((Swag.sqrt(discriminant) - b) / (2 * dielectric), 0_f32, 1_f32)
        let diffuseColor = diffuse * remaining / ((1 - dielectric) * Swag.max(1 - metal, 1e-4))
        let metalColor   = (specular - (1 - metal) * dielectric) / Swag.max(metal, 1e-4)
        surface.baseColor = clamp(diffuseColor + (metalColor - diffuseColor) * (metal * metal), splat3(0), splat3(1))
        surface.metallic = metal
        surface.roughness = Swag.sqrt(2 / (Swag.max(input.parameters.w, 0) + 2))
    }
    """


struct MaterialCollectionUse
{
    material:   u32
    binding:    MaterialCollectionBinding
}

struct MaterialLibrary
{
    materials:    HashTable!{String, u32}
    textures:     HashTable!{String, MaterialTextureLoad}
    componentSources:  HashTable!{u32, MaterialExport}     // Export of each material that reads what its component gives,
    componentVariants: HashTable!{String, u32}     // and its copies, by material and inputs.
    incomplete:   HashSet!{String}
    missingMaterials: HashSet!{String}
    missingTextures:  HashSet!{String}
    collectionUses:   Array!{MaterialCollectionUse}
    decalFacings: HashTable!{u32, f32}     // Of each material of a decal that fades with the angle, [[Prism.Decal.facing]].
    report:       ImportReport
    textureBytes: u64
    programs:     HashTable!{u32, TextureProgram}
    clampedTextures: HashTable!{u32, u32}     // The clamped reading of a texture,
    clampedSources:  HashTable!{u32, u32}     // and the texture it reads.
    clampSampler:    u32 = Prism.NoSampler
    landscapes:   HashTable!{String, HashTable!{String, SurfaceSource}}
    layerNames:   HashTable!{String, String}
    landscapeFailures: HashTable!{String, String}
}

private struct MaterialExport
{
    path:   String     // Name of the material in the report.
    file:   String
    number: u64
}

private struct MaterialTextureLoad
{
    index:  u32 = Prism.NoTexture
    reason: String
}

impl MaterialLibrary
{
    mtd material(scene: *Prism.Scene, mounts: *ProjectMounts, package: *const Package, reference: s32)->u32
    {
        if reference == 0
        {
            return Prism.NoMaterial
        }

        let path = reference < 0 ? package.importPath(reference) : Format.toString("%#%", package.path, reference)
        if path.isEmpty()
        {
            return Prism.NoMaterial
        }

        if let found = .materials.tryFind(path)
        {
            return found.value
        }

        var index = Prism.NoMaterial
        var problem = String.from("The Unreal package has no supported material export.")
        catch
        {
            if reference > 0
            {
                if cast(u64, reference) > package.exports.count
                {
                    fail InvalidFormatError{"Invalid Unreal material reference."}
                }

                index = try .readMaterial(scene, mounts, package, cast(u64, reference - 1), path)
            }
            else
            {
                let source = try loadMountedAsset(mounts, path)
                for object, number in source.exports where isSurfaceClass(source.className(object))
                {
                    let resolved = Format.toString("%#%", source.path, number + 1)
                    if let cached = .materials.tryFind(resolved)
                    {
                        index = cached.value
                    }
                    else
                    {
                        index = try .readMaterial(scene, mounts, ref source, number, path)
                        .materials[resolved] = index
                    }

                    break
                }
            }
        } as error
        {
            problem = String.from(Errors.message(error))
        }

        if index == Prism.NoMaterial
        {
            .missingMaterials.add(path)
            .report.add(path, .Material, .Unavailable, problem)
        }

        .materials[path] = index
        return index
    }

    // Returns the material `source` as a component that gives it `component` shows it.
    mtd componentMaterial(scene: *Prism.Scene, mounts: *ProjectMounts, source: u32, component: ComponentInputs)->u32
    {
        let saved = .componentSources.tryFind(source)
        if component.isEmpty() or not saved
        {
            return source
        }

        let origin = saved.value
        var key    = Format.toString("%#%:%", origin.file, origin.number, component.paint)
        for value in component.primitive
        {
            key += Format.toString("/%", value)
        }

        if let variant = .componentVariants.tryFind(key)
        {
            return variant.value
        }

        var index = source
        catch
        {
            let owner = try Package.load(origin.file)
            index = try .readMaterial(scene, mounts, ref owner, origin.number, origin.path, component)
        } as error
        {
            .report.add(origin.path, .Material, .Approximate, Errors.message(error))
        }

        .componentVariants[key] = index
        return index
    }

    mtd landscapeMaterial(scene: *Prism.Scene, mounts: *ProjectMounts, package: *const Package, reference: s32, layers: [..] const s32)->u32 fail
    {
        let source = landscapeObjectKey(package, reference)
        var key = Format.toString("%/paint", source)
        for layer in layers where layer
        {
            key += Format.toString("/%", landscapeObjectKey(package, layer))
        }

        if let previous = .landscapeFailures.tryFind(key)
        {
            fail UnsupportedFormatError{Errors.mkString(previous.value)}
        }

        if let prior = .materials.tryFind(key)
        {
            return prior.value
        }

        if not .landscapes.tryFind(source)
        {
            .landscapes[source] = try loadLandscapeSurfaces(mounts, package, reference)
        }

        let surfaces = ref (unwrap .landscapes.tryFind(source)).value
        var material = Prism.Material{name: String.from("Unreal Landscape"), vertexColorChannels: .None}
        material.terrain.heightBlend = 0
        for layer, index in layers where layer
        {
            let path = landscapeObjectKey(package, layer)
            if not .layerNames.tryFind(path)
            {
                .layerNames[path] = try loadLandscapeLayerName(mounts, package, layer)
            }

            let name = (unwrap .layerNames.tryFind(path)).value
            let materialKey = Format.toString("%/layer/%", source, name)
            if let stored = .materials.tryFind(materialKey)
            {
                material.terrain.layers[index] = stored.value
                continue
            }

            let authored = surfaces.tryFind(name)
            if not authored
            {
                let reason = Format.toString("Landscape material '%' has no supported inputs for layer '%'.", source, name)
                .landscapeFailures[key] = reason
                fail UnsupportedFormatError{Errors.mkString(reason)}
            }

            let color = ref authored.value.values[cast(u32, SurfaceInput.BaseColor)]
            let normal = ref authored.value.values[cast(u32, SurfaceInput.Normal)]
            let roughness = ref authored.value.values[cast(u32, SurfaceInput.Roughness)]
            let metallic = ref authored.value.values[cast(u32, SurfaceInput.Metallic)]
            var entry = Prism.Material{name: String.from(name), vertexColorChannels: .None, metallic: 0, roughness: 0.8,
                                       baseColor: {color.factor.x, color.factor.y, color.factor.z, 1}}
            var colorFailure: String
            var albedo = .texture(scene, mounts, color, .Color, ref colorFailure)
            let missingColor = not color.texture.isEmpty() and not albedo.isPresent()
            var normals = .texture(scene, mounts, normal, .Normal)
            var approximate = authored.value.approximate or albedo.texCoord != 0 or normals.texCoord != 0
            albedo.texCoord = 0
            normals.texCoord = 0
            entry.setTexture(.BaseColor, albedo)
            entry.setTexture(.Normal, normals)
            if normals.isPresent()
            {
                entry.normalScale = Math.max(0, normal.factor.x)
            }
            if roughness.present
            {
                entry.roughness = Math.saturate(channelFactor(roughness))
            }

            if metallic.present
            {
                entry.metallic = Math.saturate(channelFactor(metallic))
            }

            if not roughness.texture.isEmpty() or not metallic.texture.isEmpty()
            {
                var packed = try .roughMetal(scene, mounts, roughness, metallic)
                approximate = approximate or packed.differentCoordinates or packed.image.texCoord != 0
                packed.image.texCoord = 0
                entry.setTexture(.MetallicRoughness, packed.image)
            }

            if missingColor
            {
                let detail = Format.toString("The landscape layer uses its saved color factor. %", colorFailure)
                .report.add(materialKey, .Material, .Approximate, detail)
            }
            else if approximate
            {
                .report.add(materialKey, .Material, .Approximate, "Used the supported Unreal landscape layer inputs.")
            }

            let placed = cast(u32, scene.materials.count)
            .materials[materialKey] = placed
            material.terrain.layers[index] = placed
            scene.materials.add(#move entry)
        }

        var index = material.terrain.layers[0]
        if material.terrain.layers[1] != Prism.NoMaterial
        {
            index = cast(u32, scene.materials.count)
            scene.materials.add(#move material)
        }

        .materials[key] = index
        return index
    }

    // Adds the material of the export `number` of `package`, which `path` names in the report.
    private mtd readMaterial(scene: *Prism.Scene, mounts: *ProjectMounts, package: *const Package, number: u64, path: string,
                             component: ComponentInputs = {})->u32 fail
    {
        let object   = package.exports[number]
        var input    = try readSurface(mounts, package, object, component)
        var material = Prism.Material{name: String.from(package.name(object.nameIndex)), metallic: 0, roughness: 0.5,
                                      vertexColorChannels: .None, alphaMode: input.alphaMode, alphaCutoff: input.cutoff, doubleSided: input.doubleSided,
                                      frontFaceShadow: not input.doubleSided, unlit: input.unlit}
        var approximate = input.approximate
        let albedo      = ref input.values[cast(u32, SurfaceInput.BaseColor)]
        let normal      = ref input.values[cast(u32, SurfaceInput.Normal)]
        let emission    = ref input.values[cast(u32, SurfaceInput.Emissive)]
        let opacity     = ref input.values[cast(u32, SurfaceInput.Opacity)]
        let mask        = ref input.values[cast(u32, SurfaceInput.OpacityMask)]
        let coverage    = material.alphaMode == .Mask and mask.present ? mask : opacity
        let ao          = ref input.values[cast(u32, SurfaceInput.Occlusion)]
        let shader = ref input.shader
        var boundGraph = false
        if not shader.source.isEmpty()
        {
            var bound = true
            for ref binding in shader.textures
            {
                let usage = materialGraphColor(binding.slot) ? ImageUsage.ShaderColor :
                            binding.linearColor ? ImageUsage.LinearColor : binding.normal ? ImageUsage.Normal : ImageUsage.Data
                let texture = .texture(scene, mounts, ref binding.value, usage)
                if not texture.isPresent()
                {
                    bound = false
                    break
                }

                if binding.indexName.isEmpty()
                {
                    material.setTexture(binding.slot, texture)
                }
                else
                {
                    material.shaderTextures.add(texture)
                }
            }

            if bound
            {
                material.materialShader = scene.addMaterialShader(material.name.toString(), shader.source.toString())
                material.displacementExtent = shader.displacementExtent
                material.materialShaderParameters = shader.parameters
                material.extraShaderParameters = shader.extraParameters
                // Only a bound shader supersedes the corresponding bake failures.
                // Keep all other diagnostics, including failures on unrelated pins.
                let hadProblems = not input.problems.isEmpty()
                let isWhole = shader.blockedNode.isEmpty()
                for index in reversed(input.problems.count)
                {
                    if isWhole and index < 64 and (input.spatialProblems & (1_u64 << index)) != 0
                    {
                        input.problems.removeAtOrdered(index)
                        continue
                    }

                    for blocked, slot in input.blockedProblem where blocked == index + 1 and (shader.outputs & (1_u32 << cast(u32, slot)))
                    {
                        input.problems.removeAtOrdered(index)
                        break
                    }
                }
                if hadProblems and input.problems.isEmpty() and input.unavailableParent.isEmpty()
                {
                    approximate = false
                }
                approximate = approximate or shader.collectionDefaults or shader.missingDistanceField
                boundGraph = true
            }
            else
            {
                material.shaderTextures.clear()
                for ref binding in shader.textures where binding.indexName.isEmpty()
                {
                    material.setTexture(binding.slot, {})
                }
                approximate = true
            }
        }

        if input.isLiquid and material.alphaMode == .Opaque
        {
            // What covers the water keeps its own colors, and the water shows the rest of the scene behind it.
            let extinction = input.liquid.scattering + input.liquid.absorption
            let strongest  = Math.max(extinction.x, Math.max(extinction.y, extinction.z))
            let isShaded   = boundGraph and (shader.outputs & (1_u32 << cast(u32, SurfaceInput.Opacity))) != 0
            material.transmission      = isShaded ? 1 : opacity.present ? 1 - Math.saturate(channelFactor(opacity)) : 0
            material.volume.thickness  = LiquidDepth
            material.volume.fillsScene = true
            if strongest > 0
            {
                material.volume.attenuationDistance = 1 / strongest
                material.volume.attenuationColor    = {Math.exp(-extinction.x / strongest), Math.exp(-extinction.y / strongest), Math.exp(-extinction.z / strongest)}
            }
        }

        if material.materialShader == Prism.NoMaterialShader and input.phong.present and albedo.present and not material.unlit
        {
            let phong = input.phong
            material.materialShader = scene.addMaterialShader("Unreal Interchange Phong", InterchangePhongShader)
            material.materialShaderParameters = {phong.specular.x, phong.specular.y, phong.specular.z, phong.shininess}
            material.roughness = Math.sqrt(2 / (phong.shininess + 2))
        }

        if material.materialShader == Prism.NoMaterialShader and albedo.vertexColor
        {
            if albedo.singleChannel
            {
                approximate = true
            }
            else
            {
                material.vertexColorChannels |= .Rgb
            }
        }

        if albedo.present
        {
            material.baseColor = {albedo.factor.x, albedo.factor.y, albedo.factor.z, 1}
            if material.alphaMode != .Opaque and not coverage.present
            {
                material.baseColor.w = Math.saturate(albedo.factor.w)
            }
            material.setTexture(.BaseColor, .texture(scene, mounts, albedo, .Color))
        }

        if boundGraph and (shader.outputs & (1_u32 << cast(u32, SurfaceInput.Subsurface)))
        {
            material.diffuseTransmission = {factor: 1, color: {1, 1, 1}, model: .TwoSidedFoliage}
        }
        else if input.foliage.present and not material.unlit
        {
            let tint = input.foliage.factor
            material.diffuseTransmission = {factor: 1, color: {tint.x, tint.y, tint.z}, model: .TwoSidedFoliage}
            material.setTexture(.DiffuseTransmissionColor, .texture(scene, mounts, ref input.foliage, .Color))
        }

        let level = ref input.specular
        if level.present and not material.unlit and not (boundGraph and (shader.outputs & (1_u32 << cast(u32, SurfaceInput.Specular))))
        {
            // Unreal reflects 0.08 of the light at a level of one, and Prism 0.04 with a white tint.
            material.specular.color = Vector3{level.factor.x, level.factor.y, level.factor.z} * 2
            material.setTexture(.SpecularColor, .texture(scene, mounts, level, .Color))
        }

        if normal.present and not normal.texture.isEmpty()
        {
            material.normalScale = Math.max(0, normal.factor.x)
            material.setTexture(.Normal, .texture(scene, mounts, normal, .Normal))
        }

        if emission.present
        {
            material.emissive = {emission.factor.x, emission.factor.y, emission.factor.z}
            material.setTexture(.Emissive, .texture(scene, mounts, emission, .Color))
        }

        // An unlit surface of Unreal shows its emission alone, and one of Prism shows its base color. A
        // base color that stands for an emission nobody could read remains.
        if material.unlit and (emission.present or (not albedo.present and not input.approximate))
        {
            material.baseColor = {material.emissive.x, material.emissive.y, material.emissive.z, material.baseColor.w}
            material.setTexture(.BaseColor, emission.present ? .texture(scene, mounts, emission, .Color) : {})
            material.emissive = {}
            material.setTexture(.Emissive, {})
        }

        if material.alphaMode != .Opaque and coverage.present
        {
            if coverage.vertexColor
            {
                if coverage.singleChannel and coverage.channel == 3
                {
                    material.vertexColorChannels |= .Alpha
                }
                else
                {
                    approximate = true
                }
            }

            material.baseColor.w = Math.saturate(channelFactor(coverage))
            material.setTexture(.Opacity, try .redChannel(scene, mounts, coverage))
        }

        if ao.present
        {
            material.occlusionStrength = Math.saturate(channelFactor(ao))
            material.setTexture(.Occlusion, try .redChannel(scene, mounts, ao))
        }

        let roughness = ref input.values[cast(u32, SurfaceInput.Roughness)]
        let metallic  = ref input.values[cast(u32, SurfaceInput.Metallic)]
        if roughness.present
        {
            material.roughness = Math.saturate(channelFactor(roughness))
        }

        if metallic.present
        {
            material.metallic = Math.saturate(channelFactor(metallic))
        }

        if not roughness.texture.isEmpty() or not metallic.texture.isEmpty()
        {
            let maps = try .roughMetal(scene, mounts, roughness, metallic)
            if maps.image.isPresent()
            {
                material.setTexture(.MetallicRoughness, maps.image)
                if maps.differentCoordinates
                {
                    approximate = true
                    input.problems.add("The roughness and metallic maps use different coordinates.")
                }
            }
        }

        if approximate
        {
            .incomplete.add(path)
            var detail = input.unavailableParent.isEmpty() ?
                         String.from("Some Unreal material inputs could only be approximated.") :
                         Format.toString("Material parent '%' could not be opened. Previewed the saved instance parameters.", input.unavailableParent)
            for problem in input.problems
            {
                detail += Format.toString(" %", problem)
            }

            if boundGraph and shader.missingDistanceField
            {
                detail += " No scene distance field is available, so its nodes read as far from every surface."
            }
            if not shader.blockedNode.isEmpty()
            {
                detail += Format.toString(" % shader translation stopped at '%'.", shader.blockedInput, shader.blockedNode)
            }
            if shader.collectionDefaults
            {
                detail += " The shader uses the saved defaults of its material parameter collection."
            }

            .report.add(path, .Material, .Approximate, detail)
        }

        let index = cast(u32, scene.materials.count)
        if boundGraph
        {
            for ref binding in shader.collections
            {
                .collectionUses.add({material: index, binding: deref binding})
            }
        }
        // Unreal draws no translucent surface in its shadow maps: a dirty pane lets all the light pass.
        material.shadowless = material.alphaMode == .Blend
        scene.materials.add(#move material)
        if input.facing > 0
        {
            .decalFacings[index] = input.facing
        }

        if input.readsComponent and component.isEmpty()
        {
            .componentSources[index] = {String.from(path), String.from(package.path), number}
        }

        return index
    }

    private mtd texture(scene: *Prism.Scene, mounts: *ProjectMounts, value: *const SurfaceValue, usage: ImageUsage,
                        failure: maybe *String = null)->Prism.TextureRef
    {
        var result = .repeatedTexture(scene, mounts, value, usage, failure)
        if value.clamped and result.isPresent()
        {
            result.texture = .clampedTexture(scene, result.texture)
        }

        return result
    }

    // The same image as `texture`, read without repeating.
    private mtd clampedTexture(scene: *Prism.Scene, texture: u32)->u32
    {
        if let known = .clampedTextures.tryFind(texture)
        {
            return known.value
        }

        if .clampSampler == Prism.NoSampler
        {
            .clampSampler = cast(u32, scene.samplers.count)
            scene.samplers.add({wrapS: .ClampToEdge, wrapT: .ClampToEdge})
        }

        let result = cast(u32, scene.textures.count)
        scene.textures.add({name: scene.textures[texture].name, image: scene.textures[texture].image, sampler: .clampSampler})
        .clampedTextures[texture] = result
        .clampedSources[result]   = texture
        return result
    }

    private mtd repeatedTexture(scene: *Prism.Scene, mounts: *ProjectMounts, value: *const SurfaceValue, usage: ImageUsage,
                                failure: maybe *String)->Prism.TextureRef
    {
        if value.texture.isEmpty()
        {
            return {}
        }

        let isComputed = not value.texels.nodes.isEmpty()
        var key        = Format.toString("%#%", isComputed ? value.texels.key() : value.texture, cast(u32, usage))
        var first, second: Prism.TextureRef
        if not value.blend.isEmpty()
        {
            var firstFailure, secondFailure: String
            first  = .texture(scene, mounts, ref value.blend[0], usage, ref firstFailure)
            second = .texture(scene, mounts, ref value.blend[1], usage, ref secondFailure)
            if not first.isPresent() and not second.isPresent()
            {
                if failure
                {
                    deref failure = firstFailure.isEmpty() ? secondFailure : firstFailure
                }

                return {}
            }

            key = Format.toString("blend%:%/%/%/%", first.texture, second.texture, textureFactorsKey(value.blend[0].factor), textureFactorsKey(value.blend[1].factor), textureFactorsKey(value.blendWeight))
        }

        if usage == .Color and value.singleChannel
        {
            key += Format.toString("/channel%", value.channel)
        }

        for operation in value.operations
        {
            let p = operation.amount
            key += Format.toString("/%,%,%,%,%", cast(u32, operation.kind), cast #bit (u32, p.x), cast #bit (u32, p.y), cast #bit (u32, p.z), cast #bit (u32, p.w))
        }

        if usage == .Normal and value.heightNormal
        {
            key += "/heightNormal"
        }

        if usage == .Normal and value.flatten != 0
        {
            key += Format.toString("/normal%", cast #bit (u32, value.flatten))
        }

        if let cached = .textures.tryFind(key)
        {
            if failure and cached.value.index == Prism.NoTexture
            {
                deref failure = cached.value.reason
            }

            return {texture: cached.value.index, texCoord: value.coordinate, transform: value.transform}
        }

        var index = Prism.NoTexture
        var problem: String
        catch
        {
            if isComputed
            {
                index = try .texelImage(scene, mounts, value, usage)
            }
            else if value.blend.isEmpty()
            {
                let asset   = try openTexture(mounts, value.texture)
                let package = ref asset.package
                let object  = package.exports[asset.number]
                let stored  = try locateTexture(package, object)
                let source  = TextureProgram.fromSource(ref stored)
                index = try .recordProgram(scene, TextureProgram.prepared(ref source, usage, value), package.name(object.nameIndex), package)
            }
            else
            {
                var program = TextureProgram.blend(.program(first), .program(second), value)
                if not value.operations.isEmpty() or value.singleChannel
                {
                    program = TextureProgram.prepared(ref program, usage, value)
                }

                index = try .recordProgram(scene, #move program, value.texture)
            }
        } as error
        {
            problem = String.from(Errors.message(error))
        }

        var loaded = MaterialTextureLoad{index: index}
        if index == Prism.NoTexture
        {
            if not .missingTextures.contains(value.texture)
            {
                .missingTextures.add(value.texture)
                .report.add(value.texture, .Texture, .Unavailable, problem)
            }

            loaded.reason = Format.toString("Texture '%' is unavailable. %", value.texture, problem)
            if failure
            {
                deref failure = loaded.reason
            }
        }

        .textures[key] = #move loaded
        return {texture: index, texCoord: value.coordinate, transform: value.transform}
    }

    // Records the image that the graph of a material computes from its textures.
    private mtd texelImage(scene: *Prism.Scene, mounts: *ProjectMounts, value: *const SurfaceValue, usage: ImageUsage)->u32 fail
    {
        var inputs: Array!{TextureProgram}
        for ref image in value.texels.images
        {
            let package = try loadMountedAsset(mounts, image.path)
            let count   = inputs.count
            for object in package.exports where package.className(object) == "Texture2D"
            {
                let stored = try locateTexture(ref package, object)
                inputs.add(TextureProgram.fromSource(ref stored))
                break
            }

            if inputs.count == count
            {
                fail UnsupportedFormatError{Errors.mkString(Format.toString("The Unreal package '%' has no Texture2D export.", image.path))}
            }
        }

        let name = Format.toString("%/%", Path.fileName(value.texture), usage)
        return try .recordProgram(scene, TextureProgram.texels(inputs.toSlice(), ref value.texels, usage), name)
    }

    private mtd redChannel(scene: *Prism.Scene, mounts: *ProjectMounts, input: *const SurfaceValue)->Prism.TextureRef fail
    {
        let original = .texture(scene, mounts, input, .Data)
        if not original.isPresent() or input.channel == 0
        {
            return original
        }

        let key = Format.toString("texture%#red%", original.texture, input.channel)
        if let known = .textures.tryFind(key)
        {
            return {texture: known.value.index, texCoord: input.coordinate, transform: input.transform}
        }

        let index = try .recordProgram(scene, TextureProgram.channel(unwrap .program(original), input.channel), key)
        .textures[key] = {index: index}
        return {texture: index, texCoord: input.coordinate, transform: input.transform}
    }

    private mtd roughMetal(scene: *Prism.Scene, mounts: *ProjectMounts, roughness, metallic: *const SurfaceValue)->struct {image: Prism.TextureRef, differentCoordinates: bool} fail
    {
        let rough = .texture(scene, mounts, roughness, .Data)
        let metal = .texture(scene, mounts, metallic, .Data)
        if not rough.isPresent() and not metal.isPresent()
        {
            return {image: {}, differentCoordinates: false}
        }

        let key    = Format.toString("texture%#rough%:texture%#metal%", rough.texture, roughness.channel, metal.texture, metallic.channel)
        let layout = rough.isPresent() ? rough : metal
        let differentCoordinates = rough.isPresent() and metal.isPresent() and not sameTextureCoordinates(ref rough, ref metal)
        if not differentCoordinates and
           rough.isPresent() and
           rough.texture == metal.texture and
           roughness.channel == 1 and
           metallic.channel == 2
        {
            return {rough, false}
        }

        if let found = .textures.tryFind(key)
        {
            return {{texture: found.value.index, texCoord: layout.texCoord, transform: layout.transform}, differentCoordinates}
        }

        let index = try .recordProgram(scene, TextureProgram.roughMetal(.program(rough), .program(metal), roughness.channel, metallic.channel), key)
        .textures[key] = {index: index}
        return {{texture: index, texCoord: layout.texCoord, transform: layout.transform}, differentCoordinates}
    }

    mtd const program(texture: Prism.TextureRef)->maybe *const TextureProgram
    {
        if not texture.isPresent()
        {
            return null
        }

        var index = texture.texture
        if let source = .clampedSources.tryFind(index)
        {
            index = source.value
        }

        return ref (unwrap .programs.tryFind(index)).value
    }

    // Adds the image a program builds, left in its package for Prism to read when it needs it.
    // A small image, or one of a package without a file, is built at once.
    mtd recordProgram(scene: *Prism.Scene, program: #move TextureProgram, name: string, package: maybe *const Package = null)->u32 fail
    {
        const InlinePixels = 256 * 256_u64
        let index = cast(u32, scene.images.count)
        let primary = ref program.sources[0]
        let small = cast(u64, program.width) * program.height <= InlinePixels
        if small or primary.path.isEmpty()
        {
            var region: File.MappedRegion
            var stored: [..] const u8 = []
            if package and package.path == primary.path
            {
                var archive = Archive{bytes: package.bytes(), offset: primary.offset}
                stored = try archive.read(primary.size)
            }
            else
            {
                var file = try File.MappedFile.open(primary.path, share: .Read | .Delete)
                region = try file.map(primary.offset, primary.size)
                stored = region.bytes()
            }

            var image = try program.run(stored)
            .textureBytes += image.pixels.count
            scene.images.add(#move image)
        }
        else
        {
            let file = try program.toImageFile(name)
            // Lightmaps may have been appended outside the material library.
            scene.imageFiles.resize(index)
            scene.imageFiles.add(file)
            scene.images.add({})
        }

        let texture = cast(u32, scene.textures.count)
        scene.textures.add({name: String.from(name), image: index})
        .programs[texture] = #move program
        return texture
    }
}

// Packs one channel of each image as roughness in green and metalness in blue.
func packRoughMetal(rough, metal: maybe *const Pixel.Image, roughChannel, metalChannel: u32)->Pixel.Image fail
{
    let width  = Math.max(rough ? rough.width : 1, metal ? metal.width : 1)
    let height = Math.max(rough ? rough.height : 1, metal ? metal.height : 1)
    var result = Pixel.Image.create(width, height, .RGBA8)
    let rows = Swag.partsOf(result.pixels.toSlice(), cast(u64, width) * 4)
    try parallel for |const rough, const metal, const rows, width, height, roughChannel, metalChannel| y in rows.count()
    {
        try checkCancellation()
        let row = rows[y]
        for x in cast(u64, width)
        {
            let at = x * 4
            row[at]     = 255     // The place of an occlusion, which the material reads elsewhere.
            row[at + 1] = rough ? sampleChannel(rough, x, y, width, height, roughChannel) : 255
            row[at + 2] = metal ? sampleChannel(metal, x, y, width, height, metalChannel) : 255
            row[at + 3] = 255
        }
    }

    return #move result
}

func prepareTexture(texture: *SourceTexture, usage: ImageUsage, input: *const SurfaceValue) fail
{
    if texture.image.pixelFormat != .RGBA8
    {
        texture.image = texture.image.convertedSamplesTo(.RGBA8)
    }

    if usage == .Normal and input.heightNormal
    {
        texture.image = try normalFromHeight(ref texture.image, texture.srgb)
        return
    }

    if input.operations.isEmpty() and usage == .Data
    {
        return
    }

    // Per-channel graph operations are independent of UVs and can be evaluated once per byte value.
    var table: [256] [4] u8
    for index in table.count
    {
        let code   = cast(u8, index)
        let sample = code / 255.0
        var value  = (usage == .Color or usage == .LinearColor or usage == .ShaderColor) and texture.srgb ? Pixel.Color{r: code, g: code, b: code, a: code}.toLinear() :
                     Vector4{sample, sample, sample, sample}
        for operation in input.operations
        {
            value = surfaceOperation(value, operation)
        }

        if usage == .Color or usage == .ShaderColor
        {
            // Unreal connects the coverage of a surface separately from its RGB inputs.
            table[index] = [Pixel.linearToSrgbByte(Math.saturate(value.x)),
                            Pixel.linearToSrgbByte(Math.saturate(value.y)),
                            Pixel.linearToSrgbByte(Math.saturate(value.z)),
                            input.singleChannel and input.channel == 3 ? Pixel.linearToSrgbByte(Math.saturate(value.w)) :
                            usage == .ShaderColor ? byteSample(value.w) : 255]
        }
        else
        {
            table[index] = [byteSample(value.x), byteSample(usage == .Normal and not texture.flipGreen ? 1 - value.y : value.y),
                            byteSample(value.z), byteSample(value.w)]
        }
    }

    let rows  = Swag.partsOf(texture.image.pixels.toSlice(), cast(u64, texture.image.width) * 4)
    let codes = Swag.makeSlice(ref table[0], table.count)
    try parallel for |const rows, const codes, const input, usage| y in rows.count()
    {
        try checkCancellation()
        let row = rows[y]
        for index in row.count / 4
        {
            let pixel = index * 4
            for channel in 4_u32
            {
                row[pixel + channel] = codes[row[pixel + channel]][channel]
            }

            if usage == .Color and input.singleChannel
            {
                let sample = row[pixel + input.channel]
                row[pixel]     = sample
                row[pixel + 1] = sample
                row[pixel + 2] = sample
                row[pixel + 3] = 255
            }

            if usage == .Normal and input.flatten != 0
            {
                let scale = 1 - input.flatten
                var n     = Vector3{(row[pixel] * (2.0 / 255) - 1) * scale,
                                    (row[pixel + 1] * (2.0 / 255) - 1) * scale,
                                    (row[pixel + 2] * (2.0 / 255) - 1) * scale + input.flatten}
                let length = n.length()
                n = length > 1e-6 ? n / length : Vector3{0, 0, 1}
                row[pixel]     = byteSample(n.x * 0.5 + 0.5)
                row[pixel + 1] = byteSample(n.y * 0.5 + 0.5)
                row[pixel + 2] = byteSample(n.z * 0.5 + 0.5)
            }
        }
    }
}

// Converts a repeating red-channel height image into Prism's top-origin tangent frame.
func normalFromHeight(image: *const Pixel.Image, srgb: bool)->Pixel.Image fail
{
    let width  = cast(u64, image.width)
    let height = cast(u64, image.height)
    var result = Pixel.Image.create(image.width, image.height, .RGBA8)
    var samples: [256] f32
    for value in samples.count
    {
        let red = cast(u8, value)
        samples[value] = srgb ? Pixel.Color{r: red}.toLinear().x : red / 255.0
    }

    let rows  = Swag.partsOf(result.pixels.toSlice(), width * 4)
    let codes = Swag.makeSlice(ref samples[0], samples.count)
    try parallel for |const image, const rows, const codes, width, height| y in rows.count()
    {
        try checkCancellation()
        let output = rows[y]
        let above = (y == 0 ? height - 1 : y - 1) * width
        let below = (y + 1 == height ? 0 : y + 1) * width
        let row   = y * width
        for x in width
        {
            let at = x * 4
            let left  = x == 0 ? width - 1 : x - 1
            let right = x + 1 == width ? 0 : x + 1
            let du = codes[image.pixels[(row + left) * 4]] - codes[image.pixels[(row + right) * 4]]
            let dv = codes[image.pixels[(above + x) * 4]] - codes[image.pixels[(below + x) * 4]]
            let n  = Vector3{du * 0.5, dv * 0.5, 1}.normalized()
            output[at]     = byteSample(n.x * 0.5 + 0.5)
            output[at + 1] = byteSample(n.y * 0.5 + 0.5)
            output[at + 2] = byteSample(n.z * 0.5 + 0.5)
            output[at + 3] = 255
        }
    }

    return #move result
}

private func byteSample(value: f32)->u8 => cast(u8, Math.saturate(value) * 255 + 0.5)

private func channelFactor(value: *const SurfaceValue)->f32
{
    let channels = [value.factor.x, value.factor.y, value.factor.z, value.factor.w]
    return channels[value.channel]
}

private func sameTextureCoordinates(a, b: *const Prism.TextureRef)->bool
{
    return a.texCoord == b.texCoord and sameTextureTransform(a.transform, b.transform)
}

func sameTextureTransform(a, b: Prism.TextureTransform)->bool
{
    return a.offset == b.offset and
           a.scale == b.scale and
           a.rotation.radians == b.rotation.radians and
           a.skew == b.skew
}

private func textureFactorsKey(factors: Vector4)->String
{
    return Format.toString("%,%,%,%", cast #bit (u32, factors.x), cast #bit (u32, factors.y), cast #bit (u32, factors.z), cast #bit (u32, factors.w))
}

func blendColorImages(firstImage, secondImage: maybe *const Pixel.Image, value: *const SurfaceValue)->Pixel.Image fail
{
    let width       = Math.max(firstImage ? firstImage.width : 1, secondImage ? secondImage.width : 1)
    let height      = Math.max(firstImage ? firstImage.height : 1, secondImage ? secondImage.height : 1)
    let firstTint   = value.blend[0].factor
    let secondTint  = value.blend[1].factor
    var linear: [256] f32
    for code in linear.count
    {
        linear[code] = Pixel.Color{r: cast(u8, code)}.toLinear().x
    }

    var image = Pixel.Image.create(width, height, .RGBA8)
    for y in cast(u64, height)
    {
        try checkCancellation()
        for x in cast(u64, width)
        {
            let at = (y * cast(u64, width) + x) * 4
            var a, b: Vector4
            if firstImage
            {
                a = sampleColor(firstImage, x, y, width, height, linear) * firstTint
            }

            if secondImage
            {
                b = sampleColor(secondImage, x, y, width, height, linear) * secondTint
            }

            let result = firstImage and secondImage ? a + (b - a) * value.blendWeight : firstImage ? a : b
            image.pixels[at]     = Pixel.linearToSrgbByte(Math.saturate(result.x))
            image.pixels[at + 1] = Pixel.linearToSrgbByte(Math.saturate(result.y))
            image.pixels[at + 2] = Pixel.linearToSrgbByte(Math.saturate(result.z))
            image.pixels[at + 3] = 255
        }
    }

    return #move image
}

private func sampleColor(image: *const Pixel.Image, x, y: u64, width, height: s32, linear: [..] const f32)->Vector4
{
    let sx = x * cast(u64, image.width) / cast(u64, width)
    let sy = y * cast(u64, image.height) / cast(u64, height)
    let at = (sy * cast(u64, image.width) + sx) * 4
    return {linear[image.pixels[at]], linear[image.pixels[at + 1]], linear[image.pixels[at + 2]], 1}
}

private func sampleChannel(image: *const Pixel.Image, x, y: u64, width, height: s32, channel: u32)->u8
{
    let sx = x * cast(u64, image.width) / cast(u64, width)
    let sy = y * cast(u64, image.height) / cast(u64, height)
    return image.pixels[(sy * cast(u64, image.width) + sx) * 4 + channel]
}
