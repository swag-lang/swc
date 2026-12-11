#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// A world of ten thousand point and spot lights spread through a city block in front of the
// camera, with small ranges as street and window lights have.
func cityLights()->RenderWorld
{
    var result: #returntype
    var noise:  TestNoise
    for index in 10000
    {
        var light = Light{kind: index % 4 == 0 ? .Spot : .Point,
                          intensity: noise.range(1, 20),
                          range: noise.range(0.5, 4),
                          outerConeAngle: Angle.fromDegrees(noise.range(15, 60))}
        light.innerConeAngle = light.outerConeAngle * 0.7
        let place = Matrix4x4.createTRS({noise.range(-30, 30), noise.range(-2, 10), noise.range(-55, 8)},
                                        Quaternion.fromAxisAngle({1, 0, 0}, -Math.ConstF32.Pi / 2),
                                        {1, 1, 1})
        discard result.addLight(light, place)
    }

    return result
}

// Ten thousand lights build the same cluster lists in parallel jobs as on one thread, every
// list holds only lights whose bounds touch its cluster, and moving lights then rebuilding keeps
// the lists in step.
#[Swag.TestTag("stress")]
#test
{
    var world = cityLights()
    let view  = gridView()

    var serial: LightGrid
    serial.parallelAt = Swag.U64.Max
    serial.build(ref world, view)
    requireClustersWithin(ref serial)

    var jobs: LightGrid
    for frame in 3
    {
        // Each frame moves a tenth of the lights, as a simulation would.
        if frame
        {
            for slot in 0 until 10000 where slot % 10 == frame
            {
                let handle = LightHandle{cast(u32, slot), 1}
                world.setLightTransform(handle, Matrix4x4.createTranslation(world.lightPosition(handle) + Vector3{0.5, 0, 0}))
            }

            serial.build(ref world, view)
        }

        jobs.build(ref world, view)
        Swag.require(jobs.indices.count == serial.indices.count and jobs.indices.count > 10000)
        for index in serial.indices.count
        {
            Swag.require(jobs.indices[index] == serial.indices[index])
        }

        for index in serial.clusters.count
        {
            Swag.require(jobs.clusters[index] == serial.clusters[index])
        }
    }
}
