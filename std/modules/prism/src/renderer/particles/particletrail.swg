#global public

using Core, Core.Math

// Describes a cross section of a camera-facing particle ribbon.
struct ParticleTrailPoint
{
    public
    {
        position: Vector3                    // Center in render-world meters.
        radius:   f32     = 0.05             // Ribbon half-width in meters, positive.
        color:    Vector4 = {1, 1, 1, 1}      // Linear RGB albedo and opacity, each in [0, 1].
    }
}

internal impl ParticleTrailPoint
{
    mtd const isValid()->bool
    {
        return ParticleSprite{position: .position, radius: .radius, color: .color}.isValid()
    }
}

// Describes one ribbon to draw from an ordered slice of points.
struct ParticleTrailStrip
{
    public
    {
        points:       [..] const ParticleTrailPoint = []  // Points from the tail to the head, borrowed for the draw.
        emission:     f32                                 // Emitted linear radiance as a multiplier of the albedo.
        softDistance: f32                                 // Meters over which intersections with opaque surfaces fade.
    }
}

internal impl ParticleTrailStrip
{
    const MaxPoints = 1024_u32
    const MaxPointsPerView = 16384_u32

    func validateAll(strips: [..] const ParticleTrailStrip) fail
    {
        var points = 0_u64
        if strips.count > MaxPointsPerView
        {
            fail Errors.BadParameterError{"too many particle trails in this view"}
        }

        for ref strip in strips
        {
            if strip.points.count > MaxPoints or strip.points.count > MaxPointsPerView - points
            {
                fail Errors.BadParameterError{"particle trails accept 1024 points per strip and 16384 points per view"}
            }

            points += strip.points.count
            if not validAppearance(strip.emission, strip.softDistance)
            {
                fail Errors.BadParameterError{"particle trail emission and fade distance must be finite and nonnegative"}
            }

            for ref point in strip.points where not point.isValid()
            {
                fail Errors.BadParameterError{"a particle trail point needs a finite position, positive radius, and valid color"}
            }
        }
    }

    func validAppearance(emission, softDistance: f32)->bool
    {
        return Math.isFinite(emission) and emission >= 0 and Math.isFinite(softDistance) and softDistance >= 0
    }
}

// Controls the history and appearance of a [[Prism.ParticleTrail]].
struct ParticleTrailSettings
{
    public
    {
        capacity:       u32 = 96     // Maximum number of points, from 2 to 1024.
        lifetime:       f32 = 0.5    // Time for each point to fade out, in seconds, positive.
        spacing:        f32 = 0.03   // Minimum distance between stored points on straight runs, in meters, positive.
        tailWidthScale: f32 = 0.15   // Width multiplier at the oldest age, from 0 to 1.
        emission:       f32          // Emitted linear radiance as a multiplier of the albedo.
        softDistance:   f32          // Meters over which intersections with opaque surfaces fade.
    }
}

private struct ParticleTrailSample
{
    point: ParticleTrailPoint
    time:  f64
}

// Owns the sampled path of one moving particle or emitter.
//
// Advance it with the simulation time and the current position. Several views may draw the same
// path. The path tapers and fades with age. The oldest points are discarded at capacity.
#[Swag.Opaque, Swag.NoCopy]
struct ParticleTrail
{
    private
    {
        settings:    ParticleTrailSettings
        time:        f64
        samples:     Array!{ParticleTrailSample}
        first:       u32
        count:       u32
        pending:     ParticleTrailSample
        hasPending:  bool
        drawn:       Array!{ParticleTrailPoint}
    }
}

impl ParticleTrail
{
    // Creates an empty trail. Fails if any setting is outside its documented range.
    func create(settings: ParticleTrailSettings = {})->ParticleTrail fail
    {
        if settings.capacity < 2 or settings.capacity > ParticleTrailStrip.MaxPoints or
           not Math.isFinite(settings.lifetime) or settings.lifetime <= 0 or
           not Math.isFinite(settings.spacing) or settings.spacing <= 0 or
           not (settings.tailWidthScale >= 0 and settings.tailWidthScale <= 1) or
           not ParticleTrailStrip.validAppearance(settings.emission, settings.softDistance)
        {
            fail Errors.BadParameterError{"a particle trail needs valid capacity, lifetime, spacing, taper, and appearance"}
        }

        var result = ParticleTrail{settings: settings}
        result.samples.resize(settings.capacity)
        result.drawn.reserve(settings.capacity)
        return #move result
    }

    // Ages the history and optionally samples an updated head.
    //
    // Omit `head` to let a trail fade after motion stops. The newest point follows the head between
    // stored samples. Significant bends also retain the preceding head as a sample.
    // Call [[Prism.ParticleTrail.clear]] before resuming at a disconnected position.
    // Fails without changing the trail for an invalid point, invalid time step or uncreated trail.
    mtd advance(seconds: f32, head: ParticleTrailPoint) fail
    {
        try .advanceWith(seconds, ref head)
    }

    mtd advance(seconds: f32) fail
    {
        try .advanceWith(seconds, null)
    }

    private mtd advanceWith(seconds: f32, head: maybe *const ParticleTrailPoint) fail
    {
        if .samples.isEmpty() or not Math.isFinite(seconds) or seconds < 0
        {
            fail Errors.BadParameterError{"a created particle trail needs a finite, nonnegative time step"}
        }

        if let point = head
        {
            if not point.isValid()
            {
                fail Errors.BadParameterError{"a particle trail point needs a finite position, positive radius, and valid color"}
            }
        }

        .time += cast(f64, seconds)
        let cutoff = .time - .settings.lifetime
        while .count and .samples[.first].time <= cutoff
        {
            .first = (.first + 1) % .settings.capacity
            .count -= 1
        }

        if .hasPending and .pending.time <= cutoff
        {
            .hasPending = false
        }

        if let point = head
        {
            .sample(deref point)
        }

        .drawn.clear()
        let skip = .hasPending and .count == .settings.capacity ? 1_u32 : 0_u32
        for i in skip until .count
        {
            .drawn.add(.aged(.samples[(.first + i) % .settings.capacity]))
        }

        if .hasPending
        {
            .drawn.add(.aged(.pending))
        }
    }

    private mtd sample(point: ParticleTrailPoint)
    {
        let sample = ParticleTrailSample{point, .time}
        if .count
        {
            var last = (.first + .count - 1) % .settings.capacity
            if .hasPending and .keepsTurn(.samples[last].point.position, point.position)
            {
                .appendSample(.pending)
                last = (last + 1) % .settings.capacity
            }

            .hasPending = false
            let distance = (point.position - .samples[last].point.position).length()
            if distance < .settings.spacing
            {
                if distance == 0
                {
                    .samples[last] = sample
                }
                else
                {
                    .pending = sample
                    .hasPending = true
                }

                return
            }
        }

        .hasPending = false
        .appendSample(sample)
    }

    // Keep an observed corner where replacing the pending point would straighten a visible
    // bend. Require motion on both sides to avoid consuming history on a stationary head.
    private mtd const keepsTurn(last, head: Vector3)->bool
    {
        let corner         = .pending.point
        let incoming       = corner.position - last
        let outgoing       = head - corner.position
        let incomingSquare = incoming.lengthSquared()
        let outgoingSquare = outgoing.lengthSquared()
        let tolerance      = Math.max(.settings.spacing * 0.125, corner.radius * 0.5)
        let limit          = tolerance * tolerance
        if incomingSquare <= limit or outgoingSquare <= limit * (1.0_f32 / 64)
        {
            return false
        }

        let along       = incoming.dot(outgoing)
        let lengths     = incomingSquare * outgoingSquare
        let alongSquare = along * along

        // Save sharp corners as soon as the head leaves them. For a shallower turn,
        // compare the pending point's perpendicular distance to the replacement chord.
        if along <= 0 or 4 * alongSquare <= lengths
        {
            return true
        }

        let chordSquare = incomingSquare + 2 * along + outgoingSquare
        return lengths - alongSquare > limit * chordSquare
    }

    private mtd appendSample(sample: ParticleTrailSample)
    {
        .samples[(.first + .count) % .settings.capacity] = sample
        if .count == .settings.capacity
        {
            .first = (.first + 1) % .settings.capacity
        }
        else
        {
            .count += 1
        }
    }

    private mtd const aged(sample: ParticleTrailSample)->ParticleTrailPoint
    {
        let fresh = 1 - cast(f32, (.time - sample.time) / .settings.lifetime)
        var point = sample.point
        point.color.w *= fresh
        let radius = point.radius * Math.lerp(.settings.tailWidthScale, 1, fresh)
        if radius > 0
        {
            point.radius = radius
        }
        return point
    }

    // Returns a ribbon whose points are borrowed until the next mutation of this trail.
    mtd const strip()->ParticleTrailStrip => {.drawn.toSlice(), .settings.emission, .settings.softDistance}

    // Removes all points and retains the allocated history for reuse.
    mtd clear()
    {
        .first = 0
        .count = 0
        .time  = 0
        .hasPending = false
        .drawn.clear()
    }

    // Registers the point-count and clear commands for one live trail.
    //
    // Keep the trail at this address until the target is removed from the catalog. Invoke commands
    // between steps. See [[Core.Commands.Catalog.add]] for registration errors.
    mtd registerCommands(catalog: *Commands.Catalog, target, label: string) fail
        where ends catalog
    {
        let bindings: [2] Commands.Binding = [
            {spec: {name: "prism.particleTrail.count", title: "Count trail points",
                    description: "Reports the number of drawable points held by this trail"},
             invoke: func|trail = me|(name, arguments, receive) fail
             {
                 try noTrailArguments(name, arguments)
                 if receive
                 {
                     try receive(trail.strip().points.count)
                 }
             }},
            {spec: {name: "prism.particleTrail.clear", title: "Clear trail",
                    description: "Discards the sampled path so the next point starts a new ribbon"},
             invoke: func|trail = me|(name, arguments, _) fail
             {
                 try noTrailArguments(name, arguments)
                 trail.clear()
             }}]
        try catalog.add(target, label, bindings)
    }

    private func noTrailArguments(name: string, arguments: [..] const string) fail
    {
        if arguments.count
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("Command [[%]] takes no arguments", name))}
        }
    }
}
