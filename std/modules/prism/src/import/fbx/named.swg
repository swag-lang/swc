#global namespace Fbx

using Core, Core.Math

// Versions 6.x name their objects instead of numbering them. A model holds its own geometry, blend
// shapes, camera or light, and the curves of each take are stored apart from the objects. This file
// gives such a document the objects and connections a file of version 7.0 or later states.

// A layer element of a geometry that lays textures over polygons, and the property they feed.
private struct TextureLayer
{
    element:  string
    property: string
}

private const TextureLayers: [..] const TextureLayer = [
    {element: "LayerElementTexture", property: "DiffuseColor"},
    {element: "LayerElementEmissiveTextures", property: "EmissiveColor"},
    {element: "LayerElementEmissive_Textures", property: "EmissiveColor"},     // As Maya writes it.
    {element: "LayerElementSpecularTextures", property: "SpecularColor"},
    {element: "LayerElementNormalMapTextures", property: "NormalMap"},
    {element: "LayerElementBumpTextures", property: "Bump"},
    {element: "LayerElementTransparentTextures", property: "TransparentColor"},
    {element: "LayerElementTransparencyFactorTextures", property: "TransparencyFactor"}
    ]

private const MinTexturedPolygons = 16 * 1024 * 1024_u64
private func maxTexturedPolygons()->u64 => hostLimit(MinTexturedPolygons, 16)

private struct NamedReader
{
    graph:       *ObjectGraph
    document:    *const Document
    objects:     HashTable!{string, u32}     // First object of each name.
    geometries:  HashTable!{u32, u32}        // Geometry of each model that holds one.
    attributes:  HashTable!{u32, u32}        // Camera or light of each model that holds one.
    channels:    HashTable!{String, u32}     // Channel of each blend shape, by model and name.
    connections: Array!{Connection}
}

impl ObjectGraph
{
    // Indexes the objects, the connections and the takes of a document of version 6.x.
    mtd buildNamed() fail
    {
        var reader = NamedReader{graph: me, document: .document}
        reader.objects.add(.document.ascii ? "Model::Scene" : "Scene\0\x01Model", SceneRoot)
        reader.readObjects()
        try reader.readConnections()
        var section = .document.child(0, "Takes")
        while section != Missing
        {
            var take = .document.child(section, "Take")
            while take != Missing
            {
                try checkImportCancellation("FBX")
                reader.readTake(take)
                take = .document.nextNamed(take)
            }

            section = .document.nextNamed(section)
        }

        .link(reader.connections)
    }

    // Returns the value of `component` of curve node `node` when no curve drives it.
    mtd const stillValue(node: u32, component: string, fallback: f64)->f64
    {
        let document = .document
        if not document.isNamed()
        {
            return .realProperty(node, component, fallback)
        }

        var element = .objects[node].element
        if .classOf(node) != component
        {
            element = document.child(element, "Channel")
            while element != Missing and document.text(element) != component[2 to]
            {
                element = document.nextNamed(element)
            }
        }

        return document.real(document.child(element, "Default"), fallback: fallback)
    }

    // Returns the span an animation stack plays, both ends at zero when it states none.
    mtd const spanOf(stack: u32)->struct {start, stop: s64}
    {
        if .document.isNamed()
        {
            let time = .member(stack, "LocalTime")
            return {.document.integer(time, 0), .document.integer(time, 1)}
        }

        return {.integerProperty(stack, "LocalStart", 0), .integerProperty(stack, "LocalStop", 0)}
    }
}

private impl NamedReader
{
    mtd addObject(object: Object)->u32
    {
        .graph.objects.add(object)
        return cast(u32, .graph.objects.count - 1)
    }

    mtd connect(child, parent: u32, property = "")
    {
        .connections.add({child, parent, property})
    }

    mtd readObjects()
    {
        let document = .document
        var section  = document.child(0, "Objects")
        while section != Missing
        {
            var element = document.elements[section].firstChild
            while element != Missing
            {
                let name = document.text(element)
                if name.count
                {
                    let kind  = kindOf(document.elements[element].name)
                    let index = .addObject({kind: kind,
                                            element: element,
                                            name: name,
                                            class: document.text(element, 1),
                                            properties: document.propertiesOf(element)})
                    if not .objects.contains(name)
                    {
                        .objects.add(name, index)
                    }

                    if kind == .Model
                    {
                        .addParts(index)
                    }
                }

                element = document.elements[element].next
            }

            section = document.nextNamed(section)
        }
    }

    // Adds what `model` holds as objects connected to it.
    mtd addParts(model: u32)
    {
        let document = .document
        let source   = .graph.objects[model]
        let isMesh   = document.child(source.element, "PolygonVertexIndex") != Missing
        if isMesh or
           document.child(source.element, "Vertices") != Missing or
           document.child(source.element, "Points") != Missing
        {
            var geometry = source
            geometry.kind  = .Geometry
            geometry.class = isMesh ? "Mesh" : source.class
            let index = .addObject(geometry)
            .geometries.add(model, index)
            .connect(index, model)
            .addShapes(model, index)
        }

        switch source.class
        {
        case "Camera", "Light", "LodGroup":
            var attribute = source
            attribute.kind = .Attribute
            let index = .addObject(attribute)
            .attributes.add(model, index)
            .connect(index, model)

        default:
            break
        }
    }

    // Adds a channel per shape stored in `model`. Its percentage is the property of the model that
    // has the name of the shape.
    mtd addShapes(model, geometry: u32)
    {
        let document = .document
        let source   = .graph.objects[model]
        var element  = document.child(source.element, "Shape")
        if element == Missing
        {
            return
        }

        let blend = .addObject({kind: .Deformer, element: source.element, name: source.name, class: "BlendShape"})
        .connect(blend, geometry)
        while element != Missing
        {
            let name    = document.text(element)
            let percent = .graph.findProperty(source.properties, name)
            let channel = .addObject({kind: .Deformer,
                                      element: element,
                                      name: name,
                                      class: "BlendShapeChannel",
                                      percent: percent})
            .channels.add(Format.toString("% %", model, name), channel)
            .connect(channel, blend)
            .connect(.addObject({kind: .Geometry, element: element, name: name, class: "Shape"}), channel)
            element = document.nextNamed(element)
        }
    }

    mtd readConnections() fail
    {
        let document = .document
        var section  = document.child(0, "Connections")
        while section != Missing
        {
            var element = document.child(section, "Connect")
            while element != Missing
            {
                let toProperty = document.text(element) == "OP"
                if toProperty or document.text(element) == "OO"
                {
                    let child  = .objects.tryFind(document.text(element, 1))
                    let parent = .objects.tryFind(document.text(element, 2))
                    if child and parent and child.value != SceneRoot
                    {
                        .connect(child.value, .ownerOf(child.value, parent.value), toProperty ? document.text(element, 3) : "")
                    }
                }

                element = document.nextNamed(element)
            }

            section = document.nextNamed(section)
        }

        try .connectTextures()
        .dropHostCameras()
    }

    // Returns the object `child` belongs to: a skin of a model deforms the geometry it holds.
    mtd const ownerOf(child, parent: u32)->u32
    {
        if .graph.objects[child].kind != .Deformer
        {
            return parent
        }

        let geometry = .geometries.tryFind(parent)
        return geometry ? geometry.value : parent
    }

    // Keeps the cameras of the scene alone. Applications also store those of their viewports, which
    // they connect to nothing.
    mtd dropHostCameras()
    {
        var isLinked: Array!{bool}
        isLinked.resize(.graph.objects.count)
        for connection in .connections
        {
            isLinked[connection.child] = true
        }

        for ref object, index in .graph.objects where object.kind == .Model and not isLinked[index]
        {
            if object.class == "Camera" or object.class == "CameraSwitcher"
            {
                object.kind = .Other
            }
        }
    }

    // Connects to the materials of each model the textures its geometry lays over their polygons.
    // The first polygon of a material gives the texture of the whole material.
    mtd connectTextures() fail
    {
        var textures:  HashTable!{u32, Array!{u32}}
        var materials: HashTable!{u32, Array!{u32}}
        var fed:       HashTable!{String, bool}     // Properties with a texture, by material.
        for connection in .connections
        {
            let child = .graph.objects[connection.child].kind
            if connection.property.count
            {
                fed.add(Format.toString("% %", connection.parent, connection.property), true)
            }
            else if child == .Texture and .geometries.contains(connection.parent)
            {
                textures.findOrAdd(connection.parent).value.add(connection.child)
            }
            else if child == .Material and .geometries.contains(connection.parent)
            {
                materials.findOrAdd(connection.parent).value.add(connection.child)
            }
        }

        for model, used in textures
        {
            if let found = materials.tryFind(model)
            {
                try checkImportCancellation("FBX")
                try .layTextures(model, used, found.value, ref fed)
            }
        }
    }

    // Connects `textures` to the `materials` of `model`, except where `fed` lists a texture already.
    mtd layTextures(model: u32, textures, materials: Array!{u32}, fed: *HashTable!{String, bool}) fail
    {
        let document = .document
        let element  = .graph.objects[model].element
        let limit    = maxTexturedPolygons()
        let slots    = try document.integers(document.child(document.child(element, "LayerElementMaterial"), "Materials"), limit)
        for layer in TextureLayers
        {
            // Several lists lie over each other, and a material keeps the texture of the lowest one.
            var lowest: Array!{u32}     // List that gave each slot its texture, one-based.
            var list:   u32
            var block = document.child(element, layer.element)
            lowest.resize(materials.count)
            while block != Missing
            {
                try checkImportCancellation("FBX")
                let images = try document.integers(document.child(block, "TextureId"), limit)
                block = document.nextNamed(block)
                list  += 1
                for index in images.isEmpty() ? 0_u64 : Math.max(images.count, slots.count)
                {
                    // A list of one value covers every polygon.
                    let image = images[images.count > 1 ? Math.min(index, images.count - 1) : 0]
                    let slot  = slots.isEmpty() ? 0_s64 : slots[slots.count > 1 ? Math.min(index, slots.count - 1) : 0]
                    if cast #bit (u64, image) >= textures.count or cast #bit (u64, slot) >= materials.count
                    {
                        continue
                    }

                    let known = ref lowest[cast(u64, slot)]
                    if deref known != 0
                    {
                        .graph.hidesTextures = .graph.hidesTextures or deref known != list
                        continue
                    }

                    deref known = list
                    let material = materials[cast(u64, slot)]
                    let key      = Format.toString("% %", material, layer.property)
                    if not fed.contains(key)
                    {
                        fed.add(key, true)
                        .connect(textures[cast(u64, image)], material, layer.property)
                    }
                }
            }
        }
    }

    // Adds a take as an animation stack with one layer.
    mtd readTake(take: u32)
    {
        let document = .document
        let name     = document.text(take)
        let stack    = .addObject({kind: .Stack, element: take, name: name})
        let layer    = .addObject({kind: .Layer, element: take, name: name})
        .connect(layer, stack)
        var target = document.elements[take].firstChild
        while target != Missing
        {
            let object  = .objects.tryFind(document.text(target))
            var channel = object ? document.child(target, "Channel") : Missing
            while channel != Missing
            {
                .readChannel(layer, object!.value, channel)
                channel = document.nextNamed(channel)
            }

            target = document.elements[target].next
        }
    }

    // Adds the curves of `channel`: the transform of model `object`, the percentage of one of its
    // shapes, or another property of the object. A model holds the properties of its camera or light.
    mtd readChannel(layer, object, channel: u32)
    {
        let document = .document
        let name     = document.text(channel)
        if name != "Transform"
        {
            let shape = .channels.tryFind(Format.toString("% %", object, name))
            if shape and document.child(channel, "Key") != Missing
            {
                const Percent = "d|DeformPercent"
                let node = .addObject({kind: .CurveNode, element: channel, class: Percent})
                .connect(node, layer)
                .connect(node, shape.value, "DeformPercent")
                .connect(.addObject({kind: .Curve, element: channel, name: name}), node, Percent)
            }

            if not shape
            {
                let attribute = .attributes.tryFind(object)
                let owner     = attribute and name != "Visibility" ? attribute.value : object
                .readAxes(layer, owner, channel, name)
                if document.child(channel, "Key") != Missing
                {
                    let node = .addObject({kind: .CurveNode, element: channel, class: name})
                    .connect(node, layer)
                    .connect(node, owner, name)
                    .connect(.addObject({kind: .Curve, element: channel, name: name}), node, name)
                }
            }

            return
        }

        var part = document.child(channel, "Channel")
        while part != Missing
        {
            switch document.text(part)
            {
            case "T": .readAxes(layer, object, part, "Lcl Translation")
            case "R": .readAxes(layer, object, part, "Lcl Rotation")
            case "S": .readAxes(layer, object, part, "Lcl Scaling")
            default:  break
            }

            part = document.nextNamed(part)
        }
    }

    // Adds the curves `part` holds for the axes of `property`, or the components of a color.
    mtd readAxes(layer, object, part: u32, property: string)
    {
        let document = .document
        var node     = Missing
        var axis     = document.child(part, "Channel")
        while axis != Missing
        {
            var component = ""
            switch document.text(axis)
            {
            case "X": component = "d|X"
            case "Y": component = "d|Y"
            case "Z": component = "d|Z"
            default:  break
            }

            if component.count and document.child(axis, "Key") != Missing
            {
                if node == Missing
                {
                    node = .addObject({kind: .CurveNode, element: part})
                    .connect(node, layer)
                    .connect(node, object, property)
                }

                .connect(.addObject({kind: .Curve, element: axis, name: property}), node, component)
            }

            axis = document.nextNamed(axis)
        }
    }
}
