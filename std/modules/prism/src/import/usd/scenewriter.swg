#global namespace Usd

using Core, Core.Math

// Name of the default prim, and of the prims beside the nodes under it.
private const ScenePrimName     = "Scene"
private const MaterialsPrimName = "Materials"
const PrototypesPrimName        = "Prototypes"

// Far plane written for a camera without one, the fallback of the USD schema.
private const UnboundedFarPlane = 1000000_f32

// Vertical film height written for perspective cameras, in the tenths of a scene unit of the
// schema: 24 mm in a scene in meters times ten. Only its ratio to the focal length matters.
private const FilmHeight = 24_f32

// Aspect ratio written for a camera that follows its viewport, which USD cannot express.
private const DefaultAspect = 16_f32 / 9

// Converts a [[Prism.Scene]] to one USD layer and the texture files it refers to.
//
// The default prim `/Scene` holds one `Xform` per node, with the meshes, light and camera the
// node places as child prims, a scope of materials, and a class with the geometry that several
// nodes share, which they reference. A skinned mesh leaves its node: it sits with the skeleton of
// its skin in a `SkelRoot` under `/Scene`, since its joints alone place it. One that is instanced
// is with a skeleton of its own in the prototype of the instancer.
#[Swag.NoCopy]
struct SceneWriter
{
    scene:            *const Scene
    options:          ExportOptions
    textureDirectory: String     // Directory of the texture files, relative to the layer.
    tree:             NodeTree
    clip:             ClipTracks
    objects:          ObjectTracks     // Channels of the clip that drive lights, cameras and materials.
    materialChannels: Array!{*const AnimationChannel}     // Those of the material being written.
    layer:            Layer
    textures:         Array!{PackageFile}            // Encoded texture files, named relative to the layer.
    encodings:        Array!{TextureEncoding}        // Images still to encode in `textures`.
    texturePaths:     Array!{String}                 // File of each scene image, empty until a material reads it.
    bakedPaths:       HashTable!{String, String}     // Files of the products of two images.
    names:            HashTable!{String, u32}        // Names taken under each prim, and the last suffix given to each.
    root:             u32                            // `/Scene`.
    prototypes:       u32 = NoPrim                   // Class holding the shared geometry, once there is some.
    materialPaths:    Array!{String}                 // Path of the prim of each material.
    tinted:           Array!{bool}                   // Whether some vertices give each material a color.
    colored:          Array!{bool}                   // Whether the diffuse color of each material is the vertex color.
    geometry:         Array!{SharedGeometry}         // Geometry that nodes place, by mesh and skin.
    nodePrims:        Array!{u32}                    // Prim of each node, once written.
    varying:          Array!{VaryingMesh}            // Meshes whose material depends on the variant.
    skinned:          Array!{u32}                    // Nodes that place a skinned mesh.
    jointOrder:       Array!{u32}                    // Joint of the skeleton being written for each joint of its skin.
}

// The geometry of one mesh, bound to one skin or rigid.
struct SharedGeometry
{
    mesh:      u32
    skin:      u32
    uses:      u32
    prototype: String     // Path of the prim that holds it for every use, empty until written.
}

impl SceneWriter
{
    // Converts the scene into `layer` and `textures`. The scene is only read.
    mtd write() fail
    {
        try .validate()
        .layer = Layer.create()
        .root  = .layer.addPrim(0, ScenePrimName, "Xform")
        .layer.prims[.root].metadata.add(Field{"kind", Value.ofToken("component")})
        discard .claimName(primScope(.root), MaterialsPrimName)
        discard .claimName(primScope(.root), PrototypesPrimName)
        .writeStageMetadata()

        .countUses()
        try .writeMaterials(MaterialsPrimName)
        try .writeNodes()
        try .writeSkins()
        try .writeEnvironment()
        try .writeVariants()
        try .encodeTextures()
    }

    private mtd validate() fail
    {
        if not Math.isFinite(.options.metersPerUnit) or
           .options.metersPerUnit <= 0 or
           not Math.isFinite(.options.timeCodesPerSecond) or
           .options.timeCodesPerSecond <= 0
        {
            fail Errors.BadParameterError{"USD units per meter and time codes per second must be positive"}
        }

        .tree = try checkScene(deref .scene)

        let index = .options.animation
        var clip: maybe *const Animation
        if index < .scene.animations.count
        {
            try checkAnimation(deref .scene, index)
            try checkLosses(deref .scene, index, .tree)
            clip = ref .scene.animations[index]
        }
        else if index != 0 and index != NoAnimation
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("USD export selects missing animation %", index))}
        }

        .clip    = ClipTracks.create(deref .scene, clip, .options.timeCodesPerSecond)
        .objects = ObjectTracks.create(clip)
    }

    private mtd writeStageMetadata()
    {
        func add(layer: *Layer, name: string, value: Value)
        {
            layer.metadata.add(Field{name, value})
        }

        let layer = ref .layer
        add(layer, "defaultPrim", Value.ofToken(ScenePrimName))
        add(layer, "metersPerUnit", scalarValue!{f64}(.Double, .options.metersPerUnit))
        add(layer, "upAxis", Value.ofToken("Y"))
        if let clip = .clip.clip
        {
            add(layer, "startTimeCode", scalarValue!{f64}(.Double, 0))
            add(layer, "endTimeCode", scalarValue!{f64}(.Double, .clip.timeCode(clip.duration())))
            add(layer, "timeCodesPerSecond", scalarValue!{f64}(.Double, .options.timeCodesPerSecond))
            add(layer, "framesPerSecond", scalarValue!{f64}(.Double, .options.timeCodesPerSecond))
        }
    }

    // Returns `name`, or `fallback` when it is empty, as an identifier not yet taken in `group`.
    //
    // Identifiers keep ASCII letters, digits and underscores: older readers accept nothing else.
    // Names that differ by case alone count as the same, since texture files are named here too.
    mtd claimName(group, name: string, fallback: string = "")->String
    {
        func isPortable(character: u8)->bool => (character >= 'a' and character <= 'z') or
                                                (character >= 'A' and character <= 'Z') or
                                                (character >= '0' and character <= '9')

        func nameKey(group, name: string)->String => Format.toString("%:%", group, String.toLower(name))

        var base: String
        for character in name.count ? name : fallback
        {
            // A character outside ASCII becomes one underscore, whatever its length.
            if (character & 0xC0) == 0x80
            {
                continue
            }

            base.append(isPortable(character) ? character : '_'_u8)
        }

        if base.isEmpty() or Latin1.isDigit(base[0])
        {
            base.insert(0, "_")
        }

        // Keep the last suffix of each base name, so a thousand nodes of one name stay linear.
        let baseKey   = nameKey(group, base)
        var candidate = String.from(base)
        while .names.contains(nameKey(group, candidate))
        {
            .names[baseKey] += 1
            candidate       = Format.toString("%_%", base, .names[baseKey])
        }

        .names.add(nameKey(group, candidate), 0)
        return candidate
    }

    // Appends a prim under `parent` named after `name`, which `displayName` keeps when the
    // identifier differs.
    mtd addPrim(parent: u32, name, fallback, typeName: string, specifier: Specifier = .Def)->u32
        where ends .layer.prims
    {
        let identifier = .claimName(primScope(parent), name, fallback)
        let result     = .layer.addPrim(parent, identifier, typeName, specifier)
        if name.count and identifier != name
        {
            .layer.prims[result].metadata.add(Field{"displayName", Value.ofString(.String, name)})
        }

        return result
    }

    // Counts how many times each geometry is placed, and lists the nodes of skinned meshes.
    private mtd countUses()
    {
        for index in .tree.order
        {
            let node = ref .scene.nodes[index]
            if node.mesh == NoMesh or .scene.meshes[node.mesh].primitives.isEmpty()
            {
                continue
            }

            let skin = .skinOf(index)
            if skin != NoSkin
            {
                .skinned.add(index)
            }

            .geometryOf(node.mesh, skin).uses += 1
        }
    }

    // Returns the skin that deforms the mesh of node `index`, or `NoSkin` when it is rigid.
    mtd const skinOf(index: u32)->u32
    {
        let node = ref .scene.nodes[index]
        return node.mesh != NoMesh and .scene.meshes[node.mesh].isSkinned() ? node.skin : NoSkin
    }

    mtd geometryOf(mesh, skin: u32)->*SharedGeometry
    {
        let key = Format.toString("geometry:%/%", mesh, skin)
        if not .names.contains(key)
        {
            .names.add(key, cast(u32, .geometry.count))
            .geometry.add(SharedGeometry{mesh: mesh, skin: skin})
        }

        return ref .geometry[.names[key]]
    }

    // Writes the nodes, except those that only the joints of a skeleton or a skinned mesh need.
    private mtd writeNodes() fail
    {
        let kept   = .keptNodes()
        let worlds = .scene.worldTransforms()
        .nodePrims.resize(.scene.nodes.count)
        for index in .tree.order where kept[index]
        {
            try checkExportCancellation()
            let node   = ref .scene.nodes[index]
            let parent = .tree.parents[index]
            let prim   = .addPrim(parent == NoNode ? .root : .nodePrims[parent], node.name, "Node", "Xform")
            .nodePrims[index] = prim
            .writeTransform(prim, index)
            .writeVisibility(prim, index)

            if node.mesh != NoMesh and
               .scene.meshes[node.mesh].primitives.count and
               .skinOf(index) == NoSkin
            {
                if node.instances.isEmpty()
                {
                    discard .placeMesh(prim, index)
                }
                else
                {
                    let instancer = .addInstancer(prim, index)
                    .writeInstancer(instancer, .placeMesh(instancer, index), index)
                }
            }

            if node.mesh != NoMesh
            {
                .writeMarks(prim, index)
            }

            if node.light != NoLight
            {
                .writeLight(prim, node.light, worlds[index])
            }

            if node.camera != NoCamera
            {
                .writeCamera(prim, node.camera, worlds[index])
            }
        }
    }

    // Reports which nodes have a prim. A skeleton holds its joints and their ancestors itself, so
    // these need one only when something else hangs from them.
    private mtd const keptNodes()->Array!{bool}
    {
        var inSkeleton: Array!{bool}
        inSkeleton.resize(.scene.nodes.count)
        inSkeleton.fill(false)
        for index in .skinned
        {
            inSkeleton[index] = true
            for joint in .scene.skins[.skinOf(index)].joints where joint != Swag.U32.Max
            {
                var ancestor = joint
                while ancestor != NoNode
                {
                    inSkeleton[ancestor] = true
                    ancestor = .tree.parents[ancestor]
                }
            }
        }

        var result: #returntype
        result.resize(.scene.nodes.count)
        result.fill(false)
        for index in .tree.order.reversed()
        {
            let node       = ref .scene.nodes[index]
            let placesMesh = node.mesh != NoMesh and
                             (.skinOf(index) == NoSkin or
                              not node.instances.isEmpty() or
                              not .scene.meshes[node.mesh].marks.isEmpty())
            let isPlacing = placesMesh or node.light != NoLight or node.camera != NoCamera
            if not result[index]
            {
                result[index] = isPlacing or not inSkeleton[index]
            }

            let parent = .tree.parents[index]
            if result[index] and parent != NoNode
            {
                result[parent] = true
            }
        }

        return result
    }

    // Writes the local transform of node `index` as operations, animated by the clip.
    private mtd writeTransform(prim, index: u32)
    {
        func translationAt(sampler: *const AnimationSampler, time: f32)->Value => vector3dValue(sampleVector(sampler, time))

        func rotationAt(sampler: *const AnimationSampler, time: f32)->Value
        {
            return scalarValue!{Quaternion}(.Quatf, sampleRotation(sampler, time))
        }

        func scaleAt(sampler: *const AnimationSampler, time: f32)->Value
        {
            return scalarValue!{Vector3}(.Vec3f, sampleVector(sampler, time))
        }

        let node = ref .scene.nodes[index]
        var operations: Array!{String}

        // A clip drives the translation, rotation and scale of a node, whatever its matrix says.
        if node.hasMatrix and not .clip.moves(index)
        {
            operations.add("xformOp:transform")
            .layer.prims[prim].author("xformOp:transform", "matrix4d", matricesValue([node.matrix], isArray: false))
        }
        else
        {
            let translation = .clip.sampler(index, .Translation)
            if translation or node.translation != Vector3.Zero
            {
                operations.add("xformOp:translate")
                let operation = .layer.prims[prim].author("xformOp:translate", "double3", vector3dValue(node.translation))
                if translation
                {
                    .writeSamples(operation, translation, ref translationAt)
                }
            }

            let rotation = .clip.sampler(index, .Rotation)
            if rotation or node.rotation != Quaternion.Identity
            {
                operations.add("xformOp:orient")
                let value     = scalarValue!{Quaternion}(.Quatf, node.rotation.normalized())
                let operation = .layer.prims[prim].author("xformOp:orient", "quatf", value)
                if rotation
                {
                    .writeSamples(operation, rotation, ref rotationAt)
                }
            }

            let scale = .clip.sampler(index, .Scale)
            if scale or node.scale != (Vector3{1, 1, 1})
            {
                operations.add("xformOp:scale")
                let operation = .layer.prims[prim].author("xformOp:scale", "float3", scalarValue!{Vector3}(.Vec3f, node.scale))
                if scale
                {
                    .writeSamples(operation, scale, ref scaleAt)
                }
            }
        }

        if not operations.isEmpty()
        {
            .layer.prims[prim].author("xformOpOrder", "token[]", tokensValue(operations.toSlice())).uniform = true
        }
    }

    // Writes whether node `index` is shown, animated by the clip.
    private mtd writeVisibility(prim, index: u32)
    {
        func visibilityAt(sampler: *const AnimationSampler, time: f32)->Value
        {
            var value: [1] f32
            sampleValues(sampler, time, value)
            return Value.ofToken(value[0] >= 0.5 ? "inherited" : "invisible")
        }

        let track = .clip.sampler(index, .Visibility)
        if track == null and .scene.nodes[index].visible
        {
            return
        }

        let token    = Value.ofToken(.scene.nodes[index].visible ? "inherited" : "invisible")
        let property = .layer.prims[prim].author("visibility", "token", token)
        if track
        {
            .writeSamples(property, track, ref visibilityAt)
        }
    }

    private mtd const writeSamples(property: *Property,
                                   sampler: *const AnimationSampler,
                                   evaluate: func(*const AnimationSampler, f32)->Value)
    {
        var times: Array!{f32}
        .clip.addTimes(ref times, sampler)
        ClipTracks.order(ref times)
        for time in times
        {
            property.samples.times.add(.clip.timeCode(time))
            property.samples.values.add(evaluate(sampler, time))
        }
    }

    private mtd writeCamera(parent, index: u32, world: Matrix4x4)
    {
        let camera = ref .scene.cameras[index]
        let prim   = .addPrim(parent, camera.name, "Camera", "Camera")
        let scales = inverseScales(world)
        authorCamera(ref .layer.prims[prim], camera, scales)
        .animateCamera(prim, index, scales)
    }

    // Authors the attributes of `camera`, always the same ones in the same order.
    //
    // USD measures the film of a camera in tenths of a scene unit. Cameras look along -Z in both.
    // As for lights, Prism distances ignore the scale of the node and those of USD do not.
    func authorCamera(prim: *Prim, camera: Camera, scales: [3] f32)
        where ends prim.properties
    {
        var width  = camera.xMagnify * 20 * scales[0]
        var height = camera.yMagnify * 20 * scales[1]
        var far    = camera.farPlane
        if camera.kind == .Perspective
        {
            height = FilmHeight
            width  = FilmHeight * (camera.aspect > 0 ? camera.aspect : DefaultAspect)
            let focalLength = FilmHeight * 0.5 / Math.tan(camera.verticalFov.radians * 0.5)
            prim.author("focalLength", "float", scalarValue!{f32}(.Float, focalLength))
            if far <= camera.nearPlane
            {
                far = Math.max(UnboundedFarPlane, camera.nearPlane * UnboundedFarPlane)
            }
        }

        prim.authorToken("projection", camera.kind == .Perspective ? "perspective" : "orthographic")
        prim.author("horizontalAperture", "float", scalarValue!{f32}(.Float, width))
        prim.author("verticalAperture", "float", scalarValue!{f32}(.Float, height))
        prim.author("horizontalApertureOffset", "float", scalarValue!{f32}(.Float, camera.xShift * width / 2))
        prim.author("verticalApertureOffset", "float", scalarValue!{f32}(.Float, camera.yShift * height / 2))
        prim.author("clippingRange", "float2", scalarValue!{Vector2}(.Vec2f, {camera.nearPlane * scales[2], far * scales[2]}))
    }

    private mtd writeLight(parent, index: u32, world: Matrix4x4)
    {
        const TypeNames = ["DistantLight", "SphereLight", "SphereLight", "CylinderLight", "RectLight", "DiskLight"]

        let light  = ref .scene.lights[index]
        let prim   = .addPrim(parent, light.name, "Light", TypeNames[cast(u32, light.kind)])
        let scales = inverseScales(world)
        authorLight(ref .layer.prims[prim], light, scales, .objects.drives(.Light, index, .LightRadius))
        .animateLight(prim, index, scales)
    }

    // Authors the attributes of `light` with the photometry of UsdLux: the intensity is the
    // luminance in nits of the emitting surface, and `normalize` divides it by the area of that
    // surface. They are always the same ones in the same order at every time of a clip.
    //
    // Prism sizes ignore the scale of the node; those of USD do not, so they are multiplied by
    // `scales`, its inverse. The range, and the second face of an area light, have no counterpart.
    // A light whose radius is animated is not a punctual one, even when it starts without size.
    func authorLight(prim: *Prim, light: Light, scales: [3] f32, isResized: bool)
        where ends prim.apiSchemas.prepended
        where ends prim.properties
    {
        func addFloat(prim: *Prim, name: string, value: f32)
        {
            prim.author(name, "float", scalarValue!{f32}(.Float, value))
        }

        let radius = Math.max(light.radius, 0)

        var intensity = light.intensity
        switch light.kind
        {
        case .Directional:

            // Normalized by the solid angle of its disk, a distant light is given by its illuminance.
            addFloat(prim, "inputs:angle", light.angularDiameter.toDegrees())

        case .Point, .Spot:

            // A sphere of luminance I / (pi r^2) and of area 4 pi r^2.
            intensity *= 4
            addFloat(prim, "inputs:radius", radius * scales[0])
            if radius == 0 and not isResized
            {
                prim.author("treatAsPoint", "bool", scalarValue!{bool}(.Bool, true))
            }

        case .Tube:

            // USD leaves the end caps out of the area of a cylinder.
            let length = Math.max(light.length, 0)
            intensity = radius > 0 ? light.luminance() * Math.ConstF32.TwoPi * radius * length : 4 * light.intensity
            addFloat(prim, "inputs:length", length * scales[0])
            addFloat(prim, "inputs:radius", radius * scales[1])
            if radius == 0 and not isResized
            {
                prim.author("treatAsLine", "bool", scalarValue!{bool}(.Bool, true))
            }

        case .Rect:
            addFloat(prim, "inputs:width", light.width * scales[0])
            addFloat(prim, "inputs:height", light.height * scales[1])

        case .Disk:
            addFloat(prim, "inputs:radius", radius * scales[0])
        }

        if light.kind == .Spot
        {
            let outer = light.outerConeAngle.radians
            let inner = Math.clamp(light.innerConeAngle.radians, 0, outer)
            prim.applySchema("ShapingAPI")
            addFloat(prim, "inputs:shaping:cone:angle", light.outerConeAngle.toDegrees())
            addFloat(prim, "inputs:shaping:cone:softness", outer > 0 ? 1 - inner / outer : 0)
        }

        let normalized = light.kind != .Rect and light.kind != .Disk
        prim.author("inputs:color", "color3f", scalarValue!{Vector3}(.Vec3f, light.color))
        addFloat(prim, "inputs:intensity", intensity)
        prim.author("inputs:normalize", "bool", scalarValue!{bool}(.Bool, normalized))
    }
}

// Scope of the names of the children of prim `index`.
private func primScope(index: u32)->String => Format.toString("prim%", index)

// Fails with [[Prism.ImportCancelledError]] when the work running the export was asked to stop.
func checkExportCancellation() fail
{
    if Swag.isCancelled()
    {
        fail ImportCancelledError{"USD export stopped after a cancellation request"}
    }
}

// Returns the inverse of the scale that `world` gives to each axis, or 1 for a flattened one.
private func inverseScales(world: Matrix4x4)->[3] f32
{
    var result: #returntype
    for ref scale, axis in result
    {
        let length = Vector3{world.m[axis, 0], world.m[axis, 1], world.m[axis, 2]}.length()
        deref scale = length > 0 ? 1 / length : 1
    }

    return result
}
