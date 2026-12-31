#global #[Swag.StrictSafety]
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

    for quality in [RenderQuality.High, RenderQuality.Reference]
    {
        for cadence in [24_f64, 60_f64, 120_f64, 0_f64]
        {
            var reference  = expect ShallowWater.create(desc, bed, quality)
            var simulation = expect ShallowWater.create(desc, bed, quality)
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
                    let markLag = simulation.displayTime() - simulation.wetnessTime
                    Swag.require(markLag <= 1.0_f64 / 30 and markLag >= -1.0_f64 / 45 - 1e-8)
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
}

// Interpolate the impact line of each section in world space, including a crest fading to calm.
#test
{
    var previous = WaterBreaker{center: {4, 6}, offshore: {1, 0}, halfWidth: 0.8, height: 0.3, plunge: 0.3}
    var current  = WaterBreaker{center: {3, 6}, offshore: {1, 0}, halfWidth: 1.2, height: 0.8, plunge: 0.7}
    previous.sections[4] = {0.17, 0.15, 0.12}
    current.sections[4]  = {-0.21, -0.22, -0.11}

    func impact(crest: WaterBreaker)->f32
    {
        let section = crest.sections[4]
        return crest.center.x + section.x - 0.76 * crest.height * (1 + section.y)
    }

    for fraction in [0_f64, 0.25, 0.50, 0.75, 1]
    {
        let display = expect WaterBreaker.interpolate(previous, current, fraction)
        expect display.validate()
        let expected = Math.lerp(impact(previous), impact(current), cast(f32, fraction))
        Swag.require(Math.abs(impact(display) - expected) < 0.000002)
    }

    let calm = WaterBreaker{}
    let faded = expect WaterBreaker.interpolate(current, calm, 0.5)
    Swag.require(faded.center == current.center and faded.halfWidth == current.halfWidth and faded.height == current.height * 0.5)
    let absent = expect WaterBreaker.interpolate(current, calm, 1)
    Swag.require(absent.height == 0)
}

// The uploaded surface interpolates a substep in conserved variables while the solver stays put.
#test
{
    let bed: [4] f32 = [-0.5, -0.5, -0.5, -0.5]
    var simulation = expect ShallowWater.create({width: 4, height: 1, cellSize: 0.5}, bed)
    simulation.cells[2] = {0.24, 0.32, 0, 0.08}
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    var texture = expect ShallowWaterTexture.create(device, ref simulation)
    let elapsed = 1.0_f64 / 30
    Swag.require((expect simulation.advanceFrame(elapsed)) == 1)
    let completed = simulation.time()
    let fraction  = cast(f32, simulation.displayTime() / completed)
    Swag.require(Math.abs(fraction - 0.50) < 0.00001)
    let before = simulation.next[2]
    let after  = simulation.cells[2]
    let blend  = (before + after) * 0.5

    expect texture.update(ref simulation)
    let displayedTexture = expect ShallowWaterTexture.create(device, ref simulation)
    Swag.require(texture.texels[2 * 4 + 1] == displayedTexture.texels[2 * 4 + 1])
    let depth = Gpu.halfToFloat(texture.texels[2 * 4 + 1])
    let flow  = Gpu.halfToFloat(texture.flow[2 * 4])
    let foam  = Gpu.halfToFloat(texture.texels[2 * 4 + 2])
    let displayed = expect simulation.sampleInterpolated(2, 0)
    Swag.require(Math.abs(displayed.depth - blend.x) < 1e-6)
    Swag.require(Math.abs(displayed.velocity.x - blend.y / blend.x) < 1e-6)
    Swag.require(Math.abs(depth - blend.x) < 0.0002)
    Swag.require(Math.abs(flow - blend.y / blend.x) < 0.001)
    Swag.require(Math.abs(foam - blend.w / blend.x) < 0.0002)
    Swag.require(simulation.time() == completed and simulation.cells[2] == after)

    let timed = expect texture.updateTimed(ref simulation)
    Swag.require(timed.uploadBytes == 4 * 16 and timed.wetnessUs == 0)
    Swag.require(Gpu.halfToFloat(texture.texels[2 * 4 + 1]) == depth)
    let wet = expect ShallowWater.create({width: 4, height: 1, cellSize: 0.5, dryingTime: 2}, bed)
    var wetTexture = expect ShallowWaterTexture.create(device, ref wet)
    let wetTiming = expect wetTexture.updateTimed(ref wet)
    Swag.require(wetTiming.uploadBytes == 4 * 24 and wetTiming.interpolationUs == 0)

    expect simulation.advance(0.01)
    expect texture.update(ref simulation)
    Swag.require(Math.abs(Gpu.halfToFloat(texture.texels[2 * 4 + 1]) - simulation.cells[2].x) < 0.0002)
    Swag.require(simulation.queuedTime() == 0 and simulation.displayTime() == simulation.time())
    Swag.require(Math.abs(simulation.time() - (elapsed + 0.01)) < 1e-8)
}

// Replaying a scheduled impact must produce the same droplets and foam even when a frame
// executes no physics or catches up across several steps.
#test
{
    const Side     = 12_u32
    const Duration = 0.42_f64
    const Impact   = 0.095_f64
    let crest = WaterBreaker{center: {1.5, 1.5}, offshore: {1, 0}, halfWidth: 0.72,
                             speed: 1.4, height: 0.45, plunge: 0.9}
    var bed: [Side * Side] f32
    var referenceWater: Array!{Vector4}
    var referenceDroplets: Array!{Vector3}
    var referenceSprites: Array!{Vector3}
    var referenceImpact = 0.0_f64
    for ref level in bed
    {
        deref level = -0.5
    }

    for cadence in [24_f64, 60_f64, 120_f64, 0_f64]
    {
        var simulation = expect ShallowWater.create({width: Side, height: Side, cellSize: 0.25}, bed)
        var emitter    = WaterSprayEmitter.create(418667)
        var particles  = expect ParticleSystem.create(768)
        var storage: [128] ParticleSpawn
        var droplets: Array!{Vector3}
        var wallTime, impactTime = 0.0_f64
        var done = false
        while not done
        {
            let wall = cadence > 0 ? 1 / cadence : (wallTime == 0 ? 0.36_f64 : 0.003_f64)
            var input = Math.min(wall, Duration - wallTime)
            wallTime += input
            for _ in 4
            {
                let before = simulation.time()
                let steps  = expect simulation.advanceFrame(input, 1)
                input = 0
                if steps == 0
                {
                    done = wallTime >= Duration
                    break
                }

                if impactTime == 0 and simulation.time() >= Impact
                {
                    expect simulation.disturb(crest.center, 0.72, 0.75)
                    impactTime = simulation.time()
                }

                let seconds = cast(f32, simulation.time() - before)
                expect particles.advanceInterpolated(seconds, {}, 1.65, {0, -9.80665, 0})
                if impactTime > 0 and simulation.time() < 0.30
                {
                    expect simulation.entrainBreakerFoam(crest, seconds)
                    for drop in (expect emitter.spawn(ref simulation, crest, seconds, storage))
                    {
                        Swag.require(expect particles.emit(drop))
                        droplets.add(drop.sprite.position)
                    }
                }
            }
        }

        var sprites: Array!{ParticleSprite}
        expect particles.sampleSprites(simulation.displayFraction(), ref sprites)
        Swag.require(impactTime >= Impact and impactTime - Impact < 1 / 45.0 and droplets.count > 12 and sprites.count > 0)
        if cadence == 24
        {
            referenceWater.add(simulation.cells.toSlice())
            referenceDroplets.add(droplets.toSlice())
            for sprite in sprites
            {
                referenceSprites.add(sprite.position)
            }

            referenceImpact = impactTime
        }

        Swag.require(impactTime == referenceImpact and droplets.count == referenceDroplets.count and sprites.count == referenceSprites.count)
        for state, i in simulation.cells
        {
            let expected = referenceWater[i]
            Swag.require(state.x == expected.x and state.y == expected.y and state.z == expected.z and state.w == expected.w)
        }

        for position, i in droplets
        {
            let expected = referenceDroplets[i]
            Swag.require(position.x == expected.x and position.y == expected.y and position.z == expected.z)
        }

        for sprite, i in sprites
        {
            Swag.require(sprite.position == referenceSprites[i])
        }
    }
}
