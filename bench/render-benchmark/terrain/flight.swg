#global internal

using Core, Core.Math, Prism

private const FlightCell = 32_u32
private const FlightRoot = 5_u8
private const FlightOrigin = WorldCell{-8_000_000, 8_000_000}
private const FlightTiles = 120_u32
private const FlightTerrainMaterial = 4_u32
private const FlightGeometry = 28_u64 * 1024 * 1024
private const FlightTextures = 8_u64 * 1024 * 1024

private func flightChannel(z: f32)->f32 => 492 + 58 * Math.sin(z * 0.0065) + 22 * Math.sin(z * 0.018)

// A glacial trough with rock ribs across the slopes and a low moraine on the eastern bank.
private func flightElevation(x, z: f32)->f32
{
    let bank     = Math.abs(x - flightChannel(z))
    let profile  = ramp(52, 420, bank)
    let warped   = z + 42 * (noise(x * 0.006, z * 0.009, 711) - 0.5)
    let spur     = ridge(x * 0.0039, warped * 0.0044, 701)
    let talus    = 44 * ridge(x * 0.032, warped * 0.017, 737) * ramp(145, 275, bank)
    let moraine  = 12 * detail(x * 0.027, z * 0.021, 793) * ramp(18, 106, bank)
    let knolls   = 3.2 * (detail(x * 0.16, z * 0.13, 809) - 0.5) * ramp(5, 65, bank)
    return 40 + 0.045 * z + (200 + 260 * spur) * profile + talus + moraine + knolls
}

private func flightRelief(x, z: f32, spacing: f64)->f32
{
    let step = cast(f32, spacing)
    return 3.2 * reliefBand(step, 28) * (ridge(x / 23, z / 32, 832) - 0.5) +
           0.72 * reliefBand(step, 7) * (detail(x / 7, z / 6, 881) - 0.5) +
           0.21 * reliefBand(step, 2.8) * (noise(x / 2.8, z / 2.8, 911) - 0.5)
}

private func flightSample(wx, wz: f64)->TerrainSample
{
    let x        = cast(f32, wx - cast(f64, FlightOrigin.x) * FlightCell)
    let z        = cast(f32, wz - cast(f64, FlightOrigin.z) * FlightCell)
    let elevation = flightElevation(x, z)
    let dx       = (flightElevation(x + 2, z) - flightElevation(x - 2, z)) * 0.25
    let dz       = (flightElevation(x, z + 2) - flightElevation(x, z - 2)) * 0.25
    let slope    = Math.sqrt(dx * dx + dz * dz)
    let patches  = detail(x * 0.032, z * 0.024, 921)
    let bank     = Math.abs(x - flightChannel(z))
    let rock     = ramp(0.54, 1.25, slope + 0.65 * (patches - 0.5))
    let snow     = ramp(282, 450, elevation - 90 * slope + 77 * patches + 34 * dz)
    let gravel   = Math.max(1 - ramp(16, 51, bank), ramp(0.38, 0.76, patches))
    let exposed  = (1 - snow) * rock
    let covered  = (1 - snow) * (1 - rock)
    return {height: elevation, weights: {covered * (1 - gravel), covered * gravel, exposed, snow}}
}

private func flightDisplacement(wx, wz, spacing: f64)->f32
{
    let x = cast(f32, wx - cast(f64, FlightOrigin.x) * FlightCell)
    let z = cast(f32, wz - cast(f64, FlightOrigin.z) * FlightCell)
    return flightRelief(x, z, spacing)
}

private func flightHeight(x, z: f32)->f32
{
    func vertex(x, z: f32)->f32 => flightElevation(x, z) + flightRelief(x, z, 1)
    let x0 = Math.floor(x)
    let z0 = Math.floor(z)
    let u  = x - x0
    let v  = z - z0
    let b  = vertex(x0 + 1, z0)
    let c  = vertex(x0, z0 + 1)
    if u + v <= 1
    {
        return vertex(x0, z0) * (1 - u - v) + b * u + c * v
    }

    return vertex(x0 + 1, z0 + 1) * (u + v - 1) + b * (1 - v) + c * (1 - u)
}

private func flightByte(x: f32)->u8 => cast(u8, 255 * Math.clamp(x, 0, 1))

// Periodic textures keep the same material at the edge of two tiles. The four materials have
// different amplitudes and characteristic sizes, from fine snow crystals to broken slate.
private func flightGrain(x, z: f32, layer: s32)->f32
{
    let phase = cast(f32, layer) * 13.0
    let low   = periodicNoise(x / 32, z / 32, 8, 911 + layer * 11)
    let clast = periodicNoise(x / 8 + phase, z / 8, 32, 1021 + layer * 31)
    let fine  = periodicNoise(x / 2, z / 2 + phase, 128, 1201 + layer * 41)
    if layer == 1
    {
        return 0.12 * low + 0.76 * ramp(0.29, 0.80, clast) + 0.12 * fine
    }

    if layer == 2
    {
        let lamina = 0.5 + 0.5 * Math.sin((z / 256 * 32 + low * 1.7 + x / 256 * 3) * Math.ConstF32.TwoPi)
        return 0.28 * low + 0.44 * lamina + 0.19 * clast + 0.09 * fine
    }

    return 0.47 * low + 0.26 * clast + 0.27 * fine
}

private func addFlightLayer(scene: *Scene, output: string, layer: s32) fail
{
    const Side = 256
    let stem = Format.toString("matter-%", layer)
    let colorPath  = Path.combine(output, Format.toString("%-albedo.png", stem))
    let normalPath = Path.combine(output, Format.toString("%-normal.png", stem))
    let lobePath   = Path.combine(output, Format.toString("%-height-roughness.png", stem))
    let colors: [4] Vector3 = [{0.39, 0.45, 0.23}, {0.52, 0.43, 0.32}, {0.44, 0.42, 0.39}, {0.82, 0.86, 0.90}]
    let rough:  [4] f32 = [0.93, 0.82, 0.69, 0.62]
    let relief: [4] f32 = [1.35, 2.45, 1.77, 0.49]
    if not File.exists(colorPath) or not File.exists(normalPath) or not File.exists(lobePath)
    {
        var albedo, normals, lobes: Array!{u8}
        for row in Side
        {
            let z = cast(f32, row)
            for column in Side
            {
                let x = cast(f32, column)
                let g = flightGrain(x, z, layer)
                let tint  = colors[layer] * (layer == 3 ? blend(0.85, 1.14, g) : blend(0.57, 1.37, g))
                let nx    = relief[layer] * (flightGrain(x - 1, z, layer) - flightGrain(x + 1, z, layer))
                let nz    = relief[layer] * (flightGrain(x, z - 1, layer) - flightGrain(x, z + 1, layer))
                let n     = Vector3{nx, nz, 1}.normalized()
                albedo.add([flightByte(tint.x), flightByte(tint.y), flightByte(tint.z), 255_u8])
                normals.add([flightByte(0.5 + 0.5 * n.x), flightByte(0.5 + 0.5 * n.y), flightByte(0.5 + 0.5 * n.z), 255_u8])
                lobes.add([flightByte(g), flightByte(rough[layer] + 0.23 * (0.5 - g)), 0_u8, 255_u8])
            }
        }

        try Pixel.Image.create(Side, Side, .RGBA8, albedo.toSlice()).save(colorPath)
        try Pixel.Image.create(Side, Side, .RGBA8, normals.toSlice()).save(normalPath)
        try Pixel.Image.create(Side, Side, .RGBA8, lobes.toSlice()).save(lobePath)
    }

    let paths: [3] string = [colorPath, normalPath, lobePath]
    let slots: [3] TextureSlot = [.BaseColor, .Normal, .MetallicRoughness]
    let repeats: [4] f32 = [4, 4, 1, 2]
    var material = Material{metallic: 0, roughness: 1}
    for path, i in paths
    {
        let image = cast(u32, scene.images.count)
        let file  = try File.info(path)
        let scale = repeats[layer]
        material.setTexture(slots[i], {texture: cast(u32, scene.textures.count), transform: {scale: {scale, scale}}})
        scene.images.add(Pixel.Image{})
        scene.imageFiles.add(ImageFile{path: String.from(path), size: file.size})
        scene.textures.add(Texture{image: image})
    }

    scene.materials.add(material)
}

private func flightCamera(t: f32)->OrbitCamera
{
    let travel = ramp(0, 1, t)
    let x      = blend(685, 533.3, travel)
    let z      = blend(1204, 836.5, travel)
    let height = 1.55 + 258 * (1 - travel) * (1 - travel)
    let near   = ramp(0.02, 0.94, t)
    let dx     = blend(-220, -8.5, near)
    let dz     = blend(-550, -16.8, near)
    let eye    = Vector3{x, flightHeight(x, z) + height, z}
    let look   = Vector3{x + dx, flightHeight(x + dx, z + dz) + blend(138, 0.1, near), z + dz}
    let back   = eye - look
    let length = back.length()
    return {target: look, distance: length, yaw: Angle.fromRadians(Math.atan2(back.x, back.z)),
            pitch: Angle.fromRadians(Math.asin(back.y / length)), verticalFov: Angle.fromDegrees(52),
            sceneRadius: 2300, nearClip: blend(3.0, 0.22, near)}
}

private func flightFocus(camera: OrbitCamera)->WorldCell
{
    let eye = camera.position()
    return {FlightOrigin.x + cast(s32, Math.floor(eye.x / FlightCell)),
            FlightOrigin.z + cast(s32, Math.floor(eye.z / FlightCell))}
}

private func flightGroundCover(stream: *WorldStreaming) fail
{
    const Cell = 8_u32
    for row in 99_s32 to 105_s32
    {
        for column in 63_s32 to 67_s32
        {
            var placements: Array!{StreamCellPlacement}
            for i in 46_s32
            {
                let index = cast(s32, i)
                let seed  = 1229 + column * 23 + row * 37
                let x     = cast(f32, column) * Cell + Cell * lattice(index, row, seed)
                let z     = cast(f32, row) * Cell + Cell * lattice(column, index, seed + 31)
                let localX = x - cast(f32, column) * Cell
                let localZ = z - cast(f32, row) * Cell
                let rock   = lattice(index, column, seed + 71)
                let mesh   = rock < 0.18 ? 3_u32 : cast(u32, index % 3)
                let scale  = lattice(index, row, seed + 61)
                let meters = mesh == 3 ? 0.52 + scale * 0.37 : 0.025 + scale * scale * scale * 0.53
                let spin   = Quaternion.fromAxisAngle(Vector3.UnitY, Math.ConstF32.TwoPi * lattice(index, seed, 53))
                let pose   = Matrix4x4.createTRS({localX, flightHeight(x, z) - meters * 0.08, localZ}, spin, {meters, meters, meters})
                placements.add({mesh, pose})
            }

            let cell = WorldCell{FlightOrigin.x * 4 + column, FlightOrigin.z * 4 + row}
            try stream.prefetchCell(cell, #move placements)
            stream.setVisible(cell.id(), true)
        }
    }
}

func captureFlight(gpu: IDevice, output: string, width, frames: u32) fail
{
    if frames < 12 or frames > 360
    {
        fail Errors.BadParameterError{"flight requires 12 to 360 frames"}
    }

    let rasterMode = Env.variable("SWAG_PRISM_TERRAIN_RASTER")
    if rasterMode != "" and rasterMode != "forward" and rasterMode != "hardware" and rasterMode != "compute"
    {
        fail Errors.BadParameterError{"flight raster mode must be forward, hardware or compute"}
    }

    var scene: Scene
    for i in 4_s32
    {
        try addFlightLayer(ref scene, output, cast(s32, i))
    }

    scene.materials.add(Material{metallic: 0, terrain: {layers: [0, 1, 2, 3], heightBlend: 1.8, triplanarPeriod: 8}})
    scene.materials.add(Material{baseColor: {0.28, 0.25, 0.20, 1}, metallic: 0, roughness: 0.84})
    scene.materials.add(Material{baseColor: {0.19, 0.23, 0.049, 1}, metallic: 0, roughness: 0.92, doubleSided: true, emissive: {0.019, 0.024, 0.003}, visibleEmissionOnly: true})
    for seed in 3_s32
    {
        scene.meshes.add(try stoneMesh(cast(s32, seed) + 41, gpu, 5))
    }

    scene.meshes.add(grassMesh(6))
    var renderer = try Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, brdfTableSize: 32, brdfTableSamples: 64})
    renderer.settings = renderSettings(.Alpine)
    let features   = gpu.features()
    let visibility = rasterMode != "forward" and features.primitiveIds and features.storageBuffers
    let canCompute = visibility and features.compute and features.indirect and features.fragmentInt64Atomics
    let compute    = canCompute and (rasterMode == "" or rasterMode == "compute")
    if (rasterMode == "compute" and not canCompute) or (rasterMode == "hardware" and not visibility)
    {
        fail Errors.BadParameterError{"the device cannot use the requested flight raster mode"}
    }

    renderer.settings.visibilityBuffer = visibility
    renderer.settings.softwareRaster   = compute
    Console.printf("flight raster=%\n", compute ? "compute" : visibility ? "hardware" : "forward")
    renderer.settings.solarSky.hour                   = 11.35
    renderer.settings.shadows.atlasSize               = 1024
    renderer.settings.shadows.cascadeSize             = 256
    renderer.settings.shadows.cascadeSplit            = 0.99
    renderer.settings.shadows.cascadeDistance         = 1600
    renderer.settings.shadows.normalOffset            = 0.45
    renderer.settings.globalIllumination.probeSpacing = 18
    renderer.settings.globalIllumination.rayBudget     = 896
    renderer.settings.volumetricFog.density            = 0.000099
    renderer.settings.volumetricFog.baseHeight         = 38
    renderer.settings.volumetricFog.heightFalloff      = 0.0045
    renderer.settings.volumetricFog.maxDistance        = 2150
    renderer.setMeshMemoryBudget(FlightGeometry)
    renderer.setImageMemoryBudget(FlightTextures)
    try renderer.upload(ref scene)
    if compute
    {
        try renderer.setVisibilityRasterCounting(true, FlightTerrainMaterial)
    }

    let eagerGeometry = renderer.meshStreamingStats().residentBytes
    var world: RenderWorld
    world.extract(ref scene)
    let tessellate = Env.variable("SWAG_PRISM_TERRAIN_TESSELLATION") != "0"
    var terrain = try TerrainStreaming.create(ref renderer, ref world, FlightOrigin, FlightCell, FlightRoot,
                                              {maxTiles: FlightTiles, refineDistance: 1.2, requestsPerFrame: 16, pixelError: 1.5,
                                               tessellation: {radius: 56, relief: 0.14, maxPatches: tessellate ? 6_u8 : 0_u8}})
    let mounts: [2] WorldCell = [FlightOrigin, {FlightOrigin.x, FlightOrigin.z + (1_s32 << FlightRoot)}]
    for origin, i in mounts
    {
        let path = Path.combine(output, Format.toString("flight-projected-%.terrain", i))
        if not File.exists(path)
        {
            try scene.writeTerrain(path, origin, FlightRoot, ref flightSample, {cellSize: FlightCell, quads: 32, material: FlightTerrainMaterial,
                                   texturePeriod: 8, skirtDepth: 0.08, displacement: ref flightDisplacement})
        }

        var region = try TerrainRegion.open(path, FlightCell)
        try terrain.mount(ref region)
    }

    var scatter = try WorldStreaming.create(ref renderer, ref world)
    try scatter.setGridOrigin({FlightOrigin.x * 4, FlightOrigin.z * 4}, 8)
    try flightGroundCover(ref scatter)
    let initial = flightCamera(0)
    let height = width * 9 / 16
    try warmCamera(gpu, ref renderer, ref terrain, ref world, initial, flightFocus(initial), height)
    let target = try gpu.createTarget({width: width, height: height})
    defer gpu.destroyTarget(target)
    var low, high: s32
    low = Swag.S32.Max
    high = Swag.S32.Min
    let start   = flightFocus(initial)
    var worstMesh, worstTexture: u64
    var refined: u32
    var terrainRaster: VisibilityRasterStats
    var peakRaster: u64
    for i in frames
    {
        let t      = Math.clamp(cast(f32, i) / cast(f32, frames - 7), 0, 1)
        let camera = flightCamera(t)
        let focus  = flightFocus(camera)
        let eye    = camera.position()
        if camera.depthRange().nearPlane >= (eye.y - flightHeight(eye.x, eye.z)) * 0.75
        {
            fail Errors.BadParameterError{"the flight camera clips the nearby ground"}
        }

        low  = Math.min(low, focus.z >> FlightRoot)
        high = Math.max(high, focus.z >> FlightRoot)
        let cut = try terrain.updateView(camera, height, 1.0 / 24)
        try renderer.render(ref world, camera, target, {})
        let meshes = renderer.meshStreamingStats()
        let images = renderer.imageStreamingStats()
        worstMesh    = Math.max(worstMesh, meshes.residentBytes)
        worstTexture = Math.max(worstTexture, images.resident)
        refined      = Math.max(refined, cut.refinedPatches)
        if cut.refinedPatches > 6 or cut.requested > FlightTiles or cut.newRequests > 16 or meshes.failed or images.failed or
           meshes.drawnTriangles == 0 or meshes.shadowTriangles == 0 or meshes.proxies == 0 or
           images.drawable < 12 or meshes.residentBytes > FlightGeometry or images.resident > FlightTextures
        {
            fail Errors.BadParameterError{"flight lost material or terrain coverage or exceeded its streaming budget"}
        }

        let image = try gpu.readTarget(target)
        if compute
        {
            terrainRaster = try renderer.visibilityRasterStats()
            peakRaster = Math.max(peakRaster, terrainRaster.computeTriangles)
        }

        try image.save(Path.combine(output, Format.toString("frame-%.png", i)))
        if i % 8 == 0 or i + 1 == frames
        {
            Console.printf("flight %/% cell=%/% tiles=% patches=% triangles=% shadow_triangles=% proxies=% terrain_compute=% terrain_samples=% terrain_tail=%\n",
                           i + 1, frames, focus.x - start.x, focus.z - start.z, cut.requested, cut.refinedPatches,
                           meshes.drawnTriangles, meshes.shadowTriangles, meshes.proxies,
                           terrainRaster.computeTriangles, terrainRaster.computeSamples, terrainRaster.hardwareTail)
        }
    }

    if low == high
    {
        fail Errors.BadParameterError{"flight did not cross a terrain region boundary"}
    }

    if tessellate and not terrain.streamingStats().refinedPatches and gpu.features().compute and gpu.features().storageBuffers
    {
        fail Errors.BadParameterError{"flight did not publish near-field terrain patches"}
    }

    if compute and (not terrainRaster.computeTriangles or not terrainRaster.computeSamples)
    {
        fail Errors.BadParameterError{"the flight's landing did not rasterize terrain samples in compute"}
    }

    terrain.clear()
    if renderer.meshStreamingStats().residentBytes != eagerGeometry
    {
        fail Errors.BadParameterError{"flight retained terrain geometry after clearing the cut"}
    }

    Console.printf("flight frames=% peak_geometry_bytes=% peak_texture_bytes=% peak_patches=% peak_terrain_compute=%\n",
                   frames, worstMesh, worstTexture, refined, peakRaster)
}
