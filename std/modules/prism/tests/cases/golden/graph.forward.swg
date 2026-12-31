#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gpu.Vulkan

// The forward frame of the glTF cube with the cheapest settings: a depth prepass, the shading
// pass drawn against that depth, and the output pass, whatever the shaders do. This golden also
// lists the resources the device holds once the frame is out.
#[Swag.TestTag("golden")]
#test
{
    var scene = expect Scene.load(testFixturePath("cube.glb"))
    discard expect graphGolden("graph/forward.cube", ref scene, graphSettings(), {dump: {device: true}})
}

// Four samples draw into a multisampled target that the output pass resolves.
#[Swag.TestTag("golden")]
#test
{
    var scene    = expect Scene.load(testFixturePath("cube.glb"))
    var settings = graphSettings()
    settings.samples = 4
    discard expect graphGolden("graph/forward.cube.msaa4", ref scene, settings)
}

// A sun, a point light and a spot light over a grid of cubes: the shadow passes, one per cascade
// and per light view, the draws each records, and the barriers that hand the atlas to shading.
#[Swag.TestTag("golden")]
#test
{
    var scene    = gridScene(3, 3)
    var settings = graphSettings()
    settings.shadows.enabled = true
    discard expect graphGolden("graph/forward.studio.shadows", ref scene, settings)
}

// The same scene without shadows draws no shadow pass and reads no atlas.
#[Swag.TestTag("golden")]
#test
{
    var scene    = gridScene(3, 3)
    var settings = graphSettings()
    settings.shadows.enabled = false
    discard expect graphGolden("graph/forward.studio.noshadows", ref scene, settings)
}

// A lit scene with the sky of the default settings and its environment as the background.
#[Swag.TestTag("golden")]
#test
{
    var scene    = gridScene(2, 2, false)
    var settings = graphSettings()
    settings.solarSky.enabled = true
    settings.background       = .Environment
    discard expect graphGolden("graph/forward.sky.background", ref scene, settings)
}
