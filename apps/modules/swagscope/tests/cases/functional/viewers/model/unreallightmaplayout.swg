#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Viewers.Model.Unreal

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

#test
{
    let positions:   [4] Vector3 = [{}, {2, 0, 0}, {2, 2, 0}, {0, 2, 0}]
    let vertices                 = [0_u32, 1, 2, 3]
    let triangles                = [0_u32, 1, 2, 0, 2, 3]
    let coordinates: [4] Vector2 = [{3, 5}, {4, 5}, {4, 6}, {3, 6}]
    let mesh                     = LightmapChartInput{positions, vertices, triangles, coordinates}
    let packed                   = repackSingleLightmapChart(mesh, {version: 8})
    Swag.require(packed.count == 4)
    let low  = 0.5_f32 / 62
    let high = 61.5_f32 / 62
    Swag.require((packed[0] - Vector2{low, low}).length() < 1e-6)
    Swag.require((packed[2] - Vector2{high, high}).length() < 1e-6)
    Swag.require(repackSingleLightmapChart(mesh, {version: 7}).isEmpty())
    Swag.require(repackSingleLightmapChart(mesh, {version: 9, resolution: 2}).isEmpty())
}

#test
{
    let triangles = [0_u32, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
    let polygons  = [4_u32, 2, 2, 9]
    let ordered   = singleChartTriangleOrder(triangles, polygons)
    let expected  = [6_u32, 7, 8, 0, 1, 2, 9, 10, 11, 3, 4, 5]
    Swag.require(ordered.count == expected.count)
    for index, i in ordered
    {
        Swag.require(index == expected[i])
    }
}
