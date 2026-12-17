#global private

using Core, Core.Math

// The HUD over the cube when budgets are exceeded: the memory readings at the bottom left, and
// the warnings at the bottom center, an error over a warning, each on the red ground of its
// severity.
#[Swag.TestTag("golden")]
#test
{
    const MiB = 1024 * 1024_u64
    const GiB = 1024 * MiB
    var rig = expect GoldenRig.open()
    defer rig.close()
    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"))
    expect rig.renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let camera = orbit(ref scene, 35, 25, 1.7)
    let plain  = expect rig.twice(ref world, camera, 840, 240)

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
    let runs = memoryRuns(memory)
    hud.set(.BottomLeft, "memory", DebugDraw.HudMessage{runs: runs.device, icon: .None}, DebugDraw.Hud.Forever)
    hud.set(.BottomLeft, "geometry", DebugDraw.HudMessage{runs: runs.geometry, icon: .None}, DebugDraw.Hud.Forever)
    hud.set(.BottomLeft, "images", DebugDraw.HudMessage{runs: runs.images, icon: .None}, DebugDraw.Hud.Forever)

    var state: ViewHudState
    memory.meshEvicted = 0
    state.updateWarnings(ref hud, memory, 1000)
    memory.meshEvicted = 4
    state.updateWarnings(ref hud, memory, 1100)
    Swag.require(hud.warningCount() == 2)

    let overlays: [1] IRenderOverlay = [drawn]
    var image = expect rig.twice(ref world, camera, 840, 240, overlays)
    requireDifferent(image, plain, 2000, "the HUD shows its warnings")
    goldenCheck(ref image, "cpu/debug/hud-warnings")
}
