#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gpu.Vulkan

const PanelSize = 48_u32

// Two cameras of the cube composed side by side into one display target. The left panel shows the
// cube with a third view, drawn first, mapped onto its base color; the right one shows it plain
// from the other side. Without the mapped view the display is another image.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    let gpu   = rig.gpu
    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"))
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(rig.renderer)
    var world: Prism.RenderWorld
    world.extract(ref scene)

    let feed    = expect gpu.createTarget({width: 16, height: 16, sampled: true})
    let left    = expect gpu.createTarget({width: PanelSize, height: PanelSize, sampled: true})
    let right   = expect gpu.createTarget({width: PanelSize, height: PanelSize, sampled: true})
    let display = expect gpu.createTarget({width: 2 * PanelSize + 6, height: PanelSize + 4})
    defer
    {
        gpu.destroyTarget(display)
        gpu.destroyTarget(right)
        gpu.destroyTarget(left)
        gpu.destroyTarget(feed)
    }

    let front                              = orbit(ref scene, 30, 20)
    let behind                             = orbit(ref scene, 210, -25)
    let remote                             = orbit(ref scene, 90, 60)
    let texture: [1] Prism.ViewTexture     = [{material: 0, slot: .BaseColor, target: feed}]
    let settings                           = cpuRenderSettings()
    let layout:  [2] Prism.ViewComposition = [
        {source: left,  region: {2, 2, PanelSize, PanelSize}},
        {source: right, region: {PanelSize + 4, 2, PanelSize, PanelSize}}]

    var shown: Array!{Pixel.Image}
    for mapped in [true, false]
    {
        var views: [3] Prism.RenderView = [
            {view: rig.renderer.createView(), camera: remote, target: feed, settings: settings, background: {0.1, 0.6, 0.2, 1}},
            {view: rig.renderer.createView(), camera: front, target: left, settings: settings},
            {view: rig.renderer.createView(), camera: behind, target: right, settings: settings}]
        if mapped
        {
            views[1].textures = texture
        }

        for _ in 2
        {
            expect rig.renderer.renderViews(ref world, views)
            expect rig.renderer.composeViews(display, layout, {0.05, 0.05, 0.1, 1})
        }

        shown.add(expect Prism.readTarget(gpu, display))
        if mapped
        {
            // A second composition of the same frames repeats.
            expect rig.renderer.composeViews(display, layout, {0.05, 0.05, 0.1, 1})
            Swag.require(countDifferent(shown[0], expect Prism.readTarget(gpu, display)) == 0)
        }
    }

    requireDifferent(shown[0], shown[1], 100, "the mapped view changes nothing")
    goldenCheck(ref shown[0], "cpu/views/composed")
    goldenCheck(ref shown[1], "cpu/views/plain")
}
