#global private

using Core, Core.Math

func terrainSwatch(files: *DocumentFiles, scene: *Scene, name: string, value: [4] u8)->u32
{
    let path = Path.combine(files.directory, name)
    files.names.add(String.from(name))
    var pixels: Array!{u8}
    for 16
    {
        pixels.add(value)
    }

    expect Pixel.Image.create(4, 4, .RGBA8, pixels.toSlice()).save(path)
    let index = cast(u32, scene.textures.count)
    scene.textures.add({image: cast(u32, scene.images.count)})
    addImageFile(scene, path)
    return index
}

func layeredPlate(files: *DocumentFiles)->Scene
{
    var scene = texturedSquares(1, {})
    scene.textures.clear()
    scene.nodes.clear()
    scene.roots.clear()
    scene.materials[0] = Material{metallic: 0, terrain: {layers: [1, 1, 1, 2], heightBlend: 2}}
    let red  = terrainSwatch(files, ref scene, "terrain-red.png", [210_u8, 41, 28, 255])
    let blue = terrainSwatch(files, ref scene, "terrain-blue.png", [22_u8, 74, 221, 255])
    let low  = terrainSwatch(files, ref scene, "terrain-low.png", [0_u8, 220, 0, 255])
    let high = terrainSwatch(files, ref scene, "terrain-high.png", [255_u8, 88, 0, 255])
    var left, right: Material
    left.metallic  = 0
    right.metallic = 0
    left.setTexture(.BaseColor, {texture: red})
    left.setTexture(.MetallicRoughness, {texture: low})
    right.setTexture(.BaseColor, {texture: blue})
    right.setTexture(.MetallicRoughness, {texture: high})
    scene.materials.add(left)
    scene.materials.add(right)
    let plate = ref scene.meshes[0].primitives[0]
    plate.positions.clear()
    plate.normals.clear()
    plate.texCoordSets[0].clear()
    plate.indices.clear()
    let columns: [4] f32 = [-1, -0.46, 0.46, 1]
    for x, column in columns
    {
        let u = (x + 1) * 0.5
        let w = column < 2 ? Vector4{1, 0, 0, 0} : Vector4{0, 0, 0, 1}
        plate.positions.add([Vector3{x, -1, 0}, {x, 1, 0}])
        plate.normals.add([Vector3.UnitZ, Vector3.UnitZ])
        plate.texCoordSets[0].add([Vector2{u, 1}, {u, 0}])
        plate.colors.add([w, w])
        if column < 3
        {
            let start = cast(u32, column * 2)
            let indices: [6] u32 = [start, start + 2, start + 3, start, start + 3, start + 1]
            plate.indices.add(indices)
        }
    }

    discard plate.generateTangents()
    return scene
}

func renderTerrainPalette(device: IDevice, scene: *const Scene, visibility: bool,
                          camera: OrbitCamera = {distance: 3.2, sceneRadius: 2}, textures = 4_u32)->Pixel.Image
{
    var renderer = expect Renderer.create(device, {quality: .Reference, streamOnUpload: false, brdfTableSize: 16, brdfTableSamples: 16})
    renderer.settings = cpuRenderSettings()
    renderer.settings.neutralLighting  = true
    renderer.settings.visibilityBuffer = visibility
    expect renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)
    var stream = expect WorldStreaming.create(ref renderer, ref world)
    const Cell = 7_u64
    let placements: [1] StreamCellPlacement = [{mesh: 0, transform: Matrix4x4.createIdentity()}]
    expect stream.prefetch(Cell, placements)
    stream.setVisible(Cell, true)
    let target = expect device.createTarget({width: 80, height: 64})
    defer device.destroyTarget(target)
    Threading.waitUntil("the terrain palette has all its texture layers", func|renderer = ref renderer, world = ref world, camera = ref camera, target, textures|()->bool
    {
        expect renderer.render(world, deref camera, target, {})
        let stats = renderer.imageStreamingStats()
        return stats.drawable == textures and stats.complete == textures
    })
    discard requireVisibilityPath(ref renderer, false, visibility)
    return expect device.readTarget(target)
}

// Ground-level framing can keep the panoramic far plane and bring the near plane closer.
#test
{
    var camera = OrbitCamera{distance: 18, sceneRadius: 2300}
    let wide   = camera.depthRange()
    Swag.require(wide.nearPlane > 4)
    camera.nearClip = 0.22
    let close = camera.depthRange()
    Swag.require(close.nearPlane == 0.22 and close.farPlane == wide.farPlane)
    camera.nearClip = 6000
    Swag.require(camera.depthRange().nearPlane == wide.nearPlane)
}

#test
{
    var files = documentFiles()
    var scene = layeredPlate(ref files)
    for visibility in [false, true]
    {
        var outputs: Array!{Pixel.Image}
        for language in [ShaderLanguage.Glsl, .Swag]
        {
            let device = expect openCpuGoldenDevice(language: language)
            defer closeCpuTestDevice(device)
            let image = renderTerrainPalette(device, ref scene, visibility)
            let left  = image.pixelColor(20, 32)
            let right = image.pixelColor(59, 32)
            let mid   = image.pixelColor(40, 32)
            Swag.require(left.r > left.b + 24)
            Swag.require(right.b > right.r + 24)
            Swag.require(mid.b > mid.r + 28)
            outputs.add(image)
        }

        Swag.require(countDifferent(outputs[0], outputs[1], 3) <= 8)
    }

    scene.materials[0].terrain.layers[0] = 0
    requireError(try scene.validateTerrainMaterials())
    scene.materials[0].terrain.layers[0] = 1
    scene.materials[0].terrain.layers[3] = 900
    requireError(try scene.validateTerrainMaterials())
}

// Whole terrain phase periods keep the same material after a tile or origin boundary.
#test
{
    var files = documentFiles()
    var scene = layeredPlate(ref files)
    for ref uv in scene.meshes[0].primitives[0].texCoordSets[0]
    {
        deref uv *= 67
    }

    let swag = expect openCpuGoldenDevice(language: .Swag)
    defer closeCpuTestDevice(swag)
    let plain = renderTerrainPalette(swag, ref scene, true)
    scene.materials[0].terrain.macroVariation = 0.5
    let tinted = renderTerrainPalette(swag, ref scene, true)
    Swag.require(countDifferent(plain, tinted, 4) > 100)
    for ref uv in scene.meshes[0].primitives[0].texCoordSets[0]
    {
        deref uv += Vector2{-256, 256}
    }

    let glsl = expect openCpuGoldenDevice(language: .Glsl)
    defer closeCpuTestDevice(glsl)
    let wrapped = renderTerrainPalette(glsl, ref scene, true)
    Swag.require(countDifferent(tinted, wrapped, 3) <= 8)
}

// A striped map follows both a horizontal patch and a wall with collapsed UV0 V coordinates.
// The wall can only show the stripes when V is projected from the surface elevation.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "terrain-stripes.png")
    files.names.add("terrain-stripes.png")
    var pixels: Array!{u8}
    for y in 4
    {
        let color: [4] u8 = y < 2 ? [226, 31, 24, 255] : [25, 77, 222, 255]
        for 4
        {
            pixels.add(color)
        }
    }

    expect Pixel.Image.create(4, 4, .RGBA8, pixels.toSlice()).save(path)
    for horizontal in [false, true]
    {
        var scene = texturedSquares(1, {})
        scene.nodes.clear()
        scene.roots.clear()
        addImageFile(ref scene, path)
        var swatch = Material{metallic: 0}
        swatch.setTexture(.BaseColor, {texture: 0})
        scene.materials[0] = Material{metallic: 0, terrain: {layers: [1, NoMaterial, NoMaterial, NoMaterial], triplanarPeriod: 2}}
        scene.materials.add(swatch)
        let plate = ref scene.meshes[0].primitives[0]
        for ref point, i in plate.positions
        {
            let x = point.x
            let y = point.y
            deref point = horizontal ? Vector3{x, 0, 1 - y} : Vector3{x, y + 1, 0}
            plate.normals[i] = horizontal ? Vector3.UnitY : Vector3.UnitZ
            if not horizontal
            {
                plate.texCoordSets[0][i].y = 0.25
            }
        }

        let camera = horizontal ? OrbitCamera{target: {0, 0, 1}, pitch: Angle.fromDegrees(85), distance: 3.2, sceneRadius: 2} :
                                  OrbitCamera{target: {0, 1, 0}, distance: 3.2, sceneRadius: 2}
        var outputs: Array!{Pixel.Image}
        for language in [ShaderLanguage.Glsl, .Swag]
        {
            let device = expect openCpuGoldenDevice(language: language)
            defer closeCpuTestDevice(device)
            let image = renderTerrainPalette(device, ref scene, horizontal, camera, textures: 1)
            let upper = image.pixelColor(40, 20)
            let lower = image.pixelColor(40, 43)
            Swag.require((upper.r > upper.b + 24 and lower.b > lower.r + 24) or
                         (upper.b > upper.r + 24 and lower.r > lower.b + 24))
            outputs.add(image)
        }

        Swag.require(countDifferent(outputs[0], outputs[1], 3) <= 8)
    }
}
