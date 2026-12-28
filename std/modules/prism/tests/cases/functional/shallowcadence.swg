#global private

using Core, Core.Math

// Replay a forced channel at the same checkpoints under steady, jittery and stalled displays.
#test
{
    const Width  = 36_u32
    const Height = 5_u32
    let desc = ShallowWaterDesc{width: Width, height: Height, cellSize: 0.16, dryingTime: 3,
                                west: {open: true, amplitude: 0.08, period: 0.86, inwardSpeed: 0.27, foam: 0.35},
                                east: {open: true, transmissive: true}}
    var bed: [Width * Height] f32
    for ref level, i in bed
    {
        deref level = -0.36 + cast(f32, i / Width) * 0.10
    }

    for cadence in [24_f64, 60_f64, 120_f64, 0_f64]
    {
        var reference  = expect ShallowWater.create(desc, bed)
        var simulation = expect ShallowWater.create(desc, bed)
        let jitter = [0.003_f64, 0.039, 0.009, 0.71, 0.011, 0.023]
        var elapsed, shown = 0.0_f64
        var frame = 0_u64
        var limited = false
        for sample in 5
        {
            let checkpoint = (sample + 1) * 0.61_f64
            discard expect reference.advanceFrame(0.61, 1024)
            while elapsed < checkpoint
            {
                let wall = cadence > 0 ? 1 / cadence : jitter[frame % jitter.count]
                let end  = Math.min(elapsed + wall, checkpoint)
                let work = expect simulation.advanceFrame(end - elapsed, 4)
                limited = limited or work == 4
                Swag.require(work <= 4 and simulation.displayTime() >= shown and simulation.displayTime() <= simulation.time())
                Swag.require(Math.abs(simulation.time() + simulation.queuedTime() - end) < 1e-12)
                shown   = simulation.displayTime()
                elapsed = end
                frame  += 1
            }

            while (expect simulation.advanceFrame(0, 4)) == 4
            {
            }

            Swag.require(simulation.time() == reference.time())
            Swag.require(Math.abs(simulation.displayTime() - reference.displayTime()) < 1e-12)
            for state, i in simulation.cells
            {
                let expected = reference.cells[i]
                Swag.require(state.x == expected.x and state.y == expected.y and state.z == expected.z and state.w == expected.w)
                Swag.require(simulation.wetness[i] == reference.wetness[i])
            }
        }

        Swag.require(cadence != 0 or limited)
        Swag.require((expect simulation.sample(0, 1)).foam > 0 and (expect simulation.sample(0, 3)).wetness > 0)
    }
}

// The uploaded surface interpolates a substep in conserved variables while the solver stays put.
#test
{
    let bed: [4] f32 = [-0.5, -0.5, -0.5, -0.5]
    var simulation = expect ShallowWater.create({width: 4, height: 1, cellSize: 0.5}, bed)
    simulation.cells[2] = {0.24, 0.32, 0, 0.08}
    let elapsed = 1.0_f64 / 30
    Swag.require((expect simulation.advanceFrame(elapsed)) == 1)
    let completed = simulation.time()
    let fraction  = cast(f32, simulation.displayTime() / completed)
    Swag.require(Math.abs(fraction - 0.50) < 0.00001)
    let before = simulation.next[2]
    let after  = simulation.cells[2]
    let blend  = (before + after) * 0.5

    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    var texture = expect ShallowWaterTexture.create(device, ref simulation)
    expect texture.updateInterpolated(ref simulation)
    let depth = Gpu.halfToFloat(texture.texels[2 * 4 + 1])
    let flow  = Gpu.halfToFloat(texture.flow[2 * 4])
    let foam  = Gpu.halfToFloat(texture.texels[2 * 4 + 2])
    Swag.require(Math.abs(depth - blend.x) < 0.0002)
    Swag.require(Math.abs(flow - blend.y / blend.x) < 0.001)
    Swag.require(Math.abs(foam - blend.w / blend.x) < 0.0002)
    Swag.require(simulation.time() == completed and simulation.cells[2] == after)

    expect texture.update(ref simulation)
    Swag.require(Math.abs(Gpu.halfToFloat(texture.texels[2 * 4 + 1]) - after.x) < 0.0002)
    expect simulation.advance(0.01)
    Swag.require(simulation.queuedTime() == 0 and simulation.displayTime() == simulation.time())
    Swag.require(Math.abs(simulation.time() - (elapsed + 0.01)) < 1e-8)
}
