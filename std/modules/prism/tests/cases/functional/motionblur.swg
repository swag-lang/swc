#global private

using Core, Core.Math

const Width  = 113_u32
const Height = 65_u32

func shutterQuad(bounds: Vector4, depth: f32, material: u32)->Mesh
{
    var primitive = Primitive{material: material}
    primitive.positions.add([Vector3{bounds.x, bounds.y, depth}, {bounds.z, bounds.y, depth}, {bounds.z, bounds.w, depth}, {bounds.x, bounds.w, depth}])
    for 4
    {
        primitive.normals.add({0, 0, 1})
    }

    primitive.indices.add([0_u32, 1, 2, 0, 2, 3])
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    return mesh
}

func shutterScene()->Scene
{
    var scene: Scene
    scene.materials.add(Material{baseColor: {1, 0.3, 0.1, 1}, unlit: true})
    scene.materials.add(Material{baseColor: {0, 0.15, 0.9, 1}, unlit: true})
    scene.meshes.add(shutterQuad({-0.045, -0.2, 0.045, 0.2}, 0, 0))
    scene.meshes.add(shutterQuad({0.075, -0.22, 0.16, 0.22}, 0.2, 1))
    scene.nodes.add(Node{mesh: 0})
    scene.nodes.add(Node{mesh: 1})
    scene.roots.add([0_u32, 1])
    return scene
}

// Motion alone asks for velocities. A moving card sweeps into the stationary background,
// while a closer stationary card stays opaque and stopped frames stay sharp.
#test
{
    let camera = OrbitCamera{}
    var scene  = shutterScene()
    var reference: Pixel.Image
    for language in [ShaderLanguage.Glsl, .Swag]
    {
        let device = expect openCpuTestDevice(language: language)
        defer closeCpuTestDevice(device)
        let gpu:   IDevice = device
        var world: RenderWorld
        world.extract(ref scene)
        let moving   = world.instanceOf(0)
        var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 16, brdfTableSamples: 32, cook: {enabled: false}})
        renderer.settings = cpuRenderSettings()
        expect renderer.upload(ref scene)
        let display = expect gpu.createTarget({width: Width, height: Height})
        defer gpu.destroyTarget(display)

        // The first frame draws the motion buffers and has no shutter interval yet.
        renderer.settings.motionBlur = {enabled: true, shutterAngle: 270}
        expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
        let sharp = expect gpu.readTarget(display)
        Swag.require(sharp.pixelColor(56, 32).r > 140 and sharp.pixelColor(48, 32).r == 0)

        world.setTransform(moving, Matrix4x4.createTranslation({-0.3, 0, 0}))
        expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
        world.setTransform(moving, Matrix4x4.createIdentity())
        expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
        let blurred = expect gpu.readTarget(display)
        Swag.require(blurred.pixelColor(48, 32).r > 24, "the moving card extends over the background")
        Swag.require(blurred.pixelColor(56, 32).r < sharp.pixelColor(56, 32).r, "the shutter integrates across the moving card")
        Swag.require(blurred.pixelColor(65, 32) == sharp.pixelColor(65, 32), "a stationary nearer card keeps its color")

        if language == .Glsl
        {
            reference = blurred
        }
        else
        {
            for y in Height
            {
                for x in Width
                {
                    let actual   = blurred.pixelColor(x, y)
                    let expected = reference.pixelColor(x, y)
                    Swag.require(Math.abs(cast(s32, actual.r) - expected.r) <= 2 and
                                 Math.abs(cast(s32, actual.b) - expected.b) <= 2 and
                                 actual.a == expected.a,
                                 "the shutter matches in GLSL and Swag")
                }
            }
        }

        expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
        let stopped = expect gpu.readTarget(display)
        Swag.require(sharp.pixels.toSlice() == stopped.pixels.toSlice(), "stationary frames bypass reconstruction")
    }
}
