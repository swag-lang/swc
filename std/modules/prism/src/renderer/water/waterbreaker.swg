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

private struct WaterBreakerImpact
{
    offset, height, plunge: f32
}

impl WaterBreaker
{
    // Interpolates two poses of the same crest, including the heights of its fitted sections.
    // A calm endpoint fades the other pose at its own position. Fractions zero and one
    // return the endpoints exactly. Fails if a pose is invalid or the fraction is outside [0, 1].
    func interpolate(previous, current: WaterBreaker, fraction: f64)->WaterBreaker fail
    {
        try previous.validate()
        try current.validate()
        if not (fraction >= 0 and fraction <= 1)
        {
            fail Errors.BadParameterError{"breaker interpolation needs a fraction from 0 to 1"}
        }

        if fraction == 0
        {
            return previous
        }

        if fraction == 1
        {
            return current
        }

        let blend = cast(f32, fraction)
        let height = Math.lerp(previous.height, current.height, blend)
        if previous.height == 0 or current.height == 0
        {
            var pose = previous.height > 0 ? previous : current
            pose.height = height
            return pose
        }

        let before = previous.offshore.normalized()
        let after  = current.offshore.normalized()
        let axis   = Vector2.lerp(before, after, blend)
        let offshore = axis.lengthSquared() >= 1e-8 ? axis.normalized() : (blend < 0.5 ? before : after)
        var pose = WaterBreaker{center: Vector2.lerp(previous.center, current.center, blend), offshore: offshore,
                                 halfWidth: Math.lerp(previous.halfWidth, current.halfWidth, blend),
                                 elevation: Math.lerp(previous.elevation, current.elevation, blend), height: height,
                                 speed: Math.lerp(previous.speed, current.speed, blend),
                                 plunge: Math.lerp(previous.plunge, current.plunge, blend)}
        for ref section, i in pose.sections
        {
            let a = previous.sections[i]
            let b = current.sections[i]
            let crest = Math.lerp(previous.height * (1 + a.y), current.height * (1 + b.y), blend)
            deref section = {Math.lerp(a.x, b.x, blend), crest / height - 1, Math.lerp(a.z, b.z, blend)}
        }

        return pose
    }
}

internal impl WaterBreaker
{
    private mtd const impact(section: Vector3)->WaterBreakerImpact
    {
        let height = .height * (1 + section.y)
        return {section.x - height * 0.76, height, Math.smoothstep(0.28, 0.71, .plunge + section.z)}
    }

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
            let local  = crest.impact(section)
            let radius = Math.max(.desc.cellSize * 1.1, local.height * 1.17)
            let rate   = 1 - Math.exp(-seconds * (9 * local.plunge))
            impact[i]        = {local.offset, radius, rate}
            maximumRate      = Math.max(maximumRate, rate)
            reachAcrossFront = Math.max(reachAcrossFront, Math.abs(local.offset) + radius)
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

// Samples airborne spray where a breaking wave hits the underlying water.
//
// Keep one emitter per reach and call it once per simulation step. The output
// can feed either [[Prism.ParticleSystem]] or [[Prism.GpuParticleSystem]].
#[Swag.Opaque]
struct WaterSprayEmitter
{
    rng:       Random.Generator
    remainder: f64
}

impl WaterSprayEmitter
{
    // Creates a deterministic emitter for the given seed.
    func create(seed: u32)->WaterSprayEmitter
    {
        var emitter: WaterSprayEmitter
        emitter.rng.seedU32(seed)
        return emitter
    }

    // Writes airborne droplets into caller-owned storage and returns the filled prefix.
    //
    // Pass the latest crest and the elapsed simulation time in seconds. Emission beyond
    // storage capacity is dropped. Fails for an uninitialized grid, an invalid crest or
    // a nonfinite or negative duration.
    mtd spawn(water: *const ShallowWater, crest: WaterBreaker, seconds: f32, storage: [..] ParticleSpawn)->[..] const ParticleSpawn fail
    {
        try crest.validate()
        if not (seconds >= 0 and Math.isFinite(seconds)) or water.cells.isEmpty()
        {
            fail Errors.BadParameterError{"breaker spray needs an initialized grid and a finite nonnegative duration"}
        }

        if crest.height <= 0.016 or seconds == 0 or not storage.count
        {
            return []
        }

        const Sections = WaterBreakerSectionCount
        const Gravity  = 9.80665_f32
        let offshore = crest.offshore.normalized()
        let across   = Vector2{-offshore.y, offshore.x}
        let spacing  = (2.0_f32 / (Sections - 1)) * crest.halfWidth
        var cumulative: [Sections] f64
        var total    = 0.0_f64
        for section, i in crest.sections
        {
            let local   = crest.impact(section)
            let lateral = 2.0_f32 * cast(f32, i) / (Sections - 1) - 1
            let point   = crest.center + across * (lateral * crest.halfWidth) + offshore * local.offset
            let depth   = water.breakerSample(point, offshore).y
            let taper   = 1 - Math.smoothstep(0.35, 1.0, Math.abs(lateral))
            let wet     = Math.smoothstep(0.018, 0.10, depth)

            // Weight by impact intensity and integrate along the length of the wet crest.
            total         += cast(f64, taper * wet * local.plunge) * local.height * local.height
            cumulative[i] = total
        }

        if total <= 0
        {
            return []
        }

        let rate       = Math.min(2800.0_f64, 2800.0_f64 * total * spacing * (0.25 + 0.60 * crest.speed))
        let integrated = .remainder + rate * seconds
        let whole      = Math.floor(integrated)
        .remainder = integrated - whole
        let count   = cast(u64, Math.min(whole, cast(f64, storage.count)))
        var written = 0_u64
        for _ in count
        {
            let choice  = cast(f64, .rng.nextF32()) * total
            var section = 0_u64
            while choice >= cumulative[section]
            {
                section += 1
            }

            // Follow the curved impact line between fit samples. The end samples have zero weight.
            let at       = cast(f32, section) + (.rng.nextF32() - 0.5)
            let first    = cast(u64, Math.floor(at))
            let fraction = Math.smoothstep(0.0, 1.0, at - cast(f32, first))
            let local    = crest.impact(Vector3.lerp(crest.sections[first], crest.sections[first + 1], fraction))
            let lateral  = at * (2.0_f32 / (Sections - 1)) - 1
            let splash   = local.height * 0.32 * (.rng.nextF32() - 0.5)
            let point    = crest.center + across * (lateral * crest.halfWidth) + offshore * (local.offset + splash)
            let surface  = water.breakerSample(point, offshore)
            if surface.y <= 0.018 or local.plunge <= 0
            {
                continue
            }

            let fall    = Math.sqrt(Gravity * local.height)
            let up      = fall * (0.56 + 1.60 * .rng.nextF32())
            let forward = Math.max(surface.z, 0) * 0.42 + fall * (0.15 + 0.65 * .rng.nextF32())
            let motion  = -offshore * forward + across * (fall * (.rng.nextF32() - 0.5))

            // A few low-opacity sprites represent clusters of unresolved droplets.
            // Keep the larger ballistic drops distinct as the spray disperses.
            let aerosol  = .rng.nextF32() < 0.22
            let grain    = .rng.nextF32()
            let radius   = aerosol ? 0.020 + 0.016 * grain : 0.003 + 0.014 * grain * grain
            let opacity  = aerosol ? 0.07 + 0.10 * grain : 0.55 + 0.31 * grain
            let lifetime = Math.clamp(2 * up / Gravity + 0.04, 0.12, aerosol ? 0.36 : 0.64)
            storage[written] = {
                sprite: {position: {point.x, surface.x + radius + 0.016, point.y}, radius: radius,
                         color: {0.83, 0.90, 0.96, opacity}, softDistance: 0.02 + radius * 2},
                velocity: {motion.x, up, motion.y}, lifetime: lifetime, radiusScale: aerosol ? 1.7 : 1.07}
            written += 1
        }

        return storage[0 until written]
    }
}
