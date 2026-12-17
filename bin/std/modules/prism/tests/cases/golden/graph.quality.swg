#global private

using Core, Core.Math

// The graph of a lit scene for each quality level: what the presets turn on, at the sample count,
// shadow budget and screen-space resolution each one sets, with every effect of the preset running
// on a device that can trace rays, read the triangle of a fragment and add 64-bit values
// atomically, so that `High` and `UltraHigh` draw through the visibility buffer and rasterize
// their small triangles in software. A barrier is counted per pass but not listed, to keep each
// golden a readable length; the effect goldens list them.

func qualityGolden(name: string, quality: RenderQuality)
{
    var scene    = gridScene(3, 3)
    var settings = RenderSettings{}
    settings.setQuality(quality)
    settings.resolution.maxPixels = 0
    discard expect graphGolden(name, ref scene, settings, {size: 96, frames: 3, dump: {barriers: false}, primitiveIds: true, int64: true})
}

#[Swag.TestTag("golden")]
#test
{
    qualityGolden("graph/quality.low", .Low)
}

#[Swag.TestTag("golden")]
#test
{
    qualityGolden("graph/quality.medium", .Medium)
}

#[Swag.TestTag("golden")]
#test
{
    qualityGolden("graph/quality.high", .High)
}

#[Swag.TestTag("golden")]
#test
{
    qualityGolden("graph/quality.ultrahigh", .UltraHigh)
}
