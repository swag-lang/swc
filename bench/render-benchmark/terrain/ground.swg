#global internal

using Core, Core.Math, Prism

const GroundCell    = 8_u32
const GroundLevel   = 4_u8
const GroundQuads   = 64_u32
const GroundSpacing = cast(f64, GroundCell) / GroundQuads
const GroundEyeX    = 64_f32
const GroundEyeZ    = 91_f32

// A rain-cut channel meanders across the crop. It also controls where finer sediment settles.
private func channelBank(x, z: f32)->f32
{
    let center = 66 + 3.8 * Math.sin(z * 0.21) + 2.4 * Math.sin(z * 0.073)
    return Math.abs(x - center)
}

private func groundErosion(kind: Landscape, x, z: f32)->f32
{
    let bank     = channelBank(x, z)
    let cut: f32 = kind == .Alpine ? 0.33 : 0.61
    return -cut * (1 - ramp(0.7, 3.7, bank)) + 0.20 * (detail(x * 0.19, z * 0.25, 571) - 0.5)
}

private struct GroundSite
{
    field:  *const HeightField
    origin: WorldCell
}

private impl GroundSite
{
    mtd const sample(x, z: f64)->TerrainSample
    {
        let macro   = .field.surface(x, z)
        let localX  = cast(f32, x - cast(f64, .origin.x) * GroundCell)
        let localZ  = cast(f32, z - cast(f64, .origin.z) * GroundCell)
        let flecks  = detail(localX * 0.93, localZ * 0.93, 511)
        let patches = ramp(0.28, 0.68, detail(localX * 0.16, localZ * 0.21, 593))
        let bank    = ramp(0.7, 3.3, channelBank(localX, localZ))
        let alpine  = .field.kind == .Alpine
        let loam    = alpine ? Vector3{0.16, 0.116, 0.076} : Vector3{0.37, 0.19, 0.098}
        let dry     = alpine ? Vector3{0.29, 0.30, 0.17} : Vector3{0.62, 0.44, 0.271}
        let surface = loam + (dry - loam) * blend(0.23, patches, bank)
        let tint    = surface + (macro.tint - surface) * 0.21
        return {macro.height + groundErosion(.field.kind, localX, localZ), tint * blend(0.73, 1.26, flecks)}
    }

    mtd const vertexHeight(x, z: f64)->f32
    {
        let wx = cast(f64, .origin.x) * GroundCell + x
        let wz = cast(f64, .origin.z) * GroundCell + z
        let lx = cast(f32, wx - cast(f64, Origin.x) * FinestCellMeters)
        let lz = cast(f32, wz - cast(f64, Origin.z) * FinestCellMeters)
        return .field.elevation(lx, lz) + groundErosion(.field.kind, cast(f32, x), cast(f32, z)) +
               landscapeRelief(.field.kind, wx, wz, GroundSpacing)
    }

    // Interpolate the actual finest triangles. Measured placements use the same diagonal as the cook.
    mtd const surfaceHeight(x, z: f32)->f32
    {
        let span = cast(f32, GroundSpacing)
        let left = Math.floor(x / span) * span
        let near = Math.floor(z / span) * span
        let u    = (x - left) / span
        let v    = (z - near) / span
        let nw   = .vertexHeight(left, near)
        let ne   = .vertexHeight(left + span, near)
        let sw   = .vertexHeight(left, near + span)
        if u + v <= 1
        {
            return nw + (ne - nw) * u + (sw - nw) * v
        }

        let se = .vertexHeight(left + span, near + span)
        return se + (sw - se) * (1 - u) + (ne - se) * (1 - v)
    }
}

private func imageByte(value: f32)->u8 => cast(u8, 255 * Math.clamp(value, 0_f32, 1_f32))

private func mineralNoise(x, z, seed: s32)->f32 => lattice(x * x + 31 * z, z * z - 17 * x, seed)

// A wrapped field of differently sized grains. The radius and axis jitter break the grid even
// when the texture repeats. The packed height is shared by the relief lookup and tangent normals.
private func mineralLayer(x, z: f32, cells, seed: s32)->f32
{
    let gx      = x * cast(f32, cells) / 256
    let gz      = z * cast(f32, cells) / 256
    let ix      = cast(s32, Math.floor(gx))
    let iz      = cast(s32, Math.floor(gz))
    let mask    = cells - 1
    var surface = 0_f32
    for dz in -1_s32 to 1_s32
    {
        for dx in -1_s32 to 1_s32
        {
            let cx      = ix + dx
            let cz      = iz + dz
            let sx      = cx & mask
            let sz      = cz & mask
            let centerX = cast(f32, cx) + blend(0.19, 0.81, mineralNoise(sx, sz, seed))
            let centerZ = cast(f32, cz) + blend(0.19, 0.81, mineralNoise(sz, sx, seed + 13))
            let rx      = blend(0.16, 0.45, mineralNoise(sx, sz, seed + 29))
            let rz      = rx * blend(0.58, 1.45, mineralNoise(sz, sx, seed + 37))
            let u       = (gx - centerX) / rx
            let v       = (gz - centerZ) / rz
            let shape   = Math.abs(u) * 0.12 + Math.abs(v) * 0.15 + u * u + v * v
            let dome    = Math.sqrt(Math.max(1 - shape, 0))
            surface = Math.max(surface, dome * blend(0.6, 1, mineralNoise(sx, sz, seed + 57)))
        }
    }

    return surface
}

private func aggregate(x, z: f32)->f32
{
    let stone = mineralLayer(x, z, 32, 1033)
    let sand  = mineralLayer(x, z, 64, 1061)
    let wear  = mineralLayer(x, z, 4, 1087)
    return Math.max(stone * blend(0.93, 0.45, wear), 0.48 * sand) * 0.88 + 0.12 * grain(x * 0.5, z * 0.5)
}

// The three streamed channels share a deterministic texture domain. Fine aggregate has its own
// albedo, tangent normal and roughness. Larger grains are displaced terrain or instanced stone.
private func groundMaterial(app: *Scene, path: string, kind: Landscape) fail
{
    const Side = 256
    let colorPath  = Path.combine(path, "aggregate-color.png")
    let normalPath = Path.combine(path, "aggregate-normal.png")
    let roughPath  = Path.combine(path, "aggregate-height-roughness.png")
    if not File.exists(colorPath) or not File.exists(normalPath) or not File.exists(roughPath)
    {
        var albedo, normals, roughness: Array!{u8}
        albedo.reserve(Side * Side * 4)
        normals.reserve(Side * Side * 4)
        roughness.reserve(Side * Side * 4)
        for row in Side
        {
            let z = cast(f32, row)
            for column in Side
            {
                let x      = cast(f32, column)
                let g      = aggregate(x, z)
                let grit   = ramp(0.14, 0.85, g)
                let tint   = blend(0.68, 0.98, grit)
                let nx     = 1.85 * (aggregate(x - 1, z) - aggregate(x + 1, z))
                let nz     = 1.85 * (aggregate(x, z - 1) - aggregate(x, z + 1))
                let normal = Vector3{nx, nz, 1}.normalized()
                albedo.add([imageByte(tint), imageByte(tint * 0.96), imageByte(tint * 0.91), 255_u8])
                normals.add([imageByte(0.5 + 0.5 * normal.x), imageByte(0.5 + 0.5 * normal.y),
                             imageByte(0.5 + 0.5 * normal.z), 255_u8])
                roughness.add([imageByte(g), imageByte(blend(0.74, 0.98, 1 - g)), 0_u8, 255_u8])
            }
        }

        try Pixel.Image.create(Side, Side, .RGBA8, albedo.toSlice()).save(colorPath)
        try Pixel.Image.create(Side, Side, .RGBA8, normals.toSlice()).save(normalPath)
        try Pixel.Image.create(Side, Side, .RGBA8, roughness.toSlice()).save(roughPath)
    }

    let files: [3] string = [colorPath, normalPath, roughPath]
    for file, index in files
    {
        let info = try File.info(file)
        app.images.add(Pixel.Image{})
        app.imageFiles.add(ImageFile{path: String.from(file), size: info.size})
        app.textures.add(Texture{image: cast(u32, index)})
    }

    var surface = Material{metallic: 0, roughness: 1, normalScale: 0.75, parallaxDepthUv: 0.009}
    surface.setTexture(.BaseColor, {texture: 0})
    surface.setTexture(.Normal, {texture: 1})
    surface.setTexture(.MetallicRoughness, {texture: 2})
    app.materials.add(surface)
    let stone = kind == .Alpine ? Vector4{0.35, 0.33, 0.29, 1} : Vector4{0.55, 0.31, 0.17, 1}
    var rock  = Material{baseColor: stone, metallic: 0, roughness: 0.83, normalScale: 0.48}
    rock.setTexture(.Normal, {texture: 1})
    app.materials.add(rock)
    app.materials.add(Material{baseColor: {0.24, 0.27, 0.076, 1}, metallic: 0, roughness: 1, doubleSided: true,
                               emissive: {0.025, 0.035, 0.006}})
}

func stoneMesh(seed: s32, gpu: IDevice, material = 1_u32)->Mesh fail
{
    const Sides = 10_u32
    const Rings = 5_u32
    var part = Primitive{material: material}
    part.texCoordSets.resize(1)
    let asymmetry        = 0.54 + 0.45 * lattice(seed, 1, 983)
    let height           = 0.53 + 0.34 * lattice(seed, 2, 997)
    let radii:   [5] f32 = [0.43, 0.87, 1, 0.81, 0.38]
    let heights: [5] f32 = [-0.28, -0.07, 0.27, 0.60, 0.83]
    for ring in Rings
    {
        for side in Sides
        {
            let angle  = cast(f32, side) * Math.ConstF32.TwoPi / Sides
            let shape  = lattice(cast(s32, side), seed, 919)
            let facet  = lattice(cast(s32, side), cast(s32, ring), seed + 941)
            let radius = radii[ring] * blend(0.72, 1.23, shape) * blend(0.92, 1.09, facet)
            let px     = radius * Math.cos(angle) + 0.08 * cast(f32, ring)
            let pz     = radius * Math.sin(angle) * asymmetry
            let py     = height * (heights[ring] + 0.16 * (facet - 0.5))
            let normal = Vector3{px, 2.1 * (py - 0.25), pz / asymmetry}.normalized()
            let tint   = blend(0.47, 1.25, 0.65 * shape + 0.35 * facet)
            part.positions.add({px, py, pz})
            part.normals.add(normal)
            part.texCoordSets[0].add({px * 0.45 + 0.5, pz * 0.45 + py * 0.18 + 0.5})
            part.colors.add({tint, tint * blend(0.85, 1.12, facet), tint, 1})
        }
    }

    for ring in Rings - 1
    {
        for side in Sides
        {
            let a = cast(u32, ring * Sides + side)
            let b = cast(u32, ring * Sides + (side + 1) % Sides)
            let c = a + Sides
            let d = b + Sides
            let triangles: [6] u32 = [a, c, b, b, c, d]
            part.indices.add(triangles)
        }
    }

    for side in 1_u32 until Sides - 1
    {
        let top = (Rings - 1) * Sides
        let caps: [6] u32 = [0, side, side + 1, top, top + side + 1, top + side]
        part.indices.add(caps)
    }

    var heightMap: [64] f32
    for ref value, i in heightMap
    {
        deref value = lattice(cast(s32, i % 8), cast(s32, i / 8), seed + 1097)
    }

    var result: Mesh
    result.primitives.add(try part.displaced(heightMap, 8, 8, {meters: 0.13, subdivisions: 1}, gpu))
    return result
}

func grassMesh(material = 2_u32)->Mesh
{
    var primitive = Primitive{material: material}
    for blade in 9
    {
        let i        = cast(s32, blade)
        let angle    = lattice(i, 1, 1207) * Math.ConstF32.TwoPi
        let side     = Vector3{Math.cos(angle), 0, Math.sin(angle)}
        let root     = side * (0.13 * lattice(i, 2, 1223))
        let height   = blend(0.16, 0.44, lattice(i, 3, 1231))
        let bend     = Vector3{0.12 + 0.1 * side.x, 0, 0.12 * side.z}
        var previous = cast(u32, primitive.positions.count)
        for row in 4
        {
            let t      = cast(f32, row) / 3
            let center = root + Vector3{0, height * t, 0} + bend * (t * t)
            let half   = side * (0.013 * (1 - 0.98 * t))
            let first  = cast(u32, primitive.positions.count)
            primitive.positions.add(center - half)
            primitive.positions.add(center + half)
            primitive.normals.add(Vector3.UnitY)
            primitive.normals.add(Vector3.UnitY)
            let c = Vector4{blend(0.46, 1.35, t), blend(0.53, 1.13, t), blend(0.48, 0.76, t), 1}
            primitive.colors.add(c)
            primitive.colors.add(c)
            if row
            {
                let strip: [6] u32 = [previous, first, previous + 1, previous + 1, first, first + 1]
                primitive.indices.add(strip)
            }

            previous = first
        }
    }

    var result: Mesh
    result.primitives.add(#move primitive)
    return result
}

private struct ForegroundStone
{
    x, z, scale: f32
    mesh:        u32
}

private func registerGravel(scene: *const Scene, site: *const GroundSite, stream: *WorldStreaming, x, z: s32)->u64 fail
{
    const Rows = 24_u32
    let step   = cast(f32, GroundCell) / Rows
    let startX = cast(f32, x) * GroundCell
    let startZ = cast(f32, z) * GroundCell
    var receiver: Array!{Scatter.Triangle}
    receiver.reserve(2 * Rows * Rows)
    for row in Rows
    {
        let near = cast(f32, row) * step
        let far  = near + step
        for column in Rows
        {
            let left  = cast(f32, column) * step
            let right = left + step
            let a     = Vector3{left, site.surfaceHeight(startX + left, startZ + near), near}
            let b     = Vector3{right, site.surfaceHeight(startX + right, startZ + near), near}
            let c     = Vector3{left, site.surfaceHeight(startX + left, startZ + far), far}
            let d     = Vector3{right, site.surfaceHeight(startX + right, startZ + far), far}
            let patch = ramp(0.15, 0.65, noise((startX + left) * 0.35, (startZ + near) * 0.35, 1019))
            receiver.add({a: a, b: c, c: b, density: patch})
            receiver.add({a: b, b: c, c: d, density: patch})
        }
    }

    let rocks: [4] Scatter.Prototype = [
        {mesh: 0, weight: 5,    minScale: 0.025, maxScale: 0.085, alignToNormal: true},
        {mesh: 1, weight: 3,    minScale: 0.038, maxScale: 0.108, alignToNormal: true},
        {mesh: 2, weight: 1,    minScale: 0.12,  maxScale: 0.31,  alignToNormal: true},
        {mesh: 3, weight: 0.12, minScale: 0.45,  maxScale: 1.25,  alignToNormal: true}]
    var palette: Array!{Scatter.Prototype}
    palette.add(rocks)
    if site.field.kind == .Alpine
    {
        palette.add({mesh: 4, weight: 0.95, minScale: 0.55, maxScale: 1.05, alignToNormal: true})
    }

    var placements = try Scatter.cellPlacements(scene, receiver.toSlice(), palette.toSlice(), {density: 4, maxInstances: 103, seed: cast(u32, 619 + x * 41 + z * 173), minUpDot: 0.37})
    for ref stone in placements
    {
        let point = startX + stone.transform.m[3, 0]
        let depth = startZ + stone.transform.m[3, 2]
        stone.transform.m[3, 1] = site.surfaceHeight(point, depth)
    }

    let foreground: [5] ForegroundStone = [{60.8, 84.1, 0.56, 1}, {61.9, 83.3, 0.26, 2}, {64.6, 86.8, 0.18, 0},
                                           {67.3, 85.7, 0.62, 3}, {66.4, 84.9, 0.36, 2}]
    for stone in foreground where stone.x >= startX and
                                  stone.x < startX + GroundCell and
                                  stone.z >= startZ and
                                  stone.z < startZ + GroundCell
    {
        var pose = Matrix4x4.createScale({stone.scale, stone.scale, stone.scale})
        pose.m[3, 0] = stone.x - startX
        pose.m[3, 1] = site.surfaceHeight(stone.x, stone.z)
        pose.m[3, 2] = stone.z - startZ
        placements.add({stone.mesh, pose})
    }

    let count    = placements.count
    let location = WorldCell{site.origin.x + x, site.origin.z + z}
    try stream.prefetchCell(location, #move placements)
    stream.setVisible(location.id(), true)
    return count
}

func captureGround(gpu: IDevice, output: string, kind: Landscape, width: u32) fail
{
    let name      = kind == .Alpine ? "alpine-ground" : "canyon-ground"
    let directory = Path.combine(output, name)
    try Directory.create(directory, recurse: true)
    let field = HeightField.create(kind)
    let x     = kind == .Alpine ? 7296 : 7808
    let z     = kind == .Alpine ? 10240 : 9344
    let site  = GroundSite{field: ref field, origin: {Origin.x * 32 + x / 8, Origin.z * 32 + z / 8}}
    var scene: Scene
    try groundMaterial(ref scene, directory, kind)
    for seed in 4_s32
    {
        scene.meshes.add(try stoneMesh(cast(s32, seed) + 17, gpu))
    }

    if kind == .Alpine
    {
        scene.meshes.add(grassMesh())
    }

    let path = Path.combine(directory, "eroded-ground.terrain")
    if not File.exists(path)
    {
        try scene.writeTerrain(path, site.origin, GroundLevel, func|site = ref site|(wx, wz) fail => site.sample(wx, wz), {cellSize: GroundCell, quads: GroundQuads, material: 0, texturePeriod: 2, skirtDepth: 0.02,
                                                                                                                           displacement: func|kind|(wx, wz, spacing) fail => landscapeRelief(kind, wx, wz, spacing)})
    }

    var renderer = try Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, brdfTableSize: 32, brdfTableSamples: 64})
    renderer.settings = renderSettings(kind)
    renderer.settings.solarSky.hour                   = kind == .Alpine ? 14.8 : 9.5
    renderer.settings.shadows.cascadeDistance         = 70
    renderer.settings.shadows.normalOffset            = 0.45
    renderer.settings.volumetricFog.enabled           = false
    renderer.settings.globalIllumination.probeSpacing = 2.5
    renderer.setMeshMemoryBudget(32 * 1024 * 1024)
    renderer.setImageMemoryBudget(4 * 1024 * 1024)
    try renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    let lookX   = kind == .Alpine ? 62_f32 : 69_f32
    let lookZ   = 78_f32
    let focus   = WorldCell{site.origin.x + 8, site.origin.z + 11}
    var terrain = try TerrainStreaming.create(ref renderer,
                                              ref world,
                                              focus,
                                              GroundCell,
                                              GroundLevel,
                                              {regionRadius: 0, refineDistance: 1, maxTiles: 40})
    var region = try TerrainRegion.open(path, GroundCell)
    try terrain.mount(ref region)
    var scatter = try WorldStreaming.create(ref renderer, ref world)
    try scatter.setGridOrigin(focus, GroundCell)
    var stones: u64
    for row in 8_s32 to 11_s32
    {
        for column in 6_s32 to 10_s32
        {
            stones += try registerGravel(ref scene, ref site, ref scatter, column, row)
        }
    }

    if stones < 200
    {
        fail Errors.BadParameterError{"ground fixture did not place enough gravel"}
    }

    let eye      = Vector3{GroundEyeX - 64, site.surfaceHeight(GroundEyeX, GroundEyeZ) + 1.6, GroundEyeZ - 88}
    let look     = Vector3{lookX - 64, site.surfaceHeight(lookX, lookZ) - 0.32, lookZ - 88}
    let delta    = eye - look
    let distance = delta.length()
    let camera   = OrbitCamera{target: look, distance: distance, yaw: Angle.fromRadians(Math.atan2(delta.x, delta.z)),
                               pitch: Angle.fromRadians(Math.asin(delta.y / distance)), verticalFov: Angle.fromDegrees(52), sceneRadius: 68}
    try warmCamera(gpu, ref renderer, ref terrain, ref world, camera, focus)

    let target = try gpu.createTarget({width: width, height: width * 9 / 16})
    defer gpu.destroyTarget(target)
    for 3
    {
        discard try terrain.update(focus, 0.125)
        try renderer.render(ref world, camera, target, {})
    }

    let image = try gpu.readTarget(target)
    let stats = renderer.meshStreamingStats()
    if not stats.drawnTriangles or not stats.shadowTriangles or not stats.proxies
    {
        fail Errors.BadParameterError{"ground fixture did not render its geometry, shadows or traced proxies"}
    }

    try image.save(Path.combine(output, Format.toString("%.png", name)))
    Console.printf("% tiles=% pebbles=% mesh_bytes=% traced_proxies=% triangles=%\n",
                   name,
                   terrain.streamingStats().requested,
                   stones,
                   stats.residentBytes,
                   stats.proxies,
                   stats.drawnTriangles)
}
