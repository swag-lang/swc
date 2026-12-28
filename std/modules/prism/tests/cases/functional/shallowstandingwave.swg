#global private

using Core, Core.Math

// A reflected standing wave separates phase speed from damping and mass drift.
#test
{
    const Length  = 9.6_f64
    const Depth   = 0.25_f64
    const Height  = 0.001_f64
    const Gravity = 9.80665_f64
    let period = Length / Math.sqrt(Gravity * Depth)
    let report = Env.variable("PRISM_SHALLOW_MEASURE") == "1"

    func projection(simulation: *const ShallowWater, mode: [..] const f64)->struct {amplitude, depth: f64}
    {
        var amplitude, depth = 0.0_f64
        for cell, index in simulation.cells
        {
            Swag.require(cell.x >= 0 and Math.isFinite(cell.x) and Math.isFinite(cell.y) and Math.isFinite(cell.z))
            depth     += cell.x
            amplitude += (cast(f64, cell.x) - Depth) * mode[index]
        }

        return {amplitude, depth}
    }

    // The accumulator receives 60 Hz frame times and runs its native CFL steps.
    let runs = [{cadence: 24_f64, quality: RenderQuality.High}, {60, .High}, {120, .High}, {0, .High},
                {60, .UltraHigh}, {60, .Reference}]
    var coarseReference = 0.0_f64
    for run in runs
    {
        let cadence = run.cadence
        let reconstructed = run.quality != .High
        var retained: [3] f64
        for resolution in [16_u32, 32_u32, 64_u32, 128_u32]
        {
            var bed:  [128] f32
            var mode: [128] f64
            for i in resolution
            {
                bed[i]  = -cast(f32, Depth)
                mode[i] = Math.cos(ConstF64.Pi * 2 * (cast(f64, i) + 0.5) / resolution)
            }

            var simulation = expect ShallowWater.create({width: resolution, height: 1,
                                                         cellSize: cast(f32, Length / resolution), drag: 0},
                                                        bed[0 until resolution], run.quality)
            for ref state, index in simulation.cells
            {
                state.x += cast(f32, Height * mode[index])
            }

            let shape    = mode[0 until resolution]
            let start    = projection(ref simulation, shape)
            var previous = start.amplitude
            var elapsed  = 0.0_f64
            var crossing = 0.0_f64
            var drift    = 0.0_f64
            var budget: ShallowWaterBudget
            var timer: Time.Stopwatch
            for cycle in 3
            {
                let end = (cycle + 1) * period
                while end - elapsed > 1e-8
                {
                    let seconds = Math.min(1 / (cadence > 0 ? cadence : 60), end - elapsed)
                    if report
                    {
                        timer.start()
                    }

                    if cadence > 0
                    {
                        expect simulation.advanceWithBudget(seconds, ref budget)
                    }
                    else
                    {
                        budget.substeps += expect simulation.advanceFrame(seconds)
                    }
                    if report
                    {
                        timer.stop()
                    }

                    let state = projection(ref simulation, shape)
                    if crossing == 0 and previous > 0 and state.amplitude <= 0
                    {
                        crossing = elapsed + seconds * previous / (previous - state.amplitude)
                    }

                    previous = state.amplitude
                    drift    = Math.max(drift, Math.abs(state.depth / start.depth - 1))
                    elapsed  += seconds
                }

                let amplitude = previous / start.amplitude
                Swag.check(amplitude > 0 and amplitude <= 1.002 and amplitude + 0.002 >= retained[cycle],
                           Format.toString("% Hz, % cells, period %: retained amplitude %",
                                           cadence,
                                           resolution,
                                           cycle + 1,
                                           amplitude))
                retained[cycle] = amplitude
            }

            let phaseError = Math.abs(crossing / period - 0.25)
            Swag.check(crossing > 0 and phaseError < 0.02 and drift < 0.000002,
                       Format.toString("% Hz, % cells: phase error % periods, mass drift %", cadence, resolution, phaseError, drift))
            Swag.require(Math.abs(simulation.time() + simulation.queuedTime() - 3 * period) < 0.00001)
            Swag.require(simulation.queuedTime() < 1 / 45.0 and budget.substeps > 0 and budget.substeps >= cast(u64, 3 * period * cadence))
            Swag.require(budget.inflow == 0 and budget.outflow == 0 and budget.depthRestored == 0 and budget.dryLoss == 0)
            if cadence == 60 and not reconstructed and resolution == 64
            {
                coarseReference = retained[0]
            }
            if reconstructed and resolution == 32
            {
                Swag.check(retained[0] > coarseReference + 0.18 and phaseError < 0.00035 and budget.reconstructionFallbacks == 0,
                           Format.toString("Reconstructed 32-cell retention % versus first-order 64-cell retention %, phase error %",
                                           retained[0], coarseReference, phaseError))
            }

            if report
            {
                let milliseconds = (cast(f64, timer.elapsedTicks()) * 1000) / Time.monotonicFrequency()
                let clock = cadence > 0 ? Format.toString("% Hz", cadence) : String.from("adaptive")
                let method = reconstructed ? "reconstructed" : "first-order"
                Console.println(Format.toString("standing-wave % % % % cells % substeps % ms, retained % / % / %, phase error %",
                                                run.quality, method, clock, resolution, budget.substeps, milliseconds, retained[0], retained[1], retained[2], phaseError))
            }
        }
    }
}
