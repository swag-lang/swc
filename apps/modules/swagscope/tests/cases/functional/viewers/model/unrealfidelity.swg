#global private

using Core, Core.Math, Core.Errors, Viewers.Model.Unreal

#test
{
    var package: Package
    for name in ["None", "FogInscatteringColor", "DirectionalInscatteringColor", "DirectionalInscatteringExponent",
                 "DirectionalInscatteringStartDistance", "StructProperty", "LinearColor", "FloatProperty"]
    {
        package.names.add(String.from(name))
    }

    // Two legacy FLinearColor tags, then two float tags. Each has no property GUID.
    for index in [1_u32, 2, 3, 4]
    {
        let isColor = index < 3
        let header  = [index, 0, isColor ? 5_u32 : 7, 0, isColor ? 16_u32 : 4, 0]
        package.data.add(Swag.makeSlice(cast([*] const u8, header), #sizeof(header)))
        if isColor
        {
            let tag: [6] u32 = [6, 0, 0, 0, 0, 0]
            package.data.add(Swag.makeSlice(cast([*] const u8, tag), #sizeof(tag)))
        }

        package.data.add(0)
        let values: [4] f32 = index == 1 ? [0.125, 0.25, 0.5, 1] :
                              index == 2 ? [2, 1, 0, 1] :
                              index == 3 ? [16, 0, 0, 0] : [1250, 0, 0, 0]
        package.data.add(Swag.makeSlice(cast([*] const u8, values), isColor ? 16 : 4))
    }

    let end = package.data.count
    package.data.add([0_u8, 0, 0, 0, 0, 0, 0, 0])
    var reader: LightingReader
    var scene:  Prism.Scene
    expect reader.readSceneLighting(ref scene, ref package, {offset: end, size: 8}, "ExponentialHeightFogComponent")
    let defaults = scene.fog.inscattering
    Swag.require(defaults.enabled and defaults.color == Vector3{0.447, 0.638, 1})
    Swag.require(defaults.directionalColor == Vector3{0.25, 0.25, 0.125} and defaults.directionalStartDistance == 100)

    scene.fog = {}
    expect reader.readSceneLighting(ref scene, ref package, {size: package.data.count}, "ExponentialHeightFogComponent")
    let fog = scene.fog.inscattering
    Swag.require(fog.enabled and fog.color == Vector3{0.125, 0.25, 0.5})
    Swag.require(fog.directionalColor == Vector3{2, 1, 0})
    Swag.require(fog.directionalExponent == 16 and fog.directionalStartDistance == 12.5)
}

#test
{
    var transform = Prism.TextureTransform{scale: {2, 1}, offset: {0.25, 0.125}}
    let center    = Vector2{0.25, 0.125}
    rotateTextureCoordinates(ref transform, center, 0.25)
    Swag.require((transform.apply({0, 0}) - center).length() < 1e-5)
    Swag.require((transform.apply({0.125, 0}) - Vector2{0.25, -0.125}).length() < 1e-5)
    Swag.require((transform.apply({0, 0.25}) - Vector2{0.5, 0.125}).length() < 1e-5)
}

#test
{
    var scene:    Prism.Scene
    var lighting: LightingReader
    let fill = Quaternion.fromAxisAngle({0, 0, 1}, -0.2)
    let sun  = Quaternion.fromAxisAngle({0, 0, 1}, -0.7)
    scene.nodes.add([Prism.Node{rotation: fill}, {rotation: sun}])
    scene.roots.add([0_u32, 1_u32])
    let light = Prism.Light{kind: .Directional}
    expect lighting.addLight(ref scene, 0, {light: light})
    let fillDirection = lighting.daylightDirection(ref scene)
    Swag.require(fillDirection.y > 0)

    expect lighting.addLight(ref scene, 1, {light: light, atmosphereSun: true})
    let sunDirection = lighting.daylightDirection(ref scene)
    Swag.require(sunDirection.y > fillDirection.y)

    expect lighting.addDaylight(ref scene)
    let baseline = deref cast(*const Vector3, scene.environment.pixels.storage())
    var package: Package
    package.names.add(String.from("None"))
    package.data.add(0)
    package.data.addLittleEndian(0_u64)
    expect lighting.readSceneLighting(ref scene, ref package, {size: package.data.count}, "SkyAtmosphereComponent")
    scene.lights[1].intensity = 0.36
    scene.lights[1].color = {0.5, 1, 1}
    expect lighting.addDaylight(ref scene)
    let scaled = deref cast(*const Vector3, scene.environment.pixels.storage())
    let expected = Vector3{baseline.x * 0.018, baseline.y * 0.036, baseline.z * 0.036}
    Swag.require(baseline.length() > 0 and (scaled - expected).length() < 1e-5)

    scene.nodes[1].rotation = Quaternion.fromAxisAngle({0, 0, 1}, 0.7)
    Swag.require(lighting.daylightDirection(ref scene) == Vector3{})
}

#test
{
    var exported: Package
    for name in ["PersistentLevel", "Lantern", "MeshComponent"]
    {
        exported.names.add(String.from(name))
    }
    exported.imports.add({nameIndex: 0})
    exported.exports.add({nameIndex: 1, outer: -1, number: 8})
    exported.exports.add({nameIndex: 2, outer: 1})

    var imported: Package
    for name in ["MeshComponent", "Lantern", "PersistentLevel"]
    {
        imported.names.add(String.from(name))
    }
    imported.imports.add({nameIndex: 0, outer: -2})
    imported.imports.add({nameIndex: 1, outer: -3, number: 8})
    imported.imports.add({nameIndex: 2})
    let source = levelComponentKey(ref imported, -1)
    Swag.require(source == "meshcomponent:lantern_7")

    var scene: Prism.Scene
    scene.nodes.add([Prism.Node{translation: {0, 3, 0}}, {translation: {10, 0, 2}},
                     {translation: {1, 0, 0}}])
    var attachments: ActorAttachments
    attachments.pending.add({key: source, node: 0, root: -1})
    attachments.remember(levelComponentKey(ref exported, 2), 1)
    attachments.attach(ref scene, 2, 0)
    attachments.remember(String.from("descendant"), 2)
    attachments.pending.add({key: String.from("descendant"), node: 1, root: -1})

    var report: ImportReport
    expect attachments.finish(ref scene, ref report)
    let transforms = scene.worldTransforms()
    Swag.require(transforms[0].transformPoint({}) == Vector3{10, 3, 2})
    Swag.require(scene.roots.count == 1 and scene.roots[0] == 1)
    Swag.require(report.issues.count == 1 and report.issues[0].asset == "descendant")
}

#test
{
    let dark  = Pixel.Image.create(1, 1, .RGBA8, [0_u8, 0, 0, 255])
    let light = Pixel.Image.create(1, 1, .RGBA8, [255_u8, 255, 255, 255])
    var value = SurfaceValue{blendWeight: {0.5, 0.5, 0.5, 0.5}}
    value.blend.add(SurfaceValue{factor: {1, 1, 1, 1}})
    value.blend.add(SurfaceValue{factor: {1, 1, 1, 1}})
    let mixed    = expect blendColorImages(ref dark, ref light, ref value)
    let expected = Pixel.linearToSrgbByte(0.5)
    Swag.require(mixed.pixels[0] == expected and mixed.pixels[1] == expected and mixed.pixels[2] == expected)
}

#test
{
    var scene: Prism.Scene
    scene.materials.add({name: String.from("MI_water_01_Inst"), alphaMode: .Blend})
    var plane = Prism.Mesh{name: String.from("Plane")}
    var part  = Prism.Primitive{material: 0}
    part.positions.add([Vector3{-1, 0, -1}, {-1, 0, 1}, {1, 0, 1}, {1, 0, -1}])
    part.indices.add([0_u32, 1, 2, 0, 2, 3])
    plane.primitives.add(#move part)
    Swag.require(usesWaterMaterial(ref scene, ref plane))

    scene.materials[0].alphaMode = .Opaque
    Swag.require(not usesWaterMaterial(ref scene, ref plane))
    scene.materials[0].alphaMode = .Blend
    scene.materials[0].name = String.from("MI_waterfall_01_Inst")
    Swag.require(not usesWaterMaterial(ref scene, ref plane))
}

#test
{
    var scene: Prism.Scene
    scene.nodes.add([Prism.Node{mesh: 0}, {mesh: 0, rotation: Quaternion.fromAxisAngle({0, 1, 0}, 0.5)}])
    scene.roots.add([0_u32, 1_u32])
    let bounds = Prism.Bounds{{-1, 0, -1}, {1, 0, 1}}
    var surfaces: MapSurfaces
    surfaces.addWater(0, bounds, false, requireAligned: true)
    surfaces.addWater(1, bounds, false, requireAligned: true)
    surfaces.finish(ref scene)
    Swag.require(scene.waterSurfaces.count == 1)
    Swag.require(scene.nodes[0].mesh == Prism.NoMesh and scene.nodes[1].mesh == 0)
}

#test
{
    var library: MaterialLibrary
    var scene: Prism.Scene
    var mounts: ProjectMounts
    let package = Package{path: String.from("Terrain.umap")}
    let source = landscapeObjectKey(ref package, 1)
    let layer = landscapeObjectKey(ref package, 2)
    const Texture = "/MissingTerrainPlugin/Textures/T_Grass"

    var grass, rock: SurfaceSource
    grass.values[cast(u32, SurfaceInput.BaseColor)] = {texture: String.from(Texture), factor: {0.25, 0.5, 0.125, 1}, present: true}
    rock.values[cast(u32, SurfaceInput.BaseColor)] = {factor: {0.5, 0.5, 0.5, 1}, present: true}
    var layers: HashTable!{String, SurfaceSource}
    layers["grass"] = #move grass
    layers["rock"]  = #move rock
    library.landscapes[source] = #move layers
    library.layerNames[layer] = String.from("grass")
    library.layerNames[landscapeObjectKey(ref package, 3)] = String.from("rock")

    // Keep the other paint layers and report the unavailable texture once.
    let first  = expect library.landscapeMaterial(ref scene, ref mounts, ref package, 1, [2_s32, 0])
    let repeat = expect library.landscapeMaterial(ref scene, ref mounts, ref package, 1, [2_s32, 0])
    let blend  = expect library.landscapeMaterial(ref scene, ref mounts, ref package, 1, [2_s32, 3])
    Swag.require(first == repeat and scene.materials.count == 3)
    Swag.require(scene.materials[first].baseColor == Vector4{0.25, 0.5, 0.125, 1})
    Swag.require(not scene.materials[first].texture(.BaseColor).isPresent())
    Swag.require(scene.materials[blend].terrain.layers[0] == first)
    Swag.require(scene.materials[scene.materials[blend].terrain.layers[1]].baseColor == Vector4{0.5, 0.5, 0.5, 1})

    Swag.require(library.missingMaterials.isEmpty() and library.missingTextures.count == 1)
    Swag.require(library.report.issues.count == 2 and library.report.issues[0].resource == .Texture)
    let issue = ref library.report.issues[1]
    Swag.require(issue.outcome == .Approximate and issue.asset == "Terrain.umap#1/layer/grass")
    Swag.require(Utf8.contains(issue.detail.toString(), Texture))
    Swag.require(Utf8.contains(issue.detail.toString(), "Unreal content mount /MissingTerrainPlugin is unavailable"))
}

#test
{
    var package: Package
    for name in ["None", "Parent", "ObjectProperty", "MaterialInstanceConstant",
                 "/Interchange/gltf/MaterialInstances/MI_Default_Blend_DS"]
    {
        package.names.add(String.from(name))
    }

    package.imports.add(ObjectImport{nameIndex: 3})
    package.imports.add(ObjectImport{nameIndex: 4})
    for word in [1_u32, 0, 2, 0, 4, 0]
    {
        package.data.addLittleEndian(word)
    }

    package.data.add(0)
    package.data.addLittleEndian(-2_s32)
    package.data.addLittleEndian(0_u64)

    var mounts: ProjectMounts
    let surface = expect readSurface(ref mounts, ref package, {classIndex: -1, size: package.data.count})
    Swag.require(surface.alphaMode == .Blend and surface.doubleSided)
    Swag.require(surface.unavailableParent == "/Interchange/gltf/MaterialInstances/MI_Default_Blend_DS")
    Swag.require(surface.values[cast(u32, SurfaceInput.Roughness)].channel == 1)
    Swag.require(surface.values[cast(u32, SurfaceInput.Metallic)].channel == 2)
}

// An older material can hide its diffuse color behind an unsupported function.
// Its imported texture name is still sufficient to recover a preview albedo.
#test
{
    var package: Package
    for name in ["None", "BaseColor", "StructProperty", "ColorMaterialInput", "Texture", "ObjectProperty",
                 "Material", "MaterialExpressionMaterialFunctionCall", "MaterialExpressionTextureSample",
                 "/Game/Textures/stone_diff", "/Game/Textures/stone_spec"]
    {
        package.names.add(String.from(name))
    }

    for name in [6_u32, 7, 8, 9, 10]
    {
        package.imports.add(ObjectImport{nameIndex: name})
    }

    for word in [1_u32, 0, 2, 0, 4, 0, 3, 0, 0, 0, 0, 0]
    {
        package.data.addLittleEndian(word)
    }

    package.data.add(0)
    package.data.addLittleEndian(2_s32)
    package.data.addLittleEndian(0_u64)
    package.exports.add({classIndex: -1, nameIndex: 6, size: package.data.count})
    let function = package.data.count
    package.data.addLittleEndian(0_u64)
    package.exports.add({classIndex: -2, nameIndex: 7, offset: function, size: 8})
    for texture in [-5_s32, -4]
    {
        let offset = package.data.count
        for word in [4_u32, 0, 5, 0, 4, 0]
        {
            package.data.addLittleEndian(word)
        }

        package.data.add(0)
        package.data.addLittleEndian(texture)
        package.data.addLittleEndian(0_u64)
        package.exports.add({classIndex: -3, nameIndex: 8, offset: offset, size: package.data.count - offset})
    }

    var mounts: ProjectMounts
    let material = expect readSurface(ref mounts, ref package, package.exports[0])
    Swag.require(material.approximate)
    Swag.require(material.values[cast(u32, SurfaceInput.BaseColor)].texture == "/Game/Textures/stone_diff")
}

#test
{
    var package: Package
    for name in ["None", "Settings", "StructProperty", "PostProcessSettings", "AutoExposureMethod",
                 "ByteProperty", "EAutoExposureMethod", "AEM_Manual", "bOverride_AutoExposureMethod",
                 "BoolProperty", "bUnbound", "bOverride_AutoExposureBias", "AutoExposureBias", "FloatProperty",
                 "bOverride_ColorGradingLUT", "ColorGradingLUT", "ObjectProperty", "/Engine/MapTemplates/lut/TestLook",
                 "bOverride_ColorGradingIntensity", "ColorGradingIntensity", "bOverride_FilmSlope",
                 "FilmSlope", "FilmToe"]
    {
        package.names.add(String.from(name))
    }

    var settings: Array!{u8}
    package.imports.add(ObjectImport{nameIndex: 17})
    for field in [8_u32, 11, 14, 18, 20]
    {
        for word in [field, 0, 9, 0, 0, 0]
        {
            settings.addLittleEndian(word)
        }

        settings.add([1_u8, 0])
    }

    for word in [4_u32, 0, 5, 0, 8, 0, 6, 0]
    {
        settings.addLittleEndian(word)
    }

    settings.add(0)
    settings.addLittleEndian(7_u64)
    for word in [12_u32, 0, 13, 0, 4, 0]
    {
        settings.addLittleEndian(word)
    }

    settings.add(0)
    settings.addLittleEndian(cast #bit(u32, 10.5_f32))
    for word in [15_u32, 0, 16, 0, 4, 0]
    {
        settings.addLittleEndian(word)
    }

    settings.add(0)
    settings.addLittleEndian(-1_s32)
    for word in [19_u32, 0, 13, 0, 4, 0]
    {
        settings.addLittleEndian(word)
    }

    settings.add(0)
    settings.addLittleEndian(cast #bit(u32, 0.5_f32))
    for value, index in [0.5_f32, 0.65]
    {
        for word in [cast(u32, 21 + index), 0, 13, 0, 4, 0]
        {
            settings.addLittleEndian(word)
        }

        settings.add(0)
        settings.addLittleEndian(cast #bit(u32, value))
    }

    settings.addLittleEndian(0_u64)

    for word in [10_u32, 0, 9, 0, 0, 0]
    {
        package.data.addLittleEndian(word)
    }

    package.data.add([1_u8, 0])
    for word in [1_u32, 0, 2, 0, cast(u32, settings.count), 0, 3, 0, 0, 0, 0, 0]
    {
        package.data.addLittleEndian(word)
    }

    package.data.add(0)
    package.data.add(settings.toSlice())
    package.data.addLittleEndian(0_u64)

    var scene: Prism.Scene
    var lighting: LightingReader
    expect lighting.readSceneLighting(ref scene, ref package, {size: package.data.count}, "PostProcessVolume")
    let meter = scene.metering
    Swag.require(meter.enabled and meter.minEv100 == meter.maxEv100)

    // Unreal exposes by 2^(compensation - EV100), and Prism by that over 1.2.
    let exposure = Prism.Exposure.fromEv100(meter.minEv100).compensated(meter.compensation)
    Swag.require(Math.abs(Math.log2(exposure.scale) - (10.5 - Math.log2(960_f32))) < 1e-4)
    Swag.require(lighting.gradeReference == -1 and lighting.gradeIntensity == 0.5)
    var mounts: ProjectMounts
    var report: ImportReport
    let grade = expect lighting.readColorGrade(ref mounts, ref report)
    Swag.require(grade.lut.size == 0 and report.issues.count == 1)
    Swag.require(grade.filmCurve == Vector3{0.5, 0.55, 0.26})
    Swag.require(report.issues[0].resource == .Lighting and report.issues[0].asset == "/Engine/MapTemplates/lut/TestLook")
}

// Compact tagged properties for a UE5 material graph.
private func graphProperty(bytes: *Array!{u8}, name, kind: u32, data: [..] const u8, flags = 0_u8)
{
    for word in [name, 0, kind, 0, 0, cast(u32, data.count)]
    {
        bytes.addLittleEndian(word)
    }

    bytes.add(flags)
    bytes.add(data)
}

private func graphLink(bytes: *Array!{u8}, name: u32, expression: u32)
{
    graphProperty(bytes, name, 17, [cast(u8, expression), 0_u8, 0, 0])
}

// The FBX Interchange template lives in an engine plugin. Its saved color and
// highlight parameters remain readable when the plugin content is unavailable.
#test
{
    var package = Package{version: 1018}
    for name in ["None", "MaterialInstanceConstant", "/InterchangeAssets/Materials/PhongSurfaceMaterial",
                 "Parent", "ObjectProperty", "VectorParameterValues", "ScalarParameterValues", "ArrayProperty",
                 "ParameterName", "NameProperty", "ParameterValue", "StructProperty", "FloatProperty",
                 "DiffuseColor", "SpecularColor", "Shininess"]
    {
        package.names.add(String.from(name))
    }
    package.imports.add([{nameIndex: 1}, {nameIndex: 2}])
    package.data.add(0)
    graphProperty(ref package.data, 3, 4, [254_u8, 255, 255, 255])
    var colors: Array!{u8}
    colors.addLittleEndian(2_u32)
    let diffuse: [4] f32 = [0.2, 0.4, 0.6, 1]
    let specular: [4] f32 = [0.04, 0.05, 0.06, 1]
    graphProperty(ref colors, 8, 9, [13_u8, 0, 0, 0, 0, 0, 0, 0])
    graphProperty(ref colors, 10, 11, Swag.makeSlice(cast([*] const u8, diffuse), #sizeof(diffuse)))
    colors.addLittleEndian(0_u64)
    graphProperty(ref colors, 8, 9, [14_u8, 0, 0, 0, 0, 0, 0, 0])
    graphProperty(ref colors, 10, 11, Swag.makeSlice(cast([*] const u8, specular), #sizeof(specular)))
    colors.addLittleEndian(0_u64)
    graphProperty(ref package.data, 5, 7, colors.toSlice())
    var scalars: Array!{u8}
    scalars.addLittleEndian(1_u32)
    graphProperty(ref scalars, 8, 9, [15_u8, 0, 0, 0, 0, 0, 0, 0])
    graphProperty(ref scalars, 10, 12, [0_u8, 0, 128, 65])
    scalars.addLittleEndian(0_u64)
    graphProperty(ref package.data, 6, 7, scalars.toSlice())
    package.data.addLittleEndian(0_u64)
    package.exports.add({classIndex: -1, nameIndex: 1, size: package.data.count})

    var library: MaterialLibrary
    var mounts: ProjectMounts
    var scene: Prism.Scene
    let material = library.material(ref scene, ref mounts, ref package, 1)
    Swag.require(material == 0 and scene.materialShaders.count == 1)
    Swag.require(scene.materials[material].baseColor == Vector4{0.2, 0.4, 0.6, 1})
    Swag.require(scene.materials[material].materialShaderParameters == Vector4{0.04, 0.05, 0.06, 16})
    Swag.require(library.report.issues.count == 1 and library.report.issues[0].outcome == .Approximate)
}

// Manual exposure is stored in the CameraComponent rather than a level volume.
#test
{
    var package = Package{version: 1018}
    for name in ["None", "PostProcessSettings", "StructProperty", "BoolProperty", "ByteProperty",
                 "FloatProperty", "PostProcessBlendWeight", "AEM_Manual", "bOverride_AutoExposureMethod",
                 "bOverride_AutoExposureApplyPhysicalCameraExposure", "AutoExposureMethod",
                 "AutoExposureApplyPhysicalCameraExposure", "bOverride_AutoExposureBias", "AutoExposureBias"]
    {
        package.names.add(String.from(name))
    }

    var settings: Array!{u8}
    for field in [8_u32, 9, 12]
    {
        graphProperty(ref settings, field, 3, [], 0x10)
    }
    graphProperty(ref settings, 10, 4, [7_u8, 0, 0, 0, 0, 0, 0, 0])
    graphProperty(ref settings, 11, 3, [])
    graphProperty(ref settings, 13, 5, [0_u8, 0, 0, 64])
    settings.addLittleEndian(0_u64)

    for weight in [1_f32, 0.5, 0]
    {
        let start = package.data.count
        package.data.add(0)
        graphProperty(ref package.data, 1, 2, settings.toSlice())
        graphProperty(ref package.data, 6, 5, Swag.makeSlice(cast([*] const u8, ref weight), 4))
        package.data.addLittleEndian(0_u64)
        let camera = expect readMapCamera(ref package, {offset: start, size: package.data.count - start})
        Swag.require(camera.metering.fixed == (weight > 0))
        let exposure = Prism.Exposure.fromEv100(camera.metering.minEv100).compensated(camera.metering.compensation)
        Swag.require(weight > 0 ? Math.abs(Math.log2(exposure.scale) - 2 * weight) < 1e-4 : camera.metering.compensation == 0)
    }
}

// A material can read normalized dome direction through the same expression reader
// used for numeric surface inputs. Negative emitted radiance is clipped at the sky.
#test
{
    var package = Package{version: 1018}
    for name in ["None", "StructProperty", "BoolProperty", "MaterialExpressionNormalize",
                 "MaterialExpressionSubtract", "MaterialExpressionWorldPosition", "MaterialExpressionObjectPositionWS",
                 "MaterialExpressionComponentMask", "VectorInput", "A", "B", "Input"]
    {
        package.names.add(String.from(name))
    }
    for kind in 3_u32 until 8
    {
        package.imports.add({nameIndex: kind})
        let start = package.data.count
        package.data.add(0)
        switch kind
        {
        case 3: graphProperty(ref package.data, 8, 1, [2_u8, 0, 0, 0, 0, 0, 0, 0])
        case 4:
            graphProperty(ref package.data, 9, 1, [3_u8, 0, 0, 0, 0, 0, 0, 0])
            graphProperty(ref package.data, 10, 1, [4_u8, 0, 0, 0, 0, 0, 0, 0])
        case 7:
            graphProperty(ref package.data, 11, 1, [1_u8, 0, 0, 0, 0, 0, 0, 0])
            graphProperty(ref package.data, 10, 2, [], 0x10)
        default: break
        }
        package.data.addLittleEndian(0_u64)
        package.exports.add({nameIndex: kind, classIndex: -cast(s32, kind - 2), offset: start, size: package.data.count - start})
    }
    var parameters: MaterialParameters
    let sky = expect bakeSkyPanorama(ref package, [5_u8, 0, 0, 0, 0, 0, 0, 0], ref parameters)
    Swag.require(sky.isValid())
    let pixels = cast([*] const Vector3, sky.pixels.storage())
    Swag.require(pixels[0] == Vector3.Zero and pixels[128 * 63].x > 0.99)
    Swag.require(pixels[128 * 63].x == pixels[128 * 63].z)
    Swag.require(not parameters.skyDirectional)
}

// A volume that acts in its brush alone writes its own settings over those of the level, in the space of its component.
#test
{
    var scene: Prism.Scene
    var lighting: LightingReader
    scene.nodes.add({translation: Vector3{10, 0, 0}})
    scene.roots.add(0)
    var volume = PostProcessVolume{bounded: true, blend: 1.5, exposureMin: true, exposureBias: true}
    volume.bounds.add({-1, -1, -1})
    volume.bounds.add({1, 1, 1})
    volume.meter.minEv100     = 9
    volume.meter.compensation = 2
    // The contrast is saved without being overridden, and changes nothing.
    volume.look = {written: .Gain, gain: {3, 3, 3}, contrast: {0.8, 0.8, 0.8}, weight: 1}
    lighting.localVolumes.add(volume)


    // A camera in the brush writes its shadows over the gain of the volume.
    scene.nodes.add({translation: Vector3{10, 0, 0}, camera: 0})
    scene.roots.add(1)
    scene.cameras.add({})
    lighting.cameraLooks.add({node: 1, look: {written: .ShadowGain, shadowGain: {2, 2, 2}, weight: 1}})

    let grade = ColorGrade{look: {written: .Gain, gain: {1.5, 1.5, 1.5}}}
    lighting.finishMetering(ref scene, ref grade)
    Swag.require(scene.metering.enabled and scene.meteringVolumes.count == 1)
    let local = ref scene.meteringVolumes[0]
    Swag.require(local.bounds.min == Vector3{9, -1, -1} and local.bounds.max == Vector3{11, 1, 1} and local.blend == 1.5)
    Swag.require(local.metering.minEv100 == 9 and local.metering.maxEv100 == scene.metering.maxEv100)
    Swag.require(Math.abs(local.metering.compensation - scene.metering.compensation - 1) < 1e-5)
    Swag.require((local.metering.colorGain - Vector3{2, 2, 2}).length() < 1e-5)
    Swag.require((local.metering.colorPower - Vector3.One).length() < 1e-5)
    let camera = ref scene.cameras[0].metering
    Swag.require(camera.overrideGrade and (camera.grade.colorGain - Vector3{2, 2, 2}).length() < 1e-5)
    Swag.require((camera.grade.shadowGain - Vector3{4, 4, 4}).length() < 1e-5 and camera.grade.shadowRange == 0.09)
}

// The white balance keeps a gray under daylight, and cools a picture lit by a warmer white.
#test
{
    Swag.require((whiteBalance(6500, 0) - Vector3.One).length() < 3e-3)
    Swag.require((whiteBalance(5600, 0.05) - Vector3{0.9384, 0.9984, 1.2253}).length() < 3e-3)
}

// Levels layer their unbound look settings, independently of their exposure.
#test
{
    var package = Package{version: 1012}
    for name in ["None", "Settings", "StructProperty", "BoolProperty", "FloatProperty", "bUnbound",
                 "BlendWeight", "Priority", "bOverride_ColorSaturation", "ColorSaturation",
                 "bOverride_ColorGammaShadows", "ColorGammaShadows", "bOverride_BloomIntensity",
                 "BloomIntensity", "bOverride_VignetteIntensity", "VignetteIntensity", "SkyLuminanceFactor",
                 "bOverride_ColorSaturationShadows", "ColorSaturationShadows"]
    {
        package.names.add(String.from(name))
    }

    var scene: Prism.Scene
    var lighting: LightingReader
    for priority in [80_f32, 50]
    {
        var settings: Array!{u8}
        for field in [8_u32, 10, 12, 14, 17]
        {
            graphProperty(ref settings, field, 3, [], 0x10)
        }

        let tint = priority == 80 ? 2_f64 : 1.2
        let saturation = [tint, tint, tint, 1]
        graphProperty(ref settings, 9, 2, Swag.makeSlice(cast([*] const u8, saturation), #sizeof(saturation)))
        let gamma: [4] f64 = [1, 1, 2, 1]
        graphProperty(ref settings, 11, 2, Swag.makeSlice(cast([*] const u8, gamma), #sizeof(gamma)))
        graphProperty(ref settings, 13, 4, [0_u8, 0, 0, 0])
        graphProperty(ref settings, 15, 4, [0_u8, 0, 0, 0])
        let saturationInShadows: [4] f64 = [0.8, 0.8, 0.8, 1]
        graphProperty(ref settings, 18, 2, Swag.makeSlice(cast([*] const u8, saturationInShadows), #sizeof(saturationInShadows)))
        settings.addLittleEndian(0_u64)

        let start = package.data.count
        package.data.add(0)
        graphProperty(ref package.data, 5, 3, [], 0x10)
        graphProperty(ref package.data, 1, 2, settings.toSlice())
        graphProperty(ref package.data, 7, 4, Swag.makeSlice(cast([*] const u8, ref priority), 4))
        let weight = priority == 80 ? 0.5_f32 : 1
        graphProperty(ref package.data, 6, 4, Swag.makeSlice(cast([*] const u8, ref weight), 4))
        package.data.addLittleEndian(0_u64)
        expect lighting.readSceneLighting(ref scene, ref package, {offset: start, size: package.data.count - start}, "PostProcessVolume")
    }

    var mounts: ProjectMounts
    var report: ImportReport
    let look = expect lighting.readColorGrade(ref mounts, ref report)
    var settings: Prism.RenderSettings
    settings.bloom.intensity = 0.5
    settings.vignetteStops   = 1
    look.apply(ref settings)
    Swag.require(Math.abs(settings.autoExposure.saturation - 1.6) < 1e-5)
    Swag.require(settings.autoExposure.shadowPower == Vector3{1, 1, 0.5})
    Swag.require(settings.autoExposure.shadowRange == 0.09)
    Swag.require(Math.abs(settings.autoExposure.shadowSaturation - 0.8) < 1e-5)
    Swag.require(settings.bloom.intensity == 0 and settings.vignetteStops == 0)
    Swag.require(not scene.metering.enabled)

    scene.nodes.add({})
    scene.roots.add(0)
    scene.nodes[0].rotation = Quaternion.fromAxisAngle({0, 0, 1}, -0.5)
    expect lighting.addLight(ref scene, 0, {light: {kind: .Directional, intensity: 10}})
    expect lighting.addDaylight(ref scene)
    let baseline = deref cast(*const Vector3, scene.environment.pixels.storage())
    let start = package.data.count
    package.data.add(0)
    let luminance: [4] f32 = [0.5, 1, 2, 1]
    graphProperty(ref package.data, 16, 2, Swag.makeSlice(cast([*] const u8, luminance), #sizeof(luminance)))
    package.data.addLittleEndian(0_u64)
    expect lighting.readSceneLighting(ref scene, ref package, {offset: start, size: package.data.count - start}, "SkyAtmosphereComponent")
    expect lighting.addDaylight(ref scene)
    let actual = deref cast(*const Vector3, scene.environment.pixels.storage())
    Swag.require((actual - baseline).length() < 1e-5)
    settings.environmentIntensity = 1.65
    lighting.atmosphere.apply(ref settings)
    Swag.require(settings.environmentIntensity == 1.65 and settings.environmentBackgroundIntensity == 1)
    Swag.require(settings.environmentBackgroundTint == Vector3{0.5, 1, 2})
}

#test
{
    var package = Package{version: 1012}
    for name in ["None", "Material", "MaterialExpressionMakeMaterialAttributes", "MaterialExpressionReroute",
                 "MaterialExpressionMultiply", "MaterialExpressionLandscapeLayerBlend",
                 "MaterialExpressionTextureObjectParameter", "MaterialAttributes", "BaseColor", "Input",
                 "A", "B", "Layers", "LayerName", "LayerInput", "AutoMaterial", "Texture",
                 "StructProperty", "ArrayProperty", "NameProperty", "ObjectProperty", "/Game/Terrain/Grass"]
    {
        package.names.add(String.from(name))
    }

    for index in [1_u32, 2, 3, 4, 5, 6, 21]
    {
        package.imports.add(ObjectImport{nameIndex: index})
    }

    // The paint is reached through MakeMaterialAttributes, a reroute and the
    // second operand of a color adjustment.
    for field in [7_u32, 8, 9, 11]
    {
        let start = package.data.count
        let index = cast(u32, package.exports.count)
        package.data.add(0)
        graphLink(ref package.data, field, index + 2)
        package.data.addLittleEndian(0_u64)
        package.exports.add({classIndex: -cast(s32, index + 1), nameIndex: index + 1,
                             offset: start, size: package.data.count - start})
    }

    var layers: Array!{u8}
    layers.addLittleEndian(1_u32)
    graphProperty(ref layers, 13, 19, [15_u8, 0, 0, 0, 0, 0, 0, 0])
    graphLink(ref layers, 14, 6)
    layers.addLittleEndian(0_u64)
    let blend = package.data.count
    package.data.add(0)
    graphProperty(ref package.data, 12, 18, layers.toSlice())
    package.data.addLittleEndian(0_u64)
    package.exports.add({classIndex: -5, nameIndex: 5, offset: blend, size: package.data.count - blend})

    let texture = package.data.count
    package.data.add(0)
    graphProperty(ref package.data, 16, 20, [249_u8, 255, 255, 255])
    package.data.addLittleEndian(0_u64)
    package.exports.add({classIndex: -6, nameIndex: 6, offset: texture, size: package.data.count - texture})

    var mounts: ProjectMounts
    let surfaces = expect readLandscapeSurfaces(ref mounts, ref package, package.exports[0])
    let layer = surfaces.tryFind("automaterial")
    Swag.require(layer != null)
    Swag.require(layer.value.values[cast(u32, SurfaceInput.BaseColor)].texture == "/Game/Terrain/Grass")
}

#test
{
    var package = Package{version: 1012}
    for name in ["None", "Material", "MaterialEditorOnlyData", "MaterialExpressionMakeMaterialAttributes",
                 "MaterialExpressionConstant3Vector", "MaterialAttributes", "bUseMaterialAttributes",
                 "BaseColor", "EmissiveColor", "R", "G", "B", "StructProperty", "FloatProperty", "BoolProperty"]
    {
        package.names.add(String.from(name))
    }

    for nameIndex in [1_u32, 2, 3, 4]
    {
        package.imports.add(ObjectImport{nameIndex: nameIndex})
    }

    for index in 6_u32
    {
        let start = package.data.count
        package.data.add(0)
        switch index
        {
        case 0:
            graphProperty(ref package.data, 6, 14, [], 0x10)
        case 1:
            graphProperty(ref package.data, 5, 12, [3_u8, 0, 0, 0])
            graphProperty(ref package.data, 7, 12, [5_u8, 0, 0, 0])
        case 2:
            graphProperty(ref package.data, 7, 12, [4_u8, 0, 0, 0])
            graphProperty(ref package.data, 8, 12, [6_u8, 0, 0, 0])
        default:
            graphProperty(ref package.data, 6 + index, 13, [0_u8, 0, 128, 63])
        }
        package.data.addLittleEndian(0_u64)
        let classIndex = -cast(s32, Math.min(index + 1, 4))
        package.exports.add({classIndex: classIndex, nameIndex: 1, offset: start, size: package.data.count - start})
    }

    var mounts: ProjectMounts
    let base     = cast(u32, SurfaceInput.BaseColor)
    let emissive = cast(u32, SurfaceInput.Emissive)
    let bundled  = expect readSurface(ref mounts, ref package, package.exports[0])
    Swag.require(bundled.values[base].factor == Vector4{1, 0, 0, 1})
    Swag.require(bundled.values[emissive].factor == Vector4{0, 0, 1, 1})

    // Turning off Material Attributes reactivates the individual editor pins.
    package.data[25] = 0
    let direct = expect readSurface(ref mounts, ref package, package.exports[0])
    Swag.require(direct.values[base].factor == Vector4{0, 1, 0, 1})
    Swag.require(not direct.values[emissive].present)
}

#test
{
    var package = Package{version: 1012}
    for name in ["None", "InputType", "NameProperty", "FunctionInput_Vector2", "PreviewValue", "StructProperty"]
    {
        package.names.add(String.from(name))
    }
    package.data.add(0)
    graphProperty(ref package.data, 1, 2, [3_u8, 0, 0, 0, 0, 0, 0, 0])
    graphProperty(ref package.data, 4, 5, [0_u8, 0, 128, 63, 0, 0, 0, 64, 0, 0, 0, 0, 0, 0, 0, 0])
    package.data.addLittleEndian(0_u64)
    let input = ObjectExport{offset: 0, size: package.data.count}
    var lanes: [4] f32
    let width = expect materialInputDefault(ref package, input, lanes)
    Swag.require(width == 2 and lanes[0] == 1 and lanes[1] == 2)
}

// A projected graph can sample independent color, normal and mask textures.
#test
{
    var mounts: ProjectMounts
    var parameters: MaterialParameters
    var graph = MaterialColorGraph{mounts: ref mounts, parameters: ref parameters}
    Swag.require(graph.textureMap("A", true) == "ShaderColor0")
    Swag.require(graph.textureMap("B", true) == "ShaderColor1")
    Swag.require(graph.textureMap("C", true) == "ShaderColor2")
    Swag.require(graph.textureMap("A", false) == "ShaderData0")
    Swag.require(graph.textureMap("A", false, true) == "ShaderData1")
    Swag.require(graph.textureMap("D", false) == "ShaderData2")
    Swag.require(graph.textureMap("C", true) == "ShaderColor2")
    Swag.require(graph.textures.count == 6)
    Swag.require(graph.textureMap("E", true) == "ShaderColor3")
    Swag.require(graph.textureMap("F", true) == "0" and graph.textures.back().linearColor)
    Swag.require(graph.textureMap("F", true) == "0" and graph.textures.count == 8)
    Swag.require(graph.textureMap("G", false) == "ShaderData3")
    Swag.require(graph.textureMap("H", false) == "ShaderData4")
    Swag.require(graph.textureMap("I", false) == "ShaderData5")
    Swag.require(graph.textureMap("J", false) == "ShaderData6" and graph.textures.count == 12)
    Swag.require(graph.textureMap("K", false) == "1" and not graph.textures.back().linearColor)
    Swag.require(graph.textureMap("K", true) == "2" and graph.textures.back().linearColor)
}

// The channels of a texture share one read, and a layer reads none where its weight is zero. A weight that reads the layer
// itself cannot guard it.
#test
{
    var mounts: ProjectMounts
    var parameters: MaterialParameters
    var graph   = MaterialColorGraph{mounts: ref mounts, parameters: ref parameters}
    let uv      = graph.texCoord(0)
    let base    = graph.constant({0.2, 0.3, 0.4, 0}, 3)
    let weight  = graph.sampleTexture("ShaderData0", uv, 1)
    let layer   = graph.sampleTexture("ShaderColor0", uv, 0)
    let gloss   = graph.sampleTexture("ShaderColor0", uv, 2)
    let covered = graph.blend(base, graph.apply("(@0 * @1)", [layer, gloss], 3), weight, 3)
    let code    = graph.write([covered.id])
    let read    = Utf8.indexOf(code, ".ShaderColor0")
    Swag.require(read != Swag.U64.Max and not Utf8.contains(code.toString()[read + 1 to], ".ShaderColor0"))
    Swag.require(Utf8.contains(code, "if Swag.vecAny(") and Utf8.contains(code, "Swag.vecSelect("))

    // The weight is known before the branch that reads the layer.
    Swag.require(Utf8.indexOf(code, ".ShaderData0") < Utf8.indexOf(code, "if Swag.vecAny("))
    Swag.require(Utf8.indexOf(code, "if Swag.vecAny(") < Utf8.indexOf(code, ".ShaderColor0"))

    // Another output that needs the layer everywhere leaves it without a guard.
    Swag.require(not Utf8.contains(graph.write([covered.id, gloss.id]), "if Swag.vecAny("))
    let own = graph.blend(base, layer, gloss, 3)
    Swag.require(not Utf8.contains(graph.write([own.id]), "if Swag.vecAny("))
}

// Panning preserves UV derivatives. Fresnel depends on the viewer and the surface normal.
#test
{
    var mounts: ProjectMounts
    var parameters: MaterialParameters
    var package = linkedMaterialGraph(false)
    var frame = MaterialGraphScope{source: ref package}
    let input: [8] u8 = [6, 0, 0, 0, 0, 0, 0, 0]
    var graph = MaterialColorGraph{mounts: ref mounts, parameters: ref parameters}
    package.names[12] = String.from("MaterialExpressionPanner")
    let uv = expect graph.lower(ref frame, input, 0)
    Swag.require(uv.variation == .Projected and uv.components == 2)
    Swag.require(Utf8.contains(graph.write([uv.id]).toString(), "input.time"))
    package.names[12] = String.from("MaterialExpressionFresnel")
    var other = MaterialColorGraph{mounts: ref mounts, parameters: ref parameters}
    var fresnel = MaterialGraphScope{source: ref package}
    let factor = expect other.lower(ref fresnel, input, 0)
    Swag.require(factor.variation == .Fragment and factor.components == 1)
    Swag.require(Utf8.contains(other.write([factor.id]).toString(), "input.shadingNormal"))
    Swag.require(Utf8.contains(other.write([factor.id]).toString(), "input.cameraPosition"))
    Swag.require(Utf8.contains(other.write([factor.id]).toString(), "Swag.pow"))
}

private func linkedMaterialGraph(custom: bool)->Package
{
    var package = Package{version: 1012}
    for name in ["None", "Material", "MaterialExpressionLinearInterpolate", "MaterialExpressionVertexColor",
                 "MaterialExpressionConstant3Vector", "BaseColor", "A", "B", "Alpha",
                 "R", "StructProperty", "FloatProperty", "MaterialExpressionDotProduct",
                 "MaterialExpressionTextureCoordinate", "MaterialExpressionCustom", "Code", "Inputs",
                 "OutputType", "InputName", "Input", "VC", "UV", "StrProperty", "NameProperty",
                 "ArrayProperty", "CMOT_Float1"]
    {
        package.names.add(String.from(name))
    }

    for nameIndex in [1_u32, 2, 3, 4, custom ? 14 : 12, 13]
    {
        package.imports.add(ObjectImport{nameIndex: nameIndex})
    }

    for index in 7_u32
    {
        let start = package.data.count
        package.data.add(0)
        switch index
        {
        case 0:
            graphProperty(ref package.data, 5, 10, [2_u8, 0, 0, 0, 0, 0, 0, 0])
        case 1:
            graphProperty(ref package.data, 6, 10, [4_u8, 0, 0, 0, 0, 0, 0, 0])
            graphProperty(ref package.data, 7, 10, [5_u8, 0, 0, 0, 0, 0, 0, 0])
            graphProperty(ref package.data, 8, 10, [6_u8, 0, 0, 0, 0, 0, 0, 0])
        case 3, 4:
            graphProperty(ref package.data, index == 3 ? 9 : 7, 11, [0_u8, 0, 128, 63])
        case 5:
            if custom
            {
                const Body = """
                    uint3 bytes = (uint3)round(saturate(float3(VC,.25,.5))*255.);
                    uint id = (bytes.r << 16) | (bytes.g << 8) | bytes.b;
                    if (!(id == 0u || ((id & 255u) == 128u && bytes.r > 128u && 4294967294u != 4294967295u)))
                        return 0.;
                    if (bytes.r < 128u) { return 1.; }
                    float2 scaled = UV.xy * float2(1.,.5);
                    scaled.x += fwidth(UV.x);
                    float edge = smoothstep(.5,1.5,scaled.x);
                    return VC * lerp(.25,1.25,edge);
                    """
                var code: Array!{u8}
                code.addLittleEndian(cast(u32, Body.count + 1))
                code.add(cast([..] const u8, Body))
                code.add(0)
                graphProperty(ref package.data, 15, 22, code.toSlice())
                graphProperty(ref package.data, 17, 23, [25_u8, 0, 0, 0, 0, 0, 0, 0])

                var inputs: Array!{u8}
                inputs.addLittleEndian(2_u32)
                graphProperty(ref inputs, 18, 23, [20_u8, 0, 0, 0, 0, 0, 0, 0])
                graphProperty(ref inputs, 19, 10, [3_u8, 0, 0, 0, 1, 0, 0, 0])
                inputs.addLittleEndian(0_u64)
                graphProperty(ref inputs, 18, 23, [21_u8, 0, 0, 0, 0, 0, 0, 0])
                graphProperty(ref inputs, 19, 10, [7_u8, 0, 0, 0, 0, 0, 0, 0])
                inputs.addLittleEndian(0_u64)
                graphProperty(ref package.data, 16, 24, inputs.toSlice())
            }
            else
            {
                graphProperty(ref package.data, 6, 10, [3_u8, 0, 0, 0, 1, 0, 0, 0])
                graphProperty(ref package.data, 7, 10, [7_u8, 0, 0, 0, 0, 0, 0, 0])
            }
        default: break
        }

        package.data.addLittleEndian(0_u64)
        let classes = [-1_s32, -2, -3, -4, -4, -5, -6]
        let classIndex = classes[index]
        package.exports.add({classIndex: classIndex, nameIndex: 1, offset: start, size: package.data.count - start})
    }

    return #move package
}

private func verifyImportedBlend(custom: bool)
{
    let package = linkedMaterialGraph(custom)
    var scene: Prism.Scene
    var library: MaterialLibrary
    var mounts: ProjectMounts
    let material = library.material(ref scene, ref mounts, ref package, 1)
    Swag.require(material == 0 and scene.materialShaders.count == 1)
    Swag.require(scene.materials[material].materialShader == 0)
    let shader = scene.materialShaders[0].source.toString()
    Swag.require(Utf8.contains(shader, "splat4(input.vertexColor[0])"))
    Swag.require(Utf8.contains(shader, "surface.baseColor = v"))
    Swag.require(library.report.issues.isEmpty())

    var mesh: Prism.Mesh
    var part = Prism.Primitive{material: material}
    part.positions.add([Vector3{-1, -1, 0}, {1, -1, 0}, {1, 1, 0}, {-1, 1, 0}])
    part.normals.add([Vector3.UnitZ, Vector3.UnitZ, Vector3.UnitZ, Vector3.UnitZ])
    part.colors.add([Vector4{0, 1, 1, 1}, {1, 1, 1, 1}, {1, 1, 1, 1}, {0, 1, 1, 1}])
    part.texCoordSets.resize(1)
    part.texCoordSets[0].add([Vector2{0.5, 0}, {1.5, 0}, {1.5, 0}, {0.5, 0}])
    part.indices.add([0_u32, 1, 2, 0, 2, 3])
    mesh.primitives.add(#move part)
    scene.meshes.add(#move mesh)
    scene.nodes.add({mesh: 0})
    scene.roots.add(0)

    let device = expect Prism.openCpuDevice()
    defer Gpu.CpuDevice.close(device)
    var renderer = expect Prism.Renderer.create(device, {quality: .Low, cook: {enabled: false}})
    renderer.settings.mode = .Neutral
    expect renderer.upload(ref scene)
    let gpu: Prism.IDevice = device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    expect renderer.render(ref world, {distance: 3, sceneRadius: 2}, target, {0, 0, 0, 1})
    let image = expect Prism.readTarget(device, target)
    let left  = image.pixelColor(19, 32)
    let right = image.pixelColor(44, 32)
    Swag.require(left.r > left.b and right.b > right.r)
}

// Both the regular graph and its equivalent HLSL fragment become cooked Swag shaders.
#test
{
    verifyImportedBlend(false)
    verifyImportedBlend(true)
}

// The Interchange function input stores the pin name as well as the expression.
#test
{
    var package = Package{version: 1012}
    for name in ["None", "Material", "MaterialExpressionMaterialFunctionCall", "MaterialExpressionConstant3Vector",
                 "/Interchange/Functions/MF_PhongToMetalRoughness", "BaseColor", "MaterialFunction",
                 "FunctionInputs", "Input", "DiffuseColor", "AmbientColor", "R", "B",
                 "StructProperty", "ObjectProperty", "ArrayProperty", "FloatProperty"]
    {
        package.names.add(String.from(name))
    }

    for index in 1_u32 to 4
    {
        package.imports.add(ObjectImport{nameIndex: index})
    }

    var pins: Array!{u8}
    pins.addLittleEndian(2_u32)
    for name, index in [10_u32, 9]
    {
        let input: [16] u8 = [cast(u8, index + 3), 0, 0, 0, 0, 0, 0, 0, cast(u8, name), 0, 0, 0, 0, 0, 0, 0]
        graphProperty(ref pins, 8, 13, input)
        pins.addLittleEndian(0_u64)
    }

    for index in 4_u32
    {
        let start = package.data.count
        package.data.add(0)
        switch index
        {
        case 0:
            graphProperty(ref package.data, 5, 13, [2_u8, 0, 0, 0, 0, 0, 0, 0])
        case 1:
            graphProperty(ref package.data, 6, 14, [252_u8, 255, 255, 255])
            graphProperty(ref package.data, 7, 15, pins.toSlice())
        case 2, 3:
            graphProperty(ref package.data, index == 2 ? 11 : 12, 16, [0_u8, 0, 128, 63])
        }
        package.data.addLittleEndian(0_u64)
        let classIndex = -cast(s32, Math.min(index + 1, 3))
        package.exports.add({classIndex: classIndex, nameIndex: 1, offset: start, size: package.data.count - start})
    }

    var mounts: ProjectMounts
    let material = expect readSurface(ref mounts, ref package, package.exports[0])
    let base = ref material.values[cast(u32, SurfaceInput.BaseColor)]
    Swag.require(base.present and base.factor == Vector4{0, 0, 1, 1})
    Swag.require(material.approximate)
}

// A height gradient has a top-origin tangent normal and keeps its wrapping at texture borders.
#test
{
    var height = Pixel.Image.create(3, 1, .RGBA8, [0_u8, 0, 0, 255, 128, 0, 0, 255, 255, 0, 0, 255])
    let normal = expect normalFromHeight(ref height, false)
    Swag.require(normal.pixels[0] > 128 and normal.pixels[4] < 128 and normal.pixels[8] > 128)
    Swag.require(normal.pixels[5] == 128 and normal.pixels[6] > 200 and normal.pixels[7] == 255)
}

// Packed roughness and metalness writes every channel, so that the same sources always cook to the same bytes.
#test
{
    var rough = Pixel.Image.create(2, 1, .RGBA8)
    for index in rough.pixels.count
    {
        rough.pixels[index] = cast(u8, index * 10)
    }

    let packed = expect packRoughMetal(ref rough, null, 1, 0)
    Swag.require(packed.width == 2 and packed.height == 1)
    Swag.require(packed.pixels.toSlice() == [255_u8, 10, 255, 255, 255, 50, 255, 255])
}

// A package omits an overridden exposure value that equals the default of Unreal.
#test
{
    var package = Package{version: 1018}
    for name in ["None", "BoolProperty", "bOverride_AutoExposureBias", "bOverride_AutoExposureMinBrightness",
                 "bOverride_AutoExposureMaxBrightness"]
    {
        package.names.add(String.from(name))
    }

    var settings: Array!{u8}
    for field in [2_u32, 3, 4]
    {
        graphProperty(ref settings, field, 1, [], 0x10)
    }

    settings.addLittleEndian(0_u64)
    let metering = expect readCameraMetering(ref package, settings.toSlice(), true, 1)
    Swag.require(metering.compensation == 0, "the default bias was read as no bias")
    Swag.require(metering.maxEv100 - metering.minEv100 == 30)
}

// A sky light whose own cubemap the project lacks, as it does those of the engine, gives no light: the sky that
// lights the models without one must not take its place. One that captures its level leaves the choice open.
#test
{
    for specified in [true, false]
    {
        var package: Package
        for name in ["None", "SourceType", "Cubemap", "ByteProperty", "ObjectProperty", "ESkyLightSourceType",
                     "SLS_SpecifiedCubemap", "SLS_CapturedScene", "/Engine/EngineResources/GrayLightTextureCube"]
        {
            package.names.add(String.from(name))
        }

        package.imports.add({nameIndex: 8})
        let kind: [9] u32 = [1, 0, 3, 0, 8, 0, 5, 0, 0]
        package.data.add(Swag.makeSlice(cast([*] const u8, kind), 32))
        package.data.add(0)
        let source: [2] u32 = [specified ? 6_u32 : 7, 0]
        package.data.add(Swag.makeSlice(cast([*] const u8, source), #sizeof(source)))
        let cube: [6] u32 = [2, 0, 4, 0, 4, 0]
        package.data.add(Swag.makeSlice(cast([*] const u8, cube), #sizeof(cube)))
        package.data.add(0)
        package.data.addLittleEndian(cast(u32, -1_s32))
        package.data.add([0_u8, 0, 0, 0, 0, 0, 0, 0])

        var mounts:   ProjectMounts
        var lighting: LightingReader
        var missing = false
        catch lighting.readSkyCube(ref mounts, ref package, {size: package.data.count})
        {
            missing = true
        }

        Swag.require(missing == specified and lighting.skyCube.isValid() == specified)
        if specified
        {
            for value in Swag.makeSlice(cast([*] const f32, lighting.skyCube.pixels.storage()), cast(u64, lighting.skyCube.width * lighting.skyCube.height) * 3)
            {
                Swag.require(value == 0)
            }
        }
    }
}

// The sky light of a data layer that the level does not activate lights nothing, and a level that has no other stays
// without a sky. An active layer, or one that the level does not describe, keeps its light.
#test
{
    func settle(layers, idle: Array!{String}, ordinary: f32)->LightingReader
    {
        var result: LightingReader
        result.skyIntensity = 100
        result.skyLights    = 1
        result.skyCube      = Pixel.Image.create(8, 4, .RGBF32)
        result.deferSky(layers, {}, ordinary, ordinary >= 0 ? 1 : 0)
        result.idleLayers = idle
        result.settleLayerSkies()
        return #move result
    }

    var yellow, both: Array!{String}
    yellow.add("/Game/Yellow")
    both.add(["/Game/Yellow", "/Game/Green"])

    let hidden = settle(yellow, both, -1)
    Swag.require(hidden.skyIntensity == 0 and hidden.skyLights == 0 and hidden.skyCube.width == 16)

    let shown = settle(both, yellow, -1)
    Swag.require(shown.skyIntensity == 100 and shown.skyLights == 1 and shown.skyCube.width == 8)
    Swag.require(settle(yellow, {}, -1).skyIntensity == 100)

    // The light of the level itself stays when that of the layer goes.
    let level = settle(yellow, both, 2)
    Swag.require(level.skyIntensity == 2 and level.skyLights == 1 and not level.skyCube.isValid())
}

// The layers of an actor and the state of those of the level come from their saved properties.
#test
{
    var package = Package{version: 1010}
    for name in ["None", "DataLayerAssets", "ArrayProperty", "SoftObjectProperty", "DataLayerAsset", "ObjectProperty",
                 "InitialRuntimeState", "ByteProperty", "EDataLayerRuntimeState", "EDataLayerRuntimeState::Loaded",
                 "EDataLayerRuntimeState::Activated", "/Game/Yellow"]
    {
        package.names.add(String.from(name))
    }

    package.imports.add({nameIndex: 11})
    func words(package: *Package, values: [..] const u32)
    {
        package.data.add(Swag.makeSlice(cast([*] const u8, values.buffer), values.count * 4))
    }

    // The actor is in the second of two layers.
    words(ref package, [1_u32, 0, 2, 0, 8, 0, 3, 0])
    package.data.add(0)
    words(ref package, [1_u32, 1, 0, 0])
    let actor = package.data.count
    var paths: Array!{String}
    paths.add(["/Game/Green", "/Game/Yellow"])
    let layers = expect readDataLayers(ref package, {size: actor}, paths.toSlice())
    Swag.require(layers.count == 1 and layers[0] == "/Game/Yellow")

    for state in [0_u32, 9, 10]
    {
        let start = package.data.count
        words(ref package, [4_u32, 0, 5, 0, 4, 0])
        package.data.add(0)
        words(ref package, [Swag.U32.Max])
        if state
        {
            words(ref package, [6_u32, 0, 7, 0, 8, 0, 8, 0])
            package.data.add(0)
            words(ref package, [state, 0])
        }

        words(ref package, [0_u32, 0])
        let layer = expect readDataLayer(ref package, {offset: start, size: package.data.count - start})
        Swag.require(layer.asset == "/Game/Yellow" and layer.active == (state == 10))
    }
}
