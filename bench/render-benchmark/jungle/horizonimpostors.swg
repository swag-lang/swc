#global internal

using Core, Core.Math, Prism, Pixel

private const Coverage        = 1_u32 << FinestLevel
private const FirstJunctionId = 1_u64 << 32
private const JunctionPrototypes: [13] u32 = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, UnderstoryMesh]

private func impostorPath(directory: string, mesh: u32)->String
    => Path.combine(directory, Format.toString("mesh-%.swagpack", mesh))

func cookHorizonImpostors(sourcePath, directory: string, options: *const Options) fail
{
    let source = try Scene.load(sourcePath)
    let vulkan = try Prism.openVulkanDevice({shaderFallbacks: false,
                                             cacheDirectory: options.shaderCache.toString()})
    defer VulkanDevice.close(vulkan)
    let device: IDevice = vulkan
    let atlas = options.horizonForest != 0
    for mesh in JunctionPrototypes
    {
        let path = impostorPath(directory, mesh)
        try Impostor.bake(device, ref source, mesh, path.toString(), {resolution: atlas ? 64_u32 : 96_u32, elevations: 3, sunHour: JungleSunHour,
                                                                      environmentIntensity: JungleEnvironmentIntensity, atlas: atlas, relight: atlas})
    }
}

struct HorizonAsset
{
    impostor: Impostor
    first:    u32
}

struct HorizonPlacement
{
    original: StreamCellPlacement
    inverse:  Matrix4x4
}

enum HorizonTier
{
    Canopy
    Impostors
    Geometry
}

private struct JunctionStop
{
    tier:     HorizonTier
    distance: f32
    yaw:      f32
    name:     string
}

private const JunctionRoute: [5] JunctionStop = [
    {.Canopy,    265, 22, "canopy"},
    {.Impostors, 143, 25, "impostors"},
    {.Geometry,  78,  30, "geometry"},
    {.Impostors, 143, 43, "impostors-return"},
    {.Canopy,    265, 48, "canopy-return"}]

private func junctionTier(camera: OrbitCamera, outgoing: HorizonTier)->HorizonTier
{
    // Normalize the projected height of one meter by the viewport half-height.
    // Keep a hysteresis band at both boundaries.
    let scale  = 1 / camera.halfHeightAt(camera.distance)
    let fine   = outgoing == .Geometry ? 0.019_f32 : 0.021_f32
    let coarse = outgoing == .Canopy ? 0.0105_f32 : 0.0095_f32
    return scale >= fine ? .Geometry : scale >= coarse ? .Impostors : .Canopy
}

private func junctionCamera(aim: Vector3, sceneRadius: f32, from, destination: JunctionStop, progress: f32)->OrbitCamera
{
    return {target: aim, distance: Math.lerp(from.distance, destination.distance, progress),
            yaw: Angle.fromDegrees(Math.lerp(from.yaw, destination.yaw, progress)), pitch: Angle.fromDegrees(23),
            sceneRadius: sceneRadius, nearClip: 0.5, verticalFov: Angle.fromDegrees(57)}
}

private func junctionPlacements(pack: *const WorldPack, origin: WorldCell)->Array!{HorizonPlacement} fail
{
    var result: #returntype
    for x in Coverage
    {
        for z in Coverage
        {
            let coordinate = WorldCell{origin.x + cast(s32, x), origin.z + cast(s32, z)}
            let offset     = Matrix4x4.createTranslation({cast(f32, x * CellSize), 0, cast(f32, z * CellSize)})
            let cell       = try pack.loadCell(coordinate)
            for placement in cell where placement.mesh < KarstMesh or placement.mesh == UnderstoryMesh
            {
                let transform = placement.transform.multiplied(offset)
                result.add({{placement.mesh, transform}, transform.inverted()})
            }
        }
    }

    return result
}

func requestHorizonTier(stream: *WorldStreaming, tier: HorizonTier, key: u64, origin: WorldCell, placements: [..] const HorizonPlacement, assets: [..] const HorizonAsset, firstMesh: u32, eye: Vector3, captures: maybe *Array!{u32} = null) fail
{
    var instances: Array!{StreamCellPlacement}
    instances.reserve(placements.count)
    for ref position in placements
    {
        var placement = position.original
        if tier == .Impostors
        {
            let asset   = ref assets[placement.mesh]
            let capture = asset.impostor.selectEye(eye, position.inverse)
            placement.mesh = asset.first + capture
            if let indices = captures
            {
                indices.add(capture)
            }
        }
        else
        {
            placement.mesh += firstMesh
        }

        instances.add(placement)
    }

    if tier == .Geometry
    {
        forestProxyPlacements(instances.toSlice(), firstMesh)
    }

    try stream.prefetchCell(key, origin, #move instances)
}

func openHorizonAssets(stream: *WorldStreaming, directory: string)->[PrototypeCount] HorizonAsset fail
{
    var assets: #returntype
    for mesh in JunctionPrototypes
    {
        let path      = impostorPath(directory, mesh)
        var impostor  = try Impostor.open(path.toString())
        let viewMount = try impostor.mount(stream)
        assets[mesh] = {#move impostor, viewMount.firstMesh}
    }

    return assets
}

func showImpostorJunction(device: IDevice, renderer: *Renderer, world: *RenderWorld, target: TargetHandle, cut: *HorizonCut, output: string, options: *const Options) fail
{
    let pack  = try WorldPack.open(options.horizonDetail.toString())
    let mount = try cut.stream.mountPack(ref pack)
    Swag.require(mount.meshCount == ProxyFirst + ProxyCount, "the impostor junction needs the catalog with tree proxies")
    let assets = try openHorizonAssets(cut.stream, options.horizonImpostors.toString())

    let tile      = cut.side / (2 * Coverage)
    let proxy     = cut.offsets[FinestLevel] + tile * (cut.side / Coverage) + tile
    let proxyKey  = cast(u64, proxy) + 1
    let origin    = cut.nodeCell(proxy).origin
    let positions = try junctionPlacements(ref pack, origin)
    Swag.require(positions.count > Coverage * Coverage, "the impostor junction has no scattered forest")
    let middle = cast(f32, (cut.side + Coverage) * CellSize) * 0.5
    let aim    = Vector3{middle, 5, middle}
    let radius = cast(f32, cut.side * CellSize)

    // Refine the backdrop once, then let the three representations exchange just this tile.
    let closeCamera = junctionCamera(aim, radius, JunctionRoute[2], JunctionRoute[2], 0)
    var ready       = false
    for _ in 180
    {
        let cells = try cut.update(closeCamera, options.height, options.horizonError)
        if not cells.missing and cut.nodes[proxy].visible
        {
            ready = true
            break
        }

        try renderer.render(world, closeCamera, target, Background)
    }

    Swag.require(ready, "the regional canopy tile did not become ready")
    let backdrop = world.instanceCount() - 1
    let offset   = Vector3{cast(f32, origin.x - cut.origin.x) * CellSize, 0,
                           cast(f32, origin.z - cut.origin.z) * CellSize}
    renderer.setMeshLevelError(8)
    var previousKey = proxyKey
    var tick        = options.forestFrames * cast(u32, HorizonViews.count)
    for index in JunctionRoute.count
    {
        let from        = JunctionRoute[index ? index - 1 : 0]
        let destination = JunctionRoute[index]
        let key         = destination.tier == .Canopy ? proxyKey : FirstJunctionId + index

        // Retain shared views for the return while the approach impostors are still present.
        // This starts the return's file reads before the more expensive geometry becomes visible.
        let lastRequest = index + (destination.tier == .Geometry ? 1 : 0)
        for request in index to lastRequest
        {
            let stop       = JunctionRoute[request]
            let requestKey = FirstJunctionId + request
            if stop.tier == .Canopy or cut.stream.contains(requestKey)
            {
                continue
            }

            let camera = junctionCamera(aim, radius, stop, stop, 0)
            try requestHorizonTier(cut.stream,
                                   stop.tier,
                                   requestKey,
                                   origin,
                                   positions.toSlice(),
                                   assets,
                                   mount.firstMesh,
                                   camera.position() - offset)
        }

        const TravelFrames = 20
        let child:      [1] u64 = [key]
        var complete = not index
        var waiting:    u32
        var peakImages: u64
        for frame in TravelFrames + 180
        {
            let progress = cast(f32, Math.min(frame, TravelFrames - 1)) / (TravelFrames - 1)
            let current  = junctionCamera(aim, radius, from, destination, progress)
            if not complete and junctionTier(current, from.tier) == destination.tier
            {
                var activation: WorldCellActivationBudget
                if cut.stream.isReady(key, .SecondaryTextureFallbacks) and cut.stream.prepareActivation(key, ref activation)
                {
                    complete = cut.stream.advanceDetail(previousKey, child, true, FramePacing.FrameSeconds, 0.16)
                    if complete and previousKey != proxyKey
                    {
                        Swag.require(cut.stream.remove(previousKey))
                    }
                }
                else
                {
                    waiting += 1
                }
            }

            Swag.require(world.instanceCount() > backdrop, "the junction left its tile uncovered")
            if options.wind
            {
                try world.setWindTime(cast(f64, tick) * FramePacing.FrameSeconds)
            }

            try renderer.render(world, current, target, Background)
            peakImages = Math.max(peakImages, renderer.imageStreamingStats().resident)
            tick       += 1
            if complete and frame >= TravelFrames - 1
            {
                break
            }
        }

        Swag.require(complete, "the forest did not complete its impostor transition")
        Swag.require(world.instanceCount() == backdrop + (destination.tier == .Canopy ? 1 : positions.count))
        previousKey = key
        if options.forestCapture
        {
            let image = try Prism.readTarget(device, target)
            try image.save(Format.toString("%-impostor-junction-%.png", output, destination.name))
        }

        let stats = renderer.meshStreamingStats()
        Console.printf("impostor_junction name=% distance_m=% placements=% pending_frames=% triangles=% shadow_triangles=% image_bytes=% peak_image_bytes=%\n",
                       destination.name,
                       destination.distance,
                       world.instanceCount() - backdrop,
                       waiting,
                       stats.drawnTriangles,
                       stats.shadowTriangles,
                       renderer.imageStreamingStats().resident,
                       peakImages)
    }
}
