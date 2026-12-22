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
private struct MaterialEntry
{
    object:   u32
    plain:    Material     // The scalar values alone, for a mesh without coordinates.
    textured: Material     // The same with the available textures.
    sets:     [TextureSlotCount] String     // Coordinate set each texture asks for by name.
    variants: Array!{MaterialVariant}
}

// A scene material made from an entry, and the coordinate sets it reads.
private struct MaterialVariant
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
    {
        let entry = ref .entries[.entryOf(object)]
        if source.texCoords.isEmpty() or not entry.textured.readsTangentFrame()
        {
            return Missing
        }

        return source.texCoordSet(entry.sets[cast(u32, TextureSlot.Normal)])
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
        for shader in Shaders where .propertyOf(object, shader.probe) != Missing
        {
            return .readPhysical(object, shader)
        }

        return .readClassic(object)
    }

    // Returns the texture object feeding property `name` of `object`, or `Missing`. A layered
    // texture gives its first layer.
    private mtd const textureOf(object: u32, name: string)->u32
    {
        if not name.count
        {
            return Missing
        }

        for link in .graph.childrenOf(object) where Utf8.compare(link.property, name, .Latin1NoCase) == 0
        {
            switch .graph.objects[link.object].kind
            {
            case .Texture:        return link.object
            case .LayeredTexture: return .graph.childOf(link.object, .Texture)
            default:              break
            }
        }

        return Missing
    }

    // Returns the element of property `name` of `object`, or `Missing`. The versions of 3ds Max
    // disagree on the case of the names their shaders write.
    private mtd const propertyOf(object: u32, name: string)->u32
    {
        if not name.count
        {
            return Missing
        }

        let result = .graph.property(object, name)
        return result == Missing and Utf8.startsWith(name, "3dsMax|") ?
               .graph.findProperty(.graph.objects[object].properties, name, .Latin1NoCase) :
               result
    }

    // Reads the average of a color, or a single number.
    private mtd const amount(object: u32, name: string, fallback: f32)->f32
    {
        let property = .propertyOf(object, name)
        if property == Missing
        {
            return fallback
        }

        // A number may be followed by unused zeros, so the declared type tells it from a color.
        let kind = .graph.document.text(property, 1)
        if not Utf8.startsWith(kind, "Color") and not Utf8.startsWith(kind, "Vector")
        {
            return cast(f32, .graph.document.real(property, .graph.document.propertyValue(), fallback))
        }

        let color = .graph.vectorAt(property, {fallback, fallback, fallback})
        return (color.x + color.y + color.z) / 3
    }

    private mtd const color(object: u32, name: string, fallback: Vector3)->Vector3
        => .graph.vectorAt(.propertyOf(object, name), fallback)

    // Reads a roughness, which holds a glossiness when the property `glossy` is one.
    private mtd const roughness(object: u32, name, glossy: string, fallback: f32)->f32
    {
        if .propertyOf(object, name) == Missing
        {
            return fallback
        }

        let value = Math.clamp(.amount(object, name, fallback), 0, 1)
        return .amount(object, glossy, 0) == 1 ? 1 - value : value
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

    // Reads a Lambert or Phong material. The mapping is the one of the OBJ importer: the roughness
    // is the square root of the width of the highlight, `sqrt(2 / (shininess + 2))`.
    private mtd readClassic(object: u32)->MaterialEntry
    {
        let graph  = .graph
        var result = MaterialEntry{object: object}

        let diffuseFactor  = .amount(object, "DiffuseFactor", 1)
        let emissiveFactor = .amount(object, "EmissiveFactor", 1)
        let diffuse        = .color(object, "DiffuseColor", {0.8, 0.8, 0.8}) * diffuseFactor
        with result.plain
        {
            .name      = graph.nameOf(object)
            .metallic  = 0
            .baseColor = {diffuse.x, diffuse.y, diffuse.z, me.classicOpacity(object)}
            .alphaMode = .baseColor.w < 1 ? .Blend : .Opaque
            .emissive  = me.color(object, "EmissiveColor", {}) * emissiveFactor
        }

        // Only a Phong material states a highlight.
        let shading = String.toLower(graph.document.text(graph.member(object, "ShadingModel")))
        if shading == "phong"
        {
            let legacy    = .amount(object, "Shininess", 20)
            let shininess = Math.max(.amount(object, "ShininessExponent", legacy), 0)
            result.plain.roughness      = Obj.roughnessFromShininess(shininess)
            result.plain.specular.color = .color(object, "SpecularColor", {1, 1, 1}) * .amount(object, "SpecularFactor", 1)
        }

        // A connected texture replaces the color of its property, not the factor beside it.
        result.textured = result.plain
        let base = .textureOf(object, "DiffuseColor")
        if .assign(ref result, .BaseColor, base, .images.load(base, .AsStored))
        {
            result.textured.baseColor = {diffuseFactor, diffuseFactor, diffuseFactor, result.plain.baseColor.w}
        }

        let emissive = .textureOf(object, "EmissiveColor")
        if .assign(ref result, .Emissive, emissive, .images.load(emissive, .AsStored))
        {
            result.textured.emissive = {emissiveFactor, emissiveFactor, emissiveFactor}
        }

        let specular = .textureOf(object, "SpecularColor")
        if shading == "phong" and .assign(ref result, .SpecularColor, specular, .images.load(specular, .AsStored))
        {
            let factor = .amount(object, "SpecularFactor", 1)
            result.textured.specular.color = {factor, factor, factor}
        }

        let normal = .textureOf(object, "NormalMap")
        let bump   = .textureOf(object, "Bump")
        if .assign(ref result, .Normal, normal, .images.load(normal, .AsStored)) or
           .assign(ref result, .Normal, bump, .images.load(bump, .HeightNormals))
        {
            result.textured.normalScale = .amount(object, "BumpFactor", 1)
        }

        var opacity = .textureOf(object, "TransparentColor")
        if opacity == Missing
        {
            opacity = .textureOf(object, "TransparencyFactor")
        }

        .assignOpacity(ref result, opacity, base)
        return result
    }

    // Returns the opacity of a Lambert or Phong material.
    //
    // Exporters disagree on the transparency: many write a factor of one for an opaque surface,
    // with a black color or without one. An explicit opacity wins, and a surface that only the
    // factor makes fully transparent is drawn opaque.
    private mtd const classicOpacity(object: u32)->f32
    {
        if .graph.ownProperty(object, "Opacity") != Missing
        {
            return Math.clamp(.amount(object, "Opacity", 1), 0, 1)
        }

        let transparency = .amount(object, "TransparencyFactor", 0) * .amount(object, "TransparentColor", 1)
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
        if shared or .assign(entry, .Opacity, texture, .images.load(texture, .Opacity))
        {
            entry.textured.alphaMode   = .Blend
            entry.textured.baseColor.w = 1
        }
    }

    // Reads the material of a physically based shader through the names it writes.
    private mtd readPhysical(object: u32, names: *const ShaderNames)->MaterialEntry
    {
        // Share of the light a dielectric reflects at normal incidence, which the scene scales by a color.
        const DielectricReflectance = 0.04_f32

        var result     = MaterialEntry{object: object}
        let baseWeight = .amount(object, names.baseWeight, 1)
        let base       = .color(object, names.baseColor, {1, 1, 1}) * baseWeight
        let glow       = .amount(object, names.emissiveWeight, 1)
        with result.plain
        {
            .name                = me.graph.nameOf(object)
            .baseColor           = {base.x, base.y, base.z, Math.clamp(me.amount(object, names.opacity, 1), 0, 1)}
            .alphaMode           = .baseColor.w < 1 ? .Blend : .Opaque
            .metallic            = Math.clamp(me.amount(object, names.metallic, 0), 0, 1)
            .roughness           = me.roughness(object, names.roughness, names.glossy, 0.5)
            .emissive            = me.color(object, names.emissive, {}) * glow
            .ior                 = Math.max(me.amount(object, names.ior, 1.5), 1)
            .transmission        = Math.clamp(me.amount(object, names.transmission, 0), 0, 1)
            .clearcoat.factor    = Math.clamp(me.amount(object, names.coat, 0), 0, 1)
            .clearcoat.roughness = me.roughness(object, names.coatRoughness, names.coatGlossy, 0)
        }

        if names.specular.count
        {
            result.plain.specular.color = .color(object, names.specular, {1, 1, 1}) / DielectricReflectance
        }

        result.textured = result.plain
        let baseMap = .mapOf(object, names.baseMap)
        if .assign(ref result, .BaseColor, baseMap, .images.load(baseMap, .AsStored))
        {
            result.textured.baseColor = {baseWeight, baseWeight, baseWeight, result.plain.baseColor.w}
        }

        let emissiveMap = .mapOf(object, names.emissiveMap)
        if .assign(ref result, .Emissive, emissiveMap, .images.load(emissiveMap, .AsStored))
        {
            result.textured.emissive = {glow, glow, glow}
        }

        let normalMap    = .mapOf(object, names.normalMap)
        let occlusionMap = .mapOf(object, names.occlusionMap)
        discard .assign(ref result, .Normal, normalMap, .images.load(normalMap, .AsStored))
        discard .assign(ref result, .Occlusion, occlusionMap, .images.load(occlusionMap, .AsStored))

        let specularMap = .mapOf(object, names.specularMap)
        if .assign(ref result, .SpecularColor, specularMap, .images.load(specularMap, .AsStored))
        {
            result.textured.specular.color = Vector3{1, 1, 1} / DielectricReflectance
        }

        // A loaded map replaces its factor. The other channel of the packed image reads one.
        let metallicMap  = .mapOf(object, names.metallicMap)
        let roughnessMap = .mapOf(object, names.roughnessMap)
        let packed       = .images.loadMetallicRoughness(metallicMap, roughnessMap, .amount(object, names.glossy, 0) == 1)
        if .assign(ref result, .MetallicRoughness, packed.hasRoughness ? roughnessMap : metallicMap, packed.reference)
        {
            result.textured.metallic  = packed.hasMetalness ? 1 : result.plain.metallic
            result.textured.roughness = packed.hasRoughness ? 1 : result.plain.roughness
        }

        .assignOpacity(ref result, .mapOf(object, names.opacityMap), baseMap)
        return result
    }

    // Returns the texture feeding `name`, unless the switch Stingray writes beside it is off.
    private mtd const mapOf(object: u32, name: string)->u32
    {
        const StingrayMap = "Maya|TEX_"
        if Utf8.startsWith(name, StingrayMap)
        {
            let toggle = Format.toString("Maya|use_%", name[StingrayMap.count to])
            if .graph.realProperty(object, toggle, 1) == 0
            {
                return Missing
            }
        }

        return .textureOf(object, name)
    }
}
