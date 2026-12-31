using Core, Core.Math

private const NotKept = Swag.U32.Max

// The elements of one scene array that a smaller scene keeps, renumbered in the order they are
// first asked for.
private struct KeptElements
{
    sources: Array!{u32}     // Index in the source array of each kept element.
    places:  Array!{u32}     // Index in `sources` of each source element, or `NotKept`.
}

private impl KeptElements
{
    func create(count: u64)->KeptElements
    {
        var result: #returntype
        result.places.resize(count)
        result.places.fill(NotKept)
        return result
    }

    // Keeps element `source` and returns its new index.
    mtd keep(source: u32)->u32
    {
        if .places[source] == NotKept
        {
            .places[source] = cast(u32, .sources.count)
            .sources.add(source)
        }

        return .places[source]
    }

    // Returns the new index of element `source`, or `NotKept`.
    mtd const placeOf(source: u32)->u32 => source < .places.count ? .places[source] : NotKept
}

// Copies the mesh that one node places, and everything its look and motion need, to a scene of
// its own.
struct ObjectIsolation
{
    private
    {
        late source: *const Scene
        object:      u32
        parents:     Array!{u32}     // Parent of each source node, or `NotKept` for one without.
        nodes:       KeptElements
        materials:   KeptElements
        result:      Scene
    }
}

impl ObjectIsolation
{
    func run(source: *const Scene, object: u32)->Scene
    {
        var isolation = ObjectIsolation{source: source, object: object}
        isolation.nodes     = .create(source.nodes.count)
        isolation.materials = .create(source.materials.count)
        isolation.takeNodes()
        isolation.takeMesh(source.nodes[object].mesh)
        isolation.takeMaterials()
        isolation.takeAnimations()
        return #move isolation.result
    }

    // Copies one mesh and its material dependencies, placing it at its original local origin.
    internal func meshScene(source: *const Scene, mesh: u32)->Scene
    {
        var isolation = ObjectIsolation{source: source, materials: KeptElements.create(source.materials.count)}
        isolation.takeMesh(mesh)
        isolation.takeMaterials()
        isolation.result.nodes.add({mesh: 0})
        isolation.result.roots.add(0)
        return #move isolation.result
    }
}

private impl ObjectIsolation
{
    // Keeps node `index` and its ancestors, which give it its place in the world.
    mtd keepBranch(index: u32)
    {
        var node = index
        while node != NotKept and .nodes.placeOf(node) == NotKept
        {
            discard .nodes.keep(node)
            node = .parents[node]
        }
    }

    mtd takeNodes()
    {
        .parents.resize(.source.nodes.count)
        .parents.fill(NotKept)
        for ref node, index in .source.nodes
        {
            for child in node.children
            {
                .parents[child] = cast(u32, index)
            }
        }

        .keepBranch(.object)
        let placed  = ref .source.nodes[.object]
        let skinned = placed.skin != NoSkin and .source.meshes[placed.mesh].isSkinned()
        if skinned
        {
            for joint in .source.skins[placed.skin].joints where joint != Swag.U32.Max
            {
                .keepBranch(joint)
            }
        }

        for index in .nodes.sources
        {
            let source = ref .source.nodes[index]
            var node   = Node{name: source.name, translation: source.translation, rotation: source.rotation,
                              scale: source.scale, matrix: source.matrix, hasMatrix: source.hasMatrix}
            for child in source.children where .nodes.placeOf(child) != NotKept
            {
                node.children.add(.nodes.placeOf(child))
            }

            if index == .object
            {
                node.mesh      = 0
                node.weights   = source.weights
                node.instances = source.instances
                node.skin      = skinned ? 0 : NoSkin
            }

            .result.nodes.add(#move node)
        }

        for root in .source.roots where .nodes.placeOf(root) != NotKept
        {
            .result.roots.add(.nodes.placeOf(root))
        }

        if skinned
        {
            var skin = .source.skins[placed.skin]
            for ref joint in skin.joints
            {
                deref joint = .nodes.placeOf(deref joint)
            }

            skin.skeleton = .nodes.placeOf(skin.skeleton)
            .result.skins.add(#move skin)
        }
    }

    // Keeps `material` and those of `variants`, and gives them their new indices. Returns whether there
    // is a variant.
    mtd takeLook(material: *u32, variants: *Array!{VariantMaterial})->bool
    {
        if deref material != NoMaterial
        {
            deref material = .materials.keep(deref material)
        }

        for ref mapping in variants where mapping.material != NoMaterial
        {
            mapping.material = .materials.keep(mapping.material)
        }

        return not variants.isEmpty()
    }

    mtd takeMesh(index: u32)
    {
        var mesh       = .source.meshes[index]
        var hasVariant = false
        for ref primitive in mesh.primitives
        {
            hasVariant = .takeLook(ref primitive.material, ref primitive.variants) or hasVariant
        }

        for ref marks in mesh.marks
        {
            hasVariant = .takeLook(ref marks.material, ref marks.variants) or hasVariant
        }

        .result.meshes.add(#move mesh)
        if hasVariant
        {
            .result.variants = .source.variants
        }
    }

    // Takes the kept materials, then the textures they read, then the samplers and images of these.
    mtd takeMaterials()
    {
        var textures = KeptElements.create(.source.textures.count)
        var samplers = KeptElements.create(.source.samplers.count)
        var images   = KeptElements.create(.source.images.count)
        for index in .materials.sources
        {
            var material = .source.materials[index]
            for ref reference in material.textures where reference.isPresent()
            {
                reference.texture = textures.keep(reference.texture)
            }

            for ref reference in material.shaderTextures where reference.isPresent()
            {
                reference.texture = textures.keep(reference.texture)
            }

            .result.materials.add(#move material)
        }

        for index in textures.sources
        {
            var texture = .source.textures[index]
            if texture.image != NoImage
            {
                texture.image = images.keep(texture.image)
            }

            if texture.sampler != NoSampler
            {
                texture.sampler = samplers.keep(texture.sampler)
            }

            .result.textures.add(#move texture)
        }

        for index in samplers.sources
        {
            .result.samplers.add(.source.samplers[index])
        }

        for index in images.sources
        {
            .result.images.add(.source.images[index])

            // These two are empty, or indexed like the images.
            if not .source.compressedImages.isEmpty()
            {
                .result.compressedImages.add(.source.compressedImages[index])
            }

            if not .source.imageFiles.isEmpty()
            {
                .result.imageFiles.add(.source.imageFiles[index])
            }
        }
    }

    // Takes the channels that move the object or change its look, and leaves out the clips that do
    // neither.
    mtd takeAnimations()
    {
        for ref source in .source.animations
        {
            var clip     = Animation{name: source.name}
            var samplers = KeptElements.create(source.samplers.count)
            for ref channel in source.channels
            {
                let target = .targetOf(channel)
                if target != NotKept
                {
                    clip.channels.add({target, channel.path, samplers.keep(channel.sampler), channel.slot, channel.parameterIndex})
                }
            }

            for index in samplers.sources
            {
                clip.samplers.add(source.samplers[index])
            }

            if not clip.channels.isEmpty()
            {
                .result.animations.add(#move clip)
            }
        }
    }

    // Returns the new index of the element that `channel` animates, or `NotKept`.
    mtd const targetOf(channel: *const AnimationChannel)->u32
    {
        // The other nodes place nothing here, so they have no weights to change.
        if channel.path == .Visibility or (channel.path == .Weights and channel.target != .object)
        {
            return NotKept
        }

        switch channel.path.target()
        {
        case .Node:     return .nodes.placeOf(channel.target)
        case .Material: return .materials.placeOf(channel.target)
        default:        return NotKept
        }
    }
}
