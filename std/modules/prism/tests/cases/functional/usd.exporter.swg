#global private

using Core, Core.Math

// A square in the XY plane, one unit wide, with normals and texture coordinates.
func square(material: u32 = NoMaterial)->Primitive
{
    var result: #returntype
    result.positions.add([Vector3{0, 0, 0}, Vector3{1, 0, 0}, Vector3{1, 1, 0}, Vector3{0, 1, 0}])
    result.normals.add([Vector3{0, 0, 1}, Vector3{0, 0, 1}, Vector3{0, 0, 1}, Vector3{0, 0, 1}])
    result.indices.add([0_u32, 1, 2, 0, 2, 3])
    result.material = material
    var texCoords: Array!{Vector2}
    texCoords.add([Vector2{0, 1}, Vector2{1, 1}, Vector2{1, 0}, Vector2{0, 0.25}])
    result.texCoordSets.add(#move texCoords)
    return result
}

func squareMesh(name: string, material: u32 = NoMaterial)->Mesh
{
    var result: #returntype
    result.name = name
    result.primitives.add(square(material))
    return result
}

// Adds a node under `parent`, or a root when it is `NoNode`.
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

func writeScene(scene: Scene, options: Usd.ExportOptions = {})->Usd.SceneWriter
{
    var result = Usd.SceneWriter{scene: ref scene, options: options, textureDirectory: "textures"}
    expect result.write()
    return #move result
}

func requireFailure(scene: Scene, text: string, options: Usd.ExportOptions = {})
{
    var writer = Usd.SceneWriter{scene: ref scene, options: options, textureDirectory: "textures"}
    var error: Swag.Error
    catch writer.write() into error
    Swag.require(not error.isEmpty())
    Swag.require(Utf8.contains(Errors.message(error.value()), text))
}

func primAt(layer: Usd.Layer, path: string)->*const Usd.Prim
{
    let index = layer.findPrim(path)
    Swag.require(index != Usd.NoPrim)
    return ref layer.prims[index]
}

func propertyAt(layer: Usd.Layer, path, name: string)->*const Usd.Property
{
    let property = primAt(layer, path).property(name)
    Swag.require(property != null)
    return property
}

func requireNumbers(value: Usd.Value, expected: [..] const f64, tolerance = 1e-5)
{
    let layout = Usd.elementLayout(value.type)
    Swag.require(value.count() * layout.count == expected.count)
    for number, index in expected
    {
        Swag.require(Math.isEqualEpsilon(value.number(index), number, tolerance))
    }
}

func requireInput(layer: Usd.Layer, path, name: string, expected: [..] const f64)
{
    requireNumbers(propertyAt(layer, path, name).value, expected)
}

func requireConnection(layer: Usd.Layer, path, name, source: string)
{
    let targets = ref propertyAt(layer, path, name).targets
    Swag.require(targets.isExplicit and targets.explicit.count == 1)
    Swag.require(targets.explicit[0] == source)
}

func requireSamples(property: *const Usd.Property, times: [..] const f64, numbers: [..] const f64)
{
    Swag.require(property.samples.times.count == times.count)
    var at = 0_u64
    for time, index in times
    {
        Swag.require(Math.isEqualEpsilon(property.samples.times[index], time, 1e-3))
        let value      = ref property.samples.values[index]
        let components = value.count() * Usd.elementLayout(value.type).count
        requireNumbers(value, numbers[at until at + components], 1e-3)
        at += components
    }
}

// Nodes become prims with unique identifiers, and transforms their operations.
#test
{
    var scene: Scene
    let car   = addNode(ref scene, Usd.NoNode, Node{name: "Été 2", translation: {1, 2, 3}})
    let wheel = addNode(ref scene, car, Node{name: "wheel", rotation: Quaternion.fromAxisAngle({0, 0, 1}, 1), scale: {2, 2, 2}})
    discard addNode(ref scene, car, Node{name: "Wheel", visible: false})
    discard addNode(ref scene, car, Node{name: "wheel"})
    discard addNode(ref scene, wheel, Node{hasMatrix: true, matrix: Matrix4x4.createTranslation({4, 5, 6})})
    discard addNode(ref scene, Usd.NoNode, Node{name: "Materials"})

    let writer = writeScene(scene, {metersPerUnit: 0.01})
    let layer  = ref writer.layer
    Swag.require(layer.field("defaultPrim")!.text() == "Scene")
    Swag.require(layer.field("upAxis")!.text() == "Y")
    Swag.require(layer.field("metersPerUnit")!.number(0) == 0.01)
    Swag.require(layer.field("endTimeCode") == null)
    Swag.require(primAt(layer, "/Scene").field("kind")!.text() == "component")

    let first = primAt(layer, "/Scene").children[0]
    Swag.require(layer.prims[first].field("displayName")!.text() == "Été 2")
    let path = layer.pathOf(first)
    Swag.require(path.startsWith("/Scene/_"))
    requireInput(layer, path, "xformOp:translate", [1, 2, 3])
    Swag.require(propertyAt(layer, path, "xformOpOrder").value.strings.count == 1)

    let spin = Format.toString("%/wheel", path)
    requireInput(layer, spin, "xformOp:orient", [0, 0, Math.sin(0.5_f64), Math.cos(0.5_f64)])
    requireInput(layer, spin, "xformOp:scale", [2, 2, 2])
    Swag.require(primAt(layer, spin).field("displayName") == null)
    Swag.require(propertyAt(layer, Format.toString("%/Wheel_1", path), "visibility").value.text() == "invisible")
    Swag.require(primAt(layer, Format.toString("%/wheel_2", path)).properties.isEmpty())

    let matrix = ref propertyAt(layer, Format.toString("%/Node", spin), "xformOp:transform").value
    Swag.require(matrix.number(12) == 4 and matrix.number(14) == 6 and matrix.number(15) == 1)
    Swag.require(primAt(layer, "/Scene/Materials_1").field("displayName")!.text() == "Materials")
}

// A mesh placed once is written in its node, one placed again is referenced.
#test
{
    var scene: Scene
    scene.materials.add(Material{name: "Paint", doubleSided: true})
    scene.meshes.add(squareMesh("Once", 0))
    scene.meshes.add(squareMesh("Twice", 0))
    scene.meshes[0].primitives[0].colors.add([Vector4{1, 0, 0, 1}, Vector4{0, 1, 0, 1}, Vector4{0, 0, 1, 1}, Vector4{1, 1, 1, 0.5}])
    scene.meshes[1].primitives.add(square())
    for mesh in [0_u32, 1, 1]
    {
        discard addNode(ref scene, Usd.NoNode, Node{name: "Item", mesh: mesh})
    }

    let writer = writeScene(scene)
    let layer  = ref writer.layer
    let single = "/Scene/Item/Once"
    Swag.require(primAt(layer, single).typeName == "Mesh")
    requireInput(layer, single, "faceVertexCounts", [3, 3])
    requireInput(layer, single, "faceVertexIndices", [0, 1, 2, 0, 2, 3])
    requireInput(layer, single, "points", [0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 0])
    requireInput(layer, single, "extent", [0, 0, 0, 1, 1, 0])
    requireInput(layer, single, "primvars:st", [0, 0, 1, 0, 1, 1, 0, 0.75])
    requireInput(layer, single, "primvars:displayOpacity", [1, 1, 1, 0.5])
    requireInput(layer, single, "doubleSided", [1])
    Swag.require(propertyAt(layer, single, "normals").metadata[0].value.text() == "vertex")
    Swag.require(propertyAt(layer, single, "subdivisionScheme").value.text() == "none")
    requireConnection(layer, single, "material:binding", "/Scene/Materials/Paint")

    Swag.require(primAt(layer, "/Scene/Prototypes").specifier == .Class)
    Swag.require(primAt(layer, "/Scene/Prototypes/Twice").children.count == 2)
    for node in ["/Scene/Item_1/Twice", "/Scene/Item_2/Twice"]
    {
        let use = primAt(layer, node)
        Swag.require(use.children.isEmpty())
        Swag.require(use.references.prepended[0].primPath == "/Scene/Prototypes/Twice")
        Swag.require(use.field("instanceable")!.number(0) == 1)
    }
}

// Instances become one point instancer whose prototype is its child.
#test
{
    var scene: Scene
    scene.meshes.add(squareMesh("Tree"))
    var forest = Node{name: "Forest", mesh: 0}
    forest.instances.add(Transform3{{1, 2, 3}, Quaternion.Identity, {1, 1, 1}})
    forest.instances.add(Transform3{{-1, 0, 0}, Quaternion{0, 1, 0, 0}, {2, 2, 2}})
    discard addNode(ref scene, Usd.NoNode, forest)

    let writer    = writeScene(scene)
    let layer     = ref writer.layer
    let instancer = "/Scene/Forest/Tree"
    Swag.require(primAt(layer, instancer).typeName == "PointInstancer")
    requireConnection(layer, instancer, "prototypes", "/Scene/Forest/Tree/Tree")
    requireInput(layer, instancer, "protoIndices", [0, 0])
    requireInput(layer, instancer, "positions", [1, 2, 3, -1, 0, 0])
    requireInput(layer, instancer, "orientations", [0, 0, 0, 1, 0, 1, 0, 0])
    requireInput(layer, instancer, "orientationsf", [0, 0, 0, 1, 0, 1, 0, 0])
    requireInput(layer, instancer, "scales", [1, 1, 1, 2, 2, 2])
    requireInput(layer, instancer, "extent", [-3, 0, 0, 2, 3, 3])
}

// Lights keep their photometry and their size in the world; cameras, their field of view.
#test
{
    var scene: Scene
    scene.lights.add(Light{kind: .Directional, intensity: 1000, angularDiameter: Angle.fromDegrees(0.5)})
    scene.lights.add(Light{kind: .Point, intensity: 100, radius: 0.5})
    scene.lights.add(Light{kind: .Spot, intensity: 10, innerConeAngle: Angle.fromDegrees(15), outerConeAngle: Angle.fromDegrees(30)})
    scene.lights.add(Light{kind: .Tube, intensity: 10, radius: 0.1, length: 2})
    scene.lights.add(Light{kind: .Rect, intensity: 500, width: 2, height: 3})
    scene.lights.add(Light{kind: .Disk, intensity: 500, radius: 2})
    for light in 6
    {
        discard addNode(ref scene, Usd.NoNode, Node{name: "Lamp", light: cast(u32, light), scale: {2, 2, 2}})
    }

    scene.cameras.add(Camera{verticalFov: Angle.fromDegrees(90), aspect: 2})
    scene.cameras.add(Camera{kind: .Orthographic, xMagnify: 3, yMagnify: 2, nearPlane: 1, farPlane: 10})
    discard addNode(ref scene, Usd.NoNode, Node{name: "Eye", camera: 0})
    discard addNode(ref scene, Usd.NoNode, Node{name: "Plan", camera: 1})

    let writer = writeScene(scene)
    let layer  = ref writer.layer
    requireInput(layer, "/Scene/Lamp/Light", "inputs:intensity", [1000])
    requireInput(layer, "/Scene/Lamp/Light", "inputs:normalize", [1])
    requireInput(layer, "/Scene/Lamp/Light", "inputs:angle", [0.5])
    Swag.require(primAt(layer, "/Scene/Lamp_1/Light").typeName == "SphereLight")
    requireInput(layer, "/Scene/Lamp_1/Light", "inputs:intensity", [400])
    requireInput(layer, "/Scene/Lamp_1/Light", "inputs:radius", [0.25])
    Swag.require(primAt(layer, "/Scene/Lamp_2/Light").apiSchemas.prepended[0] == "ShapingAPI")
    requireInput(layer, "/Scene/Lamp_2/Light", "treatAsPoint", [1])
    requireInput(layer, "/Scene/Lamp_2/Light", "inputs:shaping:cone:angle", [30])
    requireInput(layer, "/Scene/Lamp_2/Light", "inputs:shaping:cone:softness", [0.5])
    requireInput(layer, "/Scene/Lamp_3/Light", "inputs:intensity", [cast(f64, scene.lights[3].luminance()) * 0.4 * Math.ConstF64.Pi])
    requireInput(layer, "/Scene/Lamp_3/Light", "inputs:length", [1])
    requireInput(layer, "/Scene/Lamp_4/Light", "inputs:intensity", [500])
    requireInput(layer, "/Scene/Lamp_4/Light", "inputs:height", [1.5])
    requireInput(layer, "/Scene/Lamp_5/Light", "inputs:radius", [1])

    requireInput(layer, "/Scene/Eye/Camera", "horizontalAperture", [48])
    requireInput(layer, "/Scene/Eye/Camera", "focalLength", [12])
    requireInput(layer, "/Scene/Eye/Camera", "clippingRange", [0.01, 1000000])
    Swag.require(propertyAt(layer, "/Scene/Plan/Camera", "projection").value.text() == "orthographic")
    requireInput(layer, "/Scene/Plan/Camera", "horizontalAperture", [60])
    requireInput(layer, "/Scene/Plan/Camera", "verticalAperture", [40])
}

// Materials become preview surfaces that read their textures with flipped coordinates.
#test
{
    var scene: Scene
    let red:   [4] u8 = [255, 0, 0, 255]
    scene.images.add(Pixel.Image.create(1, 1, .RGBA8, red))
    let glow: [4] f32 = [4, 2, 1, 1]
    scene.images.add(Pixel.Image.create(1, 1, .RGBAF32, Swag.makeSlice(cast([*] const u8, ref glow), 16)))
    scene.images.add(Pixel.Image{})
    scene.samplers.add(Sampler{wrapS: .ClampToEdge, wrapT: .MirroredRepeat})
    scene.textures.add(Texture{"wood.jpg", 0, 0})
    scene.textures.add(Texture{"wood", 1})
    scene.textures.add(Texture{"lost", 2})

    with var wood: Material
    {
        .name              = "Wood"
        .baseColor         = {1, 0.5, 0.25, 0.75}
        .alphaMode         = .Mask
        .alphaCutoff       = 0.4
        .roughness         = 0.5
        .metallic          = 0.25
        .occlusionStrength = 0.5
        .emissive          = {1, 1, 0.5}
        .emissiveStrength  = 2
        .setTexture(.BaseColor, TextureRef{0, 0, TextureTransform{{0.1, 0.2}, Angle.fromDegrees(90), {2, 3}}})
        .setTexture(.MetallicRoughness, TextureRef{texture: 0, texCoord: 1})
        .setTexture(.Occlusion, TextureRef{texture: 0})
        .setTexture(.Normal, TextureRef{texture: 0})
        .setTexture(.Emissive, TextureRef{texture: 1})
        .setTexture(.Clearcoat, TextureRef{texture: 2})
        .clearcoat.factor = 0.8
    }

    scene.materials.add(wood)
    let writer  = writeScene(scene)
    let layer   = ref writer.layer
    let path    = "/Scene/Materials/Wood"
    let surface = "/Scene/Materials/Wood/Surface"
    requireConnection(layer, path, "outputs:surface", "/Scene/Materials/Wood/Surface.outputs:surface")
    requireConnection(layer, surface, "inputs:diffuseColor", "/Scene/Materials/Wood/BaseColor.outputs:rgb")
    requireConnection(layer, surface, "inputs:opacity", "/Scene/Materials/Wood/BaseColor.outputs:a")
    requireConnection(layer, surface, "inputs:metallic", "/Scene/Materials/Wood/MetallicRoughness.outputs:b")
    requireConnection(layer, surface, "inputs:roughness", "/Scene/Materials/Wood/MetallicRoughness.outputs:g")
    requireConnection(layer, surface, "inputs:occlusion", "/Scene/Materials/Wood/Occlusion.outputs:r")
    requireConnection(layer, surface, "inputs:normal", "/Scene/Materials/Wood/Normal.outputs:rgb")
    requireInput(layer, surface, "inputs:opacityThreshold", [0.4])
    requireInput(layer, surface, "inputs:clearcoat", [0.8])

    let base = "/Scene/Materials/Wood/BaseColor"
    requireInput(layer, base, "inputs:scale", [1, 0.5, 0.25, 0.75])
    Swag.require(propertyAt(layer, base, "inputs:file").value.text() == "./textures/wood.png")
    Swag.require(propertyAt(layer, base, "inputs:sourceColorSpace").value.text() == "sRGB")
    Swag.require(propertyAt(layer, base, "inputs:wrapS").value.text() == "clamp")
    Swag.require(propertyAt(layer, base, "inputs:wrapT").value.text() == "mirror")
    requireConnection(layer, base, "inputs:st", "/Scene/Materials/Wood/BaseColorTransform.outputs:result")
    requireInput(layer, "/Scene/Materials/Wood/BaseColorTransform", "inputs:rotation", [90])
    requireInput(layer, "/Scene/Materials/Wood/BaseColorTransform", "inputs:translation", [3.1, 0.8])
    requireConnection(layer, "/Scene/Materials/Wood/MetallicRoughness", "inputs:st", "/Scene/Materials/Wood/TexCoord_st1.outputs:result")
    requireInput(layer, "/Scene/Materials/Wood/MetallicRoughness", "inputs:scale", [1, 0.5, 0.25, 1])
    requireInput(layer, "/Scene/Materials/Wood/Occlusion", "inputs:scale", [0.5, 0.5, 0.5, 1])
    requireInput(layer, "/Scene/Materials/Wood/Occlusion", "inputs:bias", [0.5, 0.5, 0.5, 0])
    requireInput(layer, "/Scene/Materials/Wood/Normal", "inputs:bias", [-1, -1, -1, 0])
    Swag.require(propertyAt(layer, "/Scene/Materials/Wood/Normal", "inputs:sourceColorSpace").value.text() == "raw")
    Swag.require(propertyAt(layer, "/Scene/Materials/Wood/Emissive", "inputs:file").value.text() == "./textures/wood_1.exr")
    requireInput(layer, "/Scene/Materials/Wood/Emissive", "inputs:scale", [2, 2, 1, 1])

    // Each image is encoded once, and keeps its pixels.
    Swag.require(writer.textures.count == 2)
    let decoded = expect Pixel.Image.decode(writer.textures[0].bytes.toSlice())
    Swag.require(decoded.width == 1 and decoded.pixelColor(0, 0).r == 255 and decoded.pixelColor(0, 0).g == 0)
}

// The transform of texture coordinates written for flipped ones reads the same texel.
#test
{
    var scene: Scene
    let white: [3] u8 = [255, 255, 255]
    scene.images.add(Pixel.Image.create(1, 1, .RGB8, white))
    scene.textures.add(Texture{image: 0})
    let transform = TextureTransform{{0.3, -0.2}, Angle.fromDegrees(35), {2, 0.5}}
    var material: Material
    material.setTexture(.BaseColor, TextureRef{0, 0, transform})
    scene.materials.add(material)

    let writer      = writeScene(scene)
    let path        = "/Scene/Materials/Material/BaseColorTransform"
    let angle       = Angle.fromDegrees(cast(f32, propertyAt(writer.layer, path, "inputs:rotation").value.number(0)))
    let scale       = propertyAt(writer.layer, path, "inputs:scale").value.floats()
    let translation = propertyAt(writer.layer, path, "inputs:translation").value.floats()
    for texCoord in [Vector2{0, 0}, Vector2{1, 0}, Vector2{0.25, 0.75}]
    {
        // `UsdTransform2d` scales, turns counter-clockwise, then translates.
        let x        = texCoord.x * scale[0]
        let y        = (1 - texCoord.y) * scale[1]
        let u        = x * angle.cos() - y * angle.sin() + translation[0]
        let v        = x * angle.sin() + y * angle.cos() + translation[1]
        let expected = transform.apply(texCoord)
        Swag.require(Math.isEqualEpsilon(u, expected.x, 1e-5) and Math.isEqualEpsilon(1 - v, expected.y, 1e-5))
    }
}

// Looks without a direct counterpart: unlit, transmission, and vertex colors.
#test
{
    var scene: Scene
    scene.materials.add(Material{name: "Flat", unlit: true, baseColor: {0.5, 0.25, 1, 1}})
    scene.materials.add(Material{name: "Glass", transmission: 0.75, metallic: 0})
    scene.materials.add(Material{name: "Scan"})
    scene.meshes.add(squareMesh("Scan", 2))
    scene.meshes[0].primitives[0].colors.add([Vector4{1, 0, 0, 1}, Vector4{0, 1, 0, 1}, Vector4{0, 0, 1, 1}, Vector4{1, 1, 1, 1}])
    discard addNode(ref scene, Usd.NoNode, Node{mesh: 0})

    let writer = writeScene(scene)
    let layer  = ref writer.layer
    requireInput(layer, "/Scene/Materials/Flat/Surface", "inputs:diffuseColor", [0, 0, 0])
    requireInput(layer, "/Scene/Materials/Flat/Surface", "inputs:emissiveColor", [0.5, 0.25, 1])
    requireInput(layer, "/Scene/Materials/Glass/Surface", "inputs:opacity", [0.25])
    requireConnection(layer, "/Scene/Materials/Scan/Surface", "inputs:diffuseColor", "/Scene/Materials/Scan/VertexColor.outputs:result")
    Swag.require(primAt(layer, "/Scene/Node/Scan").property("primvars:displayOpacity") == null)
}

func sampler(interpolation: Interpolation, components: u32, times, values: [..] const f32)->AnimationSampler
{
    var result: #returntype
    result.interpolation = interpolation
    result.components    = components
    result.times.add(times)
    result.values.add(values)
    return result
}

// Keyframes become time samples: linear ones as they are, steps held, splines sampled.
#test
{
    var scene: Scene
    discard addNode(ref scene, Usd.NoNode, Node{name: "Ball", scale: {3, 3, 3}})
    var clip: Animation
    clip.samplers.add(sampler(.Linear, 3, [0, 1], [0, 0, 0, 4, 0, 0]))
    clip.samplers.add(sampler(.Step, 3, [0, 1, 2], [1, 1, 1, 2, 2, 2, 2, 2, 2]))
    clip.samplers.add(sampler(.CubicSpline, 4, [0, 0.4], [0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0]))
    clip.channels.add(AnimationChannel{0, .Translation, 0})
    clip.channels.add(AnimationChannel{0, .Scale, 1})
    clip.channels.add(AnimationChannel{0, .Rotation, 2})
    scene.animations.add(clip)

    let writer = writeScene(scene, {timeCodesPerSecond: 10})
    let layer  = ref writer.layer
    Swag.require(layer.field("endTimeCode")!.number(0) == 20)
    Swag.require(layer.field("timeCodesPerSecond")!.number(0) == 10)
    requireSamples(propertyAt(layer, "/Scene/Ball", "xformOp:translate"), [0, 10], [0, 0, 0, 4, 0, 0])
    let scale = propertyAt(layer, "/Scene/Ball", "xformOp:scale")
    requireNumbers(scale.value, [3, 3, 3])
    requireSamples(scale, [0, 9.99, 10, 19.99, 20], [1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2])

    let turn = propertyAt(layer, "/Scene/Ball", "xformOp:orient")
    Swag.require(turn.samples.times.count == 5)
    let middle = ref turn.samples.values[2]
    Swag.require(Math.isEqualEpsilon(middle.number(2), Math.sqrt(0.5_f64), 1e-3))
    Swag.require(Math.isEqualEpsilon(middle.number(3), Math.sqrt(0.5_f64), 1e-3))

    // Without a clip, nothing moves.
    let still = writeScene(scene, {animation: NoAnimation})
    Swag.require(still.layer.field("endTimeCode") == null)
    Swag.require(propertyAt(still.layer, "/Scene/Ball", "xformOp:scale").samples.times.isEmpty())
}

// Builds an arm of two joints under an animated armature, whose joints the skin lists child first.
func armScene()->Scene
{
    var result: #returntype
    let armature = addNode(ref result, Usd.NoNode, Node{name: "Armature", translation: {0, 1, 0}})
    let upper    = addNode(ref result, armature, Node{name: "Bone", translation: {1, 0, 0}})
    let lower    = addNode(ref result, upper, Node{name: "Bone", translation: {1, 0, 0}})
    discard addNode(ref result, Usd.NoNode, Node{name: "Body", mesh: 0, skin: 0, translation: {9, 9, 9}})

    var influences: SkinInfluences
    for _ in 4
    {
        influences.joints.add([0_u16, 1, 0, 0])
        influences.weights.add(Vector4{0.25, 0.75, 0, 0})
    }

    result.meshes.add(squareMesh("Body"))
    result.meshes[0].primitives[0].influences.add(influences)
    var skin: Skin
    skin.name = "Arm"
    skin.joints.add([lower, upper])
    skin.inverseBindMatrices.add(Matrix4x4.createTranslation({-2, -1, 0}))
    skin.inverseBindMatrices.add(Matrix4x4.createTranslation({-1, -1, 0}))
    result.skins.add(skin)

    var clip: Animation
    clip.samplers.add(sampler(.Linear, 3, [0, 1], [0, 1, 0, 0, 5, 0]))
    clip.samplers.add(sampler(.Linear, 4, [0, 2], [0, 0, 0, 1, 0, 0, 1, 0]))
    clip.channels.add(AnimationChannel{armature, .Translation, 0})
    clip.channels.add(AnimationChannel{lower, .Rotation, 1})
    result.animations.add(clip)
    return result
}

// A skin becomes a skeleton with the ancestors of its joints, parents first.
#test
{
    let scene  = armScene()
    let writer = writeScene(scene, {timeCodesPerSecond: 10})
    let layer  = ref writer.layer

    // The joints place nothing else, so they have no prims of their own.
    Swag.require(primAt(layer, "/Scene").children.count == 1)
    Swag.require(primAt(layer, "/Scene/Arm").typeName == "SkelRoot")
    requireConnection(layer, "/Scene/Arm", "skel:skeleton", "/Scene/Arm/Skeleton")

    let joints = ref propertyAt(layer, "/Scene/Arm/Skeleton", "joints").value
    Swag.require(joints.strings.count == 3)
    Swag.require(joints.strings[0] == "Armature")
    Swag.require(joints.strings[1] == "Armature/Bone")
    Swag.require(joints.strings[2] == "Armature/Bone/Bone")
    let binds = ref propertyAt(layer, "/Scene/Arm/Skeleton", "bindTransforms").value
    Swag.require(binds.number(16 + 12) == 1 and binds.number(32 + 12) == 2 and binds.number(32 + 13) == 1)
    let rests = ref propertyAt(layer, "/Scene/Arm/Skeleton", "restTransforms").value
    Swag.require(rests.number(13) == 1 and rests.number(32 + 12) == 1 and rests.number(32 + 13) == 0)

    let indices = propertyAt(layer, "/Scene/Arm/Body", "primvars:skel:jointIndices")
    requireNumbers(indices.value, [2, 1, 2, 2, 2, 1, 2, 2, 2, 1, 2, 2, 2, 1, 2, 2])
    Swag.require(Usd.findField(indices.metadata.toSlice(), "elementSize")!.number(0) == 4)

    requireConnection(layer, "/Scene/Arm/Skeleton", "skel:animationSource", "/Scene/Arm/Animation")
    let moved = ref propertyAt(layer, "/Scene/Arm/Animation", "joints").value
    Swag.require(moved.strings.count == 2 and moved.strings[1] == "Armature/Bone/Bone")
    requireSamples(propertyAt(layer, "/Scene/Arm/Animation", "translations"), [0, 10], [0, 1, 0, 1, 0, 0, 0, 5, 0, 1, 0, 0])
    requireSamples(propertyAt(layer, "/Scene/Arm/Animation", "rotations"), [0, 20], [0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 1, 0])
    requireInput(layer, "/Scene/Arm/Animation", "scales", [1, 1, 1, 1, 1, 1])
}

// A joint that carries a mesh keeps its prim, and so do its ancestors.
#test
{
    var scene = armScene()
    scene.meshes.add(squareMesh("Sword"))
    discard addNode(ref scene, 2, Node{name: "Hand", mesh: 1})
    let writer = writeScene(scene)
    Swag.require(primAt(writer.layer, "/Scene/Armature/Bone/Bone/Hand/Sword").typeName == "Mesh")
}

func morphScene()->Scene
{
    var result: #returntype
    result.meshes.add(squareMesh("Face"))
    for target in 2
    {
        var offsets: MorphTarget
        for _ in 4
        {
            offsets.positions.add({0, 0, cast(f32, target + 1)})
        }

        result.meshes[0].primitives[0].targets.add(offsets)
    }

    result.meshes[0].weights.add([0.5, 0])
    var clip: Animation
    clip.samplers.add(sampler(.Linear, 2, [0, 1], [0, 1, 1, 0]))
    clip.channels.add(AnimationChannel{0, .Weights, 0})
    result.animations.add(clip)
    discard addNode(ref result, Usd.NoNode, Node{name: "Head", mesh: 0})
    return result
}

// Morph targets become blend shapes, weighted by the animation of a skeleton that never moves.
#test
{
    let writer = writeScene(morphScene(), {timeCodesPerSecond: 10})
    let layer  = ref writer.layer
    let mesh   = "/Scene/Head/Face/Face"
    Swag.require(primAt(layer, "/Scene/Head/Face").typeName == "SkelRoot")
    let shapes = ref propertyAt(layer, mesh, "skel:blendShapes").value
    Swag.require(shapes.strings.count == 2 and shapes.strings[1] == "target_1")
    Swag.require(propertyAt(layer, mesh, "skel:blendShapeTargets").targets.explicit[1] == "/Scene/Head/Face/Face/target_1")
    requireInput(layer, "/Scene/Head/Face/Face/target_1", "offsets", [0, 0, 2, 0, 0, 2, 0, 0, 2, 0, 0, 2])
    let weights = propertyAt(layer, "/Scene/Head/Face/Animation", "blendShapeWeights")
    requireNumbers(weights.value, [0.5, 0])
    requireSamples(weights, [0, 10], [0, 1, 1, 0])
}

// Two heads share one geometry, each with its own weights.
#test
{
    var scene  = morphScene()
    var second = Node{name: "Twin", mesh: 0}
    second.weights.add([0, 1])
    discard addNode(ref scene, Usd.NoNode, second)
    let writer = writeScene(scene)
    Swag.require(primAt(writer.layer, "/Scene/Prototypes/Face/Face").children.count == 2)
    requireInput(writer.layer, "/Scene/Twin/Face/Animation", "blendShapeWeights", [0, 1])
    let use = primAt(writer.layer, "/Scene/Twin/Face/Face")
    Swag.require(use.references.prepended.count == 1 and use.field("instanceable") == null)
}

// Scenes with dangling indices or inconsistent arrays are refused.
#test
{
    var scene: Scene
    scene.meshes.add(squareMesh("Box"))
    discard addNode(ref scene, Usd.NoNode, Node{mesh: 0})

    scope
    {
        var broken = scene
        broken.nodes[0].mesh = 7
        requireFailure(broken, "missing mesh")
    }

    scope
    {
        var broken = scene
        broken.nodes[0].children.add(0)
        requireFailure(broken, "reaches node 0 twice")
    }

    scope
    {
        var broken = scene
        broken.roots.add(12)
        requireFailure(broken, "missing node 12")
    }

    scope
    {
        var broken = scene
        broken.meshes[0].primitives[0].indices[2] = 4
        requireFailure(broken, "missing vertex 4")
    }

    scope
    {
        var broken = scene
        discard broken.meshes[0].primitives[0].indices.popBack()
        requireFailure(broken, "incomplete triangle")
    }

    scope
    {
        var broken = scene
        discard broken.meshes[0].primitives[0].normals.popBack()
        requireFailure(broken, "one value per vertex")
    }

    scope
    {
        var broken = scene
        broken.meshes[0].primitives[0].material = 0
        requireFailure(broken, "missing material 0")
    }

    scope
    {
        var broken = scene
        broken.meshes[0].primitives[0].deferred.ranges.add(GeometryRange{})
        requireFailure(broken, "deferMeshBuffers")
    }

    scope
    {
        var broken = armScene()
        broken.meshes[0].primitives[0].influences[0].joints[3] = 2
        requireFailure(broken, "missing joint 2")
    }

    scope
    {
        var broken = armScene()
        broken.animations[0].samplers[0].times[1] = 0
        requireFailure(broken, "do not increase")
    }

    scope
    {
        var broken = armScene()
        discard broken.animations[0].samplers[0].values.popBack()
        requireFailure(broken, "has 5 values")
    }

    scope
    {
        var broken = armScene()
        broken.skins[0].inverseBindMatrices[0] = Matrix4x4.createScale({1, 0, 1})
        requireFailure(broken, "has no inverse")
    }

    requireFailure(scene, "missing animation 3", {animation: 3})
    requireFailure(scene, "must be positive", {metersPerUnit: 0})
}

// A chain of nodes deeper than readers accept is refused, without recursion.
#test
{
    var scene: Scene
    var parent = Usd.NoNode
    for _ in 1000
    {
        parent = addNode(ref scene, parent, Node{})
    }

    requireFailure(scene, "deeper than")
}

// An image left in its file is copied from its range when viewers read its format.
#test
{
    let pixels: [4] u8 = [10, 20, 30, 255]
    let image          = Pixel.Image.create(1, 1, .RGBA8, pixels)
    let png            = expect image.encodeToBytes(".png")
    let bitmap         = expect image.encodeToBytes(".bmp")
    let directory      = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-usd-export-%", Guid128.random()))
    expect Directory.create(directory)
    defer { discard catch Directory.delete(directory, recurse: true) }

    let path = Path.combine(directory, "images.bin")
    var bytes: Array!{u8}
    bytes.add([1_u8, 2, 3])
    bytes.add(png.toSlice())
    bytes.add(bitmap.toSlice())
    discard expect File.writeAllBytes(path, bytes.toSlice())

    var scene: Scene
    scene.images.resize(2)
    scene.imageFiles.add(ImageFile{path: path, offset: 3, size: png.count, name: "a"})
    scene.imageFiles.add(ImageFile{path: path, offset: 3 + png.count, size: bitmap.count, name: "b"})
    scene.textures.add(Texture{image: 0})
    scene.textures.add(Texture{image: 1})
    var material: Material
    material.setTexture(.BaseColor, TextureRef{texture: 0})
    material.setTexture(.Normal, TextureRef{texture: 1})
    scene.materials.add(material)

    let writer = writeScene(scene)
    Swag.require(writer.textures.count == 2)
    Swag.require(writer.textures[0].path == "textures/a.png")
    Swag.require(writer.textures[0].bytes.toSlice() == png.toSlice())
    let decoded = expect Pixel.Image.decode(writer.textures[1].bytes.toSlice())
    Swag.require(writer.textures[1].path == "textures/b.png" and decoded.pixelColor(0, 0).b == 30)

    scene.imageFiles[1].size += 1
    requireFailure(scene, "is shorter")
}

// Builds a textured square lit and seen, whose node turns.
func showScene()->Scene
{
    var result: #returntype
    let pixels: [8] u8 = [255, 0, 0, 255, 0, 255, 0, 255]
    result.images.add(Pixel.Image.create(2, 1, .RGBA8, pixels))
    result.textures.add(Texture{name: "wood", image: 0})
    var material = Material{name: "Wood"}
    material.setTexture(.BaseColor, TextureRef{texture: 0})
    result.materials.add(material)
    result.meshes.add(squareMesh("Box", 0))
    discard addNode(ref result, Usd.NoNode, Node{name: "Box", mesh: 0})
    return result
}

// Saves a file in every format, with its textures, over the ones already there.
#test
{
    let directory = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-usd-save-%", Guid128.random()))
    expect Directory.create(directory)
    defer { discard catch Directory.delete(directory, recurse: true) }

    let scene = showScene()
    for name in ["box.usda", "box.usdc", "box.USD", "box.usdz", "box.usda"]
    {
        expect Usd.save(scene, Path.combine(directory, name))
        Swag.require(File.exists(Path.combine(directory, name)))
    }

    let texture = expect Pixel.Image.load(Path.combine(directory, "box_textures", "wood.png"))
    Swag.require(texture.width == 2 and texture.pixelColor(1, 0).g == 255)
    let text = expect File.readAllText(Path.combine(directory, "box.usda"))
    Swag.require(text.startsWith("#usda 1.0") and text.contains("@./box_textures/wood.png@"))

    // Neither a temporary file nor a refused scene leaves a trace.
    Swag.require((expect Directory.enumerateFiles(directory, recurse: true)).count == 5)
    var broken = scene
    broken.nodes[0].mesh = 4
    var error: Swag.Error
    catch Usd.save(broken, Path.combine(directory, "broken.usda")) into error
    Swag.require(not error.isEmpty())
    catch Usd.save(scene, Path.combine(directory, "box.obj")) into error
    Swag.require(Utf8.contains(Errors.message(error.value()), "extension"))
    Swag.require((expect Directory.enumerateFiles(directory, recurse: true)).count == 5)
}

// Bytes in memory hold textures only as a package.
#test
{
    let scene = showScene()
    var error: Swag.Error
    discard catch Usd.encode(scene, .Text) into error
    Swag.require(Utf8.contains(Errors.message(error.value()), "cannot hold the 1 textures"))

    let package = expect Usd.encode(scene, .Package)
    Swag.require(Usd.isPackage(package.toSlice()))
    Swag.require(Usd.isCrate((expect Usd.encode(armScene(), .Crate)).toSlice()))
    Swag.require(Usd.isText((expect Usd.encode(morphScene(), .Text)).toSlice()))
}
