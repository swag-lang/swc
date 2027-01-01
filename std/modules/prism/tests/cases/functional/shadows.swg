#global private

using Core, Core.Math

// The atlas hands out disjoint power-of-two squares until it is full, and starts over each frame.
#test
{
    var atlas: ShadowAtlas
    atlas.reset(1024)
    var tiles: Array!{AtlasTile}
    tiles.add(atlas.allocate(512))
    for _ in 4
    {
        tiles.add(atlas.allocate(256))
    }

    tiles.add(atlas.allocate(512))
    tiles.add(atlas.allocate(512))
    for tile in tiles
    {
        Swag.require(tile.size != 0 and tile.x + tile.size <= 1024 and tile.y + tile.size <= 1024)
    }

    for a, i in tiles
    {
        for b, j in tiles where i < j
        {
            let apart = a.x + a.size <= b.x or b.x + b.size <= a.x or a.y + a.size <= b.y or b.y + b.size <= a.y
            Swag.require(apart, "two atlas tiles overlap")
        }
    }

    Swag.require(atlas.allocate(128).size == 0)
    Swag.require(atlas.allocate(2048).size == 0)

    atlas.reset(1024)
    Swag.require(atlas.allocate(1024).size == 1024)
}

// Plans the cascades of the sun of `world` seen from `view` into `maps` and `grid`.
func cascadesOf(maps: *ShadowMaps, grid: *LightGrid, world: *RenderWorld, view: LightView)
{
    grid.build(world, view)
    maps.atlasSize = 4096
    var settings: ShadowSettings
    settings.cascadeDistance = 40
    maps.plan(grid, settings, Bounds{min: {-100, -1, -100}, max: {100, 8, 100}})
}

// Returns where the world origin falls in the atlas, in texels, through shadow view `index`.
func originTexel(grid: *const LightGrid, index: u32)->Vector2
{
    let origin = grid.shadowViews[index].toView[3]
    return {origin.x / origin.w * 4096, origin.y / origin.w * 4096}
}

// The directional windows and their overlap stay fixed through a turn and a small orbit.
// Larger translations move the centers by whole texels.
#test
{
    var world: RenderWorld
    let sun = Matrix4x4.createLookAt({0, 0, 0}, {1, -1, 0.5}, {0, 1, 0}).inverted()
    discard world.addLight(Light{kind: .Directional, intensity: 3}, sun)

    var maps: ShadowMaps
    var grid: LightGrid
    var view = gridView()
    cascadesOf(ref maps, ref grid, ref world, view)
    Swag.require(maps.viewCount == 4 and grid.gpuLights[0].shadow == 0 and grid.gpuLights[0].shadows.x == 4)
    Swag.require(grid.header.directional[0].y == 0 and grid.header.directional[0].z == 4)
    for cascade in 3
    {
        Swag.require(grid.header.splits[0][cascade] < grid.header.splits[0][cascade + 1])
    }

    Swag.require(Math.abs(grid.header.splits[0][3] - 40) < 1e-3)

    // The local windows are centered on the eye and leave an inner border for blending.
    let toWorld = view.view.inverted()
    let eye     = toWorld.transformPoint({})
    for cascade in 3
    {
        let guard  = grid.shadowViews[cascade].margin
        let center = maps.views[cascade].viewProjection.transformPoint(eye)
        Swag.require(guard > 0 and guard < 0.0625)
        Swag.require(Math.abs(center.x) < 0.002 and Math.abs(center.y) < 0.002)
    }

    // A non-scene-fitting final window still covers the far corners.
    let far = grid.header.splits[0][3]
    for corner in 4
    {
        let x    = corner & 1 ? grid.tanX : -grid.tanX
        let y    = corner & 2 ? grid.tanY : -grid.tanY
        let clip = maps.views[3].viewProjection.transformPoint(toWorld.transformPoint({x * far, y * far, -far}))
        Swag.require(Math.abs(clip.x) <= 1 and Math.abs(clip.y) <= 1)
    }

    var before: [4] Matrix4x4
    var texels: [4] Vector2
    for cascade in 4
    {
        before[cascade] = maps.views[cascade].viewProjection
        texels[cascade] = originTexel(grid, cascade)
    }

    // Turned: every cascade holds the same world coordinates in the same texels.
    view.view = Matrix4x4.createLookAt({0, 2, 10}, {4, 1, 0}, {0, 1, 0})
    cascadesOf(ref maps, ref grid, ref world, view)
    for cascade in 4
    {
        Swag.require(maps.views[cascade].viewProjection.m == before[cascade].m)
    }

    // An orbit moves the eye as well. The local windows keep their locations inside the allowance.
    view.view = Matrix4x4.createLookAt({0.11, 2.01, 10.05}, {4.11, 1.01, 0.05}, {0, 1, 0})
    cascadesOf(ref maps, ref grid, ref world, view)
    for cascade in 3
    {
        Swag.require(maps.views[cascade].viewProjection.m == before[cascade].m)
    }

    // Outside the allowance, the origin stays at the same place within a texel.
    view.view = Matrix4x4.createLookAt({1.313, 2.007, 10.021}, {1.313, 0.007, 0.021}, {0, 1, 0})
    cascadesOf(ref maps, ref grid, ref world, view)
    Swag.require(maps.views[0].viewProjection.m != before[0].m)
    for cascade in 4
    {
        let moved = originTexel(grid, cascade)
        let shift = moved - texels[cascade]
        Swag.require(Math.abs(shift.x - Math.round(shift.x)) < 0.02 and Math.abs(shift.y - Math.round(shift.y)) < 0.02,
                     "a cascade moved by part of a texel")
    }
}

// Local shadow selection and the last cascade cover the authored, off-axis frustum.
#test
{
    for kind in [CameraKind.Perspective, .Orthographic]
    {
        let orthographic = kind == .Orthographic
        let author = Camera{kind: kind, nearPlane: 0.1, farPlane: 40, xMagnify: 8, yMagnify: 4, xShift: 2.5, yShift: -0.5}
        let view = LightView{view: Matrix4x4.createIdentity(), projection: author.projectionMatrix(1.5),
                             nearPlane: author.nearPlane, farPlane: author.farPlane, width: 960, height: 640}
        let spread = orthographic ? 1 : 15
        let spot = Vector3{author.xShift * spread / view.projection.m[0, 0],
                           author.yShift * spread / view.projection.m[1, 1], -15}
        var world: RenderWorld
        discard world.addLight({kind: .Spot, range: 1, intensity: 30}, Matrix4x4.createTranslation(spot))
        discard world.addLight({kind: .Directional, intensity: 3}, Matrix4x4.createIdentity())

        var grid: LightGrid
        grid.build(ref world, view)
        var maps: ShadowMaps
        maps.atlasSize = 4096
        let settings = ShadowSettings{cascadeCount: 1, cascadeSize: 1024, localViews: 1}
        maps.plan(ref grid, settings, Bounds{min: {-400, -400, -400}, max: {400, 400, 400}})
        Swag.require(grid.bounds[0].onScreen)
        for corner in 4
        {
            let at = Vector2{corner & 1 ? 1 : -1, corner & 2 ? 1 : -1}
            let point = view.projection.inverted().transformPoint({at.x, at.y, 1})
            let clip  = maps.views[0].viewProjection.transformPoint(point)
            Swag.require(Math.abs(clip.x) <= 1 and Math.abs(clip.y) <= 1, "an authored corner is outside the far shadow cascade")
        }
        Swag.require(grid.gpuLights[0].shadow != Swag.U32.Max, "a visible off-axis light has no shadow view")
    }
}

// Once a cascade can cover every caster and receiver, the last tile stays fixed in light space.
#test
{
    var world: RenderWorld
    let sun = Matrix4x4.createLookAt({}, {1, -1, 0.5}, {0, 1, 0}).inverted()
    discard world.addLight(Light{kind: .Directional, intensity: 3}, sun)

    let bounds   = Bounds{min: {-3, -1, -2}, max: {3, 2, 2}}
    let settings = ShadowSettings{cascadeDistance: 40}
    var maps: ShadowMaps
    maps.atlasSize = settings.atlasSize
    var grid: LightGrid
    var view = gridView()
    grid.build(ref world, view)
    maps.plan(ref grid, settings, bounds)
    Swag.require(maps.viewCount > 1 and maps.viewCount < settings.cascadeCount)

    let last       = maps.viewCount - 1
    let projection = maps.views[last].viewProjection
    Swag.require(grid.header.splits[0][last] == settings.cascadeDistance)
    let lightBounds = bounds.transformed(projection)
    Swag.require(lightBounds.min.x > -1 and lightBounds.max.x < 1)
    Swag.require(lightBounds.min.y > -1 and lightBounds.max.y < 1)
    Swag.require(lightBounds.min.z > -1 and lightBounds.max.z < 1)

    view.view = Matrix4x4.createLookAt({3, 3, 8}, {-1, 1, 0}, {0, 1, 0})
    grid.build(ref world, view)
    maps.plan(ref grid, settings, bounds)
    Swag.require(maps.viewCount == last + 1 and maps.views[last].viewProjection.m == projection.m)
}

// Point and spot lights share the view budget by how much of the screen they light: a point light
// takes six views, and the lights left out are unshadowed.
#test
{
    var world: RenderWorld
    for index in 12
    {
        let depth = cast(f32, index) * 3
        discard world.addLight(Light{kind: .Point, intensity: 50, range: 4}, Matrix4x4.createTranslation({0, 1, -depth}))
    }

    var spot = Light{kind: .Spot, intensity: 50, range: 4}
    discard world.addLight(spot, Matrix4x4.createTranslation({2, 1, 4}))

    var grid: LightGrid
    grid.build(ref world, gridView())
    var maps: ShadowMaps
    maps.atlasSize = 4096
    var settings: ShadowSettings
    settings.localViews = 20
    maps.plan(ref grid, settings, Bounds{min: {-30, -1, -30}, max: {30, 8, 30}})

    // The nearest lights are the largest on screen: the spot and the three nearest point lights.
    Swag.require(maps.viewCount == 19)
    var shadowed = 0
    for light, index in grid.gpuLights
    {
        let views = light.shadows.x
        if light.shadow == Swag.U32.Max
        {
            Swag.require(views == 0)
            continue
        }

        shadowed += 1
        Swag.require(views == (index == 12 ? 1 : 6))
        Swag.require(index == 12 or index < 3, "a farther light took the view budget")
    }

    Swag.require(shadowed == 4)

    // All six faces of a light use one resolution and cover diagonals with a filter margin.
    let first = grid.gpuLights[0].shadow
    let side  = maps.views[first].tile.size
    for face in first until first + 6
    {
        Swag.require(maps.views[face].tile.size == side)
    }

    let diagonal = maps.views[first].viewProjection.transformPoint({2, 1, 2})
    Swag.require(Math.abs(diagonal.x) < 1 and Math.abs(diagonal.y) < 1)
}

// Equal-importance local lights keep their lower grid slot when only one shadow view fits.
#test
{
    var world: RenderWorld
    let spot = Light{kind: .Spot, intensity: 50, range: 4}
    for _ in 2
    {
        discard world.addLight(spot, Matrix4x4.createTranslation({0, 1, -4}))
    }

    var grid: LightGrid
    grid.build(ref world, gridView())
    var maps: ShadowMaps
    maps.atlasSize = 4096
    var settings: ShadowSettings
    settings.localViews = 1
    maps.plan(ref grid, settings, Bounds{min: {-30, -1, -30}, max: {30, 8, 30}})
    Swag.require(grid.gpuLights[0].shadow != Swag.U32.Max)
    Swag.require(grid.gpuLights[1].shadow == Swag.U32.Max)
}

// The scarce shadow view follows the light with the larger projected contribution when it
// enters the viewport. A broader, dimmer light retains its direct illumination.
#test
{
    var world: RenderWorld
    let position = Matrix4x4.createTranslation({0, 1, -4})
    let broad = world.addLight({kind: .Spot, intensity: 1, range: 6}, position)
    let bright = world.addLight({kind: .Spot, intensity: 200, range: 4}, Matrix4x4.createTranslation({1000, 1, -4}))
    var grid: LightGrid
    var maps: ShadowMaps
    maps.atlasSize = 4096
    let settings = ShadowSettings{localViews: 1}
    let casters  = Bounds{min: {-30, -1, -30}, max: {30, 8, 30}}
    let view     = gridView()

    grid.build(ref world, view)
    maps.plan(ref grid, settings, casters)
    Swag.require(grid.gpuLights[grid.lightIndex(broad.slot)].shadow != Swag.U32.Max)

    world.setLightTransform(bright, position)
    grid.build(ref world, view)
    maps.plan(ref grid, settings, casters)
    let admitted = grid.gpuLights[grid.lightIndex(bright.slot)]
    let omitted  = grid.gpuLights[grid.lightIndex(broad.slot)]
    Swag.require(maps.viewCount == 1 and admitted.shadow != Swag.U32.Max)
    Swag.require(omitted.shadow == Swag.U32.Max and omitted.intensity.x == 1)
}

// Most of a bright offscreen light's influence should not evict the shadow of a light in the
// middle of the viewport. The bright light should win again when both reach the same pixels.
#test
{
    var view = gridView()
    view.view = Matrix4x4.createIdentity()
    for orthographic in [false, true]
    {
        view.projection = orthographic ? Matrix4x4.createOrthographic(-3.8, 6.2, -3, 3, view.nearPlane, view.farPlane) :
                          Matrix4x4.createPerspective(Math.toRadians(45.0_f32), 16.0 / 9.0, view.nearPlane, view.farPlane)
        let middle = Matrix4x4.createTranslation({orthographic ? 1.2 : 0, 0, -8})
        let edge   = Matrix4x4.createTranslation({orthographic ? 7.90 : 7.77, 0, -8})
        var world: RenderWorld
        let steady = world.addLight({kind: .Point, intensity: 40, range: 2}, middle)
        let bright = world.addLight({kind: .Point, intensity: 100, range: 2}, edge)
        let casters = Bounds{min: {-12, -6, -12}, max: {12, 6, 0}}
        let settings = ShadowSettings{localViews: 6}
        var grid: LightGrid
        var maps: ShadowMaps
        maps.atlasSize = 4096

        grid.build(ref world, view)
        maps.plan(ref grid, settings, casters)
        let kept = grid.gpuLights[grid.lightIndex(steady.slot)]
        let left = grid.gpuLights[grid.lightIndex(bright.slot)]
        Swag.require(maps.viewCount == 6 and kept.shadow != Swag.U32.Max, "a light at the edge took the central shadow views")
        Swag.require(left.shadow == Swag.U32.Max and left.intensity.x == 100)

        world.setLightTransform(bright, middle)
        grid.build(ref world, view)
        maps.plan(ref grid, settings, casters)
        Swag.require(maps.viewCount == 6 and grid.gpuLights[grid.lightIndex(bright.slot)].shadow != Swag.U32.Max)
    }
}

// A small camera reversal keeps the resident cube. A larger move lets a
// clearly more visible light take over, without lending priority to a reused slot.
#test
{
    var world: RenderWorld
    let lamp  = Light{kind: .Point, intensity: 30, range: 2}
    let left  = world.addLight(lamp, Matrix4x4.createTranslation({-2.4, 0, -8}))
    let rightPosition = Matrix4x4.createTranslation({2.4, 0, -8})
    let right = world.addLight(lamp, rightPosition)
    let casters = Bounds{min: {-12, -6, -12}, max: {12, 6, 0}}
    var settings = ShadowSettings{localViews: 6, localMinSize: 128, localMaxSize: 128}
    var view = gridView()
    view.projection = Matrix4x4.createOrthographic(-3, 3, -2, 2, view.nearPlane, view.farPlane)
    var grid: LightGrid
    var maps: ShadowMaps
    maps.atlasSize = 512

    for eye, index in [-0.10_f32, 0.10, -0.10, 0.10, 0.55, -0.10]
    {
        view.view = Matrix4x4.createTranslation({-eye, 0, 0})
        grid.build(ref world, view)
        maps.plan(ref grid, settings, casters)
        let winner = index < 4 ? left : right
        let loser  = index < 4 ? right : left
        Swag.require(maps.viewCount == 6)
        Swag.require(grid.gpuLights[grid.lightIndex(winner.slot)].shadow != Swag.U32.Max, "the cube changed at a near tie")
        Swag.require(grid.gpuLights[grid.lightIndex(loser.slot)].shadow == Swag.U32.Max)
    }

    world.removeLight(right)
    let replacement = world.addLight(lamp, rightPosition)
    Swag.require(replacement.slot == right.slot and replacement.generation != right.generation)
    grid.build(ref world, view)
    maps.plan(ref grid, settings, casters)
    Swag.require(grid.gpuLights[grid.lightIndex(left.slot)].shadow != Swag.U32.Max, "a replacement inherited an old light's priority")

    settings.localViews = 0
    grid.build(ref world, view)
    maps.plan(ref grid, settings, casters)
    Swag.require(maps.viewCount == 0)

    settings.localViews = 6
    view.view = Matrix4x4.createTranslation({-0.10, 0, 0})
    grid.build(ref world, view)
    maps.plan(ref grid, settings, casters)
    Swag.require(maps.viewCount == 6 and grid.gpuLights[grid.lightIndex(replacement.slot)].shadow != Swag.U32.Max)
}

// The shade is five centimeters in front of a bare bulb with no explicit range.
// Increasing exposure must not clip the shade out of the shadow map.
#test
{
    for kind in [LightKind.Point, LightKind.Spot]
    {
        var world: RenderWorld
        discard world.addLight(Light{kind: kind, intensity: 36}, Matrix4x4.createTranslation({0, 1, 0}))
        for exposure in [1_f32, 4_f32]
        {
            var view = gridView()
            view.exposure = exposure
            var grid: LightGrid
            grid.build(ref world, view)
            var maps: ShadowMaps
            maps.atlasSize = 4096
            maps.plan(ref grid, ShadowSettings{}, Bounds{min: {-4, -1, -4}, max: {4, 4, 4}})
            Swag.require(maps.viewCount == (kind == .Point ? 6 : 1))
            let face = kind == .Point ? 5 : 0
            let clip = maps.views[face].viewProjection.transformPoint({0, 1, -0.05})
            Swag.require(Math.abs(clip.z) < 1, "the lamp shade must remain in the shadow frustum")
        }
    }
}

// A frame with a sun draws one depth pass per cascade into a tile of the shadow atlas, before the
// scene: both faces of the opaque casters culled against the cascade, without color, through the
// forward pipelines of the shadow pass. A blended surface draws no depth: it tints the light in its
// own filter map instead. The shading passes then read the light data and the atlas, and the
// headlight is off.
#test
{
    func addTriangle(scene: *Scene, corners: [3] Vector3, material: u32)
    {
        var primitive: Primitive
        let indices:   [3] u32 = [0, 1, 2]
        primitive.positions.add(corners)
        primitive.indices.add(indices)
        primitive.material = material

        var mesh: Mesh
        mesh.primitives.add(#move primitive)
        scene.nodes.add(Node{mesh: cast(u32, scene.meshes.count)})
        scene.roots.add(cast(u32, scene.nodes.count - 1))
        scene.meshes.add(#move mesh)
    }

    // A floor, an opaque caster above it, and a transparent one beside it, under a sun shining
    // down.
    var scene: Scene
    scene.materials.add(Material{})
    scene.materials.add(Material{alphaMode: .Blend, baseColor: {1, 1, 1, 0.5}})
    addTriangle(ref scene, [{-4, 0, 4}, {4, 0, 4}, {0, 0, -4}], 0)
    addTriangle(ref scene, [{-1, 1, 1}, {1, 1, 1}, {0, 1, -1}], 0)
    addTriangle(ref scene, [{-1, 1.5, 1}, {1, 1.5, 1}, {0, 1.5, -1}], 1)
    scene.lights.add(Light{kind: .Directional, intensity: 3})
    scene.nodes.add(Node{light: 0, rotation: Quaternion.fromAxisAngle({1, 0, 0}, -Math.ConstF32.Pi / 2)})
    scene.roots.add(cast(u32, scene.nodes.count - 1))

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

    var atlas:     u64
    var views:     u32
    var casters:   u32
    var forwardAt: u64 = Swag.U64.Max
    for submission, index in device.submissions
    {
        // A filter map moves to shader read in a submission of barriers alone.
        let commands = submission.commands
        if commands.isEmpty()
        {
            continue
        }

        if commands[0].kind == .BeginPass and forwardAt == Swag.U64.Max and commands[0].keep
        {
            forwardAt = index
        }

        if commands[0].kind != .BeginDepthPass
        {
            continue
        }

        // Shadow views come before the scene, each in its own tile of the one atlas.
        Swag.require(forwardAt == Swag.U64.Max, "a shadow view is drawn after the scene")
        Swag.require(atlas == 0 or atlas == commands[0].texture.id)
        atlas = commands[0].texture.id
        let region = commands[0].region
        Swag.require(region.width == region.height and region.width > 0)
        views += 1

        var frame = false
        for command in commands
        {
            switch command.kind
            {
            case .SetPushConstants:
                frame = frame or cast(*const Shading.ForwardPush, ref submission.uniforms[command.dataOffset]).frame != 0

            case .SetPipeline:
                let pipeline = device.pipeline(command.pipeline.id)
                Swag.require(pipeline.cullMode == .None and not pipeline.colorWrite and pipeline.depthWrite)
                Swag.require(Utf8.startsWith(pipeline.fragment.toString(), "//@swag keepDepth"), "opaque casters use a depth-only fragment stage")

            case .DrawIndexed:
                Swag.require(frame and command.count == 3)
                casters += 1

            default:
                break
            }
        }

        Swag.require(commands[commands.count - 1].kind == .EndPass)
    }

    // At most four cascades, each holding at most the two opaque triangles.
    Swag.require(views > 0 and views <= 4 and casters > 0 and casters <= views * 2)
    Swag.require(forwardAt != Swag.U64.Max)

    // The shading pass reads the lights, whose header names the atlas and its comparison sampler.
    var lit = false
    for command in device.submissions[forwardAt].commands where command.kind == .SetPipeline
    {
        Swag.require(device.pipeline(command.pipeline.id).fragment.contains("//@file lights.swg\n"))
        lit = true
    }

    Swag.require(lit)
    let textures = renderer.lightGrid.header.textures
    Swag.require(device.tables[cast(u32, DescriptorKind.Texture)][textures[0]].id == atlas)
    Swag.require(device.sampler(device.tables[cast(u32, DescriptorKind.Sampler)][textures[2]].id).compare)

    // Changing raster bias must replace the cached pipeline and redraw the
    // retained tiles once, without growing the permutation cache.
    renderer.retainShadowAtlas = true
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let count = renderer.pipelines.count()
    renderer.settings.shadows.depthBias = 3
    renderer.settings.shadows.slopeBias = 0.5
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(renderer.shadowTriangles > 0 and renderer.pipelines.count() == count)
    var checked = false
    for index in cast(u32, renderer.pipelines.count()) where renderer.pipelines.key(index).pass() == .Shadow
    {
        let pipeline = device.pipeline(renderer.pipelines.handle(index).id)
        Swag.require(pipeline.depthBias == 3 and pipeline.slopeBias == 0.5)
        checked = true
    }

    Swag.require(checked)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(renderer.shadowTriangles == 0)
}

// The depth of a shadow view turns back into the distance from the light that the soft shadow
// filter measures, through both kinds of projection.
#test
{
    let perspective        = Matrix4x4.createPerspective(Math.ConstF32.Pi / 2, 1, 0.05, 12)
    let toPerspective      = ShadowMaps.depthToDistance(perspective, true)
    let orthographic       = Matrix4x4.createOrthographic(-5, 5, -5, 5, -3, 40)
    let toOrthographic     = ShadowMaps.depthToDistance(orthographic, false)
    let distances: [5] f32 = [0.05, 0.3, 2, 7.5, 12]
    for distance in distances
    {
        let clip  = perspective.transformVector({0.01, -0.02, -distance, 1})
        let depth = (clip.z / clip.w + 1) * 0.5
        Swag.require(Math.abs(1 / (toPerspective.x * depth + toPerspective.y) - distance) < distance * 1e-3)

        let flat      = orthographic.transformVector({1, 2, -distance, 1})
        let flatDepth = (flat.z / flat.w + 1) * 0.5
        Swag.require(Math.abs(toOrthographic.x * flatDepth + toOrthographic.y - distance) < 1e-4)
    }
}

// The penumbra grows with the gap between caster and receiver and with the size of the light,
// and vanishes where they touch or the receiver is nearer than the caster.
#test
{
    let lamp = Shading.ShadowReceiver{texelSize: 0.005, isPerspective: true}

    // A light of radius 10 cm, a caster at 2 m and a receiver at 4 m: the penumbra has a radius
    // of 10 cm at the receiver, 2.5 cm at distance one, five texels of 5 mm.
    Swag.require(Math.abs(lamp.penumbra(4, 2, 0.1) - 5) < 1e-4)
    Swag.require(lamp.penumbra(2, 2, 0.1) == 0)
    Swag.require(lamp.penumbra(1, 2, 0.1) == 0)
    Swag.require(lamp.penumbra(4, 1, 0.1) > lamp.penumbra(4, 2, 0.1))
    Swag.require(lamp.penumbra(4, 2, 0.2) > lamp.penumbra(4, 2, 0.1))

    // The sun, half a degree wide, behind a caster 3 m above the ground, in texels of 2 cm.
    let tangent = Math.tan(Math.toRadians(cast(f32, 0.25)))
    let sun     = Shading.ShadowReceiver{texelSize: 0.02}
    Swag.require(Math.abs(sun.penumbra(13, 10, tangent) - 3 * tangent / 0.02) < 1e-5)
}

// Every local light with a size but a spot takes six views, as a point light does, but for the
// faces wholly behind a one-sided light, and the header carries the widest soft filter, or zero
// when soft shadows are off.
#test
{
    var world: RenderWorld
    let place = Matrix4x4.createTranslation({0, 1, 2})
    discard world.addLight(Light{kind: .Point, intensity: 50, range: 4, radius: 0.2}, place)
    discard world.addLight(Light{kind: .Tube, intensity: 50, range: 4, radius: 0.05, length: 1}, place)
    discard world.addLight(Light{kind: .Rect, intensity: 50, range: 4}, place)
    discard world.addLight(Light{kind: .Disk, intensity: 50, range: 4, radius: 0.5, twoSided: true}, place)
    discard world.addLight(Light{kind: .Spot, intensity: 50, range: 4, radius: 0.1}, place)

    var grid: LightGrid
    grid.build(ref world, gridView())
    var maps: ShadowMaps
    maps.atlasSize = 4096
    var settings: ShadowSettings
    settings.localViews = 40
    maps.plan(ref grid, settings, Bounds{min: {-30, -1, -30}, max: {30, 8, 30}})

    // The one-sided rectangle faces -Z: its +Z face sees nothing it lights.
    Swag.require(maps.viewCount == 3 * 6 + 5 + 1)
    for light, index in grid.gpuLights
    {
        Swag.require(light.shadows.x == (index == 4 ? 1 : index == 2 ? 5 : 6))
    }

    Swag.require(grid.gpuLights[2].shadows.y == 0x2F and grid.gpuLights[0].shadows.y == 0x3F)
    let rectFirst = grid.gpuLights[2].shadow
    let behind    = maps.views[rectFirst + 4].viewProjection.transformPoint({0, 1, 1})
    Swag.require(Math.abs(behind.x) < 1 and Math.abs(behind.y) < 1, "the fifth view of the rectangle is not its -Z face")

    // A disk facing down keeps every face but +Y; tilted toward a cube corner, every face sees
    // some of its lit side; lighting both ways, it keeps them all.
    let tilted = Vector3{1, -1, 1}.normalized()
    Swag.require(ShadowMaps.litFaces({kind: .Disk, direction: {0, -1, 0}}) == 0x3B)
    Swag.require(ShadowMaps.litFaces({kind: .Disk, direction: tilted}) == 0x3F)
    Swag.require(ShadowMaps.litFaces({kind: .Disk, direction: {0, -1, 0}, twoSided: true}) == 0x3F)

    Swag.require(grid.header.shadow.w == settings.maxPenumbra)

    settings.softShadows = false
    maps.plan(ref grid, settings, Bounds{min: {-30, -1, -30}, max: {30, 8, 30}})
    Swag.require(grid.header.shadow.w == 0)
}

// A single available tile must cover the whole requested range, even when
// the preset asks for four cascades and the scene extends beyond them.
#test
{
    var world: RenderWorld
    discard world.addLight(Light{kind: .Directional, intensity: 3}, Matrix4x4.createIdentity())
    var grid: LightGrid
    let view = gridView()
    grid.build(ref world, view)
    var maps: ShadowMaps
    maps.atlasSize = 512
    let settings = ShadowSettings{cascadeCount: 4, cascadeSize: 512, cascadeDistance: 40}
    maps.plan(ref grid, settings, Bounds{min: {-100, -100, -100}, max: {100, 100, 100}})
    Swag.require(maps.viewCount == 1 and grid.header.splits[0][0] == 40)
    let corner = view.view.inverted().transformPoint({grid.tanX * 40, grid.tanY * 40, -40})
    let clip   = maps.views[0].viewProjection.transformPoint(corner)
    Swag.require(Math.abs(clip.x) < 1 and Math.abs(clip.y) < 1)
}

// The edge of a spot cone must have enough valid texels around it to
// filter a penumbra. A punctual spot keeps the extra resolution.
#test
{
    var spans: [2] f32
    for i in 2
    {
        var world: RenderWorld
        let spot = Light{kind: .Spot, intensity: 20, range: 6, radius: i == 0 ? 0 : 0.2}
        discard world.addLight(spot, Matrix4x4.createIdentity())
        var grid: LightGrid
        grid.build(ref world, gridView())
        var maps: ShadowMaps
        maps.atlasSize = 512
        let settings = ShadowSettings{localMinSize: 128, localMaxSize: 128, maxPenumbra: 16}
        maps.plan(ref grid, settings, Bounds{min: {-10, -10, -10}, max: {10, 10, 10}})
        Swag.require(maps.viewCount == 1)
        let edge = maps.views[0].viewProjection.transformPoint({1, 0, -1})
        spans[i] = Math.abs(edge.x) * 64
    }

    Swag.require(spans[0] > spans[1] and spans[0] <= 63 and spans[1] <= 48)
}

// The casters of the shadow views follow the draws of the camera, and keep only what differs
// from the state of a caster.
#test
{
    let camera  = [DrawPipelines{depth: 1, shading: 2, gbuffer: 3, level: 4, picking: 5}]
    let casters = [CasterDraw{6, 7, 0.5}, CasterDraw{8, NoLevel, 0}]
    let draws   = FrameDraws{pipelines: camera, casters: casters}
    Swag.require(draws.stateOf(0) == camera[0])

    let first = draws.stateOf(1)
    Swag.require(first.depth == 6 and first.level == 7 and first.casterOffset == 0.5 and first.fade == 0)
    Swag.require(first.shading == PipelineCache.Missing and first.gbuffer == PipelineCache.Missing and first.resolve == PipelineCache.Missing)
    let second = draws.stateOf(2)
    Swag.require(second.depth == 8 and second.level == NoLevel and not sameInstanceDraw(ref first, ref second))
    Swag.require(#sizeof(CasterDraw) == 12)
}

// A reserved tile leaves the rest of the atlas free, and no longer comes from an allocation.
#test
{
    var atlas: ShadowAtlas
    atlas.reset(1024)
    let tile = AtlasTile{768, 256, 128}
    Swag.require(atlas.reserve(tile) and not atlas.reserve(tile))
    Swag.require(atlas.freeTexels() == 1024 * 1024 - 128 * 128)
    Swag.require(not atlas.reserve({512, 0, 512}))
    for _ in 63
    {
        let other = atlas.allocate(128)
        Swag.require(other.size == 128 and (other.x != tile.x or other.y != tile.y))
    }

    Swag.require(atlas.allocate(128).size == 0)
}

// With an atlas that keeps its draws, every lamp in sight gets its shadow within a few frames, and a
// camera that turns or exposes otherwise draws none of them again, even for lamps that left the view.
#test
{
    const Lamps = 8
    var world: RenderWorld
    for index in Lamps
    {
        discard world.addLight({kind: .Point, intensity: 50, range: 3}, Matrix4x4.createTranslation({cast(f32, index) - 4, 1, -6}))
    }

    var grid: LightGrid
    var maps: ShadowMaps
    maps.atlasSize          = 2048
    maps.retainsStaticWorld = true
    var settings = ShadowSettings{cascadeCount: 0, localViews: 12, localMinSize: 64, localMaxSize: 512}
    var casters  = Bounds{min: {-30, -1, -30}, max: {30, 8, 30}}
    var view     = gridView()
    let straight = view.view

    // The view of the same eye, turned by `angle` radians.
    let turned = func(angle: f32)->Matrix4x4
    {
        let eye = Vector3{0, 2, 10}
        return Matrix4x4.createLookAt(eye, eye + {Math.sin(angle) * 10, -2, -Math.cos(angle) * 10}, {0, 1, 0})
    }

    // Draws a frame and returns the views it drew.
    let draw = func|maps = ref maps, grid = ref grid, world = ref world, settings = ref settings, casters = ref casters|(view: LightView)->u32
    {
        grid.build(world, view)
        maps.plan(grid, settings, casters)
        var result = 0_u32
        for index in maps.viewCount where not maps.views[index].retained
        {
            result += 1
        }

        maps.retainedViews = maps.viewCount
        return result
    }

    for _ in Lamps * 6 / 12
    {
        Swag.require(draw(view) == 12)
    }

    Swag.require(maps.viewCount == Lamps * 6, "a lamp in sight has no shadow")
    Swag.require(draw(view) == 0)
    for turn in [0.05_f32, 0.1, 0.2, 0.1, 0]
    {
        view.view     = turned(turn)
        view.exposure = 1 + turn
        Swag.require(draw(view) == 0, "the camera alone drew a shadow again")
    }

    // Every lamp behind the camera, then in front of it again.
    view.view = turned(3.14)
    Swag.require(draw(view) == 0)
    discard draw(view)
    view.view = straight
    Swag.require(draw(view) == 0 and maps.viewCount == Lamps * 6, "a lamp lost its shadow while out of sight")
}
