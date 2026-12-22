#global namespace ThreeMf

using Core, Core.Math

private const RelationshipsNamespace = "http://schemas.openxmlformats.org/package/2006/relationships"
private const ModelRelationship      = "http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"
private const RelationshipsPart      = "_rels/.rels"

// Components nested in each other. Readers of the scene follow its hierarchy recursively.
private const MaxComponentDepth = 128_u32

private const MaxMaterials = 65536_u64

// Triangles built between two checks for cancellation.
private const CancellationTriangles = 65536_u64

// Builds the scene from the model parts, which are read when something places their objects.
private struct Builder
{
    scene:          Scene
    package:        ZipPackage
    options:        ImportOptions
    budget:         u64     // Bytes the import can still read.
    models:         Array!{Model}
    modelIndices:   HashTable!{String, u32}     // Index in `models` of each part read.
    imageIndices:   HashTable!{String, u32}     // Index in the scene of each image decoded.
    opacities:      HashTable!{u32, bool}       // Whether each image examined is opaque.
    colorMaterial:  u32 = NoMaterial            // Material that shows vertex colors alone.
    outputVertices: u64
    outputIndices:  u64
}

// The property group of one triangle, with the property of each corner.
private struct Surface
{
    group:      maybe *PropertyGroup
    properties: [3] u32
}

// Finds the 3D model part through the package relationships.
private func findModelPart(package: *const ZipPackage, budget: *u64)->String fail
{
    let bytes = try package.read(RelationshipsPart, budget)
    var xml   = try XmlReader.open(bytes.toSlice(), RelationshipsPart)
    discard try xml.next()
    let depth = xml.depth()
    while try xml.nextChild(depth)
    {
        if xml.isElement(RelationshipsNamespace, "Relationship") and
           (xml.attribute("Type") orelse "") == ModelRelationship and
           (xml.attribute("TargetMode") orelse "Internal") == "Internal"
        {
            return partName(xml.attribute("Target") orelse "")
        }
    }

    fail invalidError("3MF package has no relationship to a 3D model")
}

private impl Builder
{
    mtd build() fail
    {
        let rootPath = try findModelPart(ref .package, ref .budget)
        discard try .modelIndex(rootPath)

        // The build of the root model is the only one that places objects.
        let items = #move .models[0].items
        if items.isEmpty()
        {
            fail invalidError("3MF model \"%\" has a build without items", rootPath)
        }

        // 3MF is Z up and gives its unit. The scene is Y up and in meters.
        let unit = .models[0].unit
        try .checkNodeCount()
        with var root: Node
        {
            .hasMatrix      = true
            .matrix         = Matrix4x4.createIdentity()
            .matrix.m[0, 0] = unit
            .matrix.m[1, 1] = 0
            .matrix.m[1, 2] = -unit
            .matrix.m[2, 1] = unit
            .matrix.m[2, 2] = 0
        }

        .scene.nodes.add(#move root)
        .scene.roots.add(0)
        var children: Array!{u32}
        for item in items
        {
            children.add(try .place(item, 0, 0))
        }

        .scene.nodes[0].children = #move children
        if .outputIndices == 0
        {
            fail invalidError("3MF model \"%\" places no triangle", rootPath)
        }
    }

    mtd const checkNodeCount() fail
    {
        if .scene.nodes.count >= .options.maxNodes
        {
            fail limitError("3MF scene exceeds the limit of % nodes", .options.maxNodes)
        }
    }

    // Returns the index in `models` of the part `path`, read at its first use.
    mtd modelIndex(path: string)->u32 fail
    {
        let key = nameKey(path)
        if let found = .modelIndices.tryFind(key)
        {
            return found.value
        }

        let bytes = try .package.read(path, ref .budget)
        .models.add(try readModel(bytes.toSlice(), path, .options, ref .scene.ignoredExtensions))
        let index = cast(u32, .models.count - 1)
        .modelIndices.add(key, index)
        return index
    }

    // Adds a node for the object that `placement`, read in the model `parent`, names, and for
    // everything below it. Returns the index of the node.
    //
    // Every placement adds a node, so the node limit also bounds components that multiply.
    mtd place(placement: Placement, parent, depth: u32)->u32 fail
    {
        try checkImportCancellation("3MF")
        try .checkNodeCount()
        if depth == MaxComponentDepth
        {
            fail limitError("3MF components exceed the limit of % nested objects", MaxComponentDepth)
        }

        var modelIndex = parent
        if not placement.path.isEmpty()
        {
            // Only the root model may reach other parts, which keeps parts free of cycles.
            if parent != 0
            {
                fail invalidError("3MF model \"%\" refers to the part \"%\", but only the root model can name parts",
                                  .models[parent].path,
                                  placement.path)
            }

            modelIndex = try .modelIndex(placement.path)
        }

        let objectIndex = try .models[modelIndex].objectIndex(placement.object)
        let nodeIndex   = cast(u32, .scene.nodes.count)
        with var node: Node
        {
            .name      = me.models[modelIndex].objects[objectIndex].name
            .hasMatrix = placement.hasTransform
            .matrix    = placement.transform

            // An object keeps the unit of its own part, below a transform in the unit of `parent`.
            let ratio = me.models[modelIndex].unit / me.models[parent].unit
            if ratio != 1
            {
                let scale = Matrix4x4.createScale({ratio, ratio, ratio})
                .matrix    = .hasMatrix ? scale.multiplied(.matrix) : scale
                .hasMatrix = true
            }
        }

        .scene.nodes.add(#move node)
        if .models[modelIndex].objects[objectIndex].isComposite
        {
            try .placeComponents(nodeIndex, modelIndex, objectIndex, depth)
        }
        else
        {
            let mesh = try .meshOf(modelIndex, objectIndex)
            .scene.nodes[nodeIndex].mesh    = mesh
            .scene.nodes[nodeIndex].visible = not .models[modelIndex].objects[objectIndex].isHidden
        }

        return nodeIndex
    }

    // Reading a part can move `models`, so objects are addressed by index around `place`.
    mtd placeComponents(nodeIndex, modelIndex, objectIndex, depth: u32) fail
    {
        let id = .models[modelIndex].objects[objectIndex].id
        if .models[modelIndex].objects[objectIndex].isPlacing
        {
            fail invalidError("3MF object % of model \"%\" contains itself through its components", id, .models[modelIndex].path)
        }

        .models[modelIndex].objects[objectIndex].isPlacing = true
        var children: Array!{u32}
        for index in .models[modelIndex].objects[objectIndex].components.count
        {
            let component = .models[modelIndex].objects[objectIndex].components[index]
            children.add(try .place(component, modelIndex, depth + 1))
        }

        .models[modelIndex].objects[objectIndex].isPlacing = false
        .scene.nodes[nodeIndex].children = #move children
    }
}

// Meshes.
private impl Builder
{
    // Returns the scene mesh of an object, built at its first use and shared by its placements,
    // or `NoMesh` when the object has no triangle.
    mtd meshOf(modelIndex, objectIndex: u32)->u32 fail
    {
        let model  = ref .models[modelIndex]
        let object = ref model.objects[objectIndex]
        if not object.isBuilt
        {
            object.isBuilt = true
            var mesh = try .buildMesh(model, object)
            if not mesh.primitives.isEmpty()
            {
                object.mesh = cast(u32, .scene.meshes.count)
                .scene.meshes.add(#move mesh)
            }

            // The scene owns the geometry from now on.
            object.positions = {}
            object.triangles = {}
        }

        return object.mesh
    }

    // Groups the triangles of `object` in one primitive per look.
    //
    // A 3MF mesh describes the facets of a solid and has no normals, so each triangle keeps its
    // own three vertices and its facet normal, as in STL.
    mtd buildMesh(model: *Model, object: *Object)->Mesh fail
    {
        var result: #returntype
        result.name = object.name
        var primitiveOfLook: HashTable!{u64, u32}
        var lastKey   = Swag.U64.Max
        var primitive = 0_u32
        for triangle, index in object.triangles
        {
            if index % CancellationTriangles == CancellationTriangles - 1
            {
                try checkImportCancellation("3MF")
            }

            for vertex in triangle.vertices where vertex >= object.positions.count
            {
                fail invalidError("3MF object % of model \"%\" has a triangle that names the missing vertex %", object.id, model.path, vertex)
            }

            let surface = try .surfaceOf(model, object, triangle)
            let look    = try .lookOf(model, surface)
            let key     = (cast(u64, look.material) << 2) | (look.hasColors ? 2 : 0) | (look.hasTexCoords ? 1 : 0)
            if key != lastKey
            {
                let found = primitiveOfLook.tryFind(key)
                if found
                {
                    primitive = found.value
                }
                else
                {
                    primitive = cast(u32, result.primitives.count)
                    primitiveOfLook.add(key, primitive)
                    result.primitives.add(Primitive{material: look.material})
                    if look.hasTexCoords
                    {
                        result.primitives[primitive].texCoordSets.add({})
                    }
                }

                lastKey = key
            }

            try .addTriangle(ref result.primitives[primitive], model, object, triangle, surface, look)
        }

        return result
    }

    mtd addTriangle(primitive: *Primitive, model: *Model, object: *const Object, triangle: Triangle, surface: Surface, look: Look) fail
    {
        let maxVertices = Math.min(.options.maxVertices, Swag.U32.Max)
        if .outputVertices + 3 > maxVertices
        {
            fail limitError("3MF scene exceeds the limit of % output vertices", maxVertices)
        }

        if .outputIndices + 3 > .options.maxIndices
        {
            fail limitError("3MF scene exceeds the limit of % triangle indices", .options.maxIndices)
        }

        let a      = object.positions[triangle.vertices[0]]
        let b      = object.positions[triangle.vertices[1]]
        let c      = object.positions[triangle.vertices[2]]
        let normal = (b - a).cross(c - a).normalizedOrZero()
        for corner in 3
        {
            primitive.indices.add(cast(u32, primitive.positions.count))
            primitive.positions.add(object.positions[triangle.vertices[corner]])
            primitive.normals.add(normal)
            if surface.group and (look.hasColors or look.hasTexCoords)
            {
                let value = try .cornerOf(model, surface.group, look, surface.properties[corner])
                if look.hasColors
                {
                    primitive.colors.add(value.color)
                }

                if look.hasTexCoords
                {
                    primitive.texCoordSets[0].add(value.texCoord)
                }
            }
        }

        .outputVertices += 3
        .outputIndices  += 3
    }

    // Returns the properties of `triangle`, or those of its object when it names none.
    mtd const surfaceOf(model: *Model, object: *const Object, triangle: Triangle)->Surface fail
    {
        let isOwn = triangle.properties[0] != NoProperty
        let id    = isOwn ? triangle.group : object.group
        if id == NoResource
        {
            if isOwn
            {
                fail invalidError("3MF object % of model \"%\" has a triangle whose property has no group", object.id, model.path)
            }

            return {}
        }

        let group  = try model.groupOf(id)
        var result = Surface{group: group, properties: triangle.properties}
        if not isOwn
        {
            result.properties = [object.property, object.property, object.property]
        }

        let count = group.count()
        for property in result.properties where property >= count
        {
            fail invalidError("3MF object % of model \"%\" names the missing property % of group %", object.id, model.path, property, id)
        }

        return result
    }
}

// Materials.
private impl Builder
{
    // Returns how a triangle draws. Base materials have one look each, other groups a single one.
    mtd lookOf(model: *Model, surface: Surface)->Look fail
    {
        let group = surface.group
        if not group
        {
            return {}
        }

        if group.kind == .Base
        {
            let material = ref group.materials[surface.properties[0]]
            if deref material == NoMaterial
            {
                let color = group.colors[surface.properties[0]]
                deref material = try .addMaterial({name: group.names[surface.properties[0]], baseColor: color, alphaMode: color.w < 1 ? .Blend : .Opaque})
            }

            return {material: deref material}
        }

        if not group.look.isResolved
        {
            switch #complete group.kind
            {
            case .Base:
                unreachable

            case .Colors:
                group.look.material  = try .vertexColorMaterial()
                group.look.hasColors = true

            case .TexCoords:
                group.look.material     = try .textureMaterial(model, group.texture)
                group.look.hasTexCoords = true

            case .Multi:
                group.look = try .resolveLayers(model, group)
            }

            group.look.isResolved = true
        }

        return group.look
    }

    // Chooses what a multiproperties group shows.
    //
    // A scene material reads one base color texture multiplied by vertex colors. The texture is
    // the highest layer that hides those below it, or multiplies them. The layers it does not
    // hide become vertex colors. A texture mixed through its transparency has no equivalent: it is
    // left out and recorded.
    mtd resolveLayers(model: *Model, group: *const PropertyGroup)->Look fail
    {
        var result = Look{hasColors: true}
        for id in group.layers where (try model.groupOf(id)).kind == .Multi
        {
            fail invalidError("3MF model \"%\" has multiproperties that contain multiproperties", model.path)
        }

        var hasLostTexture = false
        for layer in reversed(group.layers.count)
        {
            let source = try model.groupOf(group.layers[layer])
            if source.kind != .TexCoords
            {
                continue
            }

            if result.textureLayer != NoProperty
            {
                hasLostTexture = true
                break
            }

            let material = try .textureMaterial(model, source.texture)
            let isCover  = layer == 0 or (not group.multiplies[layer] and .isOpaque((try model.textureOf(source.texture)).image))
            if not isCover and not group.multiplies[layer]
            {
                hasLostTexture = true
                continue
            }

            result.material     = material
            result.textureLayer = cast(u32, layer)
            result.hasTexCoords = true
            if isCover
            {
                result.firstLayer = cast(u32, layer)
                break
            }
        }

        if hasLostTexture
        {
            ignoreFeature(ref .scene.ignoredExtensions, Format.toString("%/multiproperties", MaterialsNamespace))
        }

        if result.textureLayer == NoProperty
        {
            result.material = try .vertexColorMaterial()
        }

        return result
    }

    // Returns the color and texture coordinate of the member `index` of `group`.
    mtd const cornerOf(model: *Model, group: *const PropertyGroup, look: Look, index: u32)->{color: Vector4, texCoord: Vector2} fail
    {
        var result: #returntype
        result.color = {1, 1, 1, 1}
        switch #complete group.kind
        {
        case .Base:
            unreachable

        case .Colors:
            result.color = group.colors[index]

        case .TexCoords:
            result.texCoord = group.texCoords[index]

        case .Multi:
            for layer in look.firstLayer until cast(u32, group.layers.count)
            {
                let source   = try model.groupOf(group.layers[layer])
                let property = group.indices[cast(u64, index) * group.layers.count + layer]
                if property >= source.count()
                {
                    fail invalidError("3MF model \"%\" has multiproperties that name the missing property % of group %",
                                      model.path,
                                      property,
                                      group.layers[layer])
                }

                if source.kind == .TexCoords
                {
                    if layer == look.textureLayer
                    {
                        result.texCoord = source.texCoords[property]
                    }

                    continue
                }

                let color = source.colors[property]
                if group.multiplies[layer]
                {
                    result.color = {result.color.x * color.x, result.color.y * color.y, result.color.z * color.z, 1}
                }
                else
                {
                    let share = layer == 0 ? 1_f32 : color.w
                    result.color = result.color * (1 - share) + color * share
                }
            }
        }

        // Colors are opaque. Their alpha only weighs the layers above.
        result.color.w = 1
        return result
    }

    // Adds a dielectric material: 3MF colors say nothing of metals.
    mtd addMaterial(material: #move Material)->u32 fail
    {
        if .scene.materials.count == MaxMaterials
        {
            fail limitError("3MF scene exceeds the limit of % materials", MaxMaterials)
        }

        material.metallic = 0
        .scene.materials.add(#move material)
        return cast(u32, .scene.materials.count - 1)
    }

    mtd vertexColorMaterial()->u32 fail
    {
        if .colorMaterial == NoMaterial
        {
            .colorMaterial = try .addMaterial({})
        }

        return .colorMaterial
    }

    // Returns the material that shows the texture `id` of `model`.
    mtd textureMaterial(model: *Model, id: u32)->u32 fail
    {
        let source = try model.textureOf(id)
        if source.material == NoMaterial
        {
            source.image = try .imageIndex(source.path)
            var sampler = Swag.U32.Max
            for candidate, index in .scene.samplers where deref candidate == source.sampler
            {
                sampler = cast(u32, index)
                break
            }

            if sampler == Swag.U32.Max
            {
                sampler = cast(u32, .scene.samplers.count)
                .scene.samplers.add(source.sampler)
            }

            .scene.textures.add({image: source.image, sampler: sampler})
            var material: Material
            material.setTexture(.BaseColor, {texture: cast(u32, .scene.textures.count - 1)})
            source.material = try .addMaterial(#move material)
        }

        return source.material
    }

    // Returns the scene image of the part `path`, decoded at its first use.
    mtd imageIndex(path: string)->u32 fail
    {
        let key = nameKey(path)
        if let found = .imageIndices.tryFind(key)
        {
            return found.value
        }

        let bytes   = try .package.read(path, ref .budget)
        let options = Pixel.DecodeOptions{maxInputBytes: bytes.count,
                                          maxPixels: .options.maxImagePixels,
                                          maxDecodedBytes: .options.maxImageBytes}
        var image = catch Pixel.Image.decode(path, bytes.toSlice(), options) as e
        {
            fail invalidError("3MF texture \"%\" cannot be decoded: %", path, Errors.message(e))
        }

        let index = cast(u32, .scene.images.count)
        .scene.images.add(#move image)
        .imageIndices.add(key, index)
        return index
    }

    // Returns whether the scene image `index` covers what is below it.
    //
    // Its pixels are read once, however many groups layer the image.
    mtd isOpaque(index: u32)->bool
    {
        if let known = .opacities.tryFind(index)
        {
            return known.value
        }

        let result = hasOpaquePixels(ref .scene.images[index])
        .opacities.add(index, result)
        return result
    }

    func hasOpaquePixels(image: *const Pixel.Image)->bool
    {
        for y in image.height
        {
            for x in image.width where image.pixelColor(cast(s32, x), cast(s32, y)).a != 255
            {
                return false
            }
        }

        return true
    }
}

// Imports 3D Manufacturing Format packages.
struct Importer {}

impl ISceneImporter for Importer
{
    mtd impl format()->SceneFormat => {"3MF - 3D Manufacturing Format", ".3mf"}

    // The ZIP signature is shared with office documents, archives and other scene formats, and the
    // part that tells them apart can be anywhere in the file; the registry selects by extension.
    mtd impl matches(_: [..] const u8)->bool => false

    mtd impl load(bytes: [..] const u8, _: maybe string, options: ImportOptions)->Scene fail
    {
        if bytes.count > options.maxInputBytes
        {
            fail limitError("3MF input exceeds the limit of % bytes", options.maxInputBytes)
        }

        with var builder: Builder
        {
            .package = try ZipPackage.open(bytes)
            .options = options
            .budget  = options.maxInputBytes - bytes.count
        }

        try builder.build()
        return #move builder.scene
    }
}
