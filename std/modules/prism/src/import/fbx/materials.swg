#global namespace Fbx

using Core, Core.Math

// The property names one physically based shader writes. An empty name means it has no such input.
private struct ShaderNames
{
    probe:          string     // Property only this shader has.
    baseWeight:     string = ""
    baseColor:      string = ""
    metallic:       string = ""
    roughness:      string = ""
    emissiveWeight: string = ""
    emissive:       string = ""
    opacity:        string = ""
    ior:            string = ""
    transmission:   string = ""
    coat:           string = ""
    coatRoughness:  string = ""
    baseMap:        string = ""
    metallicMap:    string = ""
    roughnessMap:   string = ""
    normalMap:      string = ""
    occlusionMap:   string = ""
    emissiveMap:    string = ""
    opacityMap:     string = ""
    specular:       string = ""     // Color reflected at normal incidence, for a shader that has it in place of a metalness.
    specularMap:    string = ""
    glossy:         string = ""     // Switch that is one when the roughness holds a glossiness.
    coatGlossy:     string = ""
}

private const Shaders: [..] const ShaderNames = [
    // Autodesk Standard Surface and Arnold's version of it, from Maya: a map feeds the parameter itself.
    {probe: "Maya|specularRoughness",
     baseWeight: "Maya|base",
     baseColor: "Maya|baseColor",
     metallic: "Maya|metalness",
     roughness: "Maya|specularRoughness",
     emissiveWeight: "Maya|emission",
     emissive: "Maya|emissionColor",
     opacity: "Maya|opacity",
     ior: "Maya|specularIOR",
     transmission: "Maya|transmission",
     coat: "Maya|coat",
     coatRoughness: "Maya|coatRoughness",
     baseMap: "Maya|baseColor",
     metallicMap: "Maya|metalness",
     roughnessMap: "Maya|specularRoughness",
     normalMap: "Maya|normalCamera",
     emissiveMap: "Maya|emissionColor",
     opacityMap: "Maya|opacity"},

    // Stingray PBS, from Maya.
    {probe: "Maya|TEX_color_map",
     baseColor: "Maya|base_color",
     metallic: "Maya|metallic",
     roughness: "Maya|roughness",
     emissiveWeight: "Maya|emissive_intensity",
     emissive: "Maya|emissive",
     baseMap: "Maya|TEX_color_map",
     metallicMap: "Maya|TEX_metallic_map",
     roughnessMap: "Maya|TEX_roughness_map",
     normalMap: "Maya|TEX_normal_map",
     occlusionMap: "Maya|TEX_ao_map",
     emissiveMap: "Maya|TEX_emissive_map"},

    // PBR Material (Spec/Gloss), from 3ds Max.
    {probe: "3dsMax|main|specular",
     baseColor: "3dsMax|main|basecolor",
     roughness: "3dsMax|main|glossiness",
     emissive: "3dsMax|main|emit_color",
     baseMap: "3dsMax|main|base_color_map",
     roughnessMap: "3dsMax|main|glossiness_map",
     normalMap: "3dsMax|main|norm_map",
     occlusionMap: "3dsMax|main|ao_map",
     emissiveMap: "3dsMax|main|emit_color_map",
     opacityMap: "3dsMax|main|opacity_map",
     specular: "3dsMax|main|specular",
     specularMap: "3dsMax|main|specular_map",
     glossy: "3dsMax|main|useglossiness"},

    // PBR Material (Metal/Rough), from 3ds Max.
    {probe: "3dsMax|main|basecolor",
     baseColor: "3dsMax|main|basecolor",
     metallic: "3dsMax|main|metalness",
     roughness: "3dsMax|main|roughness",
     emissive: "3dsMax|main|emit_color",
     baseMap: "3dsMax|main|base_color_map",
     metallicMap: "3dsMax|main|metalness_map",
     roughnessMap: "3dsMax|main|roughness_map",
     normalMap: "3dsMax|main|norm_map",
     occlusionMap: "3dsMax|main|ao_map",
     emissiveMap: "3dsMax|main|emit_color_map",
     opacityMap: "3dsMax|main|opacity_map",
     glossy: "3dsMax|main|useglossiness"},

    // Physical Material, from 3ds Max. Its bump map holds heights, so no map gives normals.
    {probe: "3dsMax|Parameters|base_color",
     baseWeight: "3dsMax|Parameters|base_weight",
     baseColor: "3dsMax|Parameters|base_color",
     metallic: "3dsMax|Parameters|metalness",
     roughness: "3dsMax|Parameters|roughness",
     emissiveWeight: "3dsMax|Parameters|emission",
     emissive: "3dsMax|Parameters|emit_color",
     ior: "3dsMax|Parameters|trans_ior",
     transmission: "3dsMax|Parameters|transparency",
     coat: "3dsMax|Parameters|coating",
     coatRoughness: "3dsMax|Parameters|coat_roughness",
     baseMap: "3dsMax|Parameters|base_color_map",
     metallicMap: "3dsMax|Parameters|metalness_map",
     roughnessMap: "3dsMax|Parameters|roughness_map",
     emissiveMap: "3dsMax|Parameters|emit_color_map",
     opacityMap: "3dsMax|Parameters|cutout_map",
     glossy: "3dsMax|Parameters|roughness_inv",
     coatGlossy: "3dsMax|Parameters|coat_roughness_inv"}
    ]

// A material object as the scene can hold it, before a mesh decides which coordinates it reads.
struct MaterialEntry
{
    object:        u32
    shader:        u32 = Missing     // Index in `Shaders`, or `Missing` for a Lambert or Phong material.
    plain:         Material          // The scalar values alone, for a mesh without coordinates.
    textured:      Material          // The same with the available textures.
    mapsMetalness: bool              // Whether the metallic roughness texture holds a metalness.
    mapsRoughness: bool
    mapsOpacity:   bool     // Whether a texture covers the surface in place of the opacity.
    sets:          [TextureSlotCount] String     // Coordinate set each texture asks for by name.
    variants:      Array!{MaterialVariant}
}

// A scene material made from an entry, and the coordinate sets it reads.
struct MaterialVariant
{
    index:    u32
    textured: bool
    sets:     [TextureSlotCount] u32
}

// Converts material objects as meshes use them.
struct MaterialLibrary
{
    graph:   *const ObjectGraph
    scene:   *Scene
    images:  ImageStore
    entries: Array!{MaterialEntry}
    lookup:  HashTable!{u32, u32}     // Entry of each object already read.
    asked:   Array!{string}           // Properties of the material being read whose texture was looked for.
}

impl MaterialLibrary
{
    // Returns the index in `entries` of material `object`, reading it the first time.
    private mtd entryOf(object: u32)->u32
    {
        if let known = .lookup.tryFind(object)
        {
            return known.value
        }

        let index = cast(u32, .entries.count)
        .lookup.add(object, index)
        .entries.add(.read(object))
        return index
    }

    // Returns the coordinate set whose tangents `object` needs on a mesh of `source`, or `Missing`.
    mtd tangentSet(object: u32, source: *const GeometrySource)->u32
        where ends .entries
    {
        let entry = ref .entries[.entryOf(object)]
        if source.texCoords.isEmpty() or not entry.textured.readsTangentFrame()
        {
            return Missing
        }

        return source.texCoordSet(entry.sets[cast(u32, TextureSlot.Normal)])
    }

    // Guesses whether `object` turns a texture along tangents, without reading any image.
    mtd const mayReadTangents(object: u32)->bool
    {
        if let known = .lookup.tryFind(object)
        {
            return .entries[known.value].textured.readsTangentFrame()
        }

        for link in .graph.childrenOf(object) where .graph.objects[link.object].kind == .Texture
        {
            if Utf8.contains(link.property, "ormal") or Utf8.contains(link.property, "ump")
            {
                return true
            }
        }

        return false
    }

    // Returns the scene material for `object` on a mesh of `source`.
    mtd resolve(object: u32, source: *const GeometrySource)->u32
    {
        let entry = ref .entries[.entryOf(object)]
        var variant: MaterialVariant
        variant.textured = not source.texCoords.isEmpty() and entry.textured.textureMask() != 0
        if variant.textured
        {
            for ref set, slot in variant.sets where entry.textured.textures[slot].isPresent()
            {
                deref set = source.texCoordSet(entry.sets[slot])
            }
        }

        for existing in entry.variants where existing.textured == variant.textured and existing.sets == variant.sets
        {
            return existing.index
        }

        var material = variant.textured ? entry.textured : entry.plain
        for ref reference, slot in material.textures
        {
            reference.texCoord = variant.sets[slot]
        }

        variant.index = cast(u32, .scene.materials.count)
        .scene.materials.add(#move material)
        entry.variants.add(variant)
        return variant.index
    }

    private mtd read(object: u32)->MaterialEntry
    {
        let reader = PropertyReader{.graph, object}
        var result = MaterialEntry{object: object}
        .asked.clear()
        for shader, index in Shaders where reader.has(shader.probe)
        {
            result.shader = cast(u32, index)
            break
        }

        if result.shader == Missing
        {
            .readClassicMaps(ref result)
        }
        else
        {
            .readPhysicalMaps(ref result, Shaders[result.shader])
        }

        result.plain.name    = .graph.nameOf(object)
        result.textured.name = result.plain.name
        .setNumbers(ref result, reader, ref result.plain, textured: false)
        .setNumbers(ref result, reader, ref result.textured, textured: true)
        .noteOtherMaps(object)
        return result
    }

    // Lists the textures of `object` that feed a property no map of a scene stands for.
    private mtd noteOtherMaps(object: u32)
    {
        let graph = .graph
        for link in graph.childrenOf(object) where link.property.count
        {
            let kind = graph.objects[link.object].kind
            if kind != .Texture and kind != .LayeredTexture
            {
                continue
            }

            var isAsked: bool
            for name in .asked
            {
                isAsked = isAsked or Utf8.compare(link.property, name, .Latin1NoCase) == 0
            }

            if not isAsked
            {
                .scene.noteIgnored(Format.toString("FBX % map", validName(link.property)))
            }
        }
    }

    // Sets the numbers of `material` to the ones `reader` gives `entry`, with its textures when
    // `textured` is set.
    mtd const setNumbers(entry: *const MaterialEntry, reader: PropertyReader, material: *Material, textured: bool)
    {
        if entry.shader == Missing
        {
            setClassic(entry, reader, material, textured)
        }
        else
        {
            setPhysical(entry, reader, Shaders[entry.shader], material, textured)
        }

        if textured and entry.mapsOpacity
        {
            material.baseColor.w = 1
            material.alphaMode   = .Blend
        }
        else
        {
            material.alphaMode = material.baseColor.w < 1 ? .Blend : .Opaque
        }
    }

    // Returns the texture object feeding property `name` of `object`, or `Missing`. A layered
    // texture gives its first layer.
    private mtd textureOf(object: u32, name: string)->u32
    {
        if not name.count
        {
            return Missing
        }

        .asked.add(name)
        for link in .graph.childrenOf(object) where Utf8.compare(link.property, name, .Latin1NoCase) == 0
        {
            switch .graph.objects[link.object].kind
            {
            case .Texture:        return link.object
            case .LayeredTexture: return .firstLayer(link.object)
            default:              break
            }
        }

        return Missing
    }

    // Returns the texture under the others in layered texture `object`, or `Missing`.
    private mtd firstLayer(object: u32)->u32
    {
        var count: u32
        for link in .graph.childrenOf(object) where .graph.objects[link.object].kind == .Texture
        {
            count += 1
        }

        if count > 1
        {
            .scene.noteIgnored(IgnoredLayers)
        }

        return .graph.childOf(object, .Texture)
    }

    // Puts a loaded texture in `slot` of the textured material, and reports whether there is one.
    private mtd const assign(entry: *MaterialEntry, slot: TextureSlot, texture: u32, reference: TextureRef)->bool
    {
        if not reference.isPresent()
        {
            return false
        }

        entry.textured.setTexture(slot, reference)
        entry.sets[cast(u32, slot)] = .graph.textProperty(texture, "UVSet")
        return true
    }

    // Loads the textures of a Lambert or Phong material.
    private mtd readClassicMaps(entry: *MaterialEntry)
    {
        let object   = entry.object
        let base     = .textureOf(object, "DiffuseColor")
        let emissive = .textureOf(object, "EmissiveColor")
        discard .assign(entry, .BaseColor, base, .images.load(base, .AsStored))
        discard .assign(entry, .Emissive, emissive, .images.load(emissive, .AsStored))
        if .graph.document.isFromBlender()
        {
            // The images are those of the metalness and the roughness.
            .assignSurface(entry, .textureOf(object, "ReflectionFactor"), .shininessMapOf(object), {})
        }
        else if isPhong({.graph, object})
        {
            // The image holds shares of the exponent beside it, as `map_Ns` does in an MTL library.
            let stated   = statedShininess({.graph, object}, 0)
            let specular = .textureOf(object, "SpecularColor")
            discard .assign(entry, .SpecularColor, specular, .images.load(specular, .AsStored))
            .assignSurface(entry, Missing, .shininessMapOf(object), {exponent: stated > 0 ? stated : Obj.DefaultMaxShininess})
        }

        let reflection = .textureOf(object, "ReflectionColor")
        if reflection != Missing
        {
            entry.textured.setTexture(.Reflection, .images.load(reflection, .AsStored))
        }

        let normal = .textureOf(object, "NormalMap")
        let bump   = .textureOf(object, "Bump")
        if not .assign(entry, .Normal, normal, .images.load(normal, .AsStored))
        {
            discard .assign(entry, .Normal, bump, .images.load(bump, .HeightNormals))
        }

        let opacity = .textureOf(object, "TransparentColor")
        .assignOpacity(entry, opacity != Missing ? opacity : .textureOf(object, "TransparencyFactor"), base)
    }

    // Returns the texture that gives the width of the highlight of `object`, or `Missing`.
    private mtd shininessMapOf(object: u32)->u32
    {
        let result = .textureOf(object, "ShininessExponent")
        let legacy = .textureOf(object, "Shininess")
        return result != Missing ? result : legacy
    }

    // Packs the images of `metallicMap` and `roughnessMap` in the texture a surface reads.
    private mtd assignSurface(entry: *MaterialEntry, metallicMap, roughnessMap: u32, curve: ScalarCurve)
    {
        let packed = .images.loadMetallicRoughness(metallicMap, roughnessMap, curve)
        if .assign(entry, .MetallicRoughness, packed.hasRoughness ? roughnessMap : metallicMap, packed.reference)
        {
            entry.mapsMetalness = packed.hasMetalness
            entry.mapsRoughness = packed.hasRoughness
        }
    }

    // Returns the Phong exponent of a material. A curve on the legacy name counts only for a file
    // that lacks the other one.
    private func statedShininess(reader: PropertyReader, fallback: f32)->f32
    {
        let legacy = reader.amount("Shininess", fallback)
        return Math.max(reader.amount("ShininessExponent", legacy), 0)
    }

    // Only a Phong material states a highlight.
    private func isPhong(reader: PropertyReader)->bool
    {
        let graph = reader.graph
        return Utf8.compare(graph.document.text(graph.member(reader.object, "ShadingModel")), "phong", .Latin1NoCase) == 0
    }

    // Converts the numbers of a Lambert or Phong material. The mapping is the one of the OBJ
    // importer: the roughness is the square root of the width of the highlight,
    // `sqrt(2 / (shininess + 2))`. A connected texture replaces the color of its property, not the
    // factor beside it.
    //
    // Blender writes the material of its metallic surface under the names of a Phong one: the
    // reflection is the metalness, the exponent `100 * (1 - roughness)^2`, and the specular factor
    // half the specular level, whose usual value of one half reflects 4 percent of the light.
    private func setClassic(entry: *const MaterialEntry, reader: PropertyReader, material: *Material, textured: bool)
    {
        func tint(entry: *const MaterialEntry, reader: PropertyReader, slot: TextureSlot, textured: bool, name: string, fallback: Vector3, factor: f32)->Vector3
        {
            return (textured and entry.textured.texture(slot).isPresent() ? Vector3{1, 1, 1} : reader.color(name, fallback)) * factor
        }

        let diffuse = tint(entry, reader, .BaseColor, textured, "DiffuseColor", {0.8, 0.8, 0.8}, reader.amount("DiffuseFactor", 1))
        material.metallic  = 0
        material.baseColor = {diffuse.x, diffuse.y, diffuse.z, classicOpacity(reader)}
        material.emissive  = tint(entry, reader, .Emissive, textured, "EmissiveColor", {}, reader.amount("EmissiveFactor", 1))
        let isRough = textured and entry.mapsRoughness
        if reader.graph.document.isFromBlender()
        {
            const UsualSpecular = 0.25_f32
            let level = reader.amount("SpecularFactor", UsualSpecular) / UsualSpecular
            material.metallic       = textured and entry.mapsMetalness ? 1 : Math.saturate(reader.amount("ReflectionFactor", 0))
            material.roughness      = isRough ? 1 : Math.saturate(1 - Math.sqrt(statedShininess(reader, 25)) / 10)
            material.specular.color = Vector3{1, 1, 1} * Math.max(level, 0)
        }
        else if isPhong(reader)
        {
            material.roughness      = isRough ? 1 : Obj.roughnessFromShininess(statedShininess(reader, 20))
            material.specular.color = tint(entry, reader, .SpecularColor, textured, "SpecularColor", {1, 1, 1}, reader.amount("SpecularFactor", 1))
        }

        if textured and entry.textured.texture(.Reflection).isPresent()
        {
            material.reflectionStrength = Math.saturate(reader.amount("ReflectionFactor", 1))
        }

        if textured and entry.textured.texture(.Normal).isPresent()
        {
            material.normalScale = reader.amount("BumpFactor", 1)
        }
    }

    // Returns the opacity of a Lambert or Phong material.
    //
    // Exporters disagree on the transparency: many write a factor of one for an opaque surface,
    // with a black color or without one. An explicit opacity wins, and a surface that only a still
    // factor makes fully transparent is drawn opaque. A factor that moves means what it says.
    private func classicOpacity(reader: PropertyReader)->f32
    {
        if reader.isAnimated("Opacity") or reader.graph.ownProperty(reader.object, "Opacity") != Missing
        {
            return Math.clamp(reader.amount("Opacity", 1), 0, 1)
        }

        let transparency = reader.amount("TransparencyFactor", 0) * reader.amount("TransparentColor", 1)
        if reader.isAnimated("TransparencyFactor") or reader.isAnimated("TransparentColor")
        {
            return Math.clamp(1 - transparency, 0, 1)
        }

        return transparency > 0 and transparency < 1 ? 1 - transparency : 1
    }

    // Reads an opacity map. When it is the base color map, the alpha of that map already covers
    // the surface.
    private mtd assignOpacity(entry: *MaterialEntry, texture, base: u32)
    {
        if texture == Missing
        {
            return
        }

        let shared = entry.textured.texture(.BaseColor).isPresent() and .images.isSameImage(texture, base)
        entry.mapsOpacity = shared or .assign(entry, .Opacity, texture, .images.load(texture, .Opacity))
    }

    // Loads the textures of a physically based shader through the names it writes.
    private mtd readPhysicalMaps(entry: *MaterialEntry, names: *const ShaderNames)
    {
        let object       = entry.object
        let baseMap      = .mapOf(object, names.baseMap)
        let emissiveMap  = .mapOf(object, names.emissiveMap)
        let normalMap    = .mapOf(object, names.normalMap)
        let occlusionMap = .mapOf(object, names.occlusionMap)
        let specularMap  = .mapOf(object, names.specularMap)
        discard .assign(entry, .BaseColor, baseMap, .images.load(baseMap, .AsStored))
        discard .assign(entry, .Emissive, emissiveMap, .images.load(emissiveMap, .AsStored))
        discard .assign(entry, .Normal, normalMap, .images.load(normalMap, .AsStored))
        discard .assign(entry, .Occlusion, occlusionMap, .images.load(occlusionMap, .AsStored))
        discard .assign(entry, .SpecularColor, specularMap, .images.load(specularMap, .AsStored))
        let isGlossy = PropertyReader{.graph, object}.amount(names.glossy, 0) == 1
        .assignSurface(entry,
                       .mapOf(object, names.metallicMap),
                       .mapOf(object, names.roughnessMap),
                       isGlossy ? ScalarCurve{1, -1} : {})
        .assignOpacity(entry, .mapOf(object, names.opacityMap), baseMap)
    }

    // Converts the numbers of a physically based shader. A loaded map replaces the color or the
    // factor it feeds, not the weight beside it.
    private func setPhysical(entry: *const MaterialEntry, reader: PropertyReader, names: *const ShaderNames, material: *Material, textured: bool)
    {
        func isMapped(entry: *const MaterialEntry, slot: TextureSlot, textured: bool)->bool => textured and entry.textured.texture(slot).isPresent()
        let white: Vector3 = {1, 1, 1}
        let base = (isMapped(entry, .BaseColor, textured) ? white : reader.color(names.baseColor, white)) * reader.amount(names.baseWeight, 1)
        let glow = isMapped(entry, .Emissive, textured) ? white : reader.color(names.emissive, {})
        with material
        {
            .baseColor           = {base.x, base.y, base.z, Math.clamp(reader.amount(names.opacity, 1), 0, 1)}
            .metallic            = textured and entry.mapsMetalness ? 1 : Math.clamp(reader.amount(names.metallic, 0), 0, 1)
            .roughness           = textured and entry.mapsRoughness ? 1 : reader.roughness(names.roughness, names.glossy, 0.5)
            .emissive            = glow * reader.amount(names.emissiveWeight, 1)
            .ior                 = Math.max(reader.amount(names.ior, 1.5), 1)
            .transmission        = Math.clamp(reader.amount(names.transmission, 0), 0, 1)
            .clearcoat.factor    = Math.clamp(reader.amount(names.coat, 0), 0, 1)
            .clearcoat.roughness = reader.roughness(names.coatRoughness, names.coatGlossy, 0)
        }

        if names.specular.count
        {
            let specular = isMapped(entry, .SpecularColor, textured) ? white : reader.color(names.specular, white)
            material.specular.color = specular / DielectricReflectance
        }
    }

    // Returns the texture feeding `name`, unless the switch Stingray writes beside it is off.
    private mtd mapOf(object: u32, name: string)->u32
    {
        const StingrayMap = "Maya|TEX_"
        if Utf8.startsWith(name, StingrayMap)
        {
            let toggle = Format.toString("Maya|use_%", name[StingrayMap.count to])
            if .graph.realProperty(object, toggle, 1) == 0
            {
                .asked.add(name)
                return Missing
            }
        }

        return .textureOf(object, name)
    }
}
