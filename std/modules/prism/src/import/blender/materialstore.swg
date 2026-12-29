#global namespace Blender

using Core, Core.Math

// A scene material and the Blender data-block it comes from.
struct MaterialSource
{
    index:   u32
    address: u64
}

struct MaterialStore
{
    document:          *const Document
    directory:         maybe string
    externalImages:    Ply.TextureLoader
    sources:           Array!{MaterialSource}
    private materials: HashTable!{String, u32}
    private uvReads:   HashTable!{u64, Array!{String}}     // UV maps that the textures of a material name.
    private uvNames:   [..] const UvSet = []               // Maps of the mesh whose material is read.
    private named:     Array!{String}
    private textures:  HashTable!{u64, u32}
    private derived:   HashTable!{String, u32}     // Textures made from others, by how they were.
}

impl MaterialStore
{
    // A texture can name a UV map, whose index depends on the mesh, so one Blender material
    // yields one scene material per distinct assignment of its maps.
    mtd material(address: u64, uvSets: [..] const UvSet, scene: *Scene)->u32 fail
    {
        if not address
        {
            return NoMaterial
        }

        if let reads = .uvReads.tryFind(address)
        {
            if let known = .materials.tryFind(materialKey(address, reads.value.toSlice(), uvSets))
            {
                return known.value
            }
        }

        .uvNames = uvSets
        .named.clear()

        let block = try .document.requireBlock(address)
        if block.code == #run blockCode("ID")
        {
            scene.noteIgnored("Blender linked libraries")
            return NoMaterial
        }

        let record   = try .document.record(block, "Material")
        var material = Material{name: try .document.idName(record),
                                metallic: try .factor(record, "metallic", 0),
                                roughness: try .factor(record, "roughness", 0.4)}
        material.baseColor = {try .factor(record, "r", 0.8), try .factor(record, "g", 0.8),
                              try .factor(record, "b", 0.8), try .factor(record, "a", 1)}
        material.doubleSided = (try .document.numberIf(record, "blend_flag") & (1 << 2)) == 0
        material.alphaCutoff = try .factor(record, "alpha_threshold", 0.5)
        let mode = try .document.numberIf(record, "blend_method")
        if mode == 3
        {
            material.alphaMode = .Mask
        }
        else if mode == 4 or mode == 5
        {
            material.alphaMode = .Blend
        }

        let treeAddress = try .document.pointerIf(record, "nodetree")
        if treeAddress and try .document.numberIf(record, "use_nodes", 1) != 0
        {
            let tree  = try .document.record(try .document.requireBlock(treeAddress, record.owner), "bNodeTree")
            var graph = ShaderGraph{document: .document}
            try graph.read(tree)
            let surface = try graph.surface(tree)
            if surface.node
            {
                let shader = try graph.record(surface.node, "bNode")
                let kind   = try graph.nodeType(shader)
                if kind == "ShaderNodeBsdfPrincipled"
                {
                    try .principled(ref material, ref graph, shader, scene)
                }
                else if kind == "ShaderNodeEmission"
                {
                    let color = try graph.color(shader, "Color", {1, 1, 1, 1})
                    material.unlit            = true
                    material.baseColor        = {color.x, color.y, color.z, 1}
                    material.emissive         = color.xyz()
                    material.emissiveStrength = Math.max(0, try graph.scalar(shader, "Strength", 1))
                    let input = try .imageInput(ref graph, shader, "Color", scene)
                    if input.valid and input.channel == .Default
                    {
                        let reference = .converted(input, false, scene)
                        material.setTexture(.BaseColor, reference)
                        material.setTexture(.Emissive, reference)
                        material.baseColor = {1, 1, 1, 1}
                        material.emissive  = {1, 1, 1}
                    }
                    else if input.linked
                    {
                        scene.noteIgnored("Blender linked Color input")
                    }
                }
                else
                {
                    scene.noteIgnored("Blender shader expressions")
                }
            }
        }

        else if try .hasLegacyTextures(record)
        {
            scene.noteIgnored("Blender textures of materials without nodes")
        }

        if material.alphaMode == .Opaque and material.baseColor.w < 1
        {
            material.alphaMode = .Blend
        }

        let index = cast(u32, scene.materials.count)
        scene.materials.add(#move material)
        .materials.add(materialKey(address, .named.toSlice(), uvSets), index)
        .uvReads.add(address, .named)
        .sources.add({index, address})
        return index
    }

    // Reports whether a material that predates node trees names textures of its own.
    private mtd const hasLegacyTextures(record: Record)->bool fail
    {
        if let field = .document.schema.find(record.structure, "mtex")
        {
            for slot in try .document.pointersOf(record, deref field) where slot
            {
                let mtex = try .document.record(try .document.requireBlock(slot, record.owner), "MTex")
                // A texture of no type shows nothing.
                let texture = try .document.pointerIf(mtex, "tex")
                if texture and try .document.numberIf(try .document.record(try .document.requireBlock(texture, mtex.owner), "Tex"), "type")
                {
                    return true
                }
            }
        }

        return false
    }

    private mtd const factor(record: Record, name: string, fallback: f32)->f32 fail
        => Math.clamp(try .document.floatIf(record, name, fallback), 0, 1)

    private mtd principled(material: *Material, graph: *const ShaderGraph, shader: Record, scene: *Scene) fail
    {
        let color = try graph.color(shader, "Base Color", material.baseColor)
        let alpha = try graph.scalar(shader, "Alpha", 1)
        material.baseColor           = {color.x, color.y, color.z, Math.clamp(alpha, 0, 1)}
        material.metallic            = Math.clamp(try graph.scalar(shader, "Metallic", material.metallic), 0, 1)
        material.roughness           = Math.clamp(try graph.scalar(shader, "Roughness", material.roughness), 0, 1)
        material.ior                 = Math.max(1, try graph.scalar(shader, "IOR", 1.5))
        material.specular.factor     = Math.clamp(try graph.scalar(shader, "Specular IOR Level", try graph.scalar(shader, "Specular", 0.5)), 0, 1) * 2
        material.transmission        = Math.clamp(try graph.scalar(shader, "Transmission Weight", try graph.scalar(shader, "Transmission", 0)), 0, 1)
        material.clearcoat.factor    = Math.clamp(try graph.scalar(shader, "Coat Weight", try graph.scalar(shader, "Clearcoat", 0)), 0, 1)
        material.clearcoat.roughness = Math.clamp(try graph.scalar(shader, "Coat Roughness", try graph.scalar(shader, "Clearcoat Roughness", 0)), 0, 1)

        let modern       = try graph.input(shader, "Emission Color")
        let emissionName = modern ? "Emission Color" : "Emission"
        let emission     = try graph.color(shader, emissionName, {})
        material.emissive         = emission.xyz()
        material.emissiveStrength = Math.max(0, try graph.scalar(shader, "Emission Strength", 1))

        try .principledTextures(material, graph, shader, emissionName, scene)
    }

    // Binds the images that drive the surface. A link that no image reads directly keeps the
    // socket value and is reported with the name of its input.
    private mtd principledTextures(material: *Material, graph: *const ShaderGraph, shader: Record,
                                   emissionName: string, scene: *Scene) fail
    {
        for name in ["IOR", "Emission Strength", "Specular IOR Level", "Specular", "Transmission Weight", "Transmission",
                     "Coat Weight", "Clearcoat", "Coat Roughness", "Clearcoat Roughness"]
        {
            if (try .imageInput(graph, shader, name, scene)).linked
            {
                scene.noteIgnored(Format.toString("Blender linked % input", name).toString())
            }
        }

        let base = try .imageInput(graph, shader, "Base Color", scene)
        if base.valid and base.channel == .Default
        {
            material.setTexture(.BaseColor, .converted(base, false, scene))
            material.baseColor.x = 1
            material.baseColor.y = 1
            material.baseColor.z = 1
        }
        else if base.linked
        {
            scene.noteIgnored("Blender linked Base Color input")
        }

        let alpha = try .imageInput(graph, shader, "Alpha", scene)
        if alpha.valid
        {
            // The alpha of the base color image needs no copy of its own.
            if base.valid and alpha.node == base.node and alpha.channel == .Alpha
            {
                material.baseColor.w = 1
            }
            else
            {
                let key = Format.toString("channel %:%", alpha.texture, cast(u32, alpha.channel))
                var values: Pixel.Image
                if not .derived.contains(key)
                {
                    values = .channelImage(alpha, scene)
                }

                if values.isValid() or .derived.contains(key)
                {
                    var reference = alpha.reference()
                    reference.texture = .derivedTexture(key, #move values, alpha.texture, scene)
                    material.setTexture(.Opacity, reference)
                    material.baseColor.w = 1
                }
                else
                {
                    scene.noteIgnored("Blender linked Alpha input")
                }
            }

            if material.alphaMode == .Opaque
            {
                material.alphaMode = .Blend
            }
        }
        else if alpha.linked
        {
            scene.noteIgnored("Blender linked Alpha input")
        }

        try .metallicRoughnessTexture(material, graph, shader, scene)
        let emissive = try .imageInput(graph, shader, emissionName, scene)
        if emissive.valid and emissive.channel == .Default
        {
            material.setTexture(.Emissive, .converted(emissive, false, scene))
            material.emissive = {1, 1, 1}
        }
        else if emissive.linked
        {
            scene.noteIgnored("Blender linked Emission Color input")
        }

        let normal = try graph.link(try graph.input(shader, "Normal"))
        if normal.node
        {
            var mapped = false
            let normalNode = try graph.record(normal.node, "bNode")
            if try graph.nodeType(normalNode) == "ShaderNodeNormalMap" and
               try .document.numberIf(normalNode, "custom1") == 0
            {
                let map = try .imageInput(graph, normalNode, "Color", scene)
                if map.valid and map.channel == .Default
                {
                    material.setTexture(.Normal, .converted(map, true, scene))
                    material.normalScale = Math.max(0, try graph.scalar(normalNode, "Strength", 1))
                    mapped = true
                }
            }

            if not mapped
            {
                scene.noteIgnored("Blender linked Normal input")
            }
        }
    }

    // Binds roughness and metalness to the channels the scene reads, sharing the image when its
    // layout already matches and packing a new one when not.
    private mtd metallicRoughnessTexture(material: *Material, graph: *const ShaderGraph, shader: Record, scene: *Scene) fail
    {
        var rough = try .imageInput(graph, shader, "Roughness", scene)
        var metal = try .imageInput(graph, shader, "Metallic", scene)
        if rough.linked and not rough.valid
        {
            scene.noteIgnored("Blender linked Roughness input")
        }

        if metal.linked and not metal.valid
        {
            scene.noteIgnored("Blender linked Metallic input")
        }

        if not rough.valid and not metal.valid
        {
            return
        }

        if rough.valid and metal.valid and
           (rough.texCoord != metal.texCoord or rough.transform.offset != metal.transform.offset or
            rough.transform.scale != metal.transform.scale or rough.transform.rotation != metal.transform.rotation)
        {
            scene.noteIgnored("Blender roughness and metallic with different texture coordinates")
            metal.valid = false
        }

        let shared = (rough.valid ? rough.channel == .Green and rough.isData : material.roughness == 0) and
                     (metal.valid ? metal.channel == .Blue and metal.isData : material.metallic == 0) and
                     (not rough.valid or not metal.valid or rough.sameRead(metal))
        var reference = rough.valid ? rough.reference() : metal.reference()
        let key = Format.toString("pack %:%:%:%", rough.valid ? rough.texture : NoTexture, cast(u32, rough.channel),
                                  metal.valid ? metal.texture : NoTexture, cast(u32, metal.channel))
        if not shared and .derived.contains(key)
        {
            reference.texture = (unwrap .derived.tryFind(key)).value
        }
        else if not shared
        {
            let roughValues = rough.valid ? .channelImage(rough, scene) : Pixel.Image{}
            let metalValues = metal.valid ? .channelImage(metal, scene) : Pixel.Image{}
            let options     = .externalImages.options
            let limits      = Pixel.DecodeOptions{maxPixels: options.maxImagePixels, maxDecodedBytes: options.maxImageBytes}
            var packed      = packMetallicRoughness({image: ref metalValues, channel: .Red},
                                                    {image: ref roughValues, channel: .Red}, limits)
            if not packed.isValid()
            {
                scene.noteIgnored("Blender unreadable roughness or metallic images")
                return
            }

            reference.texture = .derivedTexture(key, #move packed, rough.valid ? rough.texture : metal.texture, scene)
        }

        material.setTexture(.MetallicRoughness, reference)
        if rough.valid
        {
            material.roughness = 1
        }

        if metal.valid
        {
            material.metallic = 1
        }
    }

    // The index, among the maps of the mesh, of the one a UV Map node names. An empty name
    // selects the render map, which is the first.
    private mtd namedUvSet(node: Record, scene: *Scene)->u32 fail
    {
        let address = try .document.pointerIf(node, "storage")
        if not address
        {
            return 0
        }

        let storage = try .document.record(try .document.requireBlock(address, node.owner), "NodeShaderUVMap")
        let name    = try .document.name(storage, try .document.field(storage, "uv_map"))
        if name.isEmpty()
        {
            return 0
        }

        .named.add(name)
        for set, index in .uvNames where set.name == name
        {
            return cast(u32, index)
        }

        scene.noteIgnored("Blender missing UV maps")
        return 0
    }

    private mtd imageTexture(address: u64, scene: *Scene)->u32 fail
    {
        if not address
        {
            return NoTexture
        }

        if let known = .textures.tryFind(address)
        {
            return known.value
        }

        let block = try .document.requireBlock(address)
        if block.code == #run blockCode("ID")
        {
            scene.noteIgnored("Blender linked libraries")
            return NoTexture
        }

        let record = try .document.record(block, "Image")
        let field  = try .document.fieldAny(record, "filepath", "name")
        var path   = try .document.name(record, field)
        let origin = try .document.numberIf(record, "source")
        if origin == SequenceImageSource or origin == MovieImageSource
        {
            scene.noteIgnored("Blender image sequences and movies")
            .textures.add(address, NoTexture)
            return NoTexture
        }

        if origin == TiledImageSource
        {
            scene.noteIgnored("Blender tiled images beyond the first tile")
            var first = String.from(path.toString())
            first.replace("<UDIM>", "1001")
            path = #move first
        }
        var packed = try .document.pointerIf(record, "packedfile")
        if .document.schema.find(record.structure, "packedfiles")
        {
            let first = try .document.first(record, "packedfiles")
            if first
            {
                let entry = try .document.record(try .document.requireBlock(first, record.owner), "ImagePackedFile")
                packed = try .document.pointerIf(entry, "packedfile")
            }
        }

        var texture = NoTexture
        if packed
        {
            texture = try .packedImage(packed, record.owner, path.toString(), scene)
        }
        else if let directory = .directory
        {
            if path.count and Utf8.startsWith(path.toString(), "//")
            {
                if .externalImages.options.deferImageFiles
                {
                    scene.imageFiles.resize(scene.images.count)
                }

                // A linked library names its images from its own folder.
                var relative = String.from(.document.directoryOf(record))
                if not relative.isEmpty()
                {
                    relative += "/"
                }

                relative += path.toString()[2 until]
                texture = .externalImages.load(scene, directory, relative.toString())
            }
        }

        if texture == NoTexture
        {
            scene.noteIgnored(origin == GeneratedImageSource ? "Blender generated images that are not packed"
                                                              : "Blender unavailable images")
        }

        .textures.add(address, texture)
        return texture
    }

    private mtd packedImage(address, owner: u64, path: string, scene: *Scene)->u32 fail
    {
        let packed  = try .document.record(try .document.requireBlock(address, owner), "PackedFile")
        let size    = try .document.count(packed, "size", "size")
        let pointer = try .document.pointerIf(packed, "data")
        let block   = try .document.requireBlock(pointer, packed.owner)
        if size > block.size
        {
            fail invalidError("Blender packed image is truncated")
        }

        let bytes    = .document.reader.bytes[block.offset until block.offset + size]
        let options  = .externalImages.options
        let decoding = Pixel.DecodeOptions{maxInputBytes: options.maxInputBytes,
                                           maxPixels: options.maxImagePixels,
                                           maxDecodedBytes: options.maxImageBytes}
        let image = catch decodeTexels(path, bytes, decoding) { return NoTexture }
        let index = cast(u32, scene.images.count)
        scene.images.add(#move image)
        if options.textureCompression != .None
        {
            scene.compressedImages.add(Gltf.blockImage(bytes, options.textureCompression, decoding))
        }

        scene.textures.add({image: index})
        return cast(u32, scene.textures.count - 1)
    }
}

// Identifies a material together with the maps that its named textures resolve to.
private func materialKey(address: u64, named: [..] const String, uvSets: [..] const UvSet)->String
{
    var result = Format.toString("%", address)
    for name in named
    {
        var found = 0_u64
        for set, index in uvSets where set.name == name
        {
            found = index
            break
        }

        result += Format.toString(":%", found)
    }

    return result
}
