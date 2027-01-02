#global private

using Core, Core.Math, Gpu.Vulkan

// The log of a scene that loads: each row reads what is left of the total known so far, and what
// waits for memory, without a title.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"))
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(rig.renderer)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let camera = orbit(ref scene, 35, 25, 1.7)
    let plain  = expect rig.twice(ref world, camera, 840, 400)
    var hud: DebugDraw.Hud
    var group:  ViewPrepareGroup
    var counts: [ViewCookKinds] ViewCookCount
    counts[cast(u32, ViewCook.Shaders)]   = {cooking: 2, cooked: 246}
    counts[cast(u32, ViewCook.Meshes)]    = {cooked: 119, waiting: 14}
    counts[cast(u32, ViewCook.Textures)]  = {queued: 6, cooking: 5, cooked: 180, failed: 2, waiting: 78}
    counts[cast(u32, ViewCook.Geometry)]  = {queued: 16, cooked: 114}
    counts[cast(u32, ViewCook.Pipelines)] = {queued: 27, cooking: 6, cooked: 138}
    logViewCooks(ref hud, ref group, counts, "")
    for ref row in hud.groups[0].rows
    {
        row.shownAt = 1
        row.opacity = 1
    }

    let overlay = Memory.new!{DebugDraw.Overlay}()
    let drawn: IRenderOverlay = overlay
    defer
    {
        drawn.release(rig.gpu)
        Memory.delete(overlay)
    }

    overlay.addEmitter(ref hud)
    let overlays: [1] IRenderOverlay = [drawn]
    var image = expect rig.twice(ref world, camera, 840, 400, overlays)
    requireDifferent(image, plain, 2000, "the HUD shows the preparation")
    goldenCheck(ref image, "cpu/debug/hud-preparation")
}
