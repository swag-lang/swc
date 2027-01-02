#global private

using Core, Core.Math

const SeamSide = 80_u32

struct TerrainSeamCapture
{
    picking: PickingBuffer
    depths: Array!{f32}
    lightProjection: Matrix4x4
    shadowSide: u32
    triangles: u64
}

func captureTerrainSeam(renderer: *Renderer, terrain: *TerrainStreaming, world: *RenderWorld, camera: *const OrbitCamera,
                        target: TargetHandle, viewport: u32)->TerrainSeamCapture
{
    Threading.waitUntil("all four terrain patches settle", func|renderer, terrain, world, camera, target, viewport|()->bool
    {
        let cut = expect terrain.updateView(deref camera, viewport, 0.075, viewportWidth: viewport)
        expect renderer.render(world, deref camera, target, {})
        return cut.refinedPatches == 4 and not terrain.refinement.ticket.isValid()
    })

    var result: TerrainSeamCapture
    result.triangles = terrain.streamingStats().refinedTriangles
    result.picking = expect renderer.renderPicking(world, deref camera, target, {})
    expect renderer.render(world, deref camera, target, {})
    Swag.require(renderer.shadows.viewCount == 1 and renderer.shadows.atlas.isValid())
    let view = ref renderer.shadows.views[0]
    let tile = view.tile
    result.shadowSide = tile.size
    result.lightProjection = view.viewProjection
    var raw: Array!{u8}
    expect renderer.device.readTextureBytes({renderer.shadows.atlas}, ref raw)
    let atlas = cast([*] const f32, raw.storage())
    for y in tile.size
    {
        let offset = (tile.y + y) * renderer.shadows.atlasSize + tile.x
        result.depths.add(Swag.makeSlice(atlas + offset, tile.size))
    }

    return result
}

func requireTerrainSeamCoverage(reference, adaptive: *const PickingBuffer)
{
    var checked: u32
    for y in 2_u32 until SeamSide - 2
    {
        for x in 2_u32 until SeamSide - 2
        {
            if reference.hit(x, y).isValid() and reference.hit(x - 2, y).isValid() and reference.hit(x + 2, y).isValid() and
               reference.hit(x, y - 2).isValid() and reference.hit(x, y + 2).isValid()
            {
                Swag.require(adaptive.hit(x, y).isValid(), "the adaptive cut opened a hole in the terrain silhouette")
                checked += 1
            }
        }
    }

    Swag.require(checked > 512)
}

func requireTerrainSeamShadows(reference, adaptive: *const TerrainSeamCapture)
{
    let side = reference.shadowSide
    Swag.require(side == adaptive.shadowSide and reference.lightProjection.m == adaptive.lightProjection.m)
    let toWorld = reference.lightProjection.inverted()
    let depthMeters = (toWorld.transformPoint({0, 0, 1}) - toWorld.transformPoint({})).length()
    var checked: u32
    for y in 2_u32 until side - 2
    {
        for x in 2_u32 until side - 2
        {
            let at = y * side + x
            let expected = reference.depths[at]
            if expected < 1 and reference.depths[at - 2] < 1 and reference.depths[at + 2] < 1 and
               reference.depths[at - 2 * side] < 1 and reference.depths[at + 2 * side] < 1
            {
                let actual = adaptive.depths[at]
                Swag.require(actual < 1, "the adaptive cut opened a hole in the shadow caster")
                Swag.require(Math.abs(expected - actual) * depthMeters <= 0.35, "the adaptive shadow profile moved outside its depth tolerance")
                checked += 1
            }
        }
    }

    Swag.require(checked > 128)
}

// The camera and a low directional light view the shared corner of four
// separately streamed tiles. Both cuts use identical camera and light projections.
#test
{
    var files = documentFiles()
    var scene: Scene
    scene.images.add(Pixel.Image.create(1, 1, .RGBA8, [255_u8, 255, 0, 255]))
    scene.textures.add(Texture{image: 0})
    scene.materials.add(Material{metallic: 0, terrain: {layers: [1, NoMaterial, NoMaterial, NoMaterial]}})
    var material = Material{metallic: 0}
    material.setTexture(.MetallicRoughness, {texture: 0})
    scene.materials.add(material)

    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    renderer.settings = cpuRenderSettings()
    renderer.settings.shadows = {atlasSize: 128, cascadeSize: 128, cascadeCount: 1, depthBias: 0, slopeBias: 0}
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    var world: RenderWorld
    world.extract(ref scene)
    let sun = Matrix4x4.createLookAt({}, {-0.42, -0.3, -0.85}, {0, 1, 0}).inverted()
    discard world.addLight({kind: .Directional, intensity: 2}, sun)
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, {}, 4, 0,
                        {regionRadius: 2, maxTiles: 25, tessellation: {radius: 12, relief: 0.08, seconds: 0.16, maxPatches: 4}})
    for z in 2_s32
    {
        for x in 2_s32
        {
            let name = Format.toString("terrain-seam-%-%.terrain", x, z)
            files.names.add(name)
            let path = Path.combine(files.directory, name)
            expect scene.writeTerrain(path, {x, z}, 0, func||(u, v) fail => TerrainSample{height: cast(f32, 0.08 * u + 0.04 * v)},
                                      {cellSize: 4, quads: 4, material: 0})
            var region = expect TerrainRegion.open(path, 4)
            expect terrain.mount(ref region)
        }
    }

    let target = expect gpu.createTarget({width: SeamSide, height: SeamSide})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {4, 0.5, 4}, distance: 5, pitch: Angle.fromDegrees(14), sceneRadius: 12}
    // A denser viewport requests factor four everywhere at the same projection.
    let reference = captureTerrainSeam(ref renderer, ref terrain, ref world, ref camera, target, 2 * SeamSide)
    let relief = terrain.refinement.anchorField({}, 4, 0.08)
    Swag.require(relief.quads == 16)
    Swag.require(relief.offset(0, 2) == 0 and relief.offset(0.25, 2) == 0)
    Swag.require(Math.abs(relief.offset(0.5, 2) - 0.08 * (7.0 / 27)) < 1e-6)
    Swag.require(Math.abs(relief.offset(2, 2) - 0.08) < 1e-6)
    terrain.clear()
    let adaptive = captureTerrainSeam(ref renderer, ref terrain, ref world, ref camera, target, SeamSide)

    Swag.require(reference.triangles == 4 * 544 and adaptive.triangles == 2 * (160 + 544))
    requireTerrainSeamCoverage(ref reference.picking, ref adaptive.picking)
    requireTerrainSeamCoverage(ref adaptive.picking, ref reference.picking)
    requireTerrainSeamShadows(ref reference, ref adaptive)
    requireTerrainSeamShadows(ref adaptive, ref reference)
}
