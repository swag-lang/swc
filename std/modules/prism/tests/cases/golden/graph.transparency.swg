#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gpu.Vulkan

// A pane of half-transparent glass in front of opaque cubes: the transparent pass, its sorted draws
// and the capture of what lies behind.
#[Swag.TestTag("golden")]
#test
{
    var scene    = glassScene()
    var settings = graphSettings()
    settings.shadows.enabled = false
    discard expect graphGolden("graph/transparency.glass", ref scene, settings)
}

// The same pane in the screen-space frame.
#[Swag.TestTag("golden")]
#test
{
    var scene    = glassScene()
    var settings = graphSettings()
    settings.shadows.enabled     = false
    settings.screenSpace.enabled = true
    discard expect graphGolden("graph/transparency.glass.screenspace", ref scene, settings)
}

// The layering fixture, an authored set of blended and transmissive layers.
#[Swag.TestTag("golden")]
#test
{
    var scene    = expect Scene.load(testFixturePath("transparency-layering.glb"))
    var settings = graphSettings()
    discard expect graphGolden("graph/transparency.layering", ref scene, settings)
}

// A masked surface is drawn opaque, with the cutoff in its shader.
#[Swag.TestTag("golden")]
#test
{
    var scene    = expect Scene.load(testFixturePath("transparency-mask.glb"))
    var settings = graphSettings()
    discard expect graphGolden("graph/transparency.mask", ref scene, settings)
}
