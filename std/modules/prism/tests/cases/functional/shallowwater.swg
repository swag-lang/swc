#global private

using Core, Core.Math

#test
{
    var bed: [8 * 4] f32
    for i in bed.count
    {
        bed[i] = i % 8 < 3 ? -0.75 : (i % 8 < 6 ? -0.25 : 0.2)
    }

    var simulation = expect ShallowWater.create({width: 8, height: 4, cellSize: 0.3}, bed)
    expect simulation.advance(2)
    let crest = expect simulation.breakingWave({center: {1.2, 0.6}, halfWidth: 0.40, searchRadius: 0.8})
    Swag.require(crest.height == 0)
    for z in 4
    {
        for x in 8
        {
            let cell = expect simulation.sample(cast(u32, x), cast(u32, z))
            Swag.require(Math.abs(cell.depth - Math.max(-bed[z * 8 + x], 0)) < 0.00002)
            Swag.require(cell.velocity.lengthSquared() < 1e-8 and cell.foam == 0)
        }
    }
}

#test
{
    const Width  = 64_u32
    const Height = 6_u32
    var bed: [Width * Height] f32
    for ref height in bed
    {
        deref height = -0.55
    }

    var simulation = expect ShallowWater.create({width: Width, height: Height, cellSize: 0.20, drag: 0}, bed)
    for ref cell, i in simulation.cells where i % Width >= Width / 2
    {
        deref cell = {}
    }

    let originalMass = cast(f32, simulation.cells.count / 2) * 0.55
    expect simulation.advance(0.55)
    var mass = 0.0_f32
    var generatedFoam = 0.0_f32
    for cell in simulation.cells
    {
        Swag.require(cell.x >= 0 and Math.isFinite(cell.x) and Math.isFinite(cell.y) and Math.isFinite(cell.z))
        Swag.require(cell.w >= 0 and cell.w <= cell.x)
        mass += cell.x
        generatedFoam += cell.w
    }

    let rewetted = expect simulation.sample(Width / 2 + 2, Height / 2)
    Swag.require(rewetted.depth > 0.09 and rewetted.velocity.x > 0.3)
    Swag.require(Math.abs(mass - originalMass) < 0.002)
    Swag.require(generatedFoam > 0.01)
    var crest = expect simulation.breakingWave({center: {7.0, 0.60}, offshore: {-1, 0}, halfWidth: 0.42, searchRadius: 1.45})
    Swag.require(crest.height > 0.035 and crest.speed > 0.25)
    Swag.require(crest.center.x >= 6.10 and crest.center.x < 8.1)
    crest.plunge = 1
    expect simulation.entrainBreakerFoam(crest, 0.2)
    var foamAfter = 0.0_f32
    var massAfter = 0.0_f32
    for cell in simulation.cells
    {
        foamAfter += cell.w
        massAfter += cell.x
        Swag.require(cell.w >= 0 and cell.w <= cell.x)
    }

    Swag.require(foamAfter > generatedFoam and massAfter == mass)
}

#test
{
    const Width  = 40_u32
    const Height = 25_u32
    const Cell   = 0.25_f32
    var bed: [Width * Height] f32
    for ref level in bed
    {
        deref level = -0.8
    }

    var simulation = expect ShallowWater.create({width: Width, height: Height, cellSize: Cell}, bed)
    for ref cell, i in simulation.cells
    {
        let x = i % Width
        let z = i / Width
        let front: u64 = z < 12 ? 18 : 20
        cell.x = x >= front ? 0.78 : 0.33
        cell.y = -1.5 * cell.x
    }

    let zone = WaterBreakerZone{center: {4.75, 3.125}, offshore: {1, 0}, halfWidth: 2.7,
                                 searchRadius: 1.3}
    let crest = expect simulation.breakingWave(zone)
    Swag.require(crest.height > 0.3)
    Swag.require(crest.sections[7].x - crest.sections[1].x > 0.18)
    expect simulation.entrainBreakerFoam(crest, 0.1)

    var foam: [2] Vector2
    for cell, i in simulation.cells
    {
        let z    = i / Width
        let side = z < 12 ? 0 : 1
        let at   = (cast(f32, i % Width) + 0.5) * Cell
        foam[side] += Vector2{cell.w, at * cell.w}
    }

    Swag.require(foam[0].x > 0 and foam[1].x > 0)
    Swag.require(foam[1].y / foam[1].x - foam[0].y / foam[0].x > 0.10)
}

#test
{
    const Width  = 88_u32
    const Height = 5_u32
    const Speed  = 1.4_f32
    var bed: [Width * Height] f32
    for ref height in bed
    {
        deref height = -0.60
    }

    for reconstructWaves in [false, true]
    {
        var simulation = expect ShallowWater.create({width: Width, height: Height, cellSize: 0.18, drag: 0, foamLifetime: 3,
                                                     reconstructWaves: reconstructWaves,
                                                     west: {open: true, inwardSpeed: Speed}, east: {open: true, transmissive: true}},
                                                    bed)
        var originalFoam   = 0.0_f32
        var originalMoment = 0.0_f32
        for ref cell, i in simulation.cells
        {
            cell.y = Speed * cell.x
            let x = i % Width
            if x >= 18 and x < 24
            {
                cell.w         = 0.65 * cell.x
                originalFoam   += cell.w
                originalMoment += cast(f32, x) * cell.w
            }
        }

        expect simulation.advance(1.05)
        var foam   = 0.0_f32
        var moment = 0.0_f32
        for cell, i in simulation.cells
        {
            foam   += cell.w
            moment += cast(f32, i % Width) * cell.w
        }

        // One-dimensional uniform flow has an exact tracer centroid and decay.
        let travel = (moment / foam - originalMoment / originalFoam) * 0.18
        Swag.require(Math.abs(travel - Speed * 1.05) < 0.025)
        Swag.require(Math.abs(foam / originalFoam - Math.exp(-1.05_f32 / 3)) < 0.002)
    }
}

#test
{
    const Width  = 14_u32
    const Height = 9_u32
    const Speed  = 1.85_f32
    var bed: [Width * Height] f32
    for ref level, i in bed
    {
        let z = i / Width
        deref level = z >= 2 and z < 7 ? -0.5 : 0.65
    }

    var water = expect ShallowWater.create({width: Width, height: Height, cellSize: 0.22, drag: 0,
                                           west: {open: true, inwardSpeed: Speed}, east: {open: true, transmissive: true}}, bed)
    for ref cell in water.cells
    {
        cell.y = Speed * cell.x
    }

    expect water.advance(0.63)
    for z in 2 until 7
    {
        let cell = expect water.sample(Width / 2, cast(u32, z))
        Swag.require(cell.foam < 0.0001 and Math.abs(cell.velocity.x - Speed) < 0.001)
    }
}

#test
{
    const Width = 12_u32
    const Depth = 0.52_f32
    const Speed = 1.50_f32
    var coverage: [3] f32
    for step, i in [0.10_f32, 0.42_f32, 0.54_f32]
    {
        var bed: [Width] f32
        for ref level, x in bed
        {
            // Reflect the approach to exercise the other face orientation.
            deref level = x < Width / 2 ? step - Depth : -Depth
        }

        var water = expect ShallowWater.create({width: Width, height: 1, cellSize: 0.22, drag: 0}, bed)
        for ref cell in water.cells
        {
            cell.y = -Speed * cell.x
        }

        expect water.advance(0.001)
        let contact  = expect water.sample(Width / 2, 0)
        let upstream = expect water.sample(Width / 2 + 2, 0)
        let crest    = expect water.sample(Width / 2 - 1, 0)
        coverage[i] = contact.foam
        Swag.require(upstream.foam == 0)
        Swag.require(crest.foam == 0 and (step < Depth ? crest.depth > 0 : crest.depth == 0))
    }

    // Overtopped rock still aerates the approach. Immersing it deeply removes the source.
    Swag.require(coverage[0] == 0 and coverage[1] > 0.004 and coverage[2] > coverage[1])
}

#test
{
    const Width = 15_u32
    const Depth = 0.24_f32
    const Speed = 1.40_f32
    var bed: [Width] f32
    for ref level in bed
    {
        deref level = -Depth
    }

    var water = expect ShallowWater.create({width: Width, height: 1, cellSize: 0.20, drag: 0}, bed)
    for ref cell, x in water.cells
    {
        cell.y = x < Width / 2 ? Speed * Depth : (x > Width / 2 ? -Speed * Depth : 0)
    }

    expect water.advance(0.006)
    let impact   = expect water.sample(Width / 2, 0)
    let incoming = expect water.sample(Width / 2 - 2, 0)
    let reflux   = expect water.sample(Width / 2 + 2, 0)
    Swag.require(impact.depth > Depth and Math.abs(impact.velocity.x) < 1e-5 and impact.foam > 0.012)
    Swag.require(incoming.foam == 0 and reflux.foam == 0)
}

#test
{
    const Width  = 52_u32
    const Height = 27_u32
    const Speed  = 1.50_f32
    var bed: [Width * Height] f32
    for ref level, i in bed
    {
        let x = i % Width
        let z = i / Width
        deref level = x >= 24 and x <= 27 and z >= 10 and z <= 16 ? 0.9 : -0.52
    }

    var water = expect ShallowWater.create({width: Width, height: Height, cellSize: 0.22, drag: 0,
                                           west: {open: true, inwardSpeed: Speed}, east: {open: true, transmissive: true}}, bed)
    for ref cell in water.cells
    {
        cell.y = Speed * cell.x
    }

    expect water.advance(0.42)
    let impact = expect water.sample(23, 13)
    let north  = expect water.sample(23, 9)
    let south  = expect water.sample(23, 17)
    let rock   = expect water.sample(25, 13)
    Swag.require(impact.depth > 0.60 and impact.velocity.x < 0.55 and impact.foam > 0.06)
    Swag.require(north.velocity.y < -0.12 and south.velocity.y > 0.12)
    Swag.require(rock.depth == 0 and rock.foam == 0)

    expect water.advance(1.70)
    var wake = 0.0_f32
    var peak = 0.0_f32
    for z in 8 until 19
    {
        for x in 29 until 37
        {
            let cell = expect water.sample(cast(u32, x), cast(u32, z))
            wake += cell.foam
            peak  = Math.max(peak, cell.foam)
        }
    }

    // Keep a visible tracer in the wake without covering the whole reach.
    let mean = wake / (11 * 8)
    Swag.require(mean > 0.01 and mean < 0.085 and peak > 0.02)
}

#test
{
    let bed: [5] f32 = [-0.3, -0.3, 0.1, 0.3, 0.7]
    var water = expect ShallowWater.create({width: 5, height: 1, dryingTime: 2}, bed)
    let submerged = expect water.sample(0, 0)
    let face      = expect water.sample(2, 0)
    let far       = expect water.sample(4, 0)
    Swag.require(submerged.wetness == 1 and face.depth == 0 and face.wetness > 0.5 and far.wetness == 0)

    for ref cell in water.cells
    {
        deref cell = {}
    }

    expect water.advance(2)
    let receded = expect water.sample(0, 0)
    let damp    = expect water.sample(2, 0)
    Swag.require(receded.depth == 0 and Math.abs(receded.wetness - Math.exp(-1.0_f32)) < 0.0002)
    Swag.require(Math.abs(damp.wetness - face.wetness * receded.wetness) < 0.0002)
}

#test
{
    const Side = 36_u32
    var bed: [Side * Side] f32
    for ref cell in bed
    {
        deref cell = -1.1
    }

    var lake = expect ShallowWater.create({width: Side, height: Side, cellSize: 0.25, origin: {-4.5, -4.5}}, bed)
    expect lake.disturb({}, 1.4, 1.6)
    let east = expect lake.sample(20, 18)
    let west = expect lake.sample(15, 18)
    let far  = expect lake.sample(30, 18)
    Swag.require(east.velocity.x > 0.25 and west.velocity.x < -0.25 and far.velocity.lengthSquared() == 0)
    Swag.require(east.depth == west.depth and east.depth == far.depth)
    expect lake.advance(0.52)
    var depth = 0.0_f64
    var wave  = 0.0_f32
    for cell, i in lake.cells
    {
        depth += cell.x
        if i % Side >= 24 and i % Side <= 29
        {
            wave = Math.max(wave, Math.abs(cell.x - 1.1))
        }
    }

    Swag.require(wave > 0.006)
    Swag.require(Math.abs(depth - cast(f64, Side * Side) * 1.1) < 0.0007)
}

#test
{
    const Size = 5_u32
    var bed: [Size * Size] f32
    for ref level in bed
    {
        deref level = -1
    }

    var simulation = expect ShallowWater.create({width: Size, height: Size, cellSize: 0.5}, bed)
    for ref cell, i in simulation.cells
    {
        let x = cast(f32, i % Size) - 2
        let z = cast(f32, i / Size) - 2
        cell.x = 0.6 + 0.05 * x * x + 0.03 * x * z + 0.10 * z * z
    }

    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    var texture = expect ShallowWaterTexture.create(device, ref simulation)
    const Center = (2 * Size + 2) * 4
    let xx = Gpu.SoftGpu.Image.halfToFloat(texture.texels[Center + 3])
    let xz = Gpu.SoftGpu.Image.halfToFloat(texture.flow[Center + 2])
    let zz = Gpu.SoftGpu.Image.halfToFloat(texture.flow[Center + 3])
    Swag.require(Math.abs(xx + 0.40) < 0.001)
    Swag.require(Math.abs(xz + 0.12) < 0.001)
    Swag.require(Math.abs(zz + 0.80) < 0.001)

    // A formerly wet neighbor must stop contributing to every derivative.
    simulation.cells[2 * Size + 3].x = 0
    expect texture.update(ref simulation)
    Swag.require(texture.texels[Center + 3] == 0)
    Swag.require(texture.flow[Center + 2] == 0 and texture.flow[Center + 3] == 0)
}

#test
{
    var bed: [16 * 12] f32
    for ref level, i in bed
    {
        deref level = i % 16 < 12 ? -0.5 : 1
    }

    var water   = expect ShallowWater.create({width: 16, height: 12, cellSize: 0.25}, bed)
    var emitter = WaterSprayEmitter.create(67)
    var storage: [12] ParticleSpawn
    var crest   = WaterBreaker{center: {1.65, 1.5}, offshore: {1, 0}, halfWidth: 0.9,
                               height: 0.5, speed: 1.4, plunge: 0.22}
    Swag.require((expect emitter.spawn(ref water, crest, 1, storage)).count == 0)

    crest.plunge   = 0.85
    crest.center.x = 3.8
    Swag.require((expect emitter.spawn(ref water, crest, 1, storage)).count == 0)

    crest.center.x = 1.65
    Swag.require((expect emitter.spawn(ref water, crest, 1, [])).count == 0)
    Swag.require((expect emitter.spawn(ref water, crest, 0, storage)).count == 0)
    let drops = expect emitter.spawn(ref water, crest, 1, storage)
    Swag.require(drops.count == storage.count)
    var sameSeed  = WaterSprayEmitter.create(67)
    var repeated: [12] ParticleSpawn
    let sameDrops = expect sameSeed.spawn(ref water, crest, 1, repeated)
    Swag.require(sameDrops.count == drops.count)

    var particles = expect ParticleSystem.create(12)
    for drop, i in drops
    {
        let p = drop.sprite.position
        Swag.require(Math.abs(p.x - (1.65 - crest.height * 0.76)) < 0.1 and p.y > 0)
        Swag.require(Math.abs(p.z - crest.center.y) < crest.halfWidth)
        Swag.require(drop.velocity.x < 0 and drop.velocity.y > 0)
        Swag.require(p == sameDrops[i].sprite.position and drop.velocity == sameDrops[i].velocity)
        Swag.require(expect particles.emit(drop))
    }

    expect particles.advance(0.04, {}, 1.65, {0, -9.80665, 0})
    Swag.require(particles.sprites().count == drops.count)
    for sprite, i in particles.sprites()
    {
        Swag.require(sprite.position.y > drops[i].sprite.position.y)
    }

    expect particles.advance(1, {}, 1.65, {0, -9.80665, 0})
    Swag.require(particles.sprites().count == 0)
}

// A half-float upload preserves the same small waves after translating the grid in world Y.
#test
{
    const Side      = 44_u32
    const ProbeSide = 32_u32
    const Padding   = (Side - ProbeSide) / 2
    const Samples   = ProbeSide * ProbeSide
    const Dry       = Padding * Side + Padding - 1
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    let levels       = [0_f32, 100, -500, 500, -1000, 1000, -2000, 2000]

    for level in levels
    {
        var bed: [Side * Side] f32
        for ref height in bed
        {
            deref height = level - 0.75
        }

        bed[Dry] = level + 0.5
        let grid = ShallowWaterDesc{width: Side, height: Side, cellSize: 0.5,
                                    origin: {-17, -13}, level: level, dryingTime: 8}
        var simulation = expect ShallowWater.create(grid, bed)
        var waves: [Samples] f32
        for ref height, index in waves
        {
            let phase = ConstF32.Pi * 2 * cast(f32, index) / Samples
            let x     = cast(u32, index % ProbeSide) + Padding
            let z     = cast(u32, index / ProbeSide) + Padding
            deref height = 0.1 * Math.sin(phase)
            simulation.cells[z * Side + x].x += deref height
        }

        var texture = expect ShallowWaterTexture.create(gpu, ref simulation)
        let surface = texture.surface()
        let dryAt   = grid.origin + Vector2{cast(f32, Padding) - 0.5, cast(f32, Padding) + 0.5} * grid.cellSize
        let dry     = surface.elevationRange(dryAt, 0)
        Swag.require(dry.known and dry.dry and Math.abs(dry.low - level) < 0.001)
        let blended = surface.elevationRange({grid.origin.x + 1.5, dryAt.y}, 0)
        Swag.require(not blended.known)

        let wetness     = expect gpu.readTextureTexels({surface.wetness.texture})
        var squareError = 0.0_f64
        var slopeError  = 0.0_f32
        var previous    = 0.0_f32
        var crossings   = 0_u32
        var lowest      = Swag.F32.Max
        var highest     = -Swag.F32.Max
        for wave, index in waves
        {
            let point = Vector2{cast(f32, index % ProbeSide) + Padding + 0.5,
                                cast(f32, index / ProbeSide) + Padding + 0.5}
            let range = surface.elevationRange(grid.origin + point * grid.cellSize, 0)
            Swag.require(range.known and not range.dry and range.low == range.high)
            let height = range.low - level
            let error  = cast(f64, height - wave)
            squareError += error * error
            lowest      = Math.min(lowest, height)
            highest     = Math.max(highest, height)
            if index % ProbeSide != 0
            {
                let expectedSlope = (wave - waves[index - 1]) / grid.cellSize
                let slope         = (height - previous) / grid.cellSize
                slopeError = Math.max(slopeError, Math.abs(slope - expectedSlope))
            }

            // Avoid an exact zero, whose sign can change at the quantization threshold.
            if (height > 0.0075) != (wave > 0.0075)
            {
                crossings += 1
            }

            let x          = cast(u32, index % ProbeSide) + Padding
            let z          = cast(u32, index / ProbeSide) + Padding
            let texel      = Gpu.readTexel(wetness.format, wetness.bytes.storage(), z * Side + x)
            let filmHeight = (surface.wetness.elevation - level) + texel[2]
            Swag.require(Math.abs(filmHeight - height) < 0.0002)
            previous = height
        }

        let rms = Math.sqrt(squareError / Samples)
        Swag.check(rms < 0.001 and Math.abs(highest - lowest - 0.2) < 0.001,
                   Format.toString("At % m the RMS error is % m and the wave height is % m",
                                   level,
                                   rms,
                                   highest - lowest))
        Swag.check(slopeError < 0.001 and crossings == 0,
                   Format.toString("At % m the slope error is % and % phases cross the wrong side",
                                   level,
                                   slopeError,
                                   crossings))
    }
}

// A periodic inlet has the same local waveform at both short and long elapsed times.
#test
{
    const Width  = 12_u32
    const Height = 8_u32
    const Step   = 1.0_f64 / 60
    var bed: [Width * Height] f32
    for ref level in bed
    {
        deref level = -0.5
    }

    var grid = ShallowWaterDesc{width: Width, height: Height, cellSize: 0.25, origin: {-12, -9}, drag: 0,
                                west: {open: true, amplitude: 0.08, period: 4, wavenumber: 0.37}}
    for seconds in [86400_f64, 262144_f64, 604800_f64]
    {
        var first = expect ShallowWater.create(grid, bed)
        var aged  = expect ShallowWater.create(grid, bed)
        aged.clock = seconds
        var difference = 0.0_f32
        for 61
        {
            expect first.advance(Step)
            expect aged.advance(Step)
            for cell, index in first.cells
            {
                difference = Math.max(difference, (aged.cells[index] - cell).length())
            }
        }

        Swag.check(difference < 0.000002,
                   Format.toString("After % s the inlet changed the local result by %", seconds, difference))
    }

    // Different grid origins sample the same absolute phase on their overlapping inlet cells.
    var first = expect ShallowWater.create(grid, bed)
    grid.origin.y -= 2 * grid.cellSize
    var shifted = expect ShallowWater.create(grid, bed)
    first.clock   = 604800.125
    shifted.clock = first.clock
    expect first.advance(Step)
    expect shifted.advance(Step)
    for z in Height - 2
    {
        let a = first.cells[z * Width]
        let b = shifted.cells[(z + 2) * Width]
        Swag.require((a - b).length() < 0.000002)
    }
}
