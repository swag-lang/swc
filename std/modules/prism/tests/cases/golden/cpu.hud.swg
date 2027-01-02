#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gpu.Vulkan

// The HUD over the cube when budgets are exceeded: the statistics panel at the top right, with
// the memory readings under their heading, and above them the
// warnings, an error over a warning, each in a band on the red ground of its severity.
#[Swag.TestTag("golden")]
#test
{
    const MiB = 1024 * 1024_u64
    const GiB = 1024 * MiB
    var rig = expect GoldenRig.open()
    defer rig.close()
    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"))
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(rig.renderer)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let camera = orbit(ref scene, 35, 25, 1.7)
    let plain  = expect rig.twice(ref world, camera, 840, 400)

    let overlay = Memory.new!{DebugDraw.Overlay}()
    let drawn: IRenderOverlay = overlay
    var hud:   DebugDraw.Hud
    defer
    {
        drawn.release(rig.gpu)
        Memory.delete(overlay)
    }

    overlay.addEmitter(ref hud)
    var memory = RendererMemory{meshBudget: 512 * MiB, meshResident: 506 * MiB, imageBudget: GiB, imageResident: 300 * MiB}
    memory.device.heapCount = 1
    memory.device.heaps[0]  = {size: 8 * GiB, budget: 6 * GiB, usage: 6656 * MiB, deviceLocal: true}
    var state: ViewHudState
    let stats: FrameStats
    let size = ViewResolution{renderWidth: 560, renderHeight: 267, outputWidth: 840, outputHeight: 400}
    memory.meshEvicted = 0
    state.updateWarnings(ref hud, memory, 1000)
    memory.meshEvicted = 4
    state.budgets.checkQuality(size, true, 1100)
    state.updateWarnings(ref hud, memory, 1100)
    state.updateReadings(ref hud, ref stats, memory, true)

    // The memory warnings replace the readings of the device memory and of the geometry: the panel
    // reads the images under the memory and frame time warnings.
    Swag.require(hud.warningCount() == 3 and hud.lineCount(.TopRight) == 1)

    let overlays: [1] IRenderOverlay = [drawn]
    var image = expect rig.twice(ref world, camera, 840, 400, overlays)
    requireDifferent(image, plain, 2000, "the HUD shows its warnings")
    goldenCheck(ref image, "cpu/debug/hud-warnings")
}
