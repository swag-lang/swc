#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

func isNear(a, b: f32)->bool     => Math.isEqualEpsilon(a, b, 1e-3)
func isNear(a, b: Vector3)->bool => a.isEqualEpsilon(b, 1e-3)

// Makes a scene where one triangle shows each of `materials`, in order.
func sceneOf(materials: [..] const Material)->Scene
{
    var result:    #returntype
    let positions: [3] Vector3 = [{0, 0, 0}, {2, 0, 0}, {0, 1, 0}]
    let texCoords: [3] Vector2 = [{0, 1}, {0.5, 1}, {0, 0.25}]
    result.meshes.add(Mesh{name: "Board"})
    for ref material, index in materials
    {
        var primitive: Primitive
        primitive.positions.add(positions)
        primitive.normals.add([Vector3.UnitZ, Vector3.UnitZ, Vector3.UnitZ])
        primitive.texCoordSets.resize(1)
        primitive.texCoordSets[0].add(texCoords)
        primitive.indices.add([0_u32, 1, 2])
        primitive.material = cast(u32, index)
        result.meshes[0].primitives.add(primitive)
        result.materials.add(material)
    }

    result.nodes.add(Node{mesh: 0})
    result.roots.add(0)
    return result
}

func requireSameLayers(actual, expected: Material)
{
    let name = expected.name.toString()
    Swag.require(actual.name == name)
    Swag.require(isNear(actual.baseColor.x, expected.baseColor.x), name)
    Swag.require(isNear(actual.baseColor.y, expected.baseColor.y), name)
    Swag.require(isNear(actual.baseColor.z, expected.baseColor.z), name)
    Swag.require(isNear(actual.metallic, expected.metallic), name)
    Swag.require(isNear(actual.roughness, expected.roughness), name)
    Swag.require(isNear(actual.ior, expected.ior), name)
    Swag.require(isNear(actual.specular.factor, expected.specular.factor), name)
    Swag.require(isNear(actual.specular.color, expected.specular.color), name)
    Swag.require(isNear(actual.sheen.color, expected.sheen.color), name)
    Swag.require(isNear(actual.sheen.roughness, expected.sheen.roughness), name)
    Swag.require(isNear(actual.clearcoat.factor, expected.clearcoat.factor), name)
    Swag.require(isNear(actual.clearcoat.roughness, expected.clearcoat.roughness), name)
    Swag.require(isNear(actual.clearcoat.normalScale, expected.clearcoat.normalScale), name)
    Swag.require(isNear(actual.transmission, expected.transmission), name)
    Swag.require(isNear(actual.volume.thickness, expected.volume.thickness), name)
    Swag.require(actual.volume.refractionPlane == expected.volume.refractionPlane, name)
    Swag.require(isNear(actual.iris.corneaRadius, expected.iris.corneaRadius), name)
    Swag.require(isNear(actual.iris.corneaCenterZ, expected.iris.corneaCenterZ), name)
    Swag.require(isNear(actual.iris.apertureRadius, expected.iris.apertureRadius), name)
    Swag.require(isNear(actual.iris.caustic, expected.iris.caustic), name)
    Swag.require(isNear(actual.volume.attenuationColor, expected.volume.attenuationColor), name)
    Swag.require(actual.volume.attenuationDistance == expected.volume.attenuationDistance or
                 isNear(actual.volume.attenuationDistance, expected.volume.attenuationDistance),
                 name)
    Swag.require(isNear(actual.dispersion, expected.dispersion), name)
    Swag.require(isNear(actual.iridescence.factor, expected.iridescence.factor), name)
    Swag.require(isNear(actual.iridescence.ior, expected.iridescence.ior), name)
    Swag.require(isNear(actual.iridescence.thicknessMaximum / 1000, expected.iridescence.thicknessMaximum / 1000), name)
    Swag.require(isNear(actual.anisotropy.strength, expected.anisotropy.strength), name)
    Swag.require(isNear(actual.anisotropy.rotation.radians, expected.anisotropy.rotation.radians), name)
    Swag.require(isNear(actual.diffuseTransmission.factor, expected.diffuseTransmission.factor), name)
    Swag.require(isNear(actual.diffuseTransmission.color, expected.diffuseTransmission.color), name)
    Swag.require(actual.features() == expected.features(), name)
}

// Every layer that a preview surface lacks comes back from the OpenPBR one, in each format.
#test
{
    let pane   = Material{name: "Pane", baseColor: {0.2, 0.5, 0.9, 1}, metallic: 0, roughness: 0.1, transmission: 0.75}
    let velvet = Material{name: "Velvet", sheen: {{0.5, 0.25, 0.75}, 0.6}}
    var amber  = Material{name: "Amber", metallic: 0, roughness: 0, transmission: 1, ior: 1.2, dispersion: 0.4}
    amber.volume = {1.5, 0.08, {0.95, 0.62, 0.055}}

    // The base color tints this volume too, and it disperses more than the scale of OpenPBR.
    var tinted = amber
    tinted.name       = "Tinted"
    tinted.baseColor  = {0.5, 1, 0.75, 1}
    tinted.dispersion = 3

    // A volume that absorbs nothing.
    var clear = amber
    clear.name   = "Clear"
    clear.volume = {thickness: 0.5, refractionPlane: true}
    let bubble  = Material{name: "Bubble", metallic: 0, iridescence: {0.5, 1.6, 350, 350}}
    let brushed = Material{name: "Brushed", roughness: 0.4, anisotropy: {0.7, Angle.fromDegrees(25)}}
    let leaf    = Material{name: "Leaf", metallic: 0, diffuseTransmission: {0.4, {0.25, 0.5, 0.1}}}
    let tint    = Material{name: "Tint", metallic: 0, specular: {0.5, {1, 0.5, 0.25}}}
    let iris    = Material{name: "Iris", metallic: 0, ior: 1.376, specular: {factor: 0}, iris: {0.37, -0.15, 0.26, 0.48}}
    let scene   = sceneOf([pane, velvet, amber, tinted, clear, bubble, brushed, leaf, tint, iris])
    for format in [Usd.FileFormat.Text, Usd.FileFormat.Crate, Usd.FileFormat.Package]
    {
        let read = roundTripUsd(scene, format)
        Swag.require(read.ignoredExtensions.isEmpty() and read.materials.count == scene.materials.count)
        for ref material, index in read.materials
        {
            requireSameLayers(material, scene.materials[index])
        }
    }
}

// So do the textures of the layers, with their channel, factor, coordinates and pixels.
#test
{
    const Slots = [
        TextureSlot.BaseColor, .MetallicRoughness, .Normal, .Occlusion, .Clearcoat, .ClearcoatRoughness,
        .ClearcoatNormal, .SheenColor, .SheenRoughness, .Transmission, .Thickness, .Specular,
        .SpecularColor, .Iridescence, .IridescenceThickness, .Anisotropy, .DiffuseTransmission,
        .DiffuseTransmissionColor]
    var rich = Material{name: "Rich", baseColor: {0.5, 1, 1, 1}, metallic: 0.5, roughness: 0.8, normalScale: 0.5}
    rich.clearcoat           = {0.5, 0.75, 0.25}
    rich.sheen               = {{0.5, 0.5, 1}, 0.75}
    rich.transmission        = 0.5
    rich.volume              = {2, 3, {0.5, 0.75, 1}}
    rich.specular            = {0.5, {1, 0.5, 1}}
    rich.iridescence         = {0.75, 1.4, 200, 600}
    rich.anisotropy          = {0.6, Angle.fromDegrees(-40)}
    rich.diffuseTransmission = {0.25, {1, 0.5, 0.5}}
    let transform = TextureTransform{{0.25, 0.5}, Angle.fromDegrees(30), {2, 3}, 0.75}
    for slot in Slots
    {
        rich.setTexture(slot, TextureRef{0, 0, transform})
    }

    var scene = sceneOf([rich])
    let pixels: [8] u8 = [200, 40, 90, 255, 10, 220, 130, 128]
    scene.images.add(Pixel.Image.create(2, 1, .RGBA8, pixels))
    scene.textures.add(Texture{"grain", 0})

    let read     = roundTripUsd(scene, .Package)
    let material = ref read.materials[0]
    requireSameLayers(material, rich)
    Swag.require(material.textureMask() == rich.textureMask())
    Swag.require(isNear(material.iridescence.thicknessMinimum / 1000, 0.2))
    Swag.require(isNear(material.normalScale, 0.5))
    for slot in Slots
    {
        let reference = material.texture(slot)
        let point     = Vector2{0.3, 0.7}
        Swag.require((reference.transform.apply(point) - transform.apply(point)).length() < 1e-4)

        // The channels a slot reads hold the texels of the image, in the slot's color space.
        let image = ref read.images[read.imageOf(reference)]
        let color = image.pixelColor(1, 0)
        Swag.require(image.width == 2)
        switch slot
        {
        case .SheenRoughness, .Specular, .DiffuseTransmission:       Swag.require(color.a == 128)
        case .Transmission, .Iridescence, .Clearcoat, .Occlusion:    Swag.require(color.r == 10)
        case .Thickness, .IridescenceThickness, .ClearcoatRoughness: Swag.require(color.g == 220)
        default: Swag.require(color.r == 10 and color.g == 220 and color.b == 130)
        }
    }
}

// A masked surface keeps its cutoff through OpenPBR, which has none.
#test
{
    let lace  = Material{name: "Lace", baseColor: {1, 1, 1, 0.75}, alphaMode: .Mask, alphaCutoff: 0.3, sheen: {{1, 1, 1}, 0.5}}
    let scene = sceneOf([lace])
    let read  = roundTripUsd(scene, .Text)
    Swag.require(read.materials[0].alphaMode == .Mask)
    Swag.require(isNear(read.materials[0].alphaCutoff, 0.3) and isNear(read.materials[0].baseColor.w, 0.75))
}

// Vertex colors multiply a base color that is not white, which only OpenPBR can say.
#test
{
    var scene = sceneOf([Material{name: "Paint", baseColor: {0.5, 0.25, 1, 1}}])
    let colors: [3] Vector4 = [{1, 0, 0, 1}, {0, 0.5, 0, 1}, {0, 0, 1, 1}]
    scene.meshes[0].primitives[0].colors.add(colors)
    let read = roundTripUsd(scene, .Crate)
    Swag.require(isNear(read.materials[0].baseColor.x, 0.5) and isNear(read.materials[0].baseColor.y, 0.25))
    Swag.require(read.meshes[0].primitives[0].colors.toSlice() == colors)
}

// The surface of a render context replaces the preview one when it says more and is understood.
#test
{
    func stageOf(inputs: string)->Scene
    {
        let body = Format.toString("""

            def Mesh "A" (prepend apiSchemas = ["MaterialBindingAPI"])
            {
            int[] faceVertexCounts = [3]
            int[] faceVertexIndices = [0, 1, 2]
            point3f[] points = [(0, 0, 0), (1, 0, 0), (0, 1, 0)]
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
            %
            }
            def Shader "Noise"
            {
            uniform token info:id = "ND_noise2d_float"
            }
            }

            """, inputs)
        return expect sceneOfUsda(body)
    }

    // Nothing more: the preview surface stays.
    Swag.require(isNear(stageOf("").materials[0].roughness, 0.25))

    // A layer it lacks. Light goes the depth, where it has the color its author chose.
    let glass    = stageOf("float inputs:transmission_weight = 1\nfloat inputs:transmission_depth = 0.5\ncolor3f inputs:transmission_color = (1, 0.5, 0)")
    let material = ref glass.materials[0]
    Swag.require(isNear(material.roughness, 0.75) and material.transmission == 1)
    Swag.require(isNear(Vector3{material.baseColor.x, material.baseColor.y, material.baseColor.z}, {1, 1, 1}))
    Swag.require(isNear(material.volume.thickness, 0.5) and isNear(material.volume.attenuationDistance, 0.5))
    Swag.require(isNear(material.volume.attenuationColor, {1, 0.5, 0}))

    // A node that is not understood: the preview surface again, and the loss has a name.
    let noisy = stageOf("float inputs:transmission_weight = 1\nfloat inputs:base_metalness.connect = </M/Noise.outputs:out>")
    Swag.require(isNear(noisy.materials[0].roughness, 0.25) and noisy.materials[0].transmission == 0)
    Swag.require(noisy.ignoredExtensions.count == 1 and noisy.ignoredExtensions[0] == "ND_noise2d_float")

    // A solid surface scatters over wavelength-dependent distances.
    let skin      = stageOf("""
        float inputs:subsurface_weight = 0.5
        float inputs:subsurface_radius = 0.03
        color3f inputs:subsurface_radius_scale = (1, 0.5, 0)
        color3f inputs:subsurface_color = (1, 0.5, 0.25)
        """)
    let scattered = ref skin.materials[0]
    Swag.require(skin.ignoredExtensions.isEmpty() and scattered.diffuseTransmission.factor == 0)
    Swag.require(isNear(scattered.roughness, 0.75) and isNear(scattered.subsurface.factor, 0.5))
    Swag.require(scattered.subsurface.radius.isEqualEpsilon({0.03, 0.015, 0}, 1e-6))
    Swag.require(not scattered.subsurface.useBaseColor and isNear(scattered.subsurface.color, {1, 0.5, 0.25}))
}

// The export carries the scattering distances and the choice of albedo back into the scene.
#test
{
    var wax = Material{name: "Wax", baseColor: {0.6, 0.4, 0.2, 1}, metallic: 0}
    wax.subsurface = {factor: 0.75, radius: {0.019, 0.008, 0.003}}
    var skin = wax
    skin.name = "Skin"
    skin.subsurface.useBaseColor = false
    skin.subsurface.color        = {0.9, 0.35, 0.2}

    let scene = sceneOf([wax, skin])
    for format in [Usd.FileFormat.Text, Usd.FileFormat.Crate, Usd.FileFormat.Package]
    {
        let read = roundTripUsd(scene, format)
        Swag.require(read.ignoredExtensions.isEmpty() and read.materials.count == 2)
        for ref material, index in read.materials
        {
            let expected = ref scene.materials[index].subsurface
            let actual   = ref material.subsurface
            Swag.require(isNear(actual.factor, expected.factor) and actual.radius.isEqualEpsilon(expected.radius, 1e-6))
            Swag.require(actual.useBaseColor == expected.useBaseColor)
            if not actual.useBaseColor
            {
                Swag.require(isNear(actual.color, expected.color))
            }
        }
    }
}
