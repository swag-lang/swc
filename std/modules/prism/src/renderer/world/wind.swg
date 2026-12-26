#global public

using Core, Core.Math

// A world-space velocity field shared by vegetation, grooms and other effects.
// Time is supplied by the caller so simulations and replays can sample the same field.
struct WindField
{
    public
    {
        velocity:       Vector3      // Mean world-space air velocity in meters per second.
        gustSpeed:      f32          // Largest longitudinal departure from the mean speed, in meters per second.
        gustPeriod:     f32 = 6      // Time in seconds for the main gust wave to repeat at a fixed point.
        gustWavelength: f32 = 24     // Meters between the main gust crests along the mean direction.
    }
}

// A wind field prepared for positions relative to a supplied origin and one simulation time.
//
// Use its four Vector4 values as a shader buffer record. The shader declarations returned by
// [[Prism.WindSample.shaderSource]] use the same order and size.
struct WindSample
{
    internal
    {
        mean:      Vector4
        direction: Vector4
        along:     Vector4
        across:    Vector4
    }
}

#assert(#sizeof(WindSample) == 64)

impl WindSample
{
    // Returns air velocity in meters per second at a position relative to the prepared origin.
    mtd const sample(position: Vector3)->Vector3
    {
        let mean = Vector3{.mean.x, .mean.y, .mean.z}
        if .mean.w == 0
        {
            return mean
        }

        let along  = .along.dot({position.x, position.y, position.z, 1})
        let across = .across.dot({position.x, position.y, position.z, 1})
        let pulse  = 0.73 * Math.sin(along) + 0.27 * Math.sin(along * 2 + across + 0.7)
        let eddy   = 0.24 * Math.sin(along * 2 - across - 0.65)
        return mean + .mean.w * (Vector3{.direction.x, .direction.y, .direction.z} * pulse +
                                 Vector3{-.direction.z, 0, .direction.x} * eddy)
    }

    // Returns the shader declaration and sampler supported by the selected shader language.
    //
    // In GLSL the entry is `sampleWind(WindSample, vec3)`. In Swag it is
    // `Shading.sampleWind(Shading.WindSample, #simd [3] f32)`.
    func shaderSource(language: ShaderLanguage)->[..] const u8
        => language == .Swag ? #include("../shaders/windfield.swg") : #include("../shaders/windfield.glsl")
}

impl WindField
{
    // Samples the air velocity in meters per second at an absolute world position and time.
    // A nonzero gust needs a nonzero mean direction. Invalid settings or non-finite inputs fail.
    mtd const sample(worldPosition: Vector3, seconds: f64)->Vector3 fail
        => try .sample(worldPosition.x, worldPosition.y, worldPosition.z, seconds)

    // Samples the same field with double-precision coordinates for large worlds.
    mtd const sample(x, y, z, seconds: f64)->Vector3 fail
    {
        if not .isValid() or
           not Math.isFinite(x) or
           not Math.isFinite(y) or
           not Math.isFinite(z) or
           not Math.isFinite(seconds)
        {
            fail Errors.BadParameterError{"Wind sampling needs finite inputs and valid gust settings"}
        }

        return .sampleFinite(x, y, z, seconds)
    }

    // Prepares a sample for shaders that use positions relative to a double-precision origin.
    //
    // Supply the simulation time in seconds. Invalid settings or non-finite inputs fail, as
    // in [[Prism.WindField.sample]]. Share the sample across consumers of the same frame.
    mtd const prepareSample(x, y, z, seconds: f64)->WindSample fail
    {
        if not .isValid() or
           not Math.isFinite(x) or
           not Math.isFinite(y) or
           not Math.isFinite(z) or
           not Math.isFinite(seconds)
        {
            fail Errors.BadParameterError{"Wind sampling needs finite inputs and valid gust settings"}
        }

        return .prepareSampleFinite(x, y, z, seconds)
    }
}

internal impl WindField
{
    mtd const isValid()->bool
    {
        let square = .velocity.lengthSquared()
        let peak   = Math.sqrt(square) + .gustSpeed * 1.25
        return Math.isFinite(peak * peak) and
               .velocity.isFinite() and
               Math.isFinite(square) and
               Math.isFinite(.gustSpeed) and
               .gustSpeed >= 0 and
               (.gustSpeed == 0 or square > 0) and
               Math.isFinite(.gustPeriod) and
               .gustPeriod > 0 and
               Math.isFinite(.gustWavelength) and
               .gustWavelength > 0
    }

    mtd const sampleFinite(x, y, z, seconds: f64)->Vector3
    {
        let prepared = .prepareSampleFinite(x, y, z, seconds)
        return prepared.sample({})
    }

    mtd const prepareSampleFinite(x, y, z, seconds: f64)->WindSample
    {
        let gust   = .gustSpeed
        var result = WindSample{mean: {.velocity.x, .velocity.y, .velocity.z, gust}}
        result.direction.w = cast(f32, cycles(seconds * 3.2) * Math.ConstF64.TwoPi)
        if gust == 0
        {
            return result
        }

        let direction = .velocity.normalized()
        let across    = Vector3{-direction.z, 0, direction.x}
        let along     = (x * direction.x + y * direction.y + z * direction.z) / .gustWavelength
        let lateral   = (x * across.x + z * across.z) / (.gustWavelength * 1.7_f64)
        let elapsed   = seconds / .gustPeriod
        let spatial   = cast(f32, Math.min(Math.ConstF64.TwoPi / .gustWavelength, 1e15_f64))
        let phase     = cast(f32, (cycles(along) - cycles(elapsed)) * Math.ConstF64.TwoPi)
        let sidePhase = cast(f32, cycles(lateral) * Math.ConstF64.TwoPi)
        let wave      = direction * spatial
        let crossWave = across * (spatial / 1.7)
        result.direction.x = direction.x
        result.direction.y = direction.y
        result.direction.z = direction.z
        result.along       = {wave.x, wave.y, wave.z, phase}
        result.across      = {crossWave.x, 0, crossWave.z, sidePhase}
        return result
    }

    private func cycles(value: f64)->f64 => Math.isFinite(value) ? value - Math.floor(value) : 0
}

impl RenderWorld
{
    // Replaces the world's wind field between frames. Invalid settings leave the field unchanged.
    mtd setWind(field: WindField) fail
    {
        if not field.isValid()
        {
            fail Errors.BadParameterError{"The wind needs finite velocity and gust settings with positive scales"}
        }

        if Memory.bytesEqual(ref .windField, ref field)
        {
            return
        }

        let wasActive = .hasWind()
        .windField    = field
        .windRevision += 1
        let isActive = .hasWind()
        if wasActive or isActive
        {
            .depthRevision += 1
        }

        if wasActive != isActive
        {
            for mesh, slot in .meshes where mesh != NoMesh and .windReach(slot) > 0
            {
                .logChange(cast(u32, slot))
            }

            .notePlacementChange()
        }
    }

    // Sets the simulation time, in seconds, at which the renderer samples the wind.
    // Time may move backwards for a replay. Non-finite times leave the world unchanged.
    mtd setWindTime(seconds: f64) fail
    {
        if not Math.isFinite(seconds)
        {
            fail Errors.BadParameterError{"Wind time needs a finite value"}
        }

        if .windSeconds != seconds
        {
            .windSeconds  = seconds
            .windRevision += 1
            if .hasWind()
            {
                .depthRevision += 1
            }
        }
    }

    // Returns the shader sample for positions in this world's current render coordinates.
    // A streamed grid updates the sample origin when it rebases.
    mtd const windSample()->WindSample
        => .windField.prepareSampleFinite(.windOriginX, 0, .windOriginZ, .windSeconds)

    // Sets the vertex response for instances of a catalog mesh.
    //
    // The deformation is anchored at the mesh's lowest Y. Both peak offsets are in mesh
    // units and zero disables rendering wind for that band. Non-finite or negative offsets,
    // a sum too large for a finite bound, or an unknown mesh leave the world unchanged.
    mtd setMeshWind(mesh: u32, response: MeshWind) fail
    {
        if mesh >= .meshBoxes.count or not response.isValid()
        {
            fail Errors.BadParameterError{"Mesh wind needs a catalog mesh and finite nonnegative offsets"}
        }

        if not .applyMeshWind(mesh, response)
        {
            return
        }

        for placed, slot in .meshes where placed == mesh
        {
            .boxes[slot] = .windBox(.localBoxes[slot], slot).transformed(.transforms[slot])
            .logChange(cast(u32, slot))
        }

        .notePlacementChange()
        if not .windField.velocity.isZero()
        {
            .depthRevision += 1
        }
    }

    // Returns the two peak offsets configured for a catalog mesh, or zero with no response.
    mtd const meshWindResponse(mesh: u32)->MeshWind
    {
        let wind = .windOf(mesh)
        return {wind.z, wind.w}
    }

    // Returns a snapshot of the wind field to pass to effects or simulations.
    mtd const wind()->WindField => .windField
}

internal impl RenderWorld
{
    mtd applyMeshWind(mesh: u32, response: MeshWind)->bool
    {
        let reach = response.branchBend + response.leafFlutter
        let old   = .windOf(mesh)
        if old.z == response.branchBend and old.w == response.leafFlutter
        {
            return false
        }

        if .meshWind.count <= mesh
        {
            .meshWind.resize(cast(u64, mesh) + 1)
        }

        let box    = .meshBoxes[mesh]
        let height = Math.max(box.extent.y * 2, 1e-4)
        .meshWind[mesh] = {box.center.y - box.extent.y, 1 / height, response.branchBend, response.leafFlutter}
        if (old.z + old.w == 0) != (reach == 0)
        {
            if reach == 0
            {
                .windMeshes -= 1
            }
            else
            {
                .windMeshes += 1
            }
        }

        .meshWindRevision += 1
        return true
    }

    mtd setWindOrigin(x, z: f64)
    {
        if .windOriginX != x or .windOriginZ != z
        {
            .windOriginX  = x
            .windOriginZ  = z
            .windRevision += 1
        }
    }

    mtd const hasWind()->bool => .windMeshes != 0 and not .windField.velocity.isZero()

    mtd const windOf(mesh: u32)->Vector4 => mesh < .meshWind.count ? .meshWind[mesh] : Vector4{}

    mtd const windReach(slot: u64)->f32
    {
        let wind = .windOf(.meshes[slot])
        return wind.z + wind.w
    }

    mtd const windBox(box: WorldBox, slot: u64)->WorldBox
    {
        if box.isEmpty()
        {
            return box
        }

        let reach = .windReach(slot)
        return {box.center, box.extent + Vector3{reach, reach, reach}}
    }
}
