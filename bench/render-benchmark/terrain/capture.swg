#global private

using Core, Core.Math, Prism

const TileLimit     = 160_u32
const RequestLimit  = 16_u32
const GeometryBytes = 32_u64 * 1024 * 1024
const TextureBytes  = 4_u64 * 1024 * 1024

struct Shot
{
    name:            string
    eye:             Vector2
    look:            Vector2
    eyeAboveGround:  f32
    lookAboveGround: f32
    verticalFov:     f32
}

internal func periodicNoise(x, z: f32, period, seed: s32)->f32
{
    let ix   = cast(s32, Math.floor(x))
    let iz   = cast(s32, Math.floor(z))
    let mask = period - 1
    let tx   = ramp(0, 1, x - ix)
    let tz   = ramp(0, 1, z - iz)
    let a    = blend(lattice(ix & mask, iz & mask, seed), lattice((ix + 1) & mask, iz & mask, seed), tx)
    let b    = blend(lattice(ix & mask, (iz + 1) & mask, seed), lattice((ix + 1) & mask, (iz + 1) & mask, seed), tx)
    return blend(a, b, tz)
}

internal func grain(x, z: f32)->f32
{
    return 0.62 * periodicNoise(x / 8, z / 8, 16, 271) +
           0.28 * periodicNoise(x / 4, z / 4, 32, 293) +
           0.10 * periodicNoise(x / 2, z / 2, 64, 311)
}

func normalMap(path: string) fail
{
    if File.exists(path)
    {
        return
    }

    const Side = 128
    var texels: Array!{u8}
    texels.reserve(Side * Side * 4)
    for row in Side
    {
        let v = cast(f32, row)
        for column in Side
        {
            let u            = cast(f32, column)
            let dx           = grain(u + 1, v) - grain(u - 1, v)
            let dz           = grain(u, v + 1) - grain(u, v - 1)
            let normal       = Vector3{-dx, -dz, 1}.normalized()
            let x            = normal.x
            let y            = normal.y
            let z            = normal.z
            let rgba: [4] u8 = [cast(u8, (0.5 + 0.5 * x) * 255), cast(u8, (0.5 + 0.5 * y) * 255),
                                cast(u8, (0.5 + 0.5 * z) * 255), 255]
            texels.add(rgba)
        }
    }

    let image = Pixel.Image.create(Side, Side, .RGBA8, texels.toSlice())
    try image.save(path)
}

func sceneWithMaterial(path: string)->Scene fail
{
    try normalMap(path)
    let info = try File.info(path)
    var result: Scene
    result.images.add(Pixel.Image{})
    result.imageFiles.add(ImageFile{path: String.from(path), size: info.size})
    result.textures.add(Texture{image: 0})
    var stone = Material{metallic: 0, roughness: 0.86, normalScale: 0.47}
    stone.setTexture(.Normal, {texture: 0})
    result.materials.add(stone)
    return result
}

internal func renderSettings(kind: Landscape)->RenderSettings
{
    var result: RenderSettings
    result.setQuality(.Reference)
    result.samples                 = 1
    result.background              = .Environment
    result.toneMapper              = .AgxPunchy
    result.exposure                = {kind == .Alpine ? 1.05 : 0.76}
    result.environmentIntensity    = 0.72
    result.solarSky                = {hour: kind == .Alpine ? 14.7 : 9.25, atmosphere: .Clear}
    result.shadows.atlasSize       = 2048
    result.shadows.cascadeSize     = 1024
    result.shadows.cascadeCount    = 3
    result.shadows.cascadeDistance = 11_000
    result.shadows.normalOffset    = 0.75
    result.shadows.slopeBias       = 1
    result.volumetricFog           = {enabled: true, density: 0.000038, baseHeight: 190, heightFalloff: 0.0009,
                                      maxDistance: 14_000, horizon: 18_000, tileSize: 24, slices: 24, noiseStrength: 0}
    result.globalIllumination = {enabled: true, probeSpacing: 350, probeCounts: [5, 4, 5], cascades: 3,
                                 raysPerProbe: 64, rayBudget: 3200, hysteresis: 0.9}
    return result
}

func cameraFor(field: *const HeightField, shot: Shot, focus: WorldCell)->OrbitCamera
{
    let offsetX = cast(f32, focus.x - Origin.x) * FinestCellMeters
    let offsetZ = cast(f32, focus.z - Origin.z) * FinestCellMeters
    let eye     = Vector3{shot.eye.x - offsetX, field.elevation(shot.eye.x, shot.eye.y) + shot.eyeAboveGround, shot.eye.y - offsetZ}
    let look    = Vector3{shot.look.x - offsetX, field.elevation(shot.look.x, shot.look.y) + shot.lookAboveGround, shot.look.y - offsetZ}
    let back    = eye - look
    let length  = back.length()
    return {target: look, distance: length, yaw: Angle.fromRadians(Math.atan2(back.x, back.z)),
            pitch: Angle.fromRadians(Math.asin(back.y / length)), verticalFov: Angle.fromDegrees(shot.verticalFov), sceneRadius: 16_384}
}

func sampleRegion(dir: string, field: *const HeightField, scene: *const Scene, terrain: *TerrainStreaming, x, z: s32) fail
{
    let path = Path.combine(dir, Format.toString("relief-%-%.terrain", x, z))
    if not File.exists(path)
    {
        let tile = WorldCell{Origin.x + x * RegionCells, Origin.z + z * RegionCells}
        let kind = field.kind
        try scene.writeTerrain(path, tile, RootLevel, func|field|(wx, wz) fail => field.surface(wx, wz), {cellSize: FinestCellMeters, quads: 32, material: 0, texturePeriod: 16,
                                                                                                          displacement: func|kind|(wx, wz, spacing) fail => landscapeRelief(kind, wx, wz, spacing)})
        Console.printf("cooked %\n", path)
    }

    var region = try TerrainRegion.open(path, FinestCellMeters)
    try terrain.mount(ref region)
}

func focusFor(shot: Shot)->WorldCell
{
    return {Origin.x + cast(s32, Math.floor(shot.eye.x / FinestCellMeters)),
            Origin.z + cast(s32, Math.floor(shot.eye.y / FinestCellMeters))}
}

private struct WarmCameraSample
{
    updateMicros, renderMicros, elapsedMicros: u64
    requested, newRequests, meshResident, meshActive, proxies, imageDrawable, imageActive: u32
    triangles: u64
    morphs, pending: u32
    ready: bool
}

internal func warmCamera(gpu: IDevice, renderer: *Renderer, terrain: *TerrainStreaming, world: *RenderWorld, camera: OrbitCamera, focus: WorldCell, viewportHeight: u32 = 0, viewportWidth: u32 = 0, trace = false, vulkan: maybe *VulkanDevice = null, waitCoverage = false) fail
{
    let target = try gpu.createTarget({width: 80, height: 45})
    defer gpu.destroyTarget(target)
    let shadows = renderer.settings.shadows.enabled
    let fog     = renderer.settings.volumetricFog.enabled
    if not waitCoverage
    {
        renderer.settings.shadows.enabled       = false
        renderer.settings.volumetricFog.enabled = false
    }
    defer
    {
        renderer.settings.shadows.enabled       = shadows
        renderer.settings.volumetricFog.enabled = fog
    }

    var samples: Array!{WarmCameraSample}
    var elapsed: Time.Stopwatch
    let timeoutText = Env.variable("SWAG_PRISM_TERRAIN_WARMUP_SECONDS")
    let timeoutSeconds = timeoutText.isEmpty() ? 60_u32 : try StrConv.toU32(timeoutText)
    if not timeoutSeconds
    {
        fail Errors.BadParameterError{"terrain warm-up timeout must be positive"}
    }
    let timeoutMillis = cast(u64, timeoutSeconds) * 1000
    elapsed.start()
    defer
    {
        if trace
        {
            Console.printf("flight-warmup shadows=% fog=% target=80x45 viewport=%x%\n", renderer.settings.shadows.enabled,
                           renderer.settings.volumetricFog.enabled, viewportWidth, viewportHeight)
            for ref sample, step in samples
            {
                Console.printf("flight-warmup-step step=% elapsed_us=% update_us=% render_us=% requested=% new=% mesh_resident=% mesh_active=% proxies=% image_drawable=% image_active=% triangles=% morphs=% pending_shader_cooks=% ready=%\n",
                               step, sample.elapsedMicros, sample.updateMicros, sample.renderMicros, sample.requested, sample.newRequests,
                               sample.meshResident, sample.meshActive, sample.proxies, sample.imageDrawable, sample.imageActive, sample.triangles,
                               sample.morphs, sample.pending, sample.ready)
            }
        }
    }

    var readyFrames = 0_u32
    while elapsed.elapsedMilliseconds() < timeoutMillis
    {
        var timer: Time.Stopwatch
        if trace
        {
            timer.start()
        }
        let terrainStats = viewportHeight ? try terrain.updateView(camera, viewportHeight, 0.125, viewportWidth: viewportWidth) : try terrain.update(focus, 0.125)
        let updateMicros = trace ? timer.elapsedMicroseconds() : 0
        if trace
        {
            timer.restart()
        }
        try renderer.render(world, camera, target, {})
        let renderMicros = trace ? timer.elapsedMicroseconds() : 0
        let mesh   = renderer.meshStreamingStats()
        let images = renderer.imageStreamingStats()
        var pending: u32
        if (waitCoverage or trace) and vulkan
        {
            pending = vulkan.stats().pendingPipelines
        }
        let pipelinesReady = not waitCoverage or (vulkan and pending == 0)
        let ready = terrainStats.requested > (viewportHeight ? 0_u32 : 4_u32) and
                    mesh.resident == mesh.active and
                    mesh.proxies >= mesh.active and
                    images.active > 0 and
                    images.drawable == images.active and
                    (not waitCoverage or mesh.drawnTriangles > 0) and pipelinesReady and
                    not terrainStats.newRequests and not terrainStats.morphingGroups
        if trace
        {
            samples.add({updateMicros, renderMicros, elapsed.elapsedMicroseconds(), terrainStats.requested, terrainStats.newRequests,
                         mesh.resident, mesh.active, mesh.proxies, images.drawable, images.active, mesh.drawnTriangles,
                         terrainStats.morphingGroups, pending, ready})
        }
        if terrainStats.requested > TileLimit or
           terrainStats.newRequests > RequestLimit or
           mesh.residentBytes > GeometryBytes or
           images.resident > TextureBytes or
           mesh.failed or
           images.failed
        {
            fail Errors.BadParameterError{"terrain fixture exceeded its streaming budget or failed to load"}
        }

        readyFrames = ready ? readyFrames + 1 : 0
        if readyFrames >= 6
        {
            return
        }

        if not ready
        {
            Threading.Thread.sleep(2_ms)
        }
    }

    let mesh = renderer.meshStreamingStats()
    let images = renderer.imageStreamingStats()
    let pending = vulkan ? vulkan.stats().pendingPipelines : 0
    Console.printf("terrain warmup: %/% meshes, % proxies, %/% textures, % triangles, % pending shader cooks\n", mesh.resident, mesh.active, mesh.proxies, images.drawable, images.active, mesh.drawnTriangles, pending)
    fail Errors.BadParameterError{"terrain fixture did not settle"}
}

func capture(gpu: IDevice, dir: string, field: *const HeightField, renderer: *Renderer, terrain: *TerrainStreaming, world: *RenderWorld, shot: Shot, width: u32) fail
{
    let focus = focusFor(shot)
    try terrain.setGridOrigin(focus)
    let camera = cameraFor(field, shot, focus)
    try warmCamera(gpu, renderer, terrain, world, camera, focus)

    let target = try gpu.createTarget({width: width, height: width * 9 / 16})
    defer gpu.destroyTarget(target)
    for _ in 3
    {
        discard try terrain.update(focus, 0.125)
        try renderer.render(world, camera, target, {})
    }

    let image = try Prism.readTarget(gpu, target)
    let path  = Path.combine(dir, Format.toString("%.png", shot.name))
    try image.save(path)
    let meshes = renderer.meshStreamingStats()
    let images = renderer.imageStreamingStats()
    if not meshes.drawnTriangles or not meshes.shadowTriangles or not meshes.proxies
    {
        fail Errors.BadParameterError{"terrain fixture did not render its geometry, shadows or traced proxies"}
    }

    Console.printf("% tiles=% visible=% triangles=% shadow_triangles=% traced_proxies=% mesh_bytes=% texture_bytes=%\n",
                   shot.name,
                   terrain.streamingStats().requested,
                   world.instanceCount(),
                   meshes.drawnTriangles,
                   meshes.shadowTriangles,
                   meshes.proxies,
                   meshes.residentBytes,
                   images.resident)
}

func runLandscape(gpu: IDevice, output: string, kind: Landscape, width: u32) fail
{
    let name  = kind == .Alpine ? "alpine" : "canyon"
    let files = Path.combine(output, name)
    try Directory.create(files, recurse: true)
    let scene    = try sceneWithMaterial(Path.combine(output, "surface-normal.png"))
    let field    = HeightField.create(kind)
    var renderer = try Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, brdfTableSize: 32, brdfTableSamples: 64})
    renderer.settings = renderSettings(kind)
    renderer.setMeshMemoryBudget(GeometryBytes)
    renderer.setImageMemoryBudget(TextureBytes)
    try renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var terrain = try TerrainStreaming.create(ref renderer,
                                              ref world,
                                              Origin,
                                              FinestCellMeters,
                                              RootLevel,
                                              {maxTiles: TileLimit, requestsPerFrame: RequestLimit, transitionSeconds: 0.25})
    const TilesPerRegion = ((1_u32 << (2 * (RootLevel + 1))) - 1) / 3
    try terrain.reserveTiles(4 * TilesPerRegion)
    for z in 2_s32
    {
        for x in 2_s32
        {
            try sampleRegion(files, ref field, ref scene, ref terrain, cast(s32, x), cast(s32, z))
        }
    }

    let overview = kind == .Alpine ?
                   Shot{"alpine-overview", {9280, 14700}, {7850, 6650}, 2850, 500, 48} :
                   Shot{"canyon-overview", {11450, 13860}, {7750, 7750}, 2100, 150, 45}
    let detail = kind == .Alpine ?
                 Shot{"alpine-detail", {6820, 10420}, {8200, 8820}, 265, 85, 49} :
                 Shot{"canyon-detail", {7550, 10730}, {8440, 8640}, 460, 110, 53}
    try capture(gpu, output, ref field, ref renderer, ref terrain, ref world, overview, width)
    try capture(gpu, output, ref field, ref renderer, ref terrain, ref world, detail, width)
}

func run(args: [..] const string) fail
{
    if args.count < 1 or
       args.count > 4 or
       (args.count > 1 and
        args[1] != "alpine" and
        args[1] != "canyon" and
        args[1] != "both" and
        args[1] != "ground" and
        args[1] != "wide" and args[1] != "flight")
    {
        fail Errors.BadParameterError{"usage: terrainviews OUTPUT [alpine|canyon|both|wide|ground|flight] [width] [flightFrames]"}
    }

    let mode = args.count == 1 ? "both" : args[1]
    let width = args.count >= 3 ? try StrConv.toU32(args[2]) : 720_u32
    let maxWidth = mode == "flight" ? 3840_u32 : 1920_u32
    if width < 160 or width > maxWidth
    {
        fail Errors.BadParameterError{Errors.mkString(Format.toString("capture accepts a width from 160 to % pixels, found %", maxWidth, width))}
    }

    let output = try Path.absolute(args[0])
    try Directory.create(output, recurse: true)
    let cache = Path.combine(output, "cache")
    var startup: Time.Stopwatch
    startup.start()
    if mode == "flight" and Env.variable("SWAG_PRISM_TERRAIN_VULKAN") == "1"
    {
        let fallback = Env.variable("SWAG_PRISM_TERRAIN_ASYNC_PIPELINES") == "1"
        let vulkan = try Prism.openVulkanDevice({cacheDirectory: cache, shaderFallbacks: fallback,
                                           validation: Env.variable("SWAG_PRISM_VALIDATION") == "1"})
        defer VulkanDevice.close(vulkan)
        let frames = args.count == 4 ? try StrConv.toU32(args[3]) : 96_u32
        try captureFlight(vulkan, output, width, frames, ref startup, vulkan)
        return
    }

    let cpu = try Prism.openCpuDevice({cacheDirectory: cache})
    defer CpuDevice.close(cpu)
    let gpu: IDevice = cpu
    if mode == "flight"
    {
        let frames = args.count == 4 ? try StrConv.toU32(args[3]) : 96_u32
        try captureFlight(gpu, output, width, frames, ref startup)
        return
    }

    if args.count == 4
    {
        fail Errors.BadParameterError{"only the flight mode takes a frame count"}
    }

    if mode == "alpine" or mode == "both" or mode == "wide"
    {
        try runLandscape(gpu, output, .Alpine, width)
    }

    if mode == "canyon" or mode == "both" or mode == "wide"
    {
        try runLandscape(gpu, output, .Canyon, width)
    }

    if mode == "alpine" or mode == "both" or mode == "ground"
    {
        try captureGround(gpu, output, .Alpine, width)
    }

    if mode == "canyon" or mode == "both" or mode == "ground"
    {
        try captureGround(gpu, output, .Canyon, width)
    }
}

#main
{
    expect run(Env.arguments()[1 to])
}
