#global private

using Core.Math, Viewers.Model.Unreal

#test
{
    let positions:   [4] Vector3 = [{}, {1, 0, 0}, {1, 1, 0}, {0, 1, 0}]
    let vertices                 = [0_u32, 1, 2, 3]
    let triangles                = [0_u32, 1, 2, 0, 2, 3]
    let coordinates: [4] Vector2 = [{}, {0.125, 0}, {0.125, 1}, {0, 1}]
    let mesh                     = LightmapChartInput{positions, vertices, triangles, coordinates}
    let packed                   = repackSingleLightmapChart(mesh, {version: 9})
    Swag.require(packed.count == 4)

    // The asymmetric input exercises coverage-based stopping before both axes fill the atlas.
    Swag.require((packed[0] - Vector2{0.008064516, 0.008064516}).length() < 1e-6)
    Swag.require((packed[2] - Vector2{0.9897486, 0.99193543}).length() < 1e-6)
}

#test
{
    let positions:   [6] Vector3 = [{}, {1, 0, 0}, {0, 1, 0}, {2, 0, 0}, {3, 0, 0}, {2, 1, 0}]
    let vertices                 = [0_u32, 1, 2, 3, 4, 5]
    let triangles                = [0_u32, 1, 2, 3, 4, 5]
    let coordinates: [6] Vector2 = [{}, {1, 0}, {0, 1}, {}, {1, 0}, {0, 1}]
    let mesh                     = LightmapChartInput{positions, vertices, triangles, coordinates}
    Swag.require(repackSingleLightmapChart(mesh, {version: 9}).isEmpty())
}
