#global public

using Core, Core.Math

// Boundary forcing of a shallow-water grid. A closed edge reflects normal momentum.
struct ShallowWaterBoundary
{
    public
    {
        open:         bool        // Exchanges water and foam with the exterior.
        level:        f32         // Mean exterior water elevation in world Y, in meters.
        inwardSpeed:  f32         // Exterior current normal to this edge, in meters per second.
        amplitude:    f32         // Incident wave amplitude in meters, nonnegative.
        period:       f32 = 4     // Incident wave period in seconds, positive.
        wavenumber:   f32         // Crest phase change in radians per meter along the edge.
        foam:         f32         // Fraction of the inlet occupied by entrained foam, in [0, 1].
        transmissive: bool        // On an open edge, extend the interior state so flow and waves can exit.
    }
}

// Geometry and forcing of a two-dimensional, depth-averaged water simulation.
struct ShallowWaterDesc
{
    public
    {
        width, height: u32                      // Number of cells along world X and Z.
        origin:        Vector2                  // Minimum world XZ corner, in meters.
        cellSize:      f32 = 0.25               // Length of a square cell in meters, positive.
        level:         f32                      // Initial still-water elevation in world Y, in meters.
        drag:          f32 = 0.022              // Nonnegative quadratic bed drag.
        foamLifetime:  f32 = 4                  // E-folding time of transported foam, in seconds.
        west, east:    ShallowWaterBoundary     // Boundaries at minimum and maximum X.
        north, south:  ShallowWaterBoundary     // Boundaries at minimum and maximum Z.
        dryingTime:    f32                      // E-folding time of residual surface wetness, in seconds. Zero disables wetting.
    }
}

// A cell of a [[Prism.ShallowWater]] simulation.
struct ShallowWaterSample
{
    public
    {
        elevation: f32         // Water surface in world Y, or bed elevation in a dry cell, in meters.
        depth:     f32         // Water depth in meters.
        velocity:  Vector2     // Depth-averaged velocity in world XZ, in meters per second.
        foam:      f32         // Entrained foam coverage, in [0, 1].
        wetness:   f32         // Residual wetness at the sample's bed, in [0, 1], or zero with wetting disabled.
    }
}

// Evolves depth, momentum and entrained foam over a fixed bed.
//
// The simulation integrates the nonlinear shallow-water equations on square cells. It uses
// hydrostatic reconstruction at steps in the bed, a local Lax–Friedrichs flux, and a time step
// limited by wave speed. The `UltraHigh` and `Reference` [[Prism.RenderQuality]] presets use
// limited face reconstruction and a two-stage Runge–Kutta step in wet reaches. Foam shares
// the conservative water flux, gains coverage at hydraulic fronts and decays with time.
// Coordinates and heights use world meters and durations use seconds.
#[Swag.Opaque, Swag.NoCopy]
struct ShallowWater
{
    desc:          ShallowWaterDesc
    bed:           Array!{f32}
    cells:         Array!{Vector4}     // Depth, X and Z discharge, and foam mass per unit area.
    next:          Array!{Vector4}
    stage:         Array!{Vector4}
    clock:         f64
    requestedTime: f64
    previousTime:  f64
    wetnessTime:   f64
    hasFramePair:  bool
    rate:          f32
    boundarySpeed: f32
    wetness:       Array!{Vector2}     // Relative height of the wet mark and remaining wetness.
}

private struct ShallowWaterFlux
{
    transfer:     Vector4
    nearPressure: f32
    farPressure:  f32
    contactFoam:  f32     // Positive on the near side, negative on the far side.
}

private struct ShallowWaterFaces
{
    near, far: Vector4
    usable:    bool
}

internal struct ShallowWaterBudget
{
    substeps:      u64
    inflow:        f64    // Volume entering the grid, in cubic meters.
    outflow:       f64    // Volume leaving the grid, in cubic meters.
    depthRestored: f64    // Volume added by clamping negative depth to zero.
    dryLoss:       f64    // Positive volume discarded below the dry threshold.
    reconstructionFallbacks: u64
}

private impl ShallowWaterBudget
{
    mtd exchange(depth: f32, area: f64)
    {
        .inflow  += Math.max(depth, 0) * area
        .outflow += Math.max(-depth, 0) * area
    }
}

private impl ShallowWater
{
    const Gravity         = 9.80665_f32
    const Dry             = 0.00001_f32
    const Thin            = 0.018_f32
    const Courant         = 0.40_f32
    const MaxStep         = 1.0_f32 / 45
    const WetnessInterval = 1.0_f64 / 30
    const ContactSlope    = 0.38_f32
    const ContactSpeed    = 0.25_f32

    mtd const stableStep()->f32 => Math.min(MaxStep, Courant * .desc.cellSize / Math.max(Math.max(.rate, .boundarySpeed), 0.001))

    func velocity(cell: Vector4)->Vector2
    {
        let scale = 1 / Math.max(cell.x, Thin)
        return {cell.y * scale, cell.z * scale}
    }

    mtd const velocityGradient(near, far: u64, center, front: Vector2, floodLevel, inverseCellSize: f32)->Vector2
    {
        // A dry solid has no surface velocity. A floodable cell can still
        // mark the advancing front, where only its normal velocity vanishes.
        let a        = .cells[near]
        let b        = .cells[far]
        let wetNear  = a.x > Thin
        let wetFar   = b.x > Thin
        let openNear = wetNear or .bed[near] < floodLevel
        let openFar  = wetFar or .bed[far] < floodLevel
        let before   = wetNear ? velocity(a) : (openNear ? front : center)
        let after    = wetFar ? velocity(b) : (openFar ? front : center)
        return (after - before) * (inverseCellSize * (openNear and openFar ? 0.5_f32 : 1.0_f32))
    }

    func contactFoam(depth, incident, wall: f32)->f32
    {
        let churn = Math.smoothstep(ContactSpeed, 1.30, incident) * Math.smoothstep(0.018, 0.085, depth)
        return depth * incident * churn * wall
    }

    func flux(left, right: Vector4, leftBed, rightBed, cellSize: f32, axis: u32)->ShallowWaterFlux
    {
        // Reconstruct against the higher face bed. The two pressure corrections
        // produce balanced fluxes at a lake at rest, including dry banks.
        let bed  = Math.max(leftBed, rightBed)
        let h0   = Math.clamp(left.x + (leftBed - bed), 0.0, left.x)
        let h1   = Math.clamp(right.x + (rightBed - bed), 0.0, right.x)
        let step = rightBed - leftBed
        if h0 == 0 and h1 == 0
        {
            // Reflect the incident momentum at an exposed step. The reflected
            // state has no mass or tangential flux through the solid face.
            let nearWet = left.x > right.x
            let wet     = nearWet ? left : right
            if wet.x <= Dry
            {
                return {}
            }

            let slope    = Math.abs(step) / cellSize
            let wall     = Math.smoothstep(ContactSlope, 1.15, slope)
            let resting  = (0.5 * Gravity) * wet.x * wet.x
            let outward  = nearWet ? 1.0_f32 : -1.0_f32
            let momentum = axis == 0 ? wet.y : wet.z
            let closing  = outward * momentum / Math.max(wet.x, Thin)
            let incident = Math.max(closing, 0.0)
            let wave     = Math.sqrt(Gravity * wet.x)
            let pressure = Math.max(resting + wet.x * closing * (wave + 2 * incident) * wall, 0.0)

            let foam = contactFoam(wet.x, incident, wall)
            return {{}, nearWet ? pressure : 0.0_f32, nearWet ? 0.0_f32 : pressure, outward * foam}
        }

        let u0        = velocity(left)
        let u1        = velocity(right)
        let q0        = u0 * h0
        let q1        = u1 * h1
        let normal0   = axis == 0 ? u0.x : u0.y
        let normal1   = axis == 0 ? u1.x : u1.y
        let pressure0 = (0.5 * Gravity) * h0 * h0
        let pressure1 = (0.5 * Gravity) * h1 * h1
        let c         = Math.max(Math.abs(normal0) + Math.sqrt(Gravity * h0), Math.abs(normal1) + Math.sqrt(Gravity * h1))
        let a         = Vector4{h0, q0.x, q0.y, 0}
        let b         = Vector4{h1, q1.x, q1.y, 0}
        var flow      = (a * normal0 + b * normal1 - (b - a) * c) * 0.5
        let pressure  = (pressure0 + pressure1) * 0.5
        if axis == 0
        {
            flow.y += pressure
        }
        else
        {
            flow.z += pressure
        }

        // Upwind the passive concentration with the water mass flux so an
        // initially constant concentration stays constant under advection.
        let upstream = flow.x >= 0 ? left : right
        flow.w = flow.x * upstream.w / Math.max(upstream.x, Dry)

        // A step can screen most of the incident column even when submerged.
        // Fade the contact source as more of that column clears the crest.
        var foam = 0.0_f32
        let rise = Math.abs(step)
        if rise > ContactSlope * cellSize
        {
            let fromNear = step > 0
            let incident = fromNear ? normal0 : -normal1
            if incident > ContactSpeed
            {
                let depth    = fromNear ? left.x : right.x
                let screened = Math.smoothstep(0.35, 0.95, rise / Math.max(depth, Thin))
                let wall     = Math.smoothstep(ContactSlope, 1.15, rise / cellSize)
                let source   = contactFoam(depth, incident, wall) * screened
                foam = fromNear ? source : -source
            }
        }

        return {flow, (0.5 * Gravity) * (left.x * left.x - h0 * h0),
                (0.5 * Gravity) * (right.x * right.x - h1 * h1), foam}
    }

    func corrected(value: Vector4, pressure: f32, axis: u32)->Vector4
    {
        var result = value
        if axis == 0
        {
            result.y += pressure
        }
        else
        {
            result.z += pressure
        }

        return result
    }

    func exterior(boundary: ShallowWaterBoundary, interior: Vector4, bed: f32, along, phase: f64, facing: f32, axis: u32)->Vector4
    {
        if not boundary.open
        {
            var reflected = interior
            if axis == 0
            {
                reflected.y = -reflected.y
            }
            else
            {
                reflected.z = -reflected.z
            }

            return reflected
        }

        if boundary.transmissive
        {
            return interior
        }

        let rise      = boundary.amplitude * cast(f32, Math.sin(phase + boundary.wavenumber * along))
        let h         = Math.max(boundary.level + rise - bed, 0)
        let waveSpeed = Math.sqrt(Gravity / Math.max(boundary.level - bed, 0.15))
        let discharge = facing * h * (boundary.inwardSpeed + rise * waveSpeed)
        let foam      = (discharge * facing >= 0 ? boundary.foam : interior.w / Math.max(interior.x, Dry)) * h
        return axis == 0 ? {h, discharge, velocity(interior).y * h, foam} :
               {h, velocity(interior).x * h, discharge, foam}
    }

    // Extrapolate a cell-average quadratic to the two faces, limiting each
    // increment against both neighbors and flattening local extrema.
    func faceOffsets(back, forward: f32)->Vector2
    {
        let lower  = Math.min(back, forward)
        let upper  = Math.max(back, forward)
        const Third = 1.0_f32 / 3
        const Sixth = 1.0_f32 / 6
        let near   = back * Third + forward * Sixth
        let far    = back * Sixth + forward * Third
        if lower > 0
        {
            return {Math.min(near, lower), Math.min(far, lower)}
        }

        if upper < 0
        {
            return {Math.max(near, upper), Math.max(far, upper)}
        }

        return {}
    }

    func reconstructFaces(a, b, c: Vector4, riseBefore, riseAfter, cellSize: f32)->ShallowWaterFaces
    {
        let maxRise = 0.5 * ContactSlope * cellSize
        if Math.min(Math.min(a.x, b.x), c.x) <= 2 * Thin or
           Math.max(Math.abs(riseBefore), Math.abs(riseAfter)) > maxRise
        {
            return {}
        }

        // Limit free-surface elevation relative to this cell's bed. A resting
        // lake therefore retains the original hydrostatic pressure balance.
        let surface = faceOffsets((b.x - a.x) + riseBefore, (c.x - b.x) + riseAfter)
        let qx      = faceOffsets(b.y - a.y, c.y - b.y)
        let qz      = faceOffsets(b.z - a.z, c.z - b.z)
        let near    = b.x - Math.clamp(surface.x, -0.4 * b.x, 0.4 * b.x)
        let far     = b.x + Math.clamp(surface.y, -0.4 * b.x, 0.4 * b.x)
        return {{near, b.y - qx.x, b.z - qz.x, b.w * (near / b.x)},
                {far, b.y + qx.y, b.z + qz.y, b.w * (far / b.x)}, true}
    }

    mtd sweep!{Reconstruct: bool}(axis: u32, scale: f32, seconds: f64, budget: maybe *ShallowWaterBudget)
    {
        let width       = cast(u64, .desc.width)
        let height      = cast(u64, .desc.height)
        let alongCount  = axis == 0 ? height : width
        let lineCount   = axis == 0 ? width : height
        let lineStride  = axis == 0 ? 1_u64 : width
        let alongStride = axis == 0 ? width : 1_u64
        let start       = axis == 0 ? .desc.west : .desc.north
        let stop        = axis == 0 ? .desc.east : .desc.south
        let alongOrigin = axis == 0 ? .desc.origin.y : .desc.origin.x
        let phase0      = Math.ConstF64.TwoPi * Math.wrap(seconds, 0_f64, cast(f64, start.period)) / start.period
        let phase1      = Math.ConstF64.TwoPi * Math.wrap(seconds, 0_f64, cast(f64, stop.period)) / stop.period
        let area        = cast(f64, .desc.cellSize) * .desc.cellSize
        for along in alongCount
        {
            let at       = alongOrigin + (cast(f64, along) + 0.5) * .desc.cellSize
            var i        = along * alongStride
            var edge     = .cells[i]
            var first    = exterior(start, edge, .bed[i], at, phase0, 1, axis)
            var left: ShallowWaterFaces
            #static if Reconstruct
            {
                if not start.open and lineCount > 1
                {
                    let neighbor = i + lineStride
                    left = reconstructFaces(first, edge, .cells[neighbor], 0, .bed[neighbor] - .bed[i], .desc.cellSize)
                    if left.usable
                    {
                        edge  = left.near
                        first = exterior(start, edge, .bed[i], at, phase0, 1, axis)
                    }
                }
            }

            let entrance = flux(first, edge, .bed[i], .bed[i], .desc.cellSize, axis)
            .next[i] += corrected(entrance.transfer, entrance.farPressure, axis) * scale
            for faceIndex in lineCount - 1
            {
                let j    = i + lineStride
                var face: ShallowWaterFlux
                #static if Reconstruct
                {
                    // Closed walls supply a mirrored cell. Open boundaries retain their original fluxes.
                    var right: ShallowWaterFaces
                    let rise = .bed[j] - .bed[i]
                    if faceIndex + 2 < lineCount
                    {
                        let neighbor = j + lineStride
                        right = reconstructFaces(.cells[i], .cells[j], .cells[neighbor], rise, .bed[neighbor] - .bed[j], .desc.cellSize)
                    }
                    else if not stop.open
                    {
                        let ghost = exterior(stop, .cells[j], .bed[j], at, phase1, -1, axis)
                        right = reconstructFaces(.cells[i], .cells[j], ghost, rise, 0, .desc.cellSize)
                    }

                    face = left.usable and right.usable ? flux(left.far, right.near, .bed[i], .bed[j], .desc.cellSize, axis)
                                                       : flux(.cells[i], .cells[j], .bed[i], .bed[j], .desc.cellSize, axis)
                    left = right
                }
                else
                {
                    face = flux(.cells[i], .cells[j], .bed[i], .bed[j], .desc.cellSize, axis)
                }
                .next[i] -= corrected(face.transfer, face.nearPressure, axis) * scale
                .next[j] += corrected(face.transfer, face.farPressure, axis) * scale
                if face.contactFoam != 0
                {
                    let wet = face.contactFoam > 0 ? i : j
                    .next[wet].w += Math.abs(face.contactFoam) * scale
                }

                i = j
            }

            edge = .cells[i]
            #static if Reconstruct
            {
                if not stop.open and left.usable
                {
                    edge = left.far
                }
            }

            let last = exterior(stop, edge, .bed[i], at, phase1, -1, axis)
            let exit = flux(edge, last, .bed[i], .bed[i], .desc.cellSize, axis)
            .next[i] -= corrected(exit.transfer, exit.nearPressure, axis) * scale
            if let measured = budget
            {
                measured.exchange(entrance.transfer.x * scale, area)
                measured.exchange(-exit.transfer.x * scale, area)
            }
        }
    }

    mtd fluxStep!{Reconstruct: bool}(scale: f32, time: f64, budget: maybe *ShallowWaterBudget)
    {
        Slice.copy(.next.toSlice(), .cells.toSlice())
        .sweep!{Reconstruct}(0, scale, time, budget)
        .sweep!{Reconstruct}(1, scale, time, budget)
    }

    mtd const validWaveStage()->bool
    {
        for state in .next
        {
            if not (state.x >= 0 and Math.isFinite(state.x) and Math.isFinite(state.y) and Math.isFinite(state.z) and Math.isFinite(state.w))
            {
                return false
            }
        }

        return true
    }

    mtd tryReconstructStep(seconds, scale: f32, budget: maybe *ShallowWaterBudget)->bool
    {
        var stageBudget: ShallowWaterBudget
        let measured = budget ? ref stageBudget : null
        .fluxStep!{true}(scale, .clock, measured)
        if not .validWaveStage()
        {
            return false
        }

        // The second flux uses the fully advanced predictor and the forcing at
        // the end of the step. The final state is the average with the original.
        swap(ref .cells, ref .next)
        swap(ref .next, ref .stage)
        .fluxStep!{true}(scale, .clock + seconds, measured)
        swap(ref .cells, ref .stage)
        for ref cell, i in .next
        {
            deref cell = cell * 0.5 + .cells[i] * 0.5
        }

        // Reject the whole high-order step if it would make a negative depth.
        // Recomputing both sweeps keeps the fallback conservative at every face.
        if not .validWaveStage()
        {
            return false
        }

        if let total = budget
        {
            total.inflow  += stageBudget.inflow * 0.5
            total.outflow += stageBudget.outflow * 0.5
        }

        return true
    }

    mtd step(seconds: f32, budget: maybe *ShallowWaterBudget)
    {
        let width = cast(u64, .desc.width)
        let count = .cells.count
        let inverseCellSize = 1 / .desc.cellSize
        let scale = seconds * inverseCellSize
        let reconstructWaves = not .stage.isEmpty()
        if not reconstructWaves or not .tryReconstructStep(seconds, scale, budget)
        {
            if let measured = budget where reconstructWaves
            {
                measured.reconstructionFallbacks += 1
            }

            .fluxStep!{false}(scale, .clock, budget)
        }

        let decay = Math.exp(-seconds / .desc.foamLifetime)
        let area  = cast(f64, .desc.cellSize) * .desc.cellSize
        var rate  = 0.0_f32
        for ref cell, i in .next
        {
            let h = Math.max(cell.x, 0)
            if h <= Dry
            {
                if let measured = budget where cell.x != 0
                {
                    measured.depthRestored += Math.max(-cell.x, 0) * area
                    measured.dryLoss       += h * area
                }

                deref cell = {}
                continue
            }

            let flow     = velocity(deref cell)
            let speed    = Math.sqrt(flow.lengthSquared())
            let friction = 1 / (1 + seconds * .desc.drag * speed / Math.max(h, Thin))
            cell.y *= friction
            cell.z *= friction

            let x           = i % width
            let left        = x > 0 ? i - 1 : i
            let right       = x + 1 < width ? i + 1 : i
            let near        = i >= width ? i - width : i
            let far         = i + width < count ? i + width : i
            let old         = .cells[i]
            let center      = old.x > Thin ? velocity(old) : flow
            let level       = .bed[i] + h - Thin
            let du          = .velocityGradient(left, right, center, {0, center.y}, level, inverseCellSize)
            let dv          = .velocityGradient(near, far, center, {center.x, 0}, level, inverseCellSize)
            let wave        = Math.sqrt(Gravity * h)
            let convergence = -du.x - dv.y
            let waveSpeed   = Math.max(wave, Math.sqrt(Gravity * Thin))
            let froude      = speed / waveSpeed

            // Opposing currents can come to rest at an active hydraulic front.
            let incident = Math.max(speed, convergence * .desc.cellSize)
            let front    = Math.smoothstep(0.19, 0.94, convergence) * Math.smoothstep(0.44, 1.02, incident / waveSpeed)
            let shear    = Math.smoothstep(0.80, 2.4, Math.abs(du.y - dv.x)) * Math.smoothstep(0.70, 1.25, froude)
            let aerated  = Math.smoothstep(0.014, 0.065, h) * (1 - Math.smoothstep(0.80, 2.0, h))
            let coverage = Math.clamp(cell.w / h, 0.0, 1.0) * decay
            let source   = seconds * aerated * (4.4 * front + 0.54 * shear)
            cell.w = Math.lerp(coverage, 1.0, source / (1 + source)) * h
            rate   = Math.max(rate, (Math.abs(flow.x) + Math.abs(flow.y)) * friction + 2 * wave)
        }

        swap(ref .cells, ref .next)
        .clock += seconds
        .rate  = rate
        if let measured = budget
        {
            measured.substeps += 1
        }
    }

    mtd recordWetness(seconds: f32)
    {
        let decay = Math.exp(-seconds / .desc.dryingTime)
        let width = cast(u64, .desc.width)
        for ref mark, i in .wetness
        {
            let depth   = .cells[i].x
            var contact = Math.smoothstep(0.004, 0.042, depth)
            var level   = (.bed[i] - .desc.level) + depth
            if contact == 0
            {
                // A vertical rock face can be in contact before water has
                // overtopped the cell containing the top of the rock.
                let x     = i % width
                let left  = x > 0 ? i - 1 : i
                let right = x + 1 < width ? i + 1 : i
                let near  = i >= width ? i - width : i
                let far   = i + width < .cells.count ? i + width : i
                level = -Swag.F32.Max
                for side in [left, right, near, far] where .cells[side].x > Thin
                {
                    level   = Math.max(level, (.bed[side] - .desc.level) + .cells[side].x)
                    contact = Math.max(contact, 0.68 * Math.smoothstep(Thin, 0.095, .cells[side].x))
                }
            }

            mark.y *= decay
            if contact > 0
            {
                // A new wash raises the mark. On a face that stays partly wet,
                // the higher trace drains toward the height of the current wash.
                let previous = mark.y > 0.003 ? mark.x - seconds * 0.085 : level
                mark.x = Math.max(previous, level)
                mark.y = Math.max(mark.y, contact)
            }
        }
    }

    func boundaryRate(side: ShallowWaterBoundary, bed: f32)->f32
    {
        if not side.open or side.transmissive
        {
            return 0
        }

        let h = Math.max(side.level + side.amplitude - bed, 0)
        return Math.abs(side.inwardSpeed) + side.amplitude * Math.sqrt(Gravity / Math.max(side.level - bed, 0.15)) +
               2 * Math.sqrt(Gravity * h)
    }
}

impl ShallowWater
{
    // Creates a lake at rest with one bed elevation per cell, in increasing Z row order.
    //
    // Pass the renderer's [[Prism.RenderQuality]] to use the same preset for the solver.
    // The bathymetry is copied. The call fails if the dimensions, units or boundary parameters
    // are invalid, or the bed contains a nonfinite height.
    func create(desc: ShallowWaterDesc, bed: [..] const f32, quality: RenderQuality = .High)->ShallowWater fail
    {
        let count = cast(u64, desc.width) * desc.height
        if not desc.width or
           not desc.height or
           bed.count != count or
           not (desc.cellSize > 0 and Math.isFinite(desc.cellSize)) or
           not (desc.foamLifetime > 0 and Math.isFinite(desc.foamLifetime)) or
           not (desc.dryingTime >= 0 and Math.isFinite(desc.dryingTime)) or
           not (desc.drag >= 0 and Math.isFinite(desc.drag)) or
           not Math.isFinite(desc.level) or
           not Math.isFinite(desc.origin.x + cast(f32, desc.width) * desc.cellSize) or
           not Math.isFinite(desc.origin.y + cast(f32, desc.height) * desc.cellSize)
        {
            fail Errors.BadParameterError{"shallow water needs a finite grid and one bed elevation per cell"}
        }

        for side in [desc.west, desc.east, desc.north, desc.south]
        {
            if not (side.period > 0 and Math.isFinite(side.period)) or
               not (side.amplitude >= 0 and Math.isFinite(side.amplitude)) or
               not (side.foam >= 0 and side.foam <= 1) or
               not Math.isFinite(side.level) or
               not Math.isFinite(side.inwardSpeed) or
               not Math.isFinite(side.wavenumber)
            {
                fail Errors.BadParameterError{"shallow-water boundaries need finite wave and flow parameters"}
            }
        }

        var result: ShallowWater
        result.desc = desc
        result.bed.add(bed)
        result.cells.resize(count)
        result.next.resize(count)
        if quality == .UltraHigh or quality == .Reference
        {
            result.stage.resize(count)
        }
        if desc.dryingTime > 0
        {
            result.wetness.resize(count)
        }

        var minBed = Swag.F32.Max
        for height, i in bed
        {
            let depth = Math.max(desc.level - height, 0)
            if not Math.isFinite(height) or not Math.isFinite(Gravity * depth)
            {
                fail Errors.BadParameterError{"shallow-water bed elevations need finite depths"}
            }

            result.cells[i].x = depth
            result.rate       = Math.max(result.rate, 2 * Math.sqrt(Gravity * depth))
            minBed            = Math.min(minBed, height)
        }

        for side in [desc.west, desc.east, desc.north, desc.south]
        {
            let rate = boundaryRate(side, minBed)
            if not Math.isFinite(rate)
            {
                fail Errors.BadParameterError{"shallow-water boundary wave speed needs a finite value"}
            }

            result.boundarySpeed = Math.max(result.boundarySpeed, rate)
        }

        if result.wetness.count
        {
            result.recordWetness(0)
        }

        return result
    }

    // Adds a radial velocity impulse centered at `center` in world XZ. A positive
    // `speed` pushes outward. The bell-shaped impulse is zero outside `radius` and
    // changes momentum without adding water. Use a radius of several cells.
    // Fails before changing momentum for an invalid position, radius or speed.
    mtd disturb(center: Vector2, radius, speed: f32) fail
    {
        let limit = .rate + 2 * Math.abs(speed)
        if not (radius > 0 and
                Math.isFinite(radius) and
                Math.isFinite(center.x) and
                Math.isFinite(center.y) and
                Math.isFinite(limit))
        {
            fail Errors.BadParameterError{"shallow-water impulse needs a finite center, radius and speed"}
        }

        let width = cast(u64, .desc.width)
        for ref cell, i in .cells where cell.x > Dry
        {
            let p      = .desc.origin + Vector2{cast(f32, i % width) + 0.5, cast(f32, i / width) + 0.5} * .desc.cellSize
            let radial = (p - center) / radius
            let dist   = radial.lengthSquared()
            if dist < 1
            {
                let falloff = 1 - dist
                let push    = radial * (speed * falloff * falloff) * cell.x
                cell.y += push.x
                cell.z += push.y
            }
        }

        .rate = limit
    }

    // Advances numerical time with as many stable substeps as needed, including any
    // time queued by [[Prism.ShallowWater.advanceFrame]]. Resets display interpolation.
    // Fails before advancing for a negative or nonfinite duration.
    mtd advance(seconds: f64)->void fail => try .advanceWithBudget(seconds, null)

    internal mtd advanceWithBudget(seconds: f64, budget: maybe *ShallowWaterBudget) fail
    {
        let duration = .queuedTime() + seconds
        if not (seconds >= 0 and Math.isFinite(.clock + duration))
        {
            fail Errors.BadParameterError{"shallow-water time needs a finite nonnegative duration"}
        }

        defer
        {
            .requestedTime = .clock
            .wetnessTime   = .clock
            .hasFramePair  = false
        }

        var remaining   = duration
        var lastWetness = .hasFramePair ? .wetnessTime : .clock
        while remaining > 1e-8
        {
            let limit = .stableStep()
            let dt    = cast(f32, Math.min(remaining, cast(f64, limit)))
            if not (dt > 0 and Math.isFinite(dt)) or .clock + dt <= .clock
            {
                fail Errors.BadParameterError{"shallow-water time step is below numerical precision"}
            }

            .step(dt, budget)
            remaining -= dt

            // Wetness only needs the rate of the surface updates. Long warmups
            // also take intermediate samples to retain water that has already drained.
            if .wetness.count and
               remaining > WetnessInterval and
               .clock - lastWetness >= WetnessInterval
            {
                .recordWetness(cast(f32, .clock - lastWetness))
                lastWetness = .clock
            }
        }

        if .wetness.count and .clock > lastWetness
        {
            .recordWetness(cast(f32, .clock - lastWetness))
        }
    }

    // Adds elapsed wall time and consumes only complete, stable solver substeps.
    // Called at any display cadence, it generates the same physics states at the
    // same solver times. Boundary forcing, foam and wet marks follow solver time.
    // Returns the number of completed substeps. At most `maxSubsteps` run per call.
    // Excess time remains queued. Call with zero seconds to drain it.
    // Fails for a negative or nonfinite duration or a zero work budget.
    mtd advanceFrame(seconds: f64, maxSubsteps = 16_u32)->u32 fail
    {
        let target = .requestedTime + seconds
        if not (seconds >= 0 and Math.isFinite(target)) or maxSubsteps == 0
        {
            fail Errors.BadParameterError{"shallow-water frames need a finite nonnegative duration and a positive substep budget"}
        }

        .requestedTime = target
        var steps = 0_u32
        while steps < maxSubsteps
        {
            let dt  = .stableStep()
            let end = .clock + dt
            if not (dt > 0) or end <= .clock
            {
                fail Errors.BadParameterError{"shallow-water time step is below numerical precision"}
            }

            // Equivalent sums of frame durations can land on either side of the same step.
            let tolerance = Math.min(1e-12_f64, cast(f64, dt) * 1e-6)
            if end - target > tolerance
            {
                break
            }

            .previousTime = .clock
            .step(dt, null)
            .hasFramePair = true
            steps += 1
            if .wetness.count and .clock - .wetnessTime >= WetnessInterval
            {
                .recordWetness(cast(f32, .clock - .wetnessTime))
                .wetnessTime = .clock
            }
        }

        return steps
    }

    // Returns elapsed time still queued for the cadence-independent solver.
    mtd const queuedTime()->f64 => Math.max(.requestedTime - .clock, 0)

    // Returns the time of the interpolated surface used by
    // [[Prism.ShallowWaterTexture.update]]. It lags behind the most
    // recent solver state by at most one completed step and stops at that state
    // while the solver catches up after a long frame.
    mtd const displayTime()->f64
    {
        return .hasFramePair ? Math.lerp(.previousTime, .clock, .displayFraction()) : .clock
    }

    // Returns the interpolation fraction of [[Prism.ShallowWater.displayTime]] between the
    // last two completed solver states. Returns one when there is no previous display state.
    mtd const displayFraction()->f64 => .hasFramePair ? Math.saturate(.queuedTime() / .stableStep()) : 1

    // Returns the elapsed simulation time, in seconds.
    mtd const time()->f64 => .clock

    // Returns the cell at zero-based indices X and Z.
    // Fails when either index is outside the grid.
    mtd const sample(x, z: u32)->ShallowWaterSample fail
        => try .sampleState(x, z, 1)

    // Returns the cell at zero-based indices X and Z at [[Prism.ShallowWater.displayTime]].
    // Residual wetness uses the latest physical sample. Fails if either index is outside the grid.
    mtd const sampleInterpolated(x, z: u32)->ShallowWaterSample fail
        => try .sampleState(x, z, cast(f32, .displayFraction()))

    private mtd const sampleState(x, z: u32, blend: f32)->ShallowWaterSample fail
    {
        if x >= .desc.width or z >= .desc.height
        {
            fail Errors.BadParameterError{"shallow-water sample lies outside the grid"}
        }

        let i       = cast(u64, z) * .desc.width + x
        var cell    = .cells[i]
        if blend < 1
        {
            let previous = .next[i]
            cell = previous + (cell - previous) * blend
        }

        let wetness = .wetness.count ? .wetness[i].y : 0.0_f32
        return {.bed[i] + cell.x, cell.x, velocity(cell), cell.w / Math.max(cell.x, Dry), wetness}
    }
}
