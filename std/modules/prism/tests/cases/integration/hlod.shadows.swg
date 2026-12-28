#global private

using Core, Core.Math

// The proxy covers an opening in the detailed casters. The shadow of the
// opening follows the majority representation in both fade directions.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    func panel(half: Vector2, height, center: f32)->Primitive
    {
        var result: #returntype
        let points: [4] Vector3 = [{-half.x, height, center - half.y}, {half.x, height, center - half.y},
                                   {half.x, height, center + half.y}, {-half.x, height, center + half.y}]
        result.positions.add(points)
        for _ in points
        {
            result.normals.add({0, 1, 0})
        }

        result.indices.add([0, 2, 1, 0, 3, 2])
        return result
    }

    var scene: Scene
    scene.materials.add(Material{metallic: 0, roughness: 1})
    scene.meshes.resize(3)
    scene.meshes[0].primitives.add(panel({4, 4}, 0, 0))
    scene.meshes[1].primitives.add(panel({0.6, 1}, 1, 0))
    scene.meshes[2].primitives.add(panel({0.6, 0.31}, 1, -0.65))
    scene.meshes[2].primitives.add(panel({0.6, 0.31}, 1, 0.65))
    scene.nodes.add(Node{mesh: 0})
    scene.lights.add(Light{kind: .Directional, intensity: 1})
    let sun = Matrix4x4.createLookAt({}, {1, -1, 0}, {0, 1, 0}).inverted()
    scene.nodes.add(Node{light: 0, hasMatrix: true, matrix: sun})
    scene.roots.add([0, 1])

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    const Size = 33_u32
    let target = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(target)
    let camera     = OrbitCamera{target: {1, 0, 0}, distance: 5, pitch: Angle.fromDegrees(89), sceneRadius: 10}
    let projection = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    let strip      = projection.transformPoint({1, 0, 0.65})
    let stripX     = cast(s32, (strip.x + 1) * 0.5 * Size)
    let stripY     = cast(s32, (1 - strip.y) * 0.5 * Size)
    let center     = cast(s32, Size / 2)

    let identity = Matrix4x4.createIdentity()
    let proxy:      [1] StreamCellPlacement = [{1, identity}]
    let detail:     [1] StreamCellPlacement = [{2, identity}]
    let children:   [1] u64                 = [1]
    let openingLit: [6] bool                = [false, true, true, true, false, false]
    for virtual in [false, true]
    {
        var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
        renderer.retainShadowAtlas                = true
        renderer.settings.environmentIntensity    = 0
        renderer.settings.solarSky.enabled        = false
        renderer.settings.toneMapper              = .Clamp
        renderer.settings.shadows.enabled         = true
        renderer.settings.shadows.softShadows     = false
        renderer.settings.gpuCulling                      = virtual
        renderer.settings.gpuShadowCulling                = virtual
        renderer.settings.shadows.atlasSize                = 1024
        renderer.settings.shadows.cascadeSize              = 256
        renderer.settings.shadows.cascadeDistance          = 10
        renderer.settings.shadows.virtual.enabled          = virtual
        renderer.settings.shadows.virtual.fullPagesPerFrame = 256
        expect renderer.upload(ref scene)

        var world: RenderWorld
        world.extract(ref scene)
        var cells = expect WorldStreaming.create(ref renderer, ref world)
        expect cells.prefetch(0, proxy)
        expect cells.prefetch(1, detail)
        Swag.require(cells.trySetDetail(0, children, false))

        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let coarse = expect Prism.readTarget(gpu, target)
        Swag.require(coarse.pixelColor(center, center).r < 16)
        for lit, step in openingLit
        {
            let finished = cells.advanceDetail(0, children, step < 3, 0.25, 1)
            Swag.require(finished == (step == 5))
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
            let changed = expect Prism.readTarget(gpu, target)
            Swag.check(lit ? changed.pixelColor(center, center).r > 60 : changed.pixelColor(center, center).r < 16,
                       "the opening's shadow did not follow the fade")
            Swag.check(changed.pixelColor(stripX, stripY).r < 16, "a shadow shared by both levels disappeared")

            // Virtual pages may discover more demand as the camera fade changes its depth.
            // Their cached image must keep the same shadow at the opening.
            var cached = false
            for _ in virtual ? 8 : 1
            {
                expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
                let retained = expect Prism.readTarget(gpu, target)
                if virtual
                {
                    let stats = renderer.virtualShadowStats()
                    Swag.require(stats.lights > 0)
                    cached = stats.drawn == 0 and stats.waiting == 0
                }
                else
                {
                    cached = renderer.shadowTriangles == 0
                }

                if cached
                {
                    Swag.check(retained.pixelColor(center, center) == changed.pixelColor(center, center))
                    Swag.check(retained.pixelColor(stripX, stripY).r < 16)
                    break
                }
            }

            Swag.check(cached, "the shadow map did not settle")
        }
    }
}
