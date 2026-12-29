#global namespace Blender

using Core, Core.Math

private const ImageColor = "Color"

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
                    let texture = try .inputTexture(ref graph, shader, "Color", ImageColor, scene)
                    if texture.texture != NoTexture
                    {
                        material.setTexture(.BaseColor, {texture: texture.texture, texCoord: texture.texCoord})
                        material.setTexture(.Emissive, {texture: texture.texture, texCoord: texture.texCoord})
                        material.baseColor = {1, 1, 1, 1}
                        material.emissive  = {1, 1, 1}
                    }
                }
                else
                {
                    scene.noteIgnored("Blender shader expressions")
                }
            }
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

        let base = try .inputTexture(graph, shader, "Base Color", ImageColor, scene)
        if base.texture != NoTexture
        {
            material.setTexture(.BaseColor, {texture: base.texture, texCoord: base.texCoord})
            material.baseColor.x = 1
            material.baseColor.y = 1
            material.baseColor.z = 1

            let alphaLink = try graph.link(try graph.input(shader, "Alpha"))
            if alphaLink.node == base.node and try graph.socketName(alphaLink.socket) == "Alpha"
            {
                material.baseColor.w = 1
                if material.alphaMode == .Opaque
                {
                    material.alphaMode = .Blend
                }
            }
        }

        let emissive = try .inputTexture(graph, shader, emissionName, ImageColor, scene)
        if emissive.texture != NoTexture
        {
            material.setTexture(.Emissive, {texture: emissive.texture, texCoord: emissive.texCoord})
            material.emissive = {1, 1, 1}
        }

        let normal = try graph.link(try graph.input(shader, "Normal"))
        if normal.node
        {
            let normalNode = try graph.record(normal.node, "bNode")
            if try graph.nodeType(normalNode) == "ShaderNodeNormalMap" and
               try .document.numberIf(normalNode, "custom1") == 0
            {
                let map = try .inputTexture(graph, normalNode, "Color", ImageColor, scene)
                if map.texture != NoTexture
                {
                    material.setTexture(.Normal, {texture: map.texture, texCoord: map.texCoord})
                    material.normalScale = Math.max(0, try graph.scalar(normalNode, "Strength", 1))
                }
            }
        }
    }

    private mtd inputTexture(graph: *const ShaderGraph, node: Record, input, output: string, scene: *Scene)->struct {texture: u32, node: u64, texCoord: u32} fail
    {
        let link = try graph.link(try graph.input(node, input))
        if not link.node
        {
            return {NoTexture, 0, 0}
        }

        let imageNode = try graph.record(link.node, "bNode")
        if try graph.nodeType(imageNode) != "ShaderNodeTexImage" or try graph.socketName(link.socket) != output
        {
            return {NoTexture, 0, 0}
        }

        var texCoord = 0_u32
        let vector   = try graph.link(try graph.input(imageNode, "Vector"))
        if vector.node
        {
            // A linked Vector socket may select generated coordinates or transform a UV set.
            // Only the nodes that name a UV map unchanged are representable.
            let selector = try graph.record(vector.node, "bNode")
            let kind     = try graph.nodeType(selector)
            if kind == "ShaderNodeUVMap"
            {
                texCoord = try .namedUvSet(selector, scene)
            }
            else if kind != "ShaderNodeTexCoord" or try graph.socketName(vector.socket) != "UV"
            {
                scene.noteIgnored("Blender texture coordinate graphs")
                return {NoTexture, 0, 0}
            }
        }

        let image = try .document.pointerIf(imageNode, "id")
        return {try .imageTexture(image, scene), link.node, texCoord}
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
        let path   = try .document.name(record, field)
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

                texture = .externalImages.load(scene, directory, path.toString()[2 until])
            }
        }

        if texture == NoTexture
        {
            scene.noteIgnored("Blender unavailable images")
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
