#global #[Swag.StrictSafety]
#global private

using Core

// Cached native pipelines from a default fixture cannot be used with the descriptor
// layout of a fixture that opened Vulkan without acceleration structures.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var scene = screenCube()
    scene.materials[0] = {baseColor: {0.7, 0.28, 0.12, 1}, unlit: true}
    var world: RenderWorld
    world.extract(ref scene)
    let camera = OrbitCamera{distance: 2.4, sceneRadius: 4}
    var control: Pixel.Image
    var defaultRayQuery: bool
    for rayQueries, index in [true, false, true]
    {
        let device = openTestDevice({validation: true, shaderFallbacks: false, rayQueries: rayQueries})
        defer closeTestDevice(device)
        let gpu: IDevice = device
        let before = device.validationReport().received
        if not index
        {
            defaultRayQuery = gpu.features().rayQuery
        }
        Swag.require(gpu.features().rayQuery == (defaultRayQuery and rayQueries))

        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                    brdfTableSize: 8, brdfTableSamples: 4})
        renderer.settings = cpuRenderSettings()
        renderer.settings.screenSpace.enabled = true
        expect renderer.upload(ref scene)
        let target = expect gpu.createTarget({width: 49, height: 33})
        defer gpu.destroyTarget(target)
        for _ in 3
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        var frame = expect Prism.readTarget(gpu, target)
        if not index
        {
            Swag.require(frame.pixelColor(24, 16).r > 25)
            control = #move frame
        }
        else
        {
            Swag.require(frame.pixels.toSlice() == control.pixels.toSlice())
        }

        let after = device.validationReport().received
        Swag.require(after == before, Format.toString("profile % produced % Vulkan validation messages", index, after - before))
    }
}
