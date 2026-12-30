#global public

using Core, Core.Math

// Describes a camera-facing particle in render-world coordinates.
struct ParticleSprite
{
    public
    {
        position:     Vector3           // Center in meters, in the same space as the camera.
        radius:       f32     = 0.1     // Radius in meters, positive.
        color:        Vector4 = {1, 1, 1, 1}     // Linear RGB albedo and opacity, each in [0, 1].
        emission:     f32               // Emitted linear radiance as a multiplier of the albedo.
        softDistance: f32               // Meters over which intersections with opaque surfaces fade, or zero to disable.
    }
}

internal impl ParticleSprite
{
    const MaxPerView = 65536_u32

    mtd const isValid()->bool
    {
        return Math.isFinite(.position.x) and
               Math.isFinite(.position.y) and
               Math.isFinite(.position.z) and
               Math.isFinite(.radius) and
               .radius > 0 and
               .color.x >= 0 and
               .color.x <= 1 and
               .color.y >= 0 and
               .color.y <= 1 and
               .color.z >= 0 and
               .color.z <= 1 and
               .color.w >= 0 and
               .color.w <= 1 and
               Math.isFinite(.emission) and
               .emission >= 0 and
               Math.isFinite(.softDistance) and
               .softDistance >= 0
    }

    func validateAll(sprites: [..] const ParticleSprite) fail
    {
        if sprites.count > MaxPerView
        {
            fail Errors.BadParameterError{"a view accepts at most 65536 particle sprites"}
        }

        for ref sprite in sprites where not sprite.isValid()
        {
            fail Errors.BadParameterError{"a particle sprite needs a finite position, positive radius, and valid color, emission, and fade distance"}
        }
    }
}

// Defines one sprite emitted by a [[Prism.ParticleSystem]] or [[Prism.GpuParticleSystem]].
struct ParticleSpawn
{
    public
    {
        sprite:      ParticleSprite     // Initial appearance and position.
        velocity:    Vector3            // Initial velocity in meters per second.
        lifetime:    f32 = 1            // Lifetime in seconds, positive.
        radiusScale: f32 = 1            // Final radius divided by the initial radius, positive.
    }
}

internal impl ParticleSpawn
{
    mtd const finalRadius()->f32 fail
    {
        let finalRadius = .sprite.radius * .radiusScale
        if not .sprite.isValid() or
           not Math.isFinite(.lifetime) or
           .lifetime <= 0 or
           not Math.isFinite(finalRadius) or
           finalRadius <= 0 or
           not Math.isFinite(.velocity.x) or
           not Math.isFinite(.velocity.y) or
           not Math.isFinite(.velocity.z)
        {
            fail Errors.BadParameterError{"a particle spawn needs a valid sprite, finite velocity, positive lifetime, and positive final radius"}
        }
        return finalRadius
    }
}

// Describes a spherical contribution to the view's volumetric medium.
struct ParticleVolume
{
    public
    {
        position:   Vector3       // Center in meters, in the same space as the camera.
        radius:     f32 = 0.5     // Outer radius in meters, positive.
        density:    f32 = 1       // Extinction per meter at the center, before noise.
        emission:   Vector3       // Linear RGB radiance emitted per meter at the center.
        turbulence: f32 = 0.5     // Strength of the particle-local density noise, from zero to one.
        noiseScale: f32 = 1       // Detail frequency relative to the puff radius, from 0.25 to 8.
        noiseSeed:  u32           // Selects a stable noise pattern for this puff.
    }
}

internal impl ParticleVolume
{
    const MaxVisible = 16_u32

    mtd const isValid()->bool
    {
        return Math.isFinite(.position.x) and
               Math.isFinite(.position.y) and
               Math.isFinite(.position.z) and
               Math.isFinite(.radius) and
               .radius > 0 and
               Math.isFinite(1 / .radius) and
               Math.isFinite(.density) and
               .density >= 0 and
               Math.isFinite(.emission.x) and
               Math.isFinite(.emission.y) and
               Math.isFinite(.emission.z) and
               .emission.x >= 0 and
               .emission.y >= 0 and
               .emission.z >= 0 and
               .turbulence >= 0 and
               .turbulence <= 1 and
               .noiseScale >= 0.25 and
               .noiseScale <= 8
    }

    func validateAll(volumes: [..] const ParticleVolume) fail
    {
        if volumes.count > ParticleSprite.MaxPerView
        {
            fail Errors.BadParameterError{"a view accepts at most 65536 particle volume candidates"}
        }

        for ref volume in volumes where not volume.isValid()
        {
            fail Errors.BadParameterError{"a particle volume needs a finite position, positive radius, and valid density, emission, and turbulence"}
        }
    }
}

// Defines one release of a volume into a [[Prism.ParticleSystem]].
struct ParticleVolumeSpawn
{
    public
    {
        volume:      ParticleVolume     // Initial optical properties and position.
        velocity:    Vector3            // Initial velocity in meters per second.
        lifetime:    f32 = 1            // Lifetime in seconds, positive.
        radiusScale: f32 = 1            // Final radius divided by the initial radius, positive.
    }
}

private struct ParticleMotion
{
    velocity:    Vector3
    age:         f32
    lifetime:    f32
    firstRadius: f32
    lastRadius:  f32
}

private struct ParticleSpriteSpan
{
    start, end:   ParticleSprite
    visibleUntil: f64
}

// Owns a bounded batch of CPU-simulated sprites and volumes that may be rendered in multiple views.
#[Swag.Opaque, Swag.NoCopy]
struct ParticleSystem
{
    private
    {
        capacity:      u32
        liveSprites:   Array!{ParticleSprite}
        motion:        Array!{ParticleMotion}
        liveVolumes:   Array!{ParticleVolume}
        volumeMotion:  Array!{ParticleMotion}
        spriteSpans:   Array!{ParticleSpriteSpan}
        hasSpriteStep: bool
    }
}

impl ParticleSystem
{
    // Creates an empty system with room for at most `capacity` live particles.
    //
    // Fails when the capacity is zero or exceeds 65,536.
    func create(capacity: u32)->ParticleSystem fail
    {
        if not capacity or capacity > ParticleSprite.MaxPerView
        {
            fail Errors.BadParameterError{"a particle system needs a capacity between 1 and 65536"}
        }

        return {capacity: capacity}
    }

    // Adds a particle and returns false if the system is at capacity.
    //
    // Fails for a nonfinite velocity, an invalid sprite, or a nonpositive, nonfinite lifetime or final radius.
    mtd emit(spawn: ParticleSpawn)->bool fail
    {
        let finalRadius = try spawn.finalRadius()

        if .liveSprites.count + .liveVolumes.count == .capacity
        {
            return false
        }

        .liveSprites.add(spawn.sprite)
        .motion.add({velocity: spawn.velocity, lifetime: spawn.lifetime, firstRadius: spawn.sprite.radius,
                     lastRadius: finalRadius})
        return true
    }

    // Adds a volumetric particle and returns false if the system is at its shared capacity.
    //
    // Fails for an invalid volume, nonfinite velocity, or nonpositive, nonfinite lifetime or final radius.
    mtd emitVolume(spawn: ParticleVolumeSpawn)->bool fail
    {
        let finalRadius = spawn.volume.radius * spawn.radiusScale
        if not spawn.volume.isValid() or
           not Math.isFinite(spawn.lifetime) or
           spawn.lifetime <= 0 or
           not Math.isFinite(finalRadius) or
           finalRadius <= 0 or
           not Math.isFinite(1 / finalRadius) or
           not Math.isFinite(spawn.velocity.x) or
           not Math.isFinite(spawn.velocity.y) or
           not Math.isFinite(spawn.velocity.z)
        {
            fail Errors.BadParameterError{"a volume spawn needs a valid medium, finite velocity, positive lifetime, and positive final radius"}
        }

        if .liveSprites.count + .liveVolumes.count == .capacity
        {
            return false
        }

        .liveVolumes.add(spawn.volume)
        .volumeMotion.add({velocity: spawn.velocity, lifetime: spawn.lifetime, firstRadius: spawn.volume.radius, lastRadius: finalRadius})
        return true
    }

    // Advances ages and positions, removes expired sprites, and updates their radius and opacity.
    //
    // Call once per simulation step. `wind` is sampled at the beginning of the step in
    // render-world coordinates. `drag` is the response to air velocity per second.
    // `acceleration` is in meters per second squared. Fails for nonfinite inputs, a
    // negative time step, or a negative drag. A zero time step leaves particles unchanged.
    mtd advance(seconds: f32, wind: WindSample, drag: f32, acceleration: Vector3)->void fail
        => try .advanceStep!{false}(seconds, wind, drag, acceleration)

    // Advances particles as in [[Prism.ParticleSystem.advance]] and records the last positive
    // step of sprite motion for [[Prism.ParticleSystem.sampleSprites]]. Volumes advance normally.
    mtd advanceInterpolated(seconds: f32, wind: WindSample, drag: f32, acceleration: Vector3)->void fail
        => try .advanceStep!{true}(seconds, wind, drag, acceleration)

    private mtd advanceStep!{TrackSprites: bool}(seconds: f32, wind: WindSample, drag: f32, acceleration: Vector3) fail
    {
        try validateParticleStep(seconds, drag, acceleration)

        if seconds == 0
        {
            return
        }

        .hasSpriteStep = TrackSprites
        .spriteSpans.clear()
        advanceParticles!{TrackSprites, ParticleSprite}(ref .liveSprites, ref .motion, seconds, wind, drag, acceleration, ref .spriteSpans)
        advanceParticles!{false, ParticleVolume}(ref .liveVolumes, ref .volumeMotion, seconds, wind, drag, acceleration, ref .spriteSpans)
    }

    private func advanceParticles!{Track: bool, T}(values: *Array!{T}, states: *Array!{ParticleMotion}, seconds: f32,
                                                  wind: WindSample, drag: f32, acceleration: Vector3, spans: *Array!{ParticleSpriteSpan})
    {
        var live = 0_u64
        let dragStep = Math.min(drag * seconds, 1)
        for current, index in values
        {
            var particle: T = current
            var motion      = states[index]
            let remaining   = motion.lifetime - motion.age
            motion.age += seconds
            let expired = motion.age >= motion.lifetime
            var duration = seconds
            var response = dragStep
            if expired
            {
                #static if Track
                {
                    duration   = remaining
                    response   = Math.min(drag * duration, 1)
                    motion.age = motion.lifetime
                }
                else
                {
                    continue
                }
            }

            let fade = (motion.lifetime - motion.age) / remaining
            motion.velocity += acceleration * duration
            if response > 0
            {
                motion.velocity += (wind.sample(particle.position) - motion.velocity) * response
            }

            particle.position += motion.velocity * duration
            particle.radius   = Math.lerp(motion.firstRadius, motion.lastRadius, motion.age / motion.lifetime)
            #static if T == ParticleSprite
            {
                particle.color.w *= fade
            }
            else
            {
                particle.density  *= fade
                particle.emission *= fade
            }

            let valid = particle.isValid()
            #static if Track
            {
                let initial: ParticleSprite = current
                var end = valid ? particle : initial
                if not valid
                {
                    end.color.w = 0
                }

                spans.add(ParticleSpriteSpan{initial, end, Math.min(cast(f64, duration) / seconds, 1)})
            }

            if expired or not valid
            {
                continue
            }

            values[live] = particle
            states[live] = motion
            live         += 1
        }

        values.truncate(live)
        states.truncate(live)
    }

    // Writes the sprite state at `fraction` of the last recorded step into caller-owned `output`.
    // Zero is the start, one is the live state. Sprites emitted at the end appear at one.
    // Expiring sprites remain visible until their lifetime elapses within the step.
    // With no recorded step, writes the live state. Fails without changing `output` for an
    // invalid fraction. Sampling never changes the simulation.
    mtd const sampleSprites(fraction: f64, output: *Array!{ParticleSprite}) fail
    {
        if not (fraction >= 0 and fraction <= 1)
        {
            fail Errors.BadParameterError{"sprite interpolation needs a fraction from 0 to 1"}
        }

        output.clear()
        if not .hasSpriteStep or fraction == 1
        {
            output.add(.liveSprites.toSlice())
            return
        }

        for ref span in .spriteSpans where fraction < span.visibleUntil
        {
            let blend = cast(f32, fraction / span.visibleUntil)
            var sprite = span.start
            sprite.position = sprite.position * (1 - blend) + span.end.position * blend
            sprite.radius   = Math.lerp(sprite.radius, span.end.radius, blend)
            sprite.color.w  = Math.lerp(sprite.color.w, span.end.color.w, blend)
            output.add(sprite)
        }
    }

    // Returns the live sprites, borrowed until the next mutation of this system.
    mtd const sprites()->[..] const ParticleSprite => .liveSprites.toSlice()

    // Returns the live volumes, borrowed until the next mutation of this system.
    mtd const volumes()->[..] const ParticleVolume => .liveVolumes.toSlice()

    // Removes every live particle and keeps the storage available for later emissions.
    mtd clear()
    {
        .liveSprites.clear()
        .motion.clear()
        .liveVolumes.clear()
        .volumeMotion.clear()
        .spriteSpans.clear()
        .hasSpriteStep = false
    }
}

internal func validateParticleStep(seconds, drag: f32, acceleration: Vector3) fail
{
    if not Math.isFinite(seconds) or
       seconds < 0 or
       not Math.isFinite(drag) or
       drag < 0 or
       not Math.isFinite(acceleration.x) or
       not Math.isFinite(acceleration.y) or
       not Math.isFinite(acceleration.z)
    {
        fail Errors.BadParameterError{"particle simulation needs finite acceleration and nonnegative finite time and drag"}
    }
}
