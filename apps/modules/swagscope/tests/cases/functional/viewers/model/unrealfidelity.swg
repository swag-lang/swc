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

    scene.nodes[1].rotation = Quaternion.fromAxisAngle({0, 0, 1}, 0.7)
    Swag.require(lighting.daylightDirection(ref scene) == Vector3{})
}

#test
{
    var scene: Prism.Scene
    scene.images.add(Pixel.Image.create(1, 1, .RGBA8, [0_u8, 0, 0, 255]))
    scene.images.add(Pixel.Image.create(1, 1, .RGBA8, [255_u8, 255, 255, 255]))
    scene.textures.add([Prism.Texture{image: 0}, {image: 1}])
    var value = SurfaceValue{blendWeight: {0.5, 0.5, 0.5, 0.5}}
    value.blend.add(SurfaceValue{factor: {1, 1, 1, 1}})
    value.blend.add(SurfaceValue{factor: {1, 1, 1, 1}})
    let mixed    = expect blendColorImages(ref scene, {texture: 0}, {texture: 1}, ref value)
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

    var surface: SurfaceSource
    surface.values[cast(u32, SurfaceInput.BaseColor)] = {texture: String.from(Texture), present: true}
    var layers: HashTable!{String, SurfaceSource}
    layers["grass"] = #move surface
    library.landscapes[source] = #move layers
    library.layerNames[layer] = String.from("grass")

    // Repeated palettes and distinct palettes sharing a texture must keep the original cause.
    for palette in [[2_s32, 0], [2, 0], [2, 3]]
    {
        var reason: String
        catch
        {
            discard try library.landscapeMaterial(ref scene, ref mounts, ref package, 1, palette)
        } as error
        {
            reason = String.from(Errors.message(error))
        }

        Swag.require(Utf8.contains(reason, "Layer 'grass' of landscape material 'Terrain.umap#1'"))
        Swag.require(Utf8.contains(reason, Texture))
        Swag.require(Utf8.contains(reason, "Unreal content mount /MissingTerrainPlugin is unavailable"))
    }

    Swag.require(scene.materials.isEmpty())
    Swag.require(library.report.issues.count == 1)
    Swag.require(library.report.issues[0].resource == .Texture)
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
