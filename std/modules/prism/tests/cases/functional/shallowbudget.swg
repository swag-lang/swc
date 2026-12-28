#global private

using Core, Core.Math

func waterVolume(simulation: *const ShallowWater)->f64
{
    var depth = 0.0_f64
    for cell in simulation.cells
    {
        Swag.require(cell.x >= 0 and Math.isFinite(cell.x))
        depth += cell.x
    }

    return depth * simulation.desc.cellSize * simulation.desc.cellSize
}

func checkWaterBudget(simulation: *const ShallowWater, initial: f64, budget: ShallowWaterBudget)
{
    let expected = initial + budget.inflow - budget.outflow + budget.depthRestored - budget.dryLoss
    let actual   = waterVolume(simulation)
    let error    = Math.abs(actual - expected)
    Swag.check(error < 0.000002 * Math.max(initial + budget.inflow, 0.01),
               Format.toString("Volume % m3, budget % m3, residual % m3", actual, expected, error))
    Swag.require(budget.depthRestored == 0)
}

// Reconstructed free surfaces stay level over a slope, a rock and dry ground.
#test
{
    const Width  = 32_u32
    const Height = 18_u32
    for datum in [0_f32, 1234_f32]
    {
        var bed: [Width * Height] f32
        for ref level, i in bed
        {
            let x = i % Width
            let z = i / Width
            let rock = x >= 5 and x <= 8 and z >= 8 and z <= 11 ? 0.60_f32 : 0.0_f32
            deref level = datum - 0.65 + 0.029 * cast(f32, x) + 0.005 * cast(f32, z) + rock
        }

        var simulation = expect ShallowWater.create({width: Width, height: Height, cellSize: 0.3,
                                                     level: datum, drag: 0, reconstructWaves: true}, bed)
        let start = waterVolume(ref simulation)
        var budget: ShallowWaterBudget
        expect simulation.advanceWithBudget(2.5, ref budget)
        checkWaterBudget(ref simulation, start, budget)
        Swag.require(budget.inflow == 0 and budget.outflow == 0 and budget.reconstructionFallbacks == 0)
        for cell, i in simulation.cells
        {
            Swag.require(Math.abs(cell.x - Math.max(datum - bed[i], 0)) < 0.000002)
            Swag.require(Math.abs(cell.y) < 0.000002 and Math.abs(cell.z) < 0.000002 and cell.w == 0)
        }
    }
}

// Test axial and diagonal uniform flow in both directions against the exact boundary flux.
#test
{
    const Side    = 6_u32
    const Depth   = 0.60_f32
    const Cell    = 0.20_f32
    const Speed   = 1.4_f32
    const Seconds = 0.30_f64
    let entry = ShallowWaterBoundary{open: true, inwardSpeed: Speed}
    let exit  = ShallowWaterBoundary{open: true, transmissive: true}
    var bed: [Side * Side] f32
    for ref level in bed
    {
        deref level = -Depth
    }

    for reconstructWaves in [false, true]
    {
        for direction in [Vector2{1, 0}, Vector2{0, 1}, Vector2{1, 1}]
        {
            for sign in [1_f32, -1_f32]
            {
                let near = sign > 0 ? entry : exit
                let far  = sign > 0 ? exit : entry
                var desc = ShallowWaterDesc{width: Side, height: Side, cellSize: Cell, drag: 0, reconstructWaves: reconstructWaves}
                if direction.x != 0
                {
                    desc.west = near
                    desc.east = far
                }
                if direction.y != 0
                {
                    desc.north = near
                    desc.south = far
                }

                var simulation = expect ShallowWater.create(desc, bed)
                for ref cell in simulation.cells
                {
                    cell.y = direction.x * sign * Depth * Speed
                    cell.z = direction.y * sign * Depth * Speed
                }

                let start = waterVolume(ref simulation)
                var budget: ShallowWaterBudget
                expect simulation.advanceWithBudget(Seconds, ref budget)
                let exchange = Seconds * Depth * Speed * Cell * Side * (direction.x + direction.y)
                Swag.require(Math.abs(budget.inflow - exchange) < 1e-6 and Math.abs(budget.outflow - exchange) < 1e-6)
                Swag.require(budget.dryLoss == 0)
                checkWaterBudget(ref simulation, start, budget)
            }
        }
    }
}

// A dam break advances over a wet reach and runs up a slope in front of an emerged bank.
#test
{
    const Width  = 64_u32
    const Height = 4_u32
    const Depth  = 0.50_f32
    var bed: [Width * Height] f32
    for ref level, i in bed
    {
        let x = cast(f32, i % Width)
        deref level = -Depth + 0.05 * Math.max(x - 24, 0)
    }

    for reconstructWaves in [false, true]
    {
        for downstream in [0_f32, 0.08_f32]
        {
            var simulation = expect ShallowWater.create({width: Width, height: Height, cellSize: 0.16, drag: 0, reconstructWaves: reconstructWaves}, bed)
            for ref cell, i in simulation.cells where i % Width >= 16
            {
                cell.x = Math.min(downstream, cell.x)
            }

            let start = waterVolume(ref simulation)
            var budget: ShallowWaterBudget
            expect simulation.advanceWithBudget(1.35, ref budget)
            checkWaterBudget(ref simulation, start, budget)
            Swag.require(budget.inflow == 0 and budget.outflow == 0)
            let runup = expect simulation.sample(28, 1)
            let bank  = expect simulation.sample(51, 1)
            Swag.require(runup.depth > downstream + 0.02 and bank.depth == 0)
        }
    }
}

// A prescribed inlet fills a closed basin. The once-dry film has a known removable volume.
#test
{
    const Depth = 0.000005_f32
    const Cell  = 0.50_f32
    var bed: [12] f32
    for ref level in bed
    {
        deref level = -Depth
    }

    for reconstructWaves in [false, true]
    {
        var simulation = expect ShallowWater.create({width: 4, height: 3, cellSize: Cell, reconstructWaves: reconstructWaves}, bed)
        let initial = waterVolume(ref simulation)
        var budget: ShallowWaterBudget
        expect simulation.advanceWithBudget(0.01, ref budget)
        Swag.require(budget.substeps == 1 and budget.inflow == 0 and budget.outflow == 0)
        Swag.require(Math.abs(budget.dryLoss - initial) < 1e-12 and waterVolume(ref simulation) == 0)
        checkWaterBudget(ref simulation, initial, budget)

        var filling = expect ShallowWater.create({width: 4, height: 3, cellSize: Cell, drag: 0, reconstructWaves: reconstructWaves,
                                                  west: {open: true, level: 0.40, inwardSpeed: 0.28}}, bed)
        var fillingBudget: ShallowWaterBudget
        expect filling.advanceWithBudget(0.20, ref fillingBudget)
        Swag.require(fillingBudget.inflow > 0.04 and fillingBudget.outflow == 0)
        checkWaterBudget(ref filling, initial, fillingBudget)
    }
}
