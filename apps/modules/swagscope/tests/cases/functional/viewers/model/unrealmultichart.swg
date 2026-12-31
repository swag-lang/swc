#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Viewers.Model.Unreal

#test
{
    let positions: [10] Vector3 = [{0, 0, 0}, {4, 0, 0}, {0, 2, 0}, {10.0, 0, 0}, {11.3, 1, 0}, {10.0, 4, 0}, {20.0, 5, 0}, {21.0, 5, 0}, {21.0, 8, 0}, {20.0, 8, 0}]
    let vertices                = [0_u32, 1, 2, 3, 4, 5, 6, 7, 8, 9]
    let triangles               = [0_u32, 1, 2, 3, 4, 5, 6, 7, 8, 6, 8, 9]
    let coords:    [10] Vector2 = [{1, 3}, {2, 3}, {1.2, 3.8}, {5, 6}, {5.3, 5.1}, {4.4, 5.2}, {0, 0}, {0.2, 0}, {0.2, 1}, {0, 1}]
    let normals:   [10] Vector3 = [{0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}]
    let mesh                    = LightmapChartInput{positions, vertices, triangles, coords}
    expectMultichart(mesh, normals, 3, [{0.0078125, 0.0078125}, {0.924176753, 0.0078125}, {0.191085398, 0.501289725}, {0.460937500, 0.581051588}, {0.979494333, 0.844233751}, {0.921876907, 0.0546875000}, {0.0078125, 0.955653548}, {0.0078125, 0.726562500}, {0.695085704, 0.726562500}, {0.695085704, 0.955653548}])
    expectMultichart(mesh, normals, 7, [{0.00806450844, 0.00806450844}, {0.940938830, 0.00806450844}, {0.194639444, 0.510432959}, {0.459677696, 0.592298985}, {0.987577200, 0.860222816}, {0.928921700, 0.0564515591}, {0.00806451589, 0.983218551}, {0.00806451589, 0.75}, {0.707720280, 0.75}, {0.707720280, 0.983218551}])
    expectMultichart(mesh, normals, 8, [{0.00806450844, 0.00806462765}, {0.924428701, 0.00806462765}, {0.191337347, 0.501541734}, {0.727976799, 0.185483694}, {0.991158962, 0.704040527}, {0.201612949, 0.646423101}, {0.00806451589, 0.930703878}, {0.00806451589, 0.701612830}, {0.695337713, 0.701612830}, {0.695337713, 0.930703878}])
    expectMultichart(mesh, normals, 9, [{0.00806450844, 0.00806450844}, {0.951945603, 0.00806450844}, {0.196840823, 0.516360044}, {0.711524725, 0.217741966}, {0.982609510, 0.751870155}, {0.169354916, 0.692522764}, {0.00806451589, 0.985970259}, {0.00806451589, 0.75}, {0.715975344, 0.75}, {0.715975344, 0.985970259}])
}

#test
{
    let positions: [11] Vector3 = [{0, 0, 0}, {1, 0, 0}, {1, 1, 0}, {0, 1, 0}, {1, 0, 0}, {2, 0, 0}, {2, 1, 0}, {1, 1, 0}, {4, 0, 0}, {5, 0, 0}, {4, 1, 0}]
    let vertices                = [0_u32, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
    let triangles               = [0_u32, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7, 8, 9, 10]
    let coords:    [11] Vector2 = [{0, 0}, {1, 0}, {1, 1}, {0, 1}, {0, 0}, {1, 0}, {1, 1}, {0, 1}, {0, 0}, {1, 0}, {0, 1}]
    let normals:   [11] Vector3 = [{0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}]
    let mesh                    = LightmapChartInput{positions, vertices, triangles, coords}
    expectMultichart(mesh, normals, 9, [{0.00806451589, 0.00806451589}, {0.490010947, 0.00806451589}, {0.490010947, 0.490010947}, {0.00806451589, 0.490010947}, {0.490010947, 0.00806451589}, {0.971957386, 0.00806451589}, {0.971957386, 0.490010947}, {0.490010947, 0.490010947}, {0.00806451589, 0.508064508}, {0.490010947, 0.508064508}, {0.00806451589, 0.990010977}])
}

func expectMultichart(mesh: LightmapChartInput, normals: [..] const Vector3, version: s32, expected: [..] const Vector2)
{
    let result = repackLightmapIslands(mesh, normals, {version: version, recomputeNormals: false})
    Swag.require(result.count == expected.count)
    for uv, i in result
    {
        Swag.require((uv - expected[i]).length() < 1e-6)
    }
}

#test
{
    let positions: [4] Vector3 = [{}, {1, 0, 0}, {1, 1, 0}, {0, 1, 0}]
    let vertices               = [0_u32, 1, 2, 3]
    let triangles              = [0_u32, 1, 2, 0, 2, 3]
    var packed:    [4] Vector2 = [{}, {0.5003, 0}, {0.5003, 0.5003}, {0, 0.5003}]
    let mesh                   = LightmapChartInput{positions, vertices, triangles, packed}
    Swag.require(verifyLightmapDensity(mesh, [], packed, {lods: 1, savedDensity: 2}))
    Swag.require(packed[2] == Vector2{0.5, 0.5})
    Swag.require(not verifyLightmapDensity(mesh, [], packed, {lods: 1, savedDensity: 3}))
    Swag.require(not verifyLightmapDensity(mesh, [], packed, {lods: 3, savedDensity: 2}))
}
