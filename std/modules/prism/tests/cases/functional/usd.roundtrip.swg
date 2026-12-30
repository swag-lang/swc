#global private

using Core, Core.Math

const Formats = [Usd.FileFormat.Text, Usd.FileFormat.Crate, Usd.FileFormat.Package]

func addNode(scene: *Scene, parent: u32, node: Node)->u32
{
    let index = cast(u32, scene.nodes.count)
    scene.nodes.add(node)
    if parent == Usd.NoNode
    {
        scene.roots.add(index)
    }
    else
    {
        scene.nodes[parent].children.add(index)
    }

    return index
}

// A quarter of a square, so that a flipped or swapped coordinate shows.
func triangle(material: u32)->Primitive
{
    var result:    #returntype
    let positions: [3] Vector3 = [{0, 0, 0}, {2, 0, 0}, {0, 1, 0}]
    let texCoords: [3] Vector2 = [{0, 1}, {0.5, 1}, {0, 0.25}]
    result.positions.add(positions)
    result.normals.add([Vector3.UnitZ, Vector3.UnitZ, Vector3.UnitZ])
    result.texCoordSets.resize(1)
    result.texCoordSets[0].add(texCoords)
    result.indices.add([0_u32, 1, 2])
    result.material = material
    return result
}

func mesh(name: string, material: u32 = NoMaterial)->Mesh
{
    var result: #returntype
    result.name = name
    result.primitives.add(triangle(material))
    return result
}

func nodeNamed(scene: Scene, name: string)->u32
{
    for ref node, index in scene.nodes where node.name == name
    {
        return cast(u32, index)
    }

    Swag.require(false)
    return 0
}

// Requires the boxes of two scenes to match in world space.
func requireSameBounds(first, second: Scene)
{
    let expected = first.bounds()
    let actual   = second.bounds()
    Swag.require(actual.min.isEqualEpsilon(expected.min, 1e-4))
    Swag.require(actual.max.isEqualEpsilon(expected.max, 1e-4))
}

func requireNear(actual, expected: f32, tolerance = 1e-3_f32)
{
    Swag.require(Math.isEqualEpsilon(actual, expected, tolerance))
}

// The hierarchy, shared geometry and its attributes come back.
#test
{
    var scene: Scene
    scene.meshes.add(mesh("Leaf"))
    scene.meshes.add(mesh("Bark"))
    let colors: [3] Vector4 = [{1, 0, 0, 1}, {0, 0.5, 0, 1}, {0, 0, 1, 0.25}]
    scene.meshes[1].primitives[0].colors.add(colors)
    let tree = addNode(ref scene, Usd.NoNode, Node{name: "Bäume", translation: {1, 2, 3}, scale: {2, 2, 2}})
    discard addNode(ref scene, tree, Node{name: "a", mesh: 0, rotation: Quaternion.fromAxisAngle({0, 1, 0}, 0.5)})
    discard addNode(ref scene, tree, Node{name: "b", mesh: 0, hasMatrix: true, matrix: Matrix4x4.createTranslation({0, 4, 0})})
    discard addNode(ref scene, tree, Node{name: "hidden", mesh: 1, visible: false})
    var forest = Node{name: "Forest", mesh: 0}
    forest.instances.add(Transform3{{5, 0, 0}, Quaternion.Identity, {1, 1, 1}})
    forest.instances.add(Transform3{{0, 0, -5}, Quaternion.fromAxisAngle({0, 1, 0}, 1), {3, 1, 1}})
    discard addNode(ref scene, Usd.NoNode, forest)

    for format in Formats
    {
        let read = roundTripUsd(scene, format)
        requireSameBounds(scene, read)
        Swag.require(read.triangleCount() == scene.triangleCount())
        Swag.require(read.nodes[nodeNamed(read, "Bäume")].children.count == 3)
        Swag.require(not read.nodes[nodeNamed(read, "hidden")].visible)

        // The two nodes that place the leaf share it with the instancer.
        Swag.require(read.meshes.count == 2)
        for ref result in read.meshes
        {
            let source    = ref scene.meshes[result.name == "Leaf" ? 0 : 1].primitives[0]
            let primitive = ref result.primitives[0]
            Swag.require(primitive.positions.toSlice() == source.positions.toSlice())
            Swag.require(primitive.normals.toSlice() == source.normals.toSlice())
            Swag.require(primitive.indices.toSlice() == source.indices.toSlice())
            Swag.require(primitive.texCoords() == source.texCoords())
            Swag.require(primitive.colors.toSlice() == source.colors.toSlice())
        }
    }
}

// Lights and cameras keep their units through the photometry of UsdLux.
#test
{
    var scene: Scene
    scene.lights.add(Light{name: "Sun", kind: .Directional, intensity: 1000, angularDiameter: Angle.fromDegrees(0.5)})
    scene.lights.add(Light{name: "Bulb", kind: .Point, intensity: 100, radius: 0.5, color: {1, 0.5, 0.25}})
    scene.lights.add(Light{name: "Dot", kind: .Point, intensity: 7})
    scene.lights.add(Light{name: "Spot", kind: .Spot, intensity: 10, innerConeAngle: Angle.fromDegrees(15), outerConeAngle: Angle.fromDegrees(30)})
    scene.lights.add(Light{name: "Tube", kind: .Tube, intensity: 10, radius: 0.1, length: 2})
    scene.lights.add(Light{name: "Wire", kind: .Tube, intensity: 10, length: 2})
    scene.lights.add(Light{name: "Panel", kind: .Rect, intensity: 500, width: 2, height: 3})
    scene.lights.add(Light{name: "Round", kind: .Disk, intensity: 500, radius: 2})
    for light in scene.lights.count
    {
        discard addNode(ref scene, Usd.NoNode, Node{light: cast(u32, light), scale: {2, 2, 2}})
    }

    scene.cameras.add(Camera{verticalFov: Angle.fromDegrees(40), aspect: 2, nearPlane: 0.1, farPlane: 50, xShift: 0.5, yShift: -0.25})
    scene.cameras.add(Camera{kind: .Orthographic, xMagnify: 3, yMagnify: 2, nearPlane: 1, farPlane: 10, yShift: 1.5})
    discard addNode(ref scene, Usd.NoNode, Node{camera: 0, scale: {0.02, 0.02, 0.02}})
    discard addNode(ref scene, Usd.NoNode, Node{camera: 1, scale: {2, 3, 4}})

    for format in Formats
    {
        let read = roundTripUsd(scene, format)
        Swag.require(read.lights.count == scene.lights.count and read.cameras.count == 2)
        for ref expected, index in scene.lights
        {
            let light = ref read.lights[index]
            Swag.require(light.name == expected.name and light.kind == expected.kind)
            Swag.require(light.color.isEqualEpsilon(expected.color, 1e-5))
            requireNear(light.intensity / expected.intensity, 1)
            requireNear(light.radius, expected.radius)
            requireNear(light.length, expected.length)
            requireNear(light.angularDiameter.radians, expected.angularDiameter.radians, 1e-5)
            if light.kind == .Rect
            {
                requireNear(light.width, expected.width)
                requireNear(light.height, expected.height)
            }

            if light.kind == .Spot
            {
                requireNear(light.innerConeAngle.radians, expected.innerConeAngle.radians)
                requireNear(light.outerConeAngle.radians, expected.outerConeAngle.radians)
            }
        }

        requireNear(read.cameras[0].verticalFov.radians, scene.cameras[0].verticalFov.radians)
        requireNear(read.cameras[0].aspect, 2)
        requireNear(read.cameras[0].nearPlane, 0.1)
        requireNear(read.cameras[0].farPlane, 50)
        Swag.require(read.cameras[1].kind == .Orthographic)
        requireNear(read.cameras[1].xMagnify, 3)
        requireNear(read.cameras[1].yMagnify, 2)
        for ref expected, index in scene.cameras
        {
            requireNear(read.cameras[index].xShift, expected.xShift)
            requireNear(read.cameras[index].yShift, expected.yShift)
        }
    }
}

// Materials keep their parameters, and textures their pixels, coordinates and transforms.
#test
{
    var scene:   Scene
    let pixels:  [8] u8 = [255, 0, 0, 255, 0, 255, 0, 128]
    let normals: [3] u8 = [128, 128, 255]
    scene.images.add(Pixel.Image.create(2, 1, .RGBA8, pixels))
    scene.images.add(Pixel.Image.create(1, 1, .RGB8, normals))
    scene.samplers.add(Sampler{wrapS: .ClampToEdge, wrapT: .MirroredRepeat})
    scene.textures.add(Texture{"wood", 0, 0})
    scene.textures.add(Texture{"bump", 1})
    let transform = TextureTransform{{0.3, -0.2}, Angle.fromDegrees(35), {2, 0.5}}
    with var wood = Material{name: "Wood"}
    {
        .baseColor         = {1, 0.5, 0.25, 0.75}
        .alphaMode         = .Mask
        .alphaCutoff       = 0.4
        .roughness         = 0.5
        .metallic          = 0.25
        .occlusionStrength = 0.5
        .doubleSided       = true
        .setTexture(.BaseColor, TextureRef{0, 0, transform})
        .setTexture(.MetallicRoughness, TextureRef{texture: 0})
        .setTexture(.Occlusion, TextureRef{texture: 0})
        .setTexture(.Normal, TextureRef{texture: 1})
    }

    with var coat = Material{name: "Coat"}
    {
        .baseColor           = {0.2, 0.4, 0.6, 0.5}
        .alphaMode           = .Blend
        .roughness           = 0.3
        .metallic            = 0
        .emissive            = {0.25, 0.5, 1}
        .emissiveStrength    = 4
        .ior                 = 1.3
        .clearcoat.factor    = 0.8
        .clearcoat.roughness = 0.1
    }

    scene.materials.add(wood)
    scene.materials.add(coat)
    scene.meshes.add(mesh("Board", 0))
    scene.meshes[0].primitives.add(triangle(1))
    discard addNode(ref scene, Usd.NoNode, Node{mesh: 0})

    let read = roundTripUsd(scene, .Package)
    Swag.require(read.materials.count == 2)
    for ref material in read.materials
    {
        let source = ref scene.materials[material.name == "Wood" ? 0 : 1]
        Swag.require(material.name == source.name and material.alphaMode == source.alphaMode)
        Swag.require(material.baseColor.isEqualEpsilon(source.baseColor, 1e-3))
        Swag.require(material.doubleSided == source.doubleSided)
        requireNear(material.roughness, source.roughness)
        requireNear(material.metallic, source.metallic)
        requireNear(material.ior, source.ior)
        requireNear(material.clearcoat.factor, source.clearcoat.factor)
        let glow = source.emissive * source.emissiveStrength
        Swag.require((material.emissive * material.emissiveStrength).isEqualEpsilon(glow, 1e-3))
        Swag.require(material.textureMask() == source.textureMask())
        if not source.textureMask()
        {
            requireNear(material.clearcoat.roughness, 0.1)
            continue
        }

        requireNear(material.alphaCutoff, 0.4)
        requireNear(material.occlusionStrength, 0.5)
        requireNear(material.normalScale, 1)

        // Whatever form the transform takes, it reads the same texels.
        let base    = material.texture(.BaseColor)
        let corners = triangle(0)
        for texCoord in corners.texCoords()
        {
            let expected = transform.apply(texCoord)
            let actual   = base.transform.apply(texCoord)
            requireNear(actual.x, expected.x)
            requireNear(actual.y, expected.y)
        }

        let reader = read.samplerOf(base)
        Swag.require(reader.wrapS == .ClampToEdge and reader.wrapT == .MirroredRepeat)
        let image = ref read.images[read.imageOf(base)]
        Swag.require(image.width == 2)
        Swag.require(image.pixelColor(0, 0).r == 255 and image.pixelColor(1, 0).g == 255)
    }
}

func keyframes(interpolation: Interpolation, components: u32, times, values: [..] const f32)->AnimationSampler
{
    var result: #returntype
    result.interpolation = interpolation
    result.components    = components
    result.times.add(times)
    result.values.add(values)
    return result
}

// Returns the sampler that drives `path` of node `node` in the only clip of `scene`.
func track(scene: Scene, node: u32, path: AnimationPath)->*const AnimationSampler
{
    Swag.require(scene.animations.count == 1)
    let clip = ref scene.animations[0]
    for ref channel in clip.channels where channel.target == node and channel.path == path
    {
        return ref clip.samplers[channel.sampler]
    }

    Swag.require(false)
    return ref clip.samplers[0]
}

// Keyframes give the same values at every time, whatever their interpolation.
#test
{
    var scene: Scene
    scene.meshes.add(mesh("Marble"))
    discard addNode(ref scene, Usd.NoNode, Node{name: "Ball", mesh: 0})
    var clip: Animation
    clip.samplers.add(keyframes(.Linear, 3, [0, 1], [0, 0, 0, 4, 0, 0]))
    clip.samplers.add(keyframes(.Step, 3, [0, 1, 2], [1, 1, 1, 2, 2, 2, 3, 3, 3]))
    clip.samplers.add(keyframes(.CubicSpline, 4, [0.25, 1], [0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0]))
    clip.channels.add(AnimationChannel{0, .Translation, 0})
    clip.channels.add(AnimationChannel{0, .Scale, 1})
    clip.channels.add(AnimationChannel{0, .Rotation, 2})
    scene.animations.add(clip)

    for format in Formats
    {
        let read        = roundTripUsd(scene, format)
        let node        = nodeNamed(read, "Ball")
        let translation = track(read, node, .Translation)
        let scale       = track(read, node, .Scale)
        let rotation    = track(read, node, .Rotation)
        for step in 40
        {
            let time  = cast(f32, step) * 0.05 + 0.01
            let place = Usd.sampleVector(ref clip.samplers[0], time)
            let size  = Usd.sampleVector(ref clip.samplers[1], time)
            let turn  = sampleRotation(ref clip.samplers[2], time)
            Swag.require(Usd.sampleVector(translation, time).isEqualEpsilon(place, 1e-3))
            Swag.require(Usd.sampleVector(scale, time).isEqualEpsilon(size, 1e-3))
            requireNear(Math.abs(sampleRotation(rotation, time).dot(turn)), 1)
        }
    }
}

// Returns where the joints of `scene` put vertex `vertex` of its only skinned primitive.
func skinned(scene: Scene, vertex: u64)->Vector3
{
    var result: Vector3
    let worlds = scene.worldTransforms()
    for ref node in scene.nodes where node.mesh != NoMesh and node.skin != NoSkin
    {
        let skin      = ref scene.skins[node.skin]
        let primitive = ref scene.meshes[node.mesh].primitives[0]
        for ref influence in primitive.influences
        {
            let weight = influence.weights[vertex]
            let weights: [4] f32 = [weight.x, weight.y, weight.z, weight.w]
            for slot in 4_u32 where weights[slot] != 0
            {
                let joint = influence.joints[vertex * 4 + slot]
                let bind  = skin.inverseBindMatrices[joint].multiplied(worlds[skin.joints[joint]])
                result += bind.transformPoint(primitive.positions[vertex]) * weights[slot]
            }
        }
    }

    return result
}

// A skinned mesh is deformed the same way, at rest and when its joints turn.
#test
{
    var scene: Scene
    let armature = addNode(ref scene, Usd.NoNode, Node{name: "Armature", translation: {0, 1, 0}, scale: {2, 2, 2}})
    let upper    = addNode(ref scene, armature, Node{name: "Upper", rotation: Quaternion.fromAxisAngle({0, 0, 1}, 0.5)})
    let lower    = addNode(ref scene, upper, Node{name: "Lower", translation: {1, 0, 0}})
    discard addNode(ref scene, Usd.NoNode, Node{name: "Body", mesh: 0, skin: 0, translation: {9, 9, 9}})
    scene.meshes.add(mesh("Body"))
    var influences: SkinInfluences
    for vertex in 3
    {
        let weight = cast(f32, vertex) * 0.25
        influences.joints.add([0_u16, 1, 0, 0])
        influences.weights.add(Vector4{weight, 1 - weight, 0, 0})
    }

    scene.meshes[0].primitives[0].influences.add(influences)
    var skin = Skin{name: "Arm"}
    skin.joints.add([lower, upper])
    skin.inverseBindMatrices.add(Matrix4x4.createTranslation({-1, 0, 0}))
    skin.inverseBindMatrices.add(Matrix4x4.createIdentity())
    scene.skins.add(skin)
    var clip: Animation
    clip.samplers.add(keyframes(.Linear, 4, [0, 2], [0, 0, 0, 1, 0, 0, 1, 0]))
    clip.channels.add(AnimationChannel{lower, .Rotation, 0})
    scene.animations.add(clip)

    for format in Formats
    {
        let read = roundTripUsd(scene, format)
        for vertex in 3
        {
            Swag.require(skinned(read, vertex).isEqualEpsilon(skinned(scene, vertex), 1e-4))
        }

        let turn     = track(read, nodeNamed(read, "Lower"), .Rotation)
        let expected = sampleRotation(ref clip.samplers[0], 1)
        requireNear(Math.abs(sampleRotation(turn, 1).dot(expected)), 1)
    }
}

// Morph targets keep their offsets, their rest weights and their animation.
#test
{
    var scene: Scene
    scene.meshes.add(mesh("Face"))
    for target in 2
    {
        var offsets: MorphTarget
        for vertex in 3
        {
            offsets.positions.add({cast(f32, vertex), 0, cast(f32, target + 1)})
        }

        scene.meshes[0].primitives[0].targets.add(offsets)
    }

    scene.meshes[0].weights.add([0.5_f32, 0])
    var clip: Animation
    clip.samplers.add(keyframes(.Linear, 2, [0, 1], [0, 1, 1, 0]))
    clip.channels.add(AnimationChannel{0, .Weights, 0})
    scene.animations.add(clip)
    discard addNode(ref scene, Usd.NoNode, Node{name: "Head", mesh: 0})

    for format in Formats
    {
        let read   = roundTripUsd(scene, format)
        var placed = 0
        for ref node, index in read.nodes where node.mesh != NoMesh
        {
            placed += 1
            let targets = ref read.meshes[node.mesh].primitives[0].targets
            let source  = ref scene.meshes[0].primitives[0].targets
            Swag.require(targets.count == 2)
            Swag.require(targets[1].positions.toSlice() == source[1].positions.toSlice())

            // At rest, the reader shows the start of the clip.
            requireNear(read.morphWeights(cast(u32, index))[1], 1)
            var weights: [2] f32
            sampleValues(track(read, cast(u32, index), .Weights), 0.25, weights)
            requireNear(weights[0], 0.25)
            requireNear(weights[1], 0.75)
        }

        Swag.require(placed == 1)

        // Without a clip, the rest weights are the ones of the mesh.
        let still = roundTripUsd(scene, format, {animation: NoAnimation})
        Swag.require(still.animations.isEmpty())
        for ref node, index in still.nodes where node.mesh != NoMesh
        {
            requireNear(still.morphWeights(cast(u32, index))[0], 0.5)
        }
    }
}

// The scene comes back in meters, and lights still give the same illuminance there.
#test
{
    var scene: Scene
    scene.meshes.add(mesh("Leaf"))
    scene.lights.add(Light{kind: .Point, intensity: 1000})
    discard addNode(ref scene, Usd.NoNode, Node{mesh: 0})
    discard addNode(ref scene, Usd.NoNode, Node{light: 0, translation: {0, 0, 100}})
    for format in Formats
    {
        let read = roundTripUsd(scene, format, {metersPerUnit: 0.01})
        requireNear(read.bounds().max.x, 0.02, 1e-5)
        requireNear(read.lights[0].intensity, 0.1, 1e-4)
    }
}

// Points and lines are written as `Points` and `BasisCurves`, which a scene reads back as shapes of
// their width, and pixels, which USD has no unit for, are left out.
#test
{
    var scene: Scene
    scene.materials.add(Material{name: "Ink", baseColor: {0, 0.5, 1, 1}, metallic: 0})
    var drawing = Mesh{name: "Drawing"}
    var path    = linesOf([Vector3{0, 0, 0}, Vector3{2, 0, 0}, Vector3{2, 1, 0}], [0_u32, 1, 1, 2], 0)
    path.size = 0.02
    path.unit = .Scene
    drawing.marks.add(path)
    path.kind = .Points
    path.indices.clear()
    drawing.marks.add(#move path)
    scene.meshes.add(#move drawing)
    discard addNode(ref scene, Usd.NoNode, Node{name: "Holder", mesh: 0})
    for format in [Usd.FileFormat.Text, .Crate]
    {
        let read = roundTripUsd(scene, format)
        Swag.require(read.meshes.count == 2 and read.triangleCount() > 0)
        let bounds = read.bounds()
        Swag.require(bounds.min.distanceTo({0, 0, 0}) < 0.03 and bounds.max.distanceTo({2, 1, 0}) < 0.03)
        Swag.require(read.materials[read.meshes[0].primitives[0].material].name == "Ink")
    }
}
