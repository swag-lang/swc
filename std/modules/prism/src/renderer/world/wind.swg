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
// Use its four vectors as a shader buffer record. The shader declarations returned by
// [[Prism.WindSample.shaderSource]] use the same order and size.
struct WindSample
{
    internal
    {
        values: Shading.WindSample
    }
}

#assert(#sizeof(WindSample) == 64)

impl WindSample
{
    // Returns air velocity in meters per second at a position relative to the prepared origin.
    mtd const sample(position: Vector3)->Vector3
    {
        return vector3Of(Shading.sampleWind(.values, vectorOf(position)))
    }

    // Returns the text of the shader file that samples the same air, with `Shading.WindSample` and
    // `Shading.sampleWind(wind: Shading.WindSample, position: #simd [3] f32)`.
    func shaderSource()->[..] const u8 => #include("../shaders/windfield.swg")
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
        let gust    = .gustSpeed
        let phaseX  = cycles(x * Shading.LeafWindSpatialX / Math.ConstF64.TwoPi)
        let phaseZ  = cycles(z * Shading.LeafWindSpatialZ / Math.ConstF64.TwoPi)
        let turning = cast(f32, cycles(cycles(seconds * 3.2) - phaseX - phaseZ) * Math.ConstF64.TwoPi)
        var values  = Shading.WindSample{mean: [.velocity.x, .velocity.y, .velocity.z, gust], direction: [0, 0, 0, turning]}
        if gust == 0
        {
            return {values}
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
        values.direction = [direction.x, direction.y, direction.z, turning]
        values.along     = [wave.x, wave.y, wave.z, phase]
        values.across    = [crossWave.x, 0, crossWave.z, sidePhase]
        return {values}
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
            .boxes[slot] = .windBox(.localBox(slot), slot).transformed(.transforms[slot])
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
        return Shading.windReachOf(vectorOf(wind))
    }

    // Bound a world-axis offset in mesh coordinates, including nonuniform scales and shear.
    mtd const localDisplacement(mesh: u32, transform: Matrix4x4)->f32
    {
        if not .hasDisplacement or mesh >= .meshDisplacement.count or .meshDisplacement[mesh] <= 0
        {
            return 0
        }
        let det = transform.determinant()
        if det == 0
        {
            return 0
        }
        let inverse = transform.invertedWithDeterminant(det)
        var scale = 0.0_f32
        for axis in 3
        {
            let sum = Math.abs(inverse.m[0, axis]) + Math.abs(inverse.m[1, axis]) + Math.abs(inverse.m[2, axis])
            scale = Math.max(scale, sum)
        }
        return scale * .meshDisplacement[mesh]
    }

    mtd const windBox(box: WorldBox, slot: u64)->WorldBox => .windBoxOf(box, .meshes[slot], .transforms[slot])

    mtd const windBoxOf(box: WorldBox, mesh: u32, transform: Matrix4x4)->WorldBox
    {
        if box.isEmpty()
        {
            return box
        }

        let reach = Shading.windReachOf(vectorOf(.windOf(mesh))) + .localDisplacement(mesh, transform)
        return {box.center, box.extent + Vector3{reach, reach, reach}}
    }
}

internal impl Renderer
{
    // Marks the primitives of the meshes that answer to the wind in `world`: their resolve carries the code that bends the vertices, which
    // every other surface does without. A mark stays, since another world can give no answer to the same mesh.
    //
    // It runs with [[applyWorldMaterials]], before the preparation of the draws chooses the pipelines.
    mtd applyWorldWind(world: *const RenderWorld)
    {
        if not world.windMeshes
        {
            return
        }

        for wind, mesh in world.meshWind where Shading.windReachOf(vectorOf(wind)) > 0 and mesh + 1 < .meshFirst.count
        {
            for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1]
            {
                .primitives[primitive].sways = true
            }
        }
    }
}
