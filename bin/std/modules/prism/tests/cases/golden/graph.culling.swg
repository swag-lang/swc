#global private

using Core, Core.Math

// GPU culling over a grid of sixteen cubes: a compute pass culls the instances, and the opaque
// passes draw them with one indirect draw per primitive whatever their number.
#[Swag.TestTag("golden")]
#test
{
    var scene    = gridScene(4, 4)
    var settings = graphSettings()
    settings.shadows.enabled = false
    settings.gpuCulling      = true
    discard expect graphGolden("graph/culling.gpu", ref scene, settings)
}

// Two-phase occlusion culling against the depth the frame draws first.
#[Swag.TestTag("golden")]
#test
{
    var scene    = gridScene(4, 4)
    var settings = graphSettings()
    settings.shadows.enabled = false
    settings.gpuCulling      = true
    settings.gpuOcclusion    = true
    discard expect graphGolden("graph/culling.gpu.occlusion", ref scene, settings, {frames: 3})
}

// Shadow casters culled on the GPU against every shadow view.
#[Swag.TestTag("golden")]
#test
{
    var scene    = gridScene(4, 4)
    var settings = graphSettings()
    settings.shadows.enabled     = true
    settings.gpuCulling          = true
    settings.gpuShadowCulling    = true
    discard expect graphGolden("graph/culling.gpu.shadows", ref scene, settings)
}

// The visibility buffer shades each pixel once from the draw and triangle it stores.
#[Swag.TestTag("golden")]
#test
{
    var scene    = gridScene(3, 3)
    var settings = graphSettings()
    settings.shadows.enabled    = false
    settings.visibilityBuffer   = true
    discard expect graphGolden("graph/visibility.buffer", ref scene, settings, {primitiveIds: true})
}

// Small triangles rasterized by a compute pass, large ones through the hardware, with the GPU culling.
#[Swag.TestTag("golden")]
#test
{
    var scene    = gridScene(3, 3)
    var settings = graphSettings()
    settings.shadows.enabled    = false
    settings.visibilityBuffer   = true
    settings.softwareRaster     = true
    settings.gpuCulling         = true
    discard expect graphGolden("graph/visibility.softwareraster", ref scene, settings, {primitiveIds: true, int64: true, lenient: true})
}
