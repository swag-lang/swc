#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// The visible ray starts at the clip plane. Moving the far end of the fog
// grid must not remove any of that ray, including for binned local fog.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    func linear(code: u8)->f32
    {
        let value = cast(f32, code) / 255
        return value <= 0.04045 ? value / 12.92 : Math.pow((value + 0.055) / 1.055, 2.4)
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 8, brdfTableSamples: 4})
    const Size = 33_u32
    const Density = 0.05_f32
    const Near = 0.1_f32
    let target = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(target)
    let handle = renderer.createView()
    defer renderer.destroyView(handle)

    var settings = renderer.settings
    settings.solarSky.enabled = false
    settings.screenSpace.enabled = true
    settings.toneMapper = .Clamp
    settings.volumetricFog = {enabled: true, density: Density, heightFalloff: 0, albedo: 0,
                              noiseStrength: 0, ambient: 0, slices: 64, temporalBlend: 1}
    var scene = texturedSquares(1, {})
    for alphaMode in [AlphaMode.Opaque, .Blend]
    {
        scene.materials[0] = {unlit: true, alphaMode: alphaMode}
        expect renderer.upload(ref scene)
        for local in [false, true]
        {
            var world: RenderWorld
            world.extract(ref scene)
            settings.volumetricFog.density = local ? 0 : Density
            if local
            {
                let box = Matrix4x4.createScale({40, 40, 40})
                for _ in 8
                {
                    discard world.addFogVolume({density: Density / 8, edge: 0}, box)
                }
            }

            for kind in [CameraKind.Perspective, .Orthographic]
            {
                let lens = Camera{kind: kind, nearPlane: Near, farPlane: 1500}
                let projection = lens.projectionMatrix(1)
                for depth in [1.2_f32, 5, 10]
                {
                    let camera = RenderCamera{view: Matrix4x4.createLookAt({0, 0, depth}, {}, Vector3.UnitY),
                                              projection: projection}
                    for far in [120.0_f32, 500, 1000]
                    {
                        settings.volumetricFog.maxDistance = far
                        let requests: [1] RenderView = [{view: handle, explicitCamera: ref camera,
                                                        settings: settings, target: target, background: {0, 0, 0, 1}}]
                        expect renderer.renderViews(ref world, requests)
                        let image = expect Prism.readTarget(gpu, target)
                        let expected = Math.exp(-Density * (depth - Near))
                        let center = linear(image.pixelColor(16, 16).r)
                        Swag.check(Math.abs(center - expected) < 0.012, "near fog changed with the far grid limit")
                        if depth == 1.2
                        {
                            let clip = (24.5_f32 * 2 / Size - 1) / projection.m[0, 0]
                            let stretch = kind == .Orthographic ? 1 : Math.sqrt(1 + clip * clip)
                            let edge = linear(image.pixelColor(24, 16).r)
                            Swag.check(Math.abs(edge - Math.exp(-Density * (depth - Near) * stretch)) < 0.012,
                                       "off-axis near fog did not integrate the visible ray")
                        }
                    }
                }
            }
        }
    }
}
