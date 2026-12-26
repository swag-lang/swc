#global public

using Core, Core.Math

internal const WaterBreakerSectionCount = 9

// A beach reach searched for a landward-moving front by [[Prism.ShallowWater.breakingWave]].
struct WaterBreakerZone
{
    public
    {
        center:       Vector2              // World XZ center of the breaking reach, in meters.
        offshore:     Vector2 = {0, 1}     // World XZ direction toward deep water.
        halfWidth:    f32                  // Half length of the crest along the beach, in meters.
        searchRadius: f32     = 3          // Distance to search either side of the center across shore, in meters.
    }
}

// A plunging crest that deforms a simulated [[Prism.WaterSurface]].
//
// Supply a fresh value from [[Prism.ShallowWater.breakingWave]] when the simulation advances.
// A zero height omits the deformation.
struct WaterBreaker
{
    public
    {
        center:    Vector2     // World XZ position of the moving front, in meters.
        offshore:  Vector2 = {0, 1}     // Direction toward deep water.
        halfWidth: f32         // Half length of the crest along the beach, in meters.
        elevation: f32         // Water elevation on the shallow side of the front, in meters.
        height:    f32         // Height scale of the plunging sheet, in meters.
        speed:     f32         // Landward speed of the crest, in meters per second.
        plunge:    f32         // Progress from standing crest to plunging lip, in [0, 1].
    }

    internal
    {
        // Offshore offset in meters, relative height change and plunge offset.
        sections: [WaterBreakerSectionCount] Vector3
    }
}

internal impl WaterBreaker
{
    mtd const validate() fail
    {
        for value in [.center.x, .center.y, .offshore.x, .offshore.y, .halfWidth, .elevation, .height, .speed, .plunge] where not Math.isFinite(value)
        {
            fail Errors.BadParameterError{"breaker parameters need finite values"}
        }

        if .height < 0 or
           .speed < 0 or
           .halfWidth < 0 or
           .plunge < 0 or
           .plunge > 1 or
           (.height > 0 and
            (.halfWidth <= 0 or
             .offshore.lengthSquared() < 1e-8 or
             not Math.isFinite(.offshore.lengthSquared())))
        {
            fail Errors.BadParameterError{"breaker needs positive dimensions, a direction and plunge from 0 to 1"}
        }
    }
}

impl ShallowWater
{
    // Locates a plunging front over the sample reach. Returns a zero height when it is calm or dry.
    // Fails for a nonfinite reach, a zero direction, or nonpositive dimensions.
    mtd const breakingWave(zone: WaterBreakerZone)->WaterBreaker fail
    {
        if .cells.isEmpty()
        {
            fail Errors.BadParameterError{"breaker search needs an initialized shallow-water grid"}
        }

        let directionLength = zone.offshore.lengthSquared()
        if not (Math.isFinite(zone.center.x) and
                Math.isFinite(zone.center.y) and
                directionLength > 1e-8 and
                Math.isFinite(directionLength) and
                zone.halfWidth > 0 and
                Math.isFinite(zone.halfWidth) and
                zone.searchRadius > 0 and
                Math.isFinite(zone.searchRadius))
        {
            fail Errors.BadParameterError{"breaker search needs finite dimensions and an offshore direction"}
        }

        let offshore = zone.offshore / Math.sqrt(directionLength)
        let across   = Vector2{-offshore.y, offshore.x} * (zone.halfWidth * 0.36)
        let steps    = cast(u32, Math.clamp(Math.ceil(2 * zone.searchRadius / .desc.cellSize), 4, 64))
        let interval = 2 * (zone.searchRadius / steps)
        var sum: Vector4
        var weight   = 0.0_f32
        var peak     = 0.0_f32
        for i in steps + 1
        {
            let distance  = -zone.searchRadius + cast(f32, i) * interval
            let point     = zone.center + offshore * distance
            let rear      = .breakerSection(point + offshore * 0.42, across, offshore)
            let front     = .breakerSection(point - offshore * 0.47, across, offshore)
            let rise      = rear.x - front.x
            let shoreward = Math.max(rear.z, front.z)
            let wet       = Math.smoothstep(0.055, 0.24, front.y)
            let shallow   = 1 - Math.smoothstep(1.05, 2.2, rear.y)
            let border    = 1 - Math.smoothstep(0.70, 1.0, Math.abs(distance) / zone.searchRadius)
            let active    = wet * shallow * border * Math.smoothstep(0.18, 0.95, shoreward)
            let score     = active * Math.max(rise, 0)
            if score > 0.008
            {
                let plunge = Math.smoothstep(0.13, 0.62, rise / Math.max(rear.y, 0.09))

                // Concentrate the fit around the strongest part of the front.
                let squared = score * score
                let power   = squared * squared * score
                sum    += Vector4{distance, front.x, shoreward, plunge} * power
                weight += power
                peak   = Math.max(peak, score)
            }
        }

        if weight <= 0
        {
            return {}
        }

        let fit    = sum / weight
        let height = Math.min(1.23, peak * (1.42 + 0.92 * fit.w)) * Math.smoothstep(0.018, 0.10, peak)
        var crest = WaterBreaker{center: zone.center + offshore * fit.x, offshore: offshore,
                                 halfWidth: zone.halfWidth, elevation: fit.y, height: height,
                                 speed: fit.z, plunge: fit.w}
        let tangent = Vector2{-offshore.y, offshore.x}
        let travel  = Math.clamp(2 * .desc.cellSize, 0.28, 0.78)
        for ref section, i in crest.sections
        {
            let lateral = 2 * cast(f32, i) / (WaterBreakerSectionCount - 1) - 1
            let point   = crest.center + tangent * (lateral * crest.halfWidth)
            deref section = .fitBreakerSection(point, offshore, travel, crest.speed, crest.plunge, peak)
        }

        return crest
    }

    // Entrains air where a plunging sheet meets the surface. The resulting foam
    // persists in the simulation and shares its water flux, including backwash.
    // Fails before depositing foam for an invalid crest or duration.
    mtd entrainBreakerFoam(crest: WaterBreaker, seconds: f32) fail
    {
        try crest.validate()
        if not (seconds >= 0 and Math.isFinite(seconds)) or .cells.isEmpty()
        {
            fail Errors.BadParameterError{"breaker foam needs an initialized grid and a finite nonnegative duration"}
        }

        if crest.height <= 0.016 or seconds == 0
        {
            return
        }

        let offshore = crest.offshore.normalized()
        let across   = Vector2{-offshore.y, offshore.x}
        let width    = .desc.width
        var impact: [WaterBreakerSectionCount] Vector3
        var reachAcrossFront = 0.0_f32
        var maximumRate      = 0.0_f32
        for section, i in crest.sections
        {
            let height = crest.height * (1 + section.y)
            let radius = Math.max(.desc.cellSize * 1.1, height * 1.17)
            let offset = section.x - height * 0.76
            let plunge = Math.smoothstep(0.28, 0.71, crest.plunge + section.z)
            let rate   = 1 - Math.exp(-seconds * (9 * plunge))
            impact[i]        = {offset, radius, rate}
            maximumRate      = Math.max(maximumRate, rate)
            reachAcrossFront = Math.max(reachAcrossFront, Math.abs(offset) + radius)
        }

        if maximumRate <= 0
        {
            return
        }

        let reach = Vector2{Math.abs(across.x), Math.abs(across.y)} * crest.halfWidth +
                    Vector2{Math.abs(offshore.x), Math.abs(offshore.y)} * reachAcrossFront
        let lower = (crest.center - reach - .desc.origin) / .desc.cellSize
        let upper = (crest.center + reach - .desc.origin) / .desc.cellSize
        let x0    = cast(u64, Math.clamp(Math.floor(lower.x), 0, cast(f32, width)))
        let x1    = cast(u64, Math.clamp(Math.ceil(upper.x), 0, cast(f32, width)))
        let z0    = cast(u64, Math.clamp(Math.floor(lower.y), 0, cast(f32, .desc.height)))
        let z1    = cast(u64, Math.clamp(Math.ceil(upper.y), 0, cast(f32, .desc.height)))
        for z in z0 until z1
        {
            for x in x0 until x1
            {
                let p = .desc.origin + Vector2{cast(f32, x) + 0.5, cast(f32, z) + 0.5} * .desc.cellSize -
                        crest.center
                let lateral = p.dot(across) / crest.halfWidth
                let sideways = Math.abs(lateral)
                if sideways >= 1
                {
                    continue
                }

                let at       = (lateral + 1) * (0.5 * (WaterBreakerSectionCount - 1))
                let section  = Math.min(cast(u64, at), WaterBreakerSectionCount - 2)
                let fraction = Math.smoothstep(0.0, 1.0, at - cast(f32, section))
                let local    = Vector3.lerp(impact[section], impact[section + 1], fraction)
                let front    = Math.abs(p.dot(offshore) - local.x) / local.y
                let mask     = (1 - Math.smoothstep(0.35, 1.0, sideways)) *
                               (1 - Math.smoothstep(0.1, 1.0, front))
                let cell = ref .cells[z * width + x]
                let wet  = Math.smoothstep(0.018, 0.10, cell.x)
                cell.w += (cell.x - cell.w) * (local.z * mask * wet)
            }
        }
    }

    // Refine each point of the span near the fitted front. Averaging the
    // candidates keeps the lip on the measured crest as it crosses grid cells.
    private mtd const fitBreakerSection(point, offshore: Vector2, travel, speed, phase, peak: f32)->Vector3
    {
        var sum: Vector3
        var mass = 0.0_f32
        for i in 5
        {
            let offset   = (cast(f32, i) * 0.5 - 1) * travel
            let p        = point + offshore * offset
            let rear     = .breakerSample(p + offshore * 0.42, offshore)
            let front    = .breakerSample(p - offshore * 0.47, offshore)
            let shoreward = Math.max(rear.z, front.z)
            let rise      = Math.max(rear.x - front.x, 0)
            let wet       = Math.smoothstep(0.055, 0.24, front.y)
            let shallow   = 1 - Math.smoothstep(1.05, 2.2, rear.y)
            let active    = wet * shallow * Math.smoothstep(0.18, 0.95, shoreward)
            let score     = rise * active
            let bias      = 1 - 0.45 * Math.abs(offset) / travel
            let weight    = score * score * score * bias
            let speedBias = 0.22 * Math.clamp((shoreward - speed) / Math.max(1.0, speed), -0.8, 0.8)
            // Near-critical flow overtakes the front sooner in shallower water.
            let froude   = shoreward / Math.sqrt(9.81 * Math.max(front.y, 0.045))
            let overrun  = 0.25 * Math.smoothstep(0.54, 1.05, froude)
            let plunge   = Math.smoothstep(0.13, 0.62, rise / Math.max(rear.y, 0.09)) + speedBias + overrun
            sum  += Vector3{offset, score, plunge} * weight
            mass += weight
        }

        let rest = Math.max(-phase, -0.45)
        if mass <= 1e-8
        {
            return {0, -0.71, rest}
        }

        let fit       = sum / mass
        let confidence = Math.smoothstep(0.008, 0.045, fit.y)
        let height     = Math.clamp(0.38 + 0.62 * fit.y / Math.max(peak, 0.03), 0.29, 1.30)
        let phaseShift = Math.clamp(fit.z - phase, -0.45, 0.45)
        return {fit.x * confidence, Math.lerp(0.29, height, confidence) - 1,
                Math.lerp(rest, phaseShift, confidence)}
    }

    private mtd const breakerSection(p, across, offshore: Vector2)->Vector3
    {
        let a = .breakerSample(p - across, offshore)
        let b = .breakerSample(p, offshore)
        let c = .breakerSample(p + across, offshore)
        return (a + b * 2 + c) * 0.25
    }

    private mtd const breakerSample(p, offshore: Vector2)->Vector3
    {
        let uv = (p - .desc.origin) / .desc.cellSize - Vector2{0.5, 0.5}
        if not (uv.x >= -0.5 and
                uv.y >= -0.5 and
                uv.x <= cast(f32, .desc.width) - 0.5 and
                uv.y <= cast(f32, .desc.height) - 0.5)
        {
            return {}
        }

        let x        = cast(u64, Math.clamp(Math.floor(uv.x), 0, cast(f32, .desc.width - 1)))
        let z        = cast(u64, Math.clamp(Math.floor(uv.y), 0, cast(f32, .desc.height - 1)))
        let east     = Math.min(x + 1, cast(u64, .desc.width - 1))
        let next     = Math.min(z + 1, cast(u64, .desc.height - 1))
        let a        = .breakerCell(z * .desc.width + x, offshore)
        let b        = .breakerCell(z * .desc.width + east, offshore)
        let c        = .breakerCell(next * .desc.width + x, offshore)
        let d        = .breakerCell(next * .desc.width + east, offshore)
        let fraction = uv - Vector2{cast(f32, x), cast(f32, z)}
        let s        = Math.clamp(fraction.x, 0, 1)
        let t        = Math.clamp(fraction.y, 0, 1)
        return Vector3.lerp(Vector3.lerp(a, b, s), Vector3.lerp(c, d, s), t)
    }

    private mtd const breakerCell(i: u64, offshore: Vector2)->Vector3
    {
        let cell  = .cells[i]
        let speed = -Vector2{cell.y, cell.z}.dot(offshore) / Math.max(cell.x, 0.018)
        return {.bed[i] + cell.x, cell.x, speed}
    }
}
