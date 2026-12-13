#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// Every input is a maintained GLB fixture, loaded through Prism's real importer and renderer.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    var renderer = expect Prism.Renderer.create(gpu)
    renderer.settings.screenSpace.enabled  = false
    renderer.settings.shadows.enabled      = false
    renderer.settings.exposure             = {0.5}
    renderer.settings.environmentIntensity = 0

    let target = expect gpu.createTarget({width: 448, height: 320})
    defer gpu.destroyTarget(target)

    let fixtures: [6] string = [
        "transparency-layering.glb",
        "transparency-intersection.glb",
        "transparency-depth.glb",
        "transparency-mask.glb",
        "transparency-overdraw.glb",
        "transparency-lighting.glb"]
    let captures: [6] string = [
        "prism-transparency-layering.png",
        "prism-transparency-intersection.png",
        "prism-transparency-depth.png",
        "prism-transparency-mask.png",
        "prism-transparency-overdraw.png",
        "prism-transparency-lighting.png"]

    for index in fixtures.count
    {
        var scene = expect Prism.Scene.load(testFixturePath(fixtures[index]))
        Swag.require(scene.meshes.count > 0 and scene.materials.count > 1)
        if fixtures[index] == "transparency-lighting.glb"
        {
            Swag.require(scene.lights.count == 2)
        }

        if fixtures[index] == "transparency-mask.glb"
        {
            Swag.require(scene.materials[1].alphaMode == .Mask and scene.images.count > 0)
        }

        expect renderer.upload(ref scene)
        var world: Prism.RenderWorld
        world.extract(ref scene)
        var camera: Prism.OrbitCamera
        camera.fit(scene.bounds())
        expect renderer.render(ref world, camera, target, {0.025, 0.025, 0.03, 1})
        let image = expect gpu.readTarget(target)

        let corner           = image.pixelColor(2, 2)
        let center           = image.pixelColor(224, 160)
        let centerBrightness = cast(s32, center.r) + center.g + center.b
        let cornerBrightness = cast(s32, corner.r) + corner.g + corner.b
        Swag.require(centerBrightness > cornerBrightness + 20,
                     Format.toString("%: center RGB sum %, background %", fixtures[index], centerBrightness, cornerBrightness))

        let output = Path.combine(Env.getSpecialDirectory(.Temp), captures[index])
        expect image.save(output.toString())
    }
}
