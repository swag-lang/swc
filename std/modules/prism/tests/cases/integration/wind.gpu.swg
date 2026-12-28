#global private

using Core, Core.Math

func windLeafScene()->Scene
{
    func square(side, y: f32, material: u32)->Mesh
    {
        let half      = side * 0.5
        var primitive = Primitive{material: material}
        primitive.positions.add([Vector3{-half, y, -half}, {half, y, -half}, {half, y, half}, {-half, y, half}])
        primitive.normals.add([Vector3.UnitY, Vector3.UnitY, Vector3.UnitY, Vector3.UnitY])
        primitive.indices.add([0_u32, 2, 1, 0, 3, 2])
        var mesh: Mesh
        mesh.primitives.add(#move primitive)
        return mesh
    }

    var scene: Scene
    scene.materials.add(Material{metallic: 0, roughness: 1})
    scene.materials.add(Material{baseColor: {0.03, 0.36, 0.08, 1}, metallic: 0, roughness: 1, doubleSided: true})
    scene.meshes.add(square(10, -1, 0))
    var leaf = square(0.82, 2, 1)

    // A lower stem fixes the base at Y=0, below the leaf's height.
    var stem: Primitive
    stem.material = 1
    stem.positions.add([Vector3{-0.025, 0, 0}, {0.025, 0, 0}, {0, 2, 0}])
    stem.normals.add([Vector3.UnitZ, Vector3.UnitZ, Vector3.UnitZ])
    stem.indices.add([0_u32, 1, 2])
    leaf.primitives.add(#move stem)
    leaf.wind = {1, 0.04}
    scene.meshes.add(#move leaf)

    scene.lights.add(Light{kind: .Directional, intensity: 1})
    let sun = Matrix4x4.createLookAt({}, {0, -1, -0.5}, {0, 0, 1}).inverted()
    scene.nodes.add(Node{mesh: 0})
    scene.nodes.add(Node{mesh: 1})
    scene.nodes.add(Node{light: 0, hasMatrix: true, matrix: sun})
    scene.roots.add([0_u32, 1, 2])
    return scene
}

const WindImageSize = 97_u32

func windRed(image: Pixel.Image, projection: Matrix4x4, point: Vector3)->u32
{
    let ndc = projection.transformPoint(point)
    let x   = cast(s32, (ndc.x + 1) * 0.5 * WindImageSize)
    let y   = cast(s32, (1 - ndc.y) * 0.5 * WindImageSize)
    return cast(u32, image.pixelColor(x, y).r)
}

// A still camera sees the leaf and its shadow cross the center when the field reverses.
func verifyLeafShadow(relight: bool)
{
    var scene      = windLeafScene()
    let camera     = OrbitCamera{target: {0, 0, -0.25}, distance: 7, pitch: Angle.fromDegrees(89), sceneRadius: 8}
    let projection = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    let device     = openTestDevice({shaderFallbacks: false})
    defer closeTestDevice(device)
    let gpu:      IDevice = device
    var files = documentFiles()
    var impostor: Impostor
    if relight
    {
        let path = files.write("wind-leaf.swagpack", [])
        expect Impostor.bake(gpu, ref scene, 1, path.toString(), {resolution: 40, azimuths: 4, elevations: 3, relight: true})
        impostor = expect Impostor.open(path.toString())
        scene.nodes[1].mesh = NoMesh
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: not relight})
    renderer.settings.toneMapper              = .Clamp
    renderer.settings.environmentIntensity    = 0
    renderer.settings.solarSky.enabled        = false
    renderer.settings.shadows.enabled         = true
    renderer.settings.shadows.virtual.enabled = false
    renderer.settings.shadows.softShadows     = false
    renderer.settings.visibilityBuffer        = true
    renderer.settings.gpuCulling              = true
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    expect world.setWind({velocity: {1, 0, 0}, gustSpeed: 10, gustPeriod: 4, gustWavelength: 200})
    let target = expect gpu.createTarget({width: WindImageSize, height: WindImageSize})
    defer gpu.destroyTarget(target)
    var stream: WorldStreaming
    if relight
    {
        stream = expect WorldStreaming.create(ref renderer, ref world)
        let mount = expect impostor.mount(ref stream)
        let view  = impostor.select(camera.position() - impostor.center())
        let placement: [1] StreamCellPlacement = [{mount.firstMesh + view, Matrix4x4.createIdentity()}]
        expect stream.prefetch(42, placement)
        drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(r: *Renderer)->bool =>
                      r.imageStreamingStats().drawable == 2 and r.meshStreamingStats().resident == 1)
        Swag.require(stream.isReady(42) and stream.setVisible(42, true))
    }

    for virtual in [false, true]
    {
        renderer.settings.shadows.virtual.enabled  = virtual
        renderer.settings.shadows.virtual.poolSize = 2048
        if virtual and not VirtualShadowMaps.supports(renderer.settings.shadows, renderer.settings.samples, gpu.features())
        {
            continue
        }

        for side in [1.0_f32, -1.0_f32]
        {
            expect world.setWindTime(side > 0 ? 3 : 1)
            let frames = virtual ? 4 : 1
            for index in frames
            {
                expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
                if index + 1 < frames
                {
                    discard expect Prism.readTarget(gpu, target)
                }
            }

            let image  = expect Prism.readTarget(gpu, target)
            let shadow = windRed(image, projection, {side, -1, -1.5})
            let lit    = windRed(image, projection, {-side, -1, -1.5})
            let leaf   = windRed(image, projection, {side, 2, 0})
            Swag.require(lit > 75 and shadow + 25 < lit and leaf + 25 < lit,
                         "the leaf and its shadow must cross the image together")
            if virtual
            {
                Swag.require(renderer.virtualShadowStats().lights > 0, "the wind scene uses virtual shadows")
            }
        }
    }
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    verifyLeafShadow(false)
}

#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    verifyLeafShadow(true)
}
