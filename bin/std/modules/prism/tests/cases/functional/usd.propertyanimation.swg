#global private

using Core, Core.Math

func channelOf(scene: *const Scene, target: u32, path: AnimationPath, slot: TextureSlot = .BaseColor)->maybe *const AnimationSampler
{
    for ref clip in scene.animations
    {
        for ref channel in clip.channels
        {
            if channel.target == target and channel.path == path and channel.slot == slot
            {
                return ref clip.samplers[channel.sampler]
            }
        }
    }

    return null
}

// Returns the numbers of a property at `time`: those of its channel, else those of the scene.
func numbersAt(scene: *Scene, target: u32, path: AnimationPath, time: f32, slot: TextureSlot = .BaseColor)->[4] f32
{
    var result: #returntype
    let count = path.components()
    if let sampler = channelOf(scene, target, path, slot)
    {
        Swag.require(sampler.components == count and sampler.values.count == sampler.times.count * count)
        sampleValues(sampler, time, result[0 until count])
        return result
    }

    var numbers: [*] f32
    switch path.target()
    {
    case .Light:  numbers = lightNumbers(ref scene.lights[target], path)
    case .Camera: numbers = cameraNumbers(ref scene.cameras[target], path)
    default:      numbers = materialNumbers(ref scene.materials[target], path, slot)
    }

    for index in count
    {
        result[index] = numbers[index]
    }

    return result
}

func requireClose(actual, expected: f32, tolerance = 5e-3_f32)
{
    Swag.require(Math.abs(actual - expected) <= Math.max(Math.abs(expected), 1e-3) * tolerance)
}

func requireAt(scene: *Scene, target: u32, path: AnimationPath, time: f32, expected: [..] const f32, slot: TextureSlot = .BaseColor)
{
    let numbers = numbersAt(scene, target, path, time, slot)
    for value, index in expected
    {
        requireClose(numbers[index], value)
    }
}

func ignores(scene: *const Scene, feature: string)->bool
{
    for known in scene.ignoredExtensions where deref known == feature
    {
        return true
    }

    return false
}

const Seconds = "metersPerUnit = 1\nstartTimeCode = 24\ntimeCodesPerSecond = 24"

// The channels of a light hold photometric values: what is in proportion to an attribute keeps its
// samples, and what bends follows the conversion between them.
#test
{
    const Pi = Math.ConstF32.Pi
    var scene = expect sceneOfUsda("""
        def RectLight "Panel"
        {
            float inputs:intensity.timeSamples = { 24: 100, 48: 300 }
            color3f inputs:color.timeSamples = { 24: (1, 0, 0), 36: (0, 1, 0) }
            float inputs:width = 2
        }
        def SphereLight "Bulb"
        {
            float inputs:intensity = 10
            float inputs:exposure.timeSamples = { 24: 0, 72: 6 }
            float inputs:radius = 1
        }
        def SphereLight "Ball"
        {
            float inputs:intensity = 10
            float inputs:radius.timeSamples = { 24: 0, 72: 2 }
        }
        def DistantLight "Sun"
        {
            float inputs:intensity = 1000
            float inputs:angle.timeSamples = { 24: 1, 48: 3 }
        }""", Seconds)
    Swag.require(scene.animations.count == 1 and scene.lights.count == 4 and scene.ignoredExtensions.isEmpty())
    let flicker = unwrap channelOf(ref scene, 0, .LightIntensity)
    Swag.require(flicker.interpolation == .Linear and flicker.times.count == 3)
    Swag.require(flicker.times[0] == 0 and flicker.times[1] == 0.5 and flicker.times[2] == 1)
    Swag.require(flicker.values[0] == 100 and flicker.values[1] == 200 and flicker.values[2] == 300)
    Swag.require(scene.lights[0].intensity == 100 and channelOf(ref scene, 0, .LightWidth) == null)
    requireAt(ref scene, 0, .LightColor, 0.25, [0.5, 0.5, 0])
    requireAt(ref scene, 0, .LightColor, 1, [0, 1, 0])

    // Doubling the light bends the line, and the keyframes stay far under one per frame.
    let exposed = unwrap channelOf(ref scene, 1, .LightIntensity)
    Swag.require(exposed.times.count > 8 and exposed.times.count < 40)
    Swag.require(channelOf(ref scene, 1, .LightRadius) == null)
    for step in 21
    {
        let time = cast(f32, step) * 0.1
        requireAt(ref scene, 1, .LightIntensity, time, [10 * Pi * Math.pow(2_f32, 3 * time)])
        requireAt(ref scene, 2, .LightRadius, time, [time])
        if step > 5
        {
            requireAt(ref scene, 2, .LightIntensity, time, [10 * Pi * time * time])
        }
    }

    Swag.require(scene.lights[2].kind == .Point and scene.lights[2].intensity == 0)
    for step in 11
    {
        let time   = cast(f32, step) * 0.1
        let radius = Math.toRadians(0.5 + time)
        requireAt(ref scene, 3, .AngularDiameter, time, [2 * radius])
        requireAt(ref scene, 3, .LightIntensity, time, [1000 * Pi * Math.sin(radius) * Math.sin(radius)])
    }
}

// Values that hold in USD hold in the scene, a repeated value gives no channel, and samples that a
// clip cannot take are dropped.
#test
{
    var scene = expect sceneOfUsda("""
        def RectLight "Switch"
        {
            float inputs:intensity = 8
            float inputs:width = 4
            bool inputs:normalize.timeSamples = { 24: 0, 48: 1, 72: 0 }
        }
        def RectLight "Both"
        {
            float inputs:intensity.timeSamples = { 24: 8, 72: 16 }
            float inputs:width = 4
            bool inputs:normalize.timeSamples = { 24: 0, 48: 1 }
        }
        def RectLight "Still"
        {
            float inputs:intensity.timeSamples = { 24: 5, 48: 5, 72: 5 }
            color3f inputs:color.timeSamples = { 24: (1, 1, 1) }
        }
        def RectLight "Wild"
        {
            float inputs:intensity.timeSamples = { 24: 1, 24.000000001: 2, 48: None, 72: 1e38 }
            float inputs:exposure.timeSamples = { 24: 0, 72: 1e30 }
        }""", Seconds)
    let held  = unwrap channelOf(ref scene, 0, .LightIntensity)
    Swag.require(held.interpolation == .Step and held.times.count == 3)
    requireAt(ref scene, 0, .LightIntensity, 0.99, [8])
    requireAt(ref scene, 0, .LightIntensity, 1.5, [2])

    let mixed = unwrap channelOf(ref scene, 1, .LightIntensity)
    Swag.require(mixed.interpolation == .Linear and mixed.times.count == 4)
    requireAt(ref scene, 1, .LightIntensity, 0.5, [10])
    requireAt(ref scene, 1, .LightIntensity, 0.99, [12])
    requireAt(ref scene, 1, .LightIntensity, 1.5, [3.5])

    Swag.require(channelOf(ref scene, 2, .LightIntensity) == null and scene.lights[2].intensity == 5)
    for sampler in scene.animations[0].samplers
    {
        for value in sampler.values
        {
            Swag.require(Math.isFinite(value))
        }

        for key in 1 until sampler.times.count
        {
            Swag.require(sampler.times[key] > sampler.times[key - 1])
        }
    }

    // A stage that only repeats its values has no clip.
    let still = expect sceneOfUsda("def SphereLight \"A\" { float inputs:radius.timeSamples = { 0: 1, 1: 1 } }\ndef Camera \"B\" { float focalLength.timeSamples = { 0: 30, 9: 30 } }")
    Swag.require(still.animations.isEmpty())
}

// A cone that shows from the start is animated; one that appears later changes the kind of the
// light, which a scene cannot do.
#test
{
    var scene = expect sceneOfUsda("""
        def SphereLight "Spot"
        {
            float inputs:shaping:cone:angle.timeSamples = { 24: 20, 48: 40, 72: 120 }
            float inputs:shaping:cone:softness = 0.5
        }
        def SphereLight "Late"
        {
            float inputs:shaping:cone:angle.timeSamples = { 24: 180, 48: 30 }
        }""", Seconds)
    Swag.require(scene.lights[0].kind == .Spot and scene.lights[1].kind == .Point)
    requireAt(ref scene, 0, .OuterConeAngle, 0.5, [Math.toRadians(30_f32)])
    requireAt(ref scene, 0, .InnerConeAngle, 0.5, [Math.toRadians(15_f32)])
    requireAt(ref scene, 0, .OuterConeAngle, 2, [Math.toRadians(90_f32)])
    Swag.require(channelOf(ref scene, 0, .LightIntensity) == null)
    Swag.require(channelOf(ref scene, 1, .OuterConeAngle) == null)
    Swag.require(ignores(ref scene, "UsdLuxShapingAPI.shaping:cone:angle.timeSamples"))
}

// The lens of a camera becomes a field of view, and its distances meters.
#test
{
    var scene = expect sceneOfUsda("""
        def Camera "Zoom"
        {
            float focalLength.timeSamples = { 0: 10, 20: 50 }
            float horizontalAperture = 40
            float verticalAperture = 20
            float2 clippingRange.timeSamples = { 0: (10, 1000), 20: (20, 3000) }
        }
        def Camera "Plan"
        {
            token projection.timeSamples = { 0: "orthographic", 20: "perspective" }
            float horizontalAperture.timeSamples = { 0: 400, 20: 800 }
            float verticalAperture = 200
        }""", "metersPerUnit = 0.1\ntimeCodesPerSecond = 10")
    for step in 21
    {
        let time = cast(f32, step) * 0.1
        requireAt(ref scene, 0, .VerticalFov, time, [2 * Math.atan(10 / (10 + 20 * time))])
        requireAt(ref scene, 0, .NearPlane, time, [1 + 0.5 * time])
        requireAt(ref scene, 0, .FarPlane, time, [100 + 100 * time])
        requireAt(ref scene, 1, .XMagnify, time, [2 + time])
    }

    Swag.require(channelOf(ref scene, 0, .CameraAspect) == null and channelOf(ref scene, 1, .YMagnify) == null)
    Swag.require(scene.cameras[1].kind == .Orthographic)
    Swag.require(ignores(ref scene, "UsdGeomCamera.projection.timeSamples"))
}

// The instances of a light share its keyframes, except one of another size. The clip also holds
// the motion of the nodes.
#test
{
    var scene = expect sceneOfUsda("""
        class Xform "Lamp"
        {
            def SphereLight "Bulb"
            {
                float inputs:radius.timeSamples = { 0: 1, 24: 2 }
            }
        }
        def Xform "A" ( instanceable = true
                        prepend references = </Lamp> )
        {
            double3 xformOp:translate.timeSamples = { 0: (0, 0, 0), 24: (1, 0, 0) }
            uniform token[] xformOpOrder = ["xformOp:translate"]
        }
        def Xform "B" ( instanceable = true
                        prepend references = </Lamp> )
        {
        }
        def Xform "C" ( instanceable = true
                        prepend references = </Lamp> )
        {
            double3 xformOp:scale = (3, 3, 3)
            uniform token[] xformOpOrder = ["xformOp:scale"]
        }""")
    Swag.require(scene.lights.count == 3 and scene.animations.count == 1)
    Swag.require(scene.animations[0].channels.count == 7 and scene.animations[0].samplers.count == 5)
    Swag.require(channelOf(ref scene, 0, .LightRadius) == channelOf(ref scene, 1, .LightRadius))
    requireAt(ref scene, 0, .LightRadius, 0.5, [1.5])
    requireAt(ref scene, 2, .LightRadius, 0.5, [4.5])
}

// Constant inputs of a surface animate the factors of a material, whose layers and transparency
// are there from the start.
#test
{
    const Look   = """
        def Material "Look"
        {
            token outputs:surface.connect = </Look/S.outputs:surface>
            color3f inputs:tint.timeSamples = { 0: (1, 0, 0), 24: (0, 0, 1) }
            def Shader "S"
            {
                uniform token info:id = "UsdPreviewSurface"
                color3f inputs:diffuseColor.connect = </Look.inputs:tint>
                float inputs:opacity.timeSamples = { 0: 1, 24: 0.5 }
                float inputs:roughness.timeSamples = { 0: 0.2, 12: 0.8, 24: 0.4 }
                float inputs:metallic.timeSamples = { 0: 1, 24: 1 }
                color3f inputs:emissiveColor.timeSamples = { 0: (0, 0, 0), 24: (4, 2, 0) }
                float inputs:clearcoat.timeSamples = { 0: 0, 24: 1 }
                float inputs:clearcoatRoughness = 0.3
                float inputs:ior.timeSamples = { 0: 1.5, 24: 2 }
                float inputs:occlusion.timeSamples = { 0: 1, 24: 0 }
                token outputs:surface
            }
        }
        """
    const Shapes = """
        def Cube "A" ( prepend apiSchemas = ["MaterialBindingAPI"] )
        {
            rel material:binding = </Look>
        }
        def Cube "B" ( prepend apiSchemas = ["MaterialBindingAPI"] )
        {
            uniform bool doubleSided = 1
            rel material:binding = </Look>
        }
        """
    var scene = expect sceneOfUsda(Format.toString("%\n%", Look, Shapes))
    Swag.require(scene.materials.count == 2 and scene.animations.count == 1)
    Swag.require(channelOf(ref scene, 0, .Roughness) == channelOf(ref scene, 1, .Roughness))
    for index in 2_u32
    {
        let material = ref scene.materials[index]
        Swag.require(material.alphaMode == .Blend and material.metallic == 1)
        requireClose(material.clearcoat.roughness, 0.3)
        Swag.require(material.emissive == Vector3.Zero and material.emissiveStrength == 4)
        requireAt(ref scene, index, .BaseColor, 0.5, [0.5, 0, 0.5, 0.75])
        requireAt(ref scene, index, .Roughness, 0.25, [0.5])
        requireAt(ref scene, index, .Emissive, 0.5, [0.5, 0.25, 0])
        requireAt(ref scene, index, .Clearcoat, 0.5, [0.5])
        requireAt(ref scene, index, .Ior, 1, [2])
        Swag.require(channelOf(ref scene, index, .Metallic) == null and channelOf(ref scene, index, .EmissiveStrength) == null)
    }

    Swag.require(channelOf(ref scene, 0, .Roughness)!.times.count == 3)
    Swag.require(scene.ignoredExtensions.count == 1 and ignores(ref scene, "UsdPreviewSurface.occlusion.timeSamples"))
}

// Factors and coordinates of a texture are animated without touching its image. What would alter
// its texels or turn its coordinates is named.
#test
{
    const Text = """
        #usda 1.0
        def Mesh "A" ( prepend apiSchemas = ["MaterialBindingAPI"] )
        {
            rel material:binding = </M>
        }
        def Material "M"
        {
            token outputs:surface.connect = </M/S.outputs:surface>
            def Shader "S"
            {
                uniform token info:id = "UsdPreviewSurface"
                color3f inputs:diffuseColor.connect = </M/Color.outputs:rgb>
                float inputs:roughness.connect = </M/Rough.outputs:g>
                float inputs:metallic.timeSamples = { 0: 0, 24: 1 }
                token outputs:surface
            }
            def Shader "Color"
            {
                uniform token info:id = "UsdUVTexture"
                asset inputs:file = @color.png@
                float2 inputs:st.connect = </M/Place.outputs:result>
                float4 inputs:scale.timeSamples = { 0: (1, 1, 1, 1), 24: (0, 0.5, 1, 1) }
                float3 outputs:rgb
            }
            def Shader "Rough"
            {
                uniform token info:id = "UsdUVTexture"
                asset inputs:file = @packed.png@
                float4 inputs:BIAS = (0, 0, 0, 0)
                float outputs:g
            }
            def Shader "Place"
            {
                uniform token info:id = "UsdTransform2d"
                float2 inputs:translation.timeSamples = { 0: (0, 0), 24: (1, 0.5) }
                float inputs:TURN = 0
                float2 outputs:result
            }
        }
        """

    func sceneOf(text: string)->Scene
    {
        let stage = parseStage(text)
        var source: MemorySource
        source.addImage("color.png", 1, 1, .RGB8, [188_u8, 100_u8, 50_u8])
        source.addImage("packed.png", 1, 1, .RGB8, [10_u8, 20_u8, 30_u8])
        var builder = createBuilder(ref stage, ref source)
        var reader  = Usd.MaterialReader.create(ref builder)
        discard expect reader.materialFor(1)
        builder.publishAnimation()
        return builder.scene
    }

    var scene = sceneOf(Text)
    Swag.require(scene.images.count == 2 and scene.textures.count == 2 and scene.ignoredExtensions.isEmpty())
    Swag.require(scene.animations[0].channels.count == 3)
    requireAt(ref scene, 0, .BaseColor, 0.5, [0.5, 0.75, 1, 1])
    requireAt(ref scene, 0, .Metallic, 0.5, [0.5])
    requireAt(ref scene, 0, .TextureOffset, 0.5, [0.5, -0.25])

    var changed = String.from(Text)
    changed.replace("inputs:BIAS = (0, 0, 0, 0)", "inputs:bias.timeSamples = { 0: (0, 0, 0, 0), 24: (0, 1, 0, 0) }")
    changed.replace("inputs:TURN = 0", "inputs:rotation.timeSamples = { 0: 0, 24: 90 }")
    changed.replace("asset inputs:file = @color.png@", "asset inputs:file.timeSamples = { 0: @color.png@, 24: @packed.png@ }")
    var named = sceneOf(changed)
    Swag.require(named.images.count == 2 and channelOf(ref named, 0, .TextureOffset) == null)
    requireAt(ref named, 0, .Metallic, 0.5, [0.5])
    Swag.require(ignores(ref named, "USD animated input baked into a texture"))
    Swag.require(ignores(ref named, "UsdTransform2d.rotation.timeSamples"))
    Swag.require(ignores(ref named, "UsdShade.inputs:file.timeSamples"))
}

func keyframes(components: u32, times, values: [..] const f32, interpolation: Interpolation = .Linear)->AnimationSampler
{
    var result: #returntype
    result.interpolation = interpolation
    result.components    = components
    result.times.add(times)
    result.values.add(values)
    return result
}

func drive(scene: *Scene, target: u32, path: AnimationPath, sampler: AnimationSampler, slot: TextureSlot = .BaseColor)
{
    if scene.animations.isEmpty()
    {
        scene.animations.add({})
    }

    let clip = ref scene.animations[0]
    clip.channels.add({target, path, cast(u32, clip.samplers.count), slot})
    clip.samplers.add(sampler)
}

func place(scene: *Scene, node: Node)
{
    scene.roots.add(cast(u32, scene.nodes.count))
    scene.nodes.add(node)
}

// Encodes `scene` in every format, and requires each channel to give the same values once read.
func requireSameMotion(scene: *Scene)
{
    for format in [Usd.FileFormat.Text, Usd.FileFormat.Crate, Usd.FileFormat.Package]
    {
        let isTextured = not scene.textures.isEmpty()
        if isTextured and format != .Package
        {
            continue
        }

        let bytes = expect Usd.encode(deref scene, format)
        var importer: Usd.Importer
        let loader:   ISceneImporter = ref importer
        var read  = expect loader.load(bytes.toSlice(), null, {})
        Swag.require(read.animations.count == 1 and read.ignoredExtensions.isEmpty())
        for ref channel in scene.animations[0].channels
        {
            let sampler = ref scene.animations[0].samplers[channel.sampler]
            for step in 41
            {
                let time   = cast(f32, step) * 0.05 + 0.003
                var actual = numbersAt(ref read, channel.target, channel.path, time, channel.slot)
                var wanted: [4] f32
                sampleValues(sampler, time, wanted[0 until sampler.components])
                if channel.path == .Emissive
                {
                    // The strength keeps the peak of the color.
                    let strength = numbersAt(ref read, channel.target, .EmissiveStrength, time)[0]
                    let factor   = numbersAt(scene, channel.target, .EmissiveStrength, time)[0]
                    for index in 3
                    {
                        actual[index] *= strength
                        wanted[index] *= factor
                    }
                }
                else if channel.path == .EmissiveStrength
                {
                    continue
                }

                for index in sampler.components
                {
                    let floor = Math.max(Math.abs(wanted[index]), 0.05)
                    Swag.require(Math.abs(actual[index] - wanted[index]) <= floor * 1e-2)
                }
            }
        }
    }
}

// Lights and cameras move the same way after a round trip, whatever their shape, the scale of
// their node and the interpolation. Their targets are not nodes.
#test
{
    var scene: Scene
    scene.lights.add(Light{name: "Sun", kind: .Directional, intensity: 1000, angularDiameter: Angle.fromDegrees(0.5)})
    scene.lights.add(Light{name: "Bulb", intensity: 100, radius: 0.5})
    scene.lights.add(Light{name: "Dot", intensity: 100})
    scene.lights.add(Light{name: "Spot", kind: .Spot, intensity: 10, innerConeAngle: Angle.fromDegrees(15), outerConeAngle: Angle.fromDegrees(30)})
    scene.lights.add(Light{name: "Tube", kind: .Tube, intensity: 10, radius: 0.1, length: 2})
    scene.lights.add(Light{name: "Panel", kind: .Rect, intensity: 500, width: 2, height: 3})
    scene.lights.add(Light{name: "Round", kind: .Disk, intensity: 500, radius: 2})
    scene.cameras.add(Camera{verticalFov: Angle.fromDegrees(40), aspect: 2, nearPlane: 0.1, farPlane: 50})
    scene.cameras.add(Camera{kind: .Orthographic, xMagnify: 3, yMagnify: 2, nearPlane: 1, farPlane: 10})
    place(ref scene, Node{camera: 0, scale: {0.5, 0.5, 0.5}})
    place(ref scene, Node{camera: 1})
    for light in scene.lights.count
    {
        scene.nodes[0].children.add(cast(u32, scene.nodes.count))
        scene.nodes.add(Node{light: cast(u32, light), scale: {2, 2, 2}})
    }

    let pulse = keyframes(1, [0, 1, 2], [100, 400, 50])
    drive(ref scene, 0, .LightIntensity, pulse)
    drive(ref scene, 0, .AngularDiameter, keyframes(1, [0, 2], [0.01, 0.05]))
    drive(ref scene, 1, .LightColor, keyframes(3, [0, 1, 2], [1, 0, 0, 0, 1, 0, 0, 0, 1], .Step))
    drive(ref scene, 1, .LightRadius, keyframes(1, [0, 2], [0.5, 1]))
    drive(ref scene, 2, .LightRadius, keyframes(1, [0, 2], [0, 1]))
    drive(ref scene, 3, .OuterConeAngle, keyframes(1, [0, 2], [0.5, 1.2]))
    drive(ref scene, 3, .InnerConeAngle, keyframes(1, [0, 2], [0.4, 0.5]))
    drive(ref scene, 4, .LightRadius, keyframes(1, [0, 2], [0.1, 1]))
    drive(ref scene, 4, .LightIntensity, pulse)
    drive(ref scene, 4, .LightLength, keyframes(1, [0, 1], [2, 1]))
    drive(ref scene, 5, .LightWidth, keyframes(1, [0, 2], [0, 0, 0, 0, 4, 0], .CubicSpline))
    drive(ref scene, 5, .LightHeight, keyframes(1, [0.5, 2], [3, 1]))
    drive(ref scene, 6, .LightRadius, keyframes(1, [0, 2], [2, 1]))
    drive(ref scene, 0, .VerticalFov, keyframes(1, [0, 2], [0.4, 1.4]))
    drive(ref scene, 0, .CameraAspect, keyframes(1, [0, 2], [2, 1]))
    drive(ref scene, 0, .FarPlane, keyframes(1, [0, 2], [50, 80]))
    drive(ref scene, 1, .XMagnify, keyframes(1, [0, 2], [3, 6]))
    drive(ref scene, 1, .NearPlane, keyframes(1, [0, 2], [1, 2]))
    requireSameMotion(ref scene)
}

func square(material: u32)->Mesh
{
    var part:      Primitive
    let positions: [3] Vector3 = [{0, 0, 0}, {2, 0, 0}, {0, 1, 0}]
    let texCoords: [3] Vector2 = [{0, 1}, {0.5, 1}, {0, 0.25}]
    part.positions.add(positions)
    part.normals.add([Vector3.UnitZ, Vector3.UnitZ, Vector3.UnitZ])
    part.colors.add([Vector4{1, 0, 0, 1}, Vector4{1, 0, 0, 1}, Vector4{1, 0, 0, 1}])
    part.texCoordSets.resize(1)
    part.texCoordSets[0].add(texCoords)
    part.indices.add([0_u32, 1, 2])
    part.material = material
    var result: #returntype
    result.primitives.add(#move part)
    return result
}

func addMaterial(scene: *Scene, material: Material)->u32
{
    let index = cast(u32, scene.materials.count)
    scene.materials.add(material)
    scene.meshes.add(square(index))
    place(scene, Node{mesh: index})
    return index
}

// The channels of a material become the samples of a preview surface: inputs, or factors of its
// textures and their coordinates.
#test
{
    var scene: Scene
    let plain = addMaterial(ref scene, Material{alphaMode: .Blend, roughness: 0.5, metallic: 0})
    drive(ref scene, plain, .BaseColor, keyframes(4, [0, 2], [1, 1, 1, 1, 0, 0.5, 1, 0.25]))
    drive(ref scene, plain, .Metallic, keyframes(1, [0, 1, 2], [0, 1, 0.5], .Step))
    drive(ref scene, plain, .Roughness, keyframes(1, [0, 2], [0.5, 1]))
    drive(ref scene, plain, .Ior, keyframes(1, [0, 2], [1.5, 2]))
    drive(ref scene, plain, .Emissive, keyframes(3, [0, 2], [0, 0, 0, 1, 0.5, 0]))
    drive(ref scene, plain, .EmissiveStrength, keyframes(1, [0, 2], [1, 10]))
    drive(ref scene, plain, .Clearcoat, keyframes(1, [0, 2], [0, 1]))
    drive(ref scene, plain, .ClearcoatRoughness, keyframes(1, [0, 2], [0, 0.5]))

    let cut = addMaterial(ref scene, Material{baseColor: {1, 1, 1, 0.8}, alphaMode: .Mask, alphaCutoff: 0.5})
    drive(ref scene, cut, .AlphaCutoff, keyframes(1, [0, 2], [0.5, 0.9]))
    requireSameMotion(ref scene)

    // The channels of textures.
    scene.images.add(Pixel.Image.create(1, 1, .RGB8, [188_u8, 100_u8, 50_u8]))
    scene.textures.add({image: 0})
    var material = Material{metallic: 1, roughness: 1, emissive: {1, 1, 1}}
    for slot in [TextureSlot.BaseColor, TextureSlot.MetallicRoughness, TextureSlot.Normal, TextureSlot.Emissive]
    {
        material.setTexture(slot, {texture: 0})
    }

    let textured = addMaterial(ref scene, material)
    scene.animations.clear()
    drive(ref scene, textured, .BaseColor, keyframes(4, [0, 2], [1, 1, 1, 1, 0, 0.5, 1, 1]))
    drive(ref scene, textured, .Roughness, keyframes(1, [0, 2], [1, 0.5]))
    drive(ref scene, textured, .NormalScale, keyframes(1, [0, 2], [1, 0.5]))
    drive(ref scene, textured, .EmissiveStrength, keyframes(1, [0, 2], [1, 3]))
    drive(ref scene, textured, .Emissive, keyframes(3, [0, 2], [1, 1, 1, 0, 1, 1]))
    drive(ref scene, textured, .TextureOffset, keyframes(2, [0, 2], [0, 0, 1, 0.5]))
    drive(ref scene, textured, .TextureScale, keyframes(2, [0, 2], [1, 1, 2, 3]))
    drive(ref scene, textured, .TextureOffset, keyframes(2, [0, 2], [0, 0, -1, 0.5]), .Normal)
    requireSameMotion(ref scene)
}

// The turn of a texture is written, in the degrees and around the corner of USD.
#test
{
    var scene: Scene
    scene.images.add(Pixel.Image.create(1, 1, .RGB8, [188_u8, 100_u8, 50_u8]))
    scene.textures.add({image: 0})
    var material: Material
    material.setTexture(.BaseColor, {texture: 0})
    drive(ref scene, addMaterial(ref scene, material), .TextureRotation, keyframes(1, [0, 1], [0, Math.ConstF32.Pi / 2]))
    var writer = Usd.SceneWriter{scene: ref scene, options: {timeCodesPerSecond: 10}, textureDirectory: "textures"}
    expect writer.write()
    for ref prim in writer.layer.prims where prim.name == "BaseColorTransform"
    {
        let turn = unwrap prim.property("inputs:rotation")
        let move = unwrap prim.property("inputs:translation")
        Swag.require(turn.samples.times.count == 11 and move.samples.times.count == 11)
        Swag.require(prim.property("inputs:scale")!.samples.times.isEmpty())
        requireClose(cast(f32, turn.samples.values[5].number(0)), 45)
        requireClose(cast(f32, move.samples.values[10].number(0)), 1)
        return
    }

    Swag.require(false)
}

// Returns the prim named `name` under the prim of the only material of `layer`.
func shaderNamed(layer: *const Usd.Layer, name: string)->*const Usd.Prim
{
    for ref prim in layer.prims where prim.name == name
    {
        return prim
    }

    Swag.require(false)
    return ref layer.prims[0]
}

// The layers a preview surface lacks move in an OpenPBR surface, also when they start hidden.
#test
{
    var scene: Scene
    let ramp   = keyframes(1, [0, 2], [0, 0.8])
    let velvet = addMaterial(ref scene, {})
    drive(ref scene, velvet, .SheenColor, keyframes(3, [0, 2], [0, 0, 0, 1, 0.5, 0.25]))
    drive(ref scene, velvet, .SheenRoughness, keyframes(1, [0, 1, 2], [0.2, 0.9, 0.4], .Step))

    let bubble = addMaterial(ref scene, Material{metallic: 0})
    drive(ref scene, bubble, .Iridescence, ramp)
    drive(ref scene, bubble, .IridescenceIor, keyframes(1, [0, 2], [1.3, 1.8]))
    drive(ref scene, bubble, .IridescenceThicknessMaximum, keyframes(1, [0, 2], [200, 600]))

    let brushed = addMaterial(ref scene, Material{roughness: 0.4})
    drive(ref scene, brushed, .AnisotropyStrength, keyframes(1, [0, 2], [0.2, 0.8]))
    drive(ref scene, brushed, .AnisotropyRotation, keyframes(1, [0, 2], [0, 1.5]))
    drive(ref scene, brushed, .Roughness, keyframes(1, [0, 2], [0.4, 0.8]))

    var amber = Material{metallic: 0, roughness: 0.1}
    amber.volume = {1, 0.5, {0.9, 0.6, 0.3}}
    let glass = addMaterial(ref scene, amber)
    drive(ref scene, glass, .Transmission, ramp)
    drive(ref scene, glass, .Dispersion, keyframes(1, [0, 2], [0, 3]))
    drive(ref scene, glass, .BaseColor, keyframes(4, [0, 2], [1, 1, 1, 1, 0.5, 0.75, 1, 1]))
    drive(ref scene, glass, .Thickness, keyframes(1, [0, 2], [0, 2]))
    drive(ref scene, glass, .AttenuationDistance, keyframes(1, [0, 2], [0.5, 2]))
    drive(ref scene, glass, .AttenuationColor, keyframes(3, [0, 2], [0.9, 0.6, 0.3, 0.2, 0.6, 1]))

    let leaf = addMaterial(ref scene, Material{metallic: 0})
    drive(ref scene, leaf, .DiffuseTransmission, ramp)
    drive(ref scene, leaf, .DiffuseTransmissionColor, keyframes(3, [0, 2], [1, 1, 1, 0.25, 0.5, 0.1]))

    let tint = addMaterial(ref scene, Material{metallic: 0})
    drive(ref scene, tint, .Specular, keyframes(1, [0, 2], [1, 0.25]))
    drive(ref scene, tint, .SpecularColor, keyframes(3, [0, 2], [1, 1, 1, 1, 0.5, 0.25]))

    let lace = addMaterial(ref scene, Material{baseColor: {1, 1, 1, 0.8}, alphaMode: .Mask, alphaCutoff: 0.5, sheen: {{1, 1, 1}, 0.5}})
    drive(ref scene, lace, .AlphaCutoff, keyframes(1, [0, 2], [0.5, 0.9]))
    drive(ref scene, lace, .EmissiveStrength, keyframes(1, [0, 2], [0, 5]))
    drive(ref scene, lace, .Emissive, keyframes(3, [0, 2], [1, 0.5, 0, 0, 0.5, 1]))
    requireSameMotion(ref scene)
}

// So do the factors and the coordinates of their textures, one of which is black at first.
#test
{
    const Slots = [TextureSlot.BaseColor, .MetallicRoughness, .SheenColor, .SheenRoughness, .Transmission,
                   .Thickness, .Specular, .Iridescence, .IridescenceThickness, .ClearcoatNormal, .Occlusion]
    var scene:  Scene
    let pixels: [8] u8 = [200, 40, 90, 255, 10, 220, 130, 128]
    scene.images.add(Pixel.Image.create(2, 1, .RGBA8, pixels))
    scene.textures.add({image: 0})
    var rich = Material{metallic: 1, roughness: 1}
    rich.clearcoat   = {0.5, 0.25, 1}
    rich.iridescence = {1, 1.4, 200, 600}
    rich.volume      = {thickness: 1}
    for slot in Slots
    {
        rich.setTexture(slot, {texture: 0})
    }

    let target = addMaterial(ref scene, rich)
    let ramp   = keyframes(1, [0, 2], [0, 0.8])
    drive(ref scene, target, .BaseColor, keyframes(4, [0, 2], [1, 1, 1, 1, 0.5, 0.25, 1, 1]))
    drive(ref scene, target, .Roughness, keyframes(1, [0, 2], [1, 0.5]))
    drive(ref scene, target, .SheenColor, keyframes(3, [0, 2], [0, 0, 0, 1, 0.5, 0.25]))
    drive(ref scene, target, .SheenRoughness, keyframes(1, [0, 2], [1, 0.25]))
    drive(ref scene, target, .Transmission, ramp)
    drive(ref scene, target, .Thickness, keyframes(1, [0, 2], [1, 3]))
    drive(ref scene, target, .Specular, keyframes(1, [0, 2], [1, 0.25]))
    drive(ref scene, target, .IridescenceThicknessMinimum, keyframes(1, [0, 2], [200, 100]))
    drive(ref scene, target, .ClearcoatNormalScale, keyframes(1, [0, 2], [1, 0.5]))
    drive(ref scene, target, .OcclusionStrength, keyframes(1, [0, 2], [1, 0.5]))
    drive(ref scene, target, .TextureOffset, keyframes(2, [0, 2], [0, 0, 1, 0.5]), .SheenColor)
    drive(ref scene, target, .TextureOffset, keyframes(2, [0, 2], [0, 0, 1, 0.5]), .BaseColor)
    requireSameMotion(ref scene)
}

// The two surfaces of a material hold the same samples of what they both have.
#test
{
    var scene: Scene
    let target = addMaterial(ref scene, Material{metallic: 0, sheen: {{1, 1, 1}, 0.5}})
    scene.meshes[0].primitives[0].colors.clear()
    drive(ref scene, target, .BaseColor, keyframes(4, [0, 1, 2], [1, 1, 1, 1, 0, 0.5, 1, 1, 0.5, 0, 0, 1]))
    drive(ref scene, target, .Roughness, keyframes(1, [0, 2], [0.5, 1], .Step))
    drive(ref scene, target, .Clearcoat, keyframes(1, [0, 2], [0, 1]))
    var writer = Usd.SceneWriter{scene: ref scene, options: {timeCodesPerSecond: 10}, textureDirectory: "textures"}
    expect writer.write()
    const Pairs = [["inputs:diffuseColor", "inputs:base_color"],
                   ["inputs:roughness", "inputs:specular_roughness"],
                   ["inputs:clearcoat", "inputs:coat_weight"]]
    let surface = shaderNamed(ref writer.layer, "Surface")
    let layered = shaderNamed(ref writer.layer, "OpenPbr")
    for pair in Pairs
    {
        let first  = ref (unwrap surface.property(pair[0])).samples
        let second = ref (unwrap layered.property(pair[1])).samples
        Swag.require(first.times.count >= 3 and first.times == second.times)
        for value, index in first.values
        {
            Swag.require(Slice.equals(value.bytes.toSlice(), second.values[index].bytes.toSlice()))
        }
    }

    // A still input has no sample, and nothing is left of the poses.
    Swag.require(layered.property("inputs:fuzz_roughness")!.samples.times.isEmpty())
    var materials = 0
    for ref prim in writer.layer.prims where prim.typeName == "Material"
    {
        materials += 1
    }

    Swag.require(materials == 1)
}

// A surface that starts to transmit clears in the preview surface too.
#test
{
    var scene: Scene
    let glass = addMaterial(ref scene, Material{metallic: 0})
    drive(ref scene, glass, .Transmission, keyframes(1, [0, 2], [0, 0.8]))
    var writer = Usd.SceneWriter{scene: ref scene, options: {}, textureDirectory: "textures"}
    expect writer.write()
    let opacity = unwrap shaderNamed(ref writer.layer, "Surface").property("inputs:opacity")
    Swag.require(opacity.samples.values.count == 2)
    requireClose(cast(f32, opacity.samples.values[0].number(0)), 1)
    requireClose(cast(f32, opacity.samples.values[1].number(0)), 0.2)
}

// A MaterialX network that says more only at some time replaces the preview surface.
#test
{
    const Text = """
        def Cube "A" ( prepend apiSchemas = ["MaterialBindingAPI"] )
        {
            rel material:binding = </M>
        }
        def Material "M"
        {
            token outputs:surface.connect = </M/P.outputs:surface>
            token outputs:mtlx:surface.connect = </M/S.outputs:out>
            def Shader "P"
            {
                uniform token info:id = "UsdPreviewSurface"
                float inputs:roughness = 0.25
            }
            def Shader "S"
            {
                uniform token info:id = "ND_open_pbr_surface_surfaceshader"
                float inputs:specular_roughness = 0.75
                float inputs:fuzz_weight.timeSamples = { 0: 0, 24: FUZZ }
                color3f inputs:fuzz_color = (1, 0.5, 0)
            }
        }
        """

    func fuzzy(weight: string)->Scene
    {
        var text = String.from(Text)
        text.replace("FUZZ", weight)
        return expect sceneOfUsda(text)
    }

    var velvet = fuzzy("1")
    requireClose(velvet.materials[0].roughness, 0.75)
    requireAt(ref velvet, 0, .SheenColor, 0.5, [0.5, 0.25, 0])
    let still = fuzzy("0")
    requireClose(still.materials[0].roughness, 0.25)
    Swag.require(still.animations.isEmpty())
}

// The look of a variant that reads other texture coordinates is a copy of its material, which moves
// like it.
#test
{
    var scene: Scene
    scene.images.add(Pixel.Image.create(1, 1, .RGB8, [188_u8, 100_u8, 50_u8]))
    scene.textures.add({image: 0})
    scene.variants.add("Other")
    for set in 2_u32
    {
        var material: Material
        material.setTexture(.BaseColor, {texture: 0, texCoord: set})
        scene.materials.add(material)
        drive(ref scene, set, .BaseColor, keyframes(4, [0, 2], [1, 1, 1, 1, 0.5, 0.5, 0.5, 1]))
    }

    scene.meshes.add(square(0))
    let part = ref scene.meshes[0].primitives[0]
    part.colors.clear()
    part.texCoordSets.addBorrowed(ref part.texCoordSets[0])
    part.variants.add(VariantMaterial{0, 1})
    place(ref scene, Node{mesh: 0})

    var read = roundTripUsd(scene, .Package)
    let look = ref read.meshes[0].primitives[0]
    Swag.require(look.variants.count == 1 and look.variants[0].material != look.material)
    Swag.require(read.materials[look.variants[0].material].texture(.BaseColor).texCoord == 1)
    requireAt(ref read, look.material, .BaseColor, 1, [0.75, 0.75, 0.75, 1])
    requireAt(ref read, look.variants[0].material, .BaseColor, 1, [0.75, 0.75, 0.75, 1])
}

// What USD has no attribute for is refused by name, unless it changes nothing.
#test
{
    func failure(scene: Scene)->String
    {
        discard catch Usd.encode(scene, .Text) as e
        {
            return Errors.message(e)
        }

        return {}
    }

    let moving = keyframes(1, [0, 1], [1, 2])
    var scene: Scene
    scene.lights.add(Light{name: "Bulb"})
    scene.lights.add(Light{name: "Unused"})
    scene.lights.add(Light{name: "Sun", kind: .Directional})
    place(ref scene, Node{light: 0})
    place(ref scene, Node{light: 2})
    drive(ref scene, 0, .LightRange, keyframes(1, [0, 1], [2, 2]))
    drive(ref scene, 1, .LightRange, moving)
    drive(ref scene, 2, .LightRange, moving)
    Swag.require(failure(scene).isEmpty())
    drive(ref scene, 0, .LightRange, moving)
    Swag.require(failure(scene).contains("channel 3 animates LightRange of light 0"))

    // An unlit surface cannot multiply the texture of the opacity by the alpha of the base color.
    let slide = keyframes(2, [0, 1], [0, 0, 1, 1])
    var painted: Scene
    let paint = addMaterial(ref painted, {unlit: true, alphaMode: .Blend})
    painted.textures.add({image: NoImage})
    painted.materials[0].setTexture(.Opacity, {texture: 0})
    drive(ref painted, paint, .SheenRoughness, moving)
    drive(ref painted, paint, .TextureOffset, slide, .Opacity)
    Swag.require(failure(painted).isEmpty())
    painted.images.add(Pixel.Image.create(1, 1, .RGBA8, [255_u8, 255, 255, 128]))
    painted.textures[0].image = 0
    painted.materials[0].setTexture(.BaseColor, {texture: 0})
    Swag.require(failure(painted).contains("channel 1 animates TextureOffset of material 0"))

    // Without a clip, nothing is refused.
    Swag.require((expect Usd.encode(painted, .Package, {animation: NoAnimation})).count > 0)
}

// The opacity texture of an unlit material is baked into the alpha of its base color when both are read at
// the same place, and is refused by name otherwise.
#test
{
    var scene: Scene
    scene.images.add(Pixel.Image.create(2, 1, .RGBA8, [10_u8, 20, 30, 255, 40, 50, 60, 128]))
    scene.images.add(Pixel.Image.create(1, 2, .Gray8, [255_u8, 51]))
    scene.textures.add({image: 0})
    scene.textures.add({image: 1})
    var material = Material{name: "Leaf", unlit: true, alphaMode: .Blend}
    material.setTexture(.BaseColor, {texture: 0})
    material.setTexture(.Opacity, {texture: 1})
    scene.materials.add(material)
    scene.materials.add(material)
    scene.meshes.add(square(0))
    scene.meshes.add(square(1))
    scene.meshes[0].primitives[0].colors.clear()
    scene.meshes[1].primitives[0].colors.clear()
    place(ref scene, Node{mesh: 0})
    place(ref scene, Node{mesh: 1})

    // The file shows an unlit surface as one that only emits light. Both materials share the product.
    let read   = roundTripUsd(scene, .Package)
    let source = read.imageOf(read.materials[0].texture(.Emissive))
    Swag.require(source != NoImage and source == read.imageOf(read.materials[1].texture(.Emissive)))
    Swag.require(read.materials[0].alphaMode == .Blend and read.materials[0].texture(.Opacity).isPresent())
    let image = ref read.images[source]
    Swag.require(image.width == 2 and image.height == 2)
    Swag.require(image.pixelColor(0, 1) == Pixel.Color.fromArgb(255, 10, 20, 30))
    Swag.require(image.pixelColor(1, 1) == Pixel.Color.fromArgb(128, 40, 50, 60))
    Swag.require(image.pixelColor(0, 0) == Pixel.Color.fromArgb(51, 10, 20, 30))
    Swag.require(image.pixelColor(1, 0) == Pixel.Color.fromArgb(26, 40, 50, 60))

    scene.materials[1].setTexture(.Opacity, {texture: 1, texCoord: 1})
    var error: Swag.Error
    discard catch Usd.encode(scene, .Package) into error
    Swag.require(not error.isEmpty())
    Swag.require(Utf8.contains(Errors.message(error.value()), "\"Leaf\""))
    Swag.require(Utf8.contains(Errors.message(error.value()), "different coordinates"))
}

// No damage to animated attributes makes a scene that a clip cannot play.
#test
{
    const Text = """
        #usda 1.0
        def SphereLight "Bulb"
        {
            float inputs:exposure.timeSamples = { 0: 0, 24: 3, 48: None, 60: 1 }
            float inputs:radius.timeSamples = { 0: 0, 24: 2 }
            bool inputs:enableColorTemperature.timeSamples = { 0: 0, 30: 1 }
            float inputs:shaping:cone:angle.timeSamples = { 0: 20, 24: 60 }
        }
        def Camera "Lens"
        {
            float focalLength.timeSamples = { 0: 10, 24: 50 }
            float2 clippingRange.timeSamples = { 0: (1, 100), 24: (2, 50) }
        }
        def Cube "Box"
        {
            rel material:binding = </M>
        }
        def Material "M"
        {
            token outputs:surface.connect = </M/S.outputs:surface>
            def Shader "S"
            {
                uniform token info:id = "UsdPreviewSurface"
                color3f inputs:diffuseColor.timeSamples = { 0: (1, 0, 0), 24: (0, 0, 1) }
                float inputs:opacity.timeSamples = { 0: 1, 24: 0.5 }
                token outputs:surface
            }
        }
        """

    func visit(text: string)
    {
        var importer: Usd.Importer
        let loader:   ISceneImporter = ref importer
        let scene = catch loader.load(text, null, {}) { return; }
        for ref clip in scene.animations
        {
            for channel in clip.channels
            {
                Swag.require(channel.sampler < clip.samplers.count)
            }

            for ref sampler in clip.samplers
            {
                Swag.require(sampler.times.count > 0 and sampler.values.count == sampler.times.count * sampler.components)
                for key in 1 until sampler.times.count
                {
                    Swag.require(sampler.times[key] > sampler.times[key - 1])
                }
            }
        }

        // What was read can be written, except what USD refuses.
        discard catch Usd.encode(scene, .Text)
    }

    let text = Latin1.trim(Text)
    visit(text)
    forEachDamaged(text, 400, ref visit)
}

// An opacity texture is kept, alone or multiplied by the alpha of the base color, still or moving.
#test
{
    for hasAlpha in [false, true]
    {
        for isMoving in [false, true]
        {
            var scene: Scene
            let paint = addMaterial(ref scene, {baseColor: {1, 1, 1, 0.5}, alphaMode: .Mask, alphaCutoff: 0.25})
            scene.meshes[0].primitives[0].colors.clear()
            scene.images.add(hasAlpha ? Pixel.Image.create(1, 1, .RGBA8, [200_u8, 100, 50, 204]) :
                             Pixel.Image.create(1, 1, .RGB8, [200_u8, 100, 50]))
            scene.images.add(Pixel.Image.create(2, 1, .RGB8, [51_u8, 51, 51, 255, 255, 255]))
            scene.textures.add({image: 0})
            scene.textures.add({image: 1})
            scene.materials[0].setTexture(.BaseColor, {texture: 0})
            scene.materials[0].setTexture(.Opacity, {texture: 1, transform: {offset: {0.25, 0}}})
            if isMoving
            {
                drive(ref scene, paint, .TextureOffset, keyframes(2, [0, 2], [0.25, 0, 1.25, 0]), .Opacity)
                drive(ref scene, paint, .BaseColor, keyframes(4, [0, 2], [1, 1, 1, 0.5, 1, 1, 1, 1]))
            }

            var read = roundTripUsd(scene, .Package)
            Swag.require(read.ignoredExtensions.isEmpty())
            let result = ref read.materials[0]
            Swag.require(result.alphaMode == .Mask)
            requireClose(result.alphaCutoff, 0.25)
            requireClose(result.baseColor.w, 0.5)
            Swag.require(result.texture(.BaseColor).isPresent() and result.texture(.Opacity).isPresent())
            requireClose(result.texture(.Opacity).transform.offset.x, 0.25)

            let color = ref read.images[read.imageOf(result.texture(.BaseColor))]
            Swag.require(color.pixelColor(0, 0).a == (hasAlpha ? 204 : 255))
            let mask = ref read.images[read.imageOf(result.texture(.Opacity))]
            Swag.require(mask.pixelColor(0, 0).r == 51 and mask.pixelColor(1, 0).r == 255)
            if isMoving
            {
                requireAt(ref read, 0, .TextureOffset, 1, [0.75, 0], .Opacity)
                requireAt(ref read, 0, .BaseColor, 1, [1, 1, 1, 0.75])
            }
        }
    }
}
