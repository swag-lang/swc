#global internal

using Core, Core.Math

// What the passes that reuse earlier frames need to know about the frame before the current one:
// its view, its exposure, the transform of every instance it drew, and the sub-pixel jitter of
// both frames' projections.
//
// The renderer owns one, and it holds the history of the one view the renderer draws; a renderer
// that alternates between cameras makes every frame a cut, and the temporal passes start over.
// [[TemporalState.begin]] records the view of the current frame before its passes are declared,
// and [[TemporalState.finish]] keeps it, with the instance transforms of the world drawn, for the
// next one. A frame is valid, that is it follows a frame of the same render size, only after a
// finished frame; passes that require a matching render grid read their histories only then.
// The temporal upscaler and screen-space lighting reproject across render sizes when the output
// size matches (`outputValid`) and previous depth is available.
//
// Instance transforms are kept by slot, with the generation of the slot: an instance added in a
// slot freed since the previous frame did not move from where the old one was.
struct TemporalState
{
    orbit:                  OrbitCamera
    explicitCamera:         bool
    frameIndex:             u64     // Frames begun so far, this one included.
    width:                  u32     // Render size of this frame.
    height:                 u32
    outputWidth:            u32     // Size the frame is upscaled to.
    outputHeight:           u32
    jitterPhases:           u32 = JitterPhases     // Frames of this frame's jitter sequence before it repeats.
    jitter:                 Vector2     // Offset of this frame's projection, in clip units.
    previousJitter:         Vector2
    shift:                  Vector2       // Lens shift in clip units, independent of raster jitter.
    previousShift:          Vector2
    viewProjection:         Matrix4x4     // World to clip of this frame, without jitter.
    previousViewProjection: Matrix4x4     // World to clip of the previous frame, without jitter.
    lens:                   Vector2       // Near plane and depth range of this frame's orthographic view, zero in perspective.
    materialTime:           f32
    wind:                   Shading.WindSample
    meshWindRevision:       u64
    imagePublication:       Shading.U32x2           // Material image revision of the last submitted frame.
    proxyPublication:       u64                    // Traced geometry revision of the last submitted frame.
    previousLens:           Vector2
    exposure:               f32 = 1
    previousExposure:       f32 = 1
    valid:                  bool                  // Whether the previous frame was finished and had this render size.
    outputValid:            bool                  // Whether the previous frame was finished and had this output size.
    finished:               bool                  // Whether the last frame begun was finished.
    previousRevision:       u64                   // Instance transform revision of the saved snapshot.
    previousLifetime:       u64                   // World identity of the saved snapshot.
    previousTransforms:     Array!{Matrix4x4}     // Transform of each instance slot in the previous frame.
    previousGenerations:    Array!{u32}           // Generations when the previous world was dense.
    sparseTransforms:       HashTable!{u32, TemporalPlacement}  // Live slots when the previous world was sparse.
    sparseSnapshot:         bool
    previousCursor:         ChangeCursor          // Change log of the world of the snapshot, read up to here.
    previousChanges:        Array!{u32}           // Slots changed since `previousCursor`.
    previousChangeMasks:    Array!{u64}           // Marks used to copy large edits once, in slot order.
}

private struct TemporalPlacement
{
    transform:  Matrix4x4
    generation: u32
}

impl TemporalState
{
    // Orbiting a fixed target translates the eye even when the centre
    // stays in view. Test pan and zoom at a common orientation, then
    // test whether the old forward direction leaves the vertical field.
    private func jumped(previous, current: OrbitCamera)->bool
    {
        var aligned = previous
        aligned.yaw = current.yaw
        aligned.pitch = current.pitch
        return StreamingOcclusion.isCut(aligned, current) or
               previous.axes().back.dot(current.axes().back) < Math.cos(current.verticalFov.radians * 0.5)
    }

    // Depth reprojection cannot detect every cut, especially if most of
    // the old view is off screen or the new one is mostly background.
    // Direct projections still rely on the depth test for their motion.
    mtd followCamera(frame: *const CameraFrame)
    {
        if .finished and (.explicitCamera != frame.explicitCamera or
                          (not frame.explicitCamera and jumped(.orbit, frame.orbit)))
        {
            .reset()
        }

        .orbit = frame.orbit
        .explicitCamera = frame.explicitCamera
    }

    // Frames of the jitter sequence before it repeats, at the output size.
    const JitterPhases = 8_u32

    // Most frames of a jitter sequence, however far a frame is upscaled.
    const MaxJitterPhases = 64_u32

    // Returns element `index` of the Halton sequence of base `base`: the digits of `index` in that
    // base mirrored around the radix point, from 0 to 1.
    func halton(index: u32, base: u32)->f32
    {
        Swag.assert(base >= 2)
        var result: f32
        var fraction = 1 / cast(f32, base)
        var rest     = index
        while rest
        {
            result   += cast(f32, rest % base) * fraction
            rest     /= base
            fraction /= cast(f32, base)
        }

        return result
    }

    // Returns the phases of the jitter sequence of a frame rendered at `width` by `height` and
    // upscaled to `outputWidth` by `outputHeight`: eight per output pixel, as FSR 2 advises, so
    // that every output pixel receives samples near its center as often as without upscaling.
    func jitterPhasesOf(width, height, outputWidth, outputHeight: u32)->u32
    {
        let ratio = cast(f32, outputWidth) * outputHeight / Math.max(cast(f32, width) * height, 1)
        return Math.clamp(cast(u32, Math.ceil(JitterPhases * Math.max(ratio, 1))), JitterPhases, MaxJitterPhases)
    }

    // The supported reconstruction sequences share these means across every view and frame.
    private const JitterMeans = #run buildJitterMeans()

    private func buildJitterMeans()->[MaxJitterPhases + 1] Vector2
    {
        var result: #returntype
        var sum: Vector2
        for index in MaxJitterPhases
        {
            sum += {halton(index + 1, 2), halton(index + 1, 3)}
            result[index + 1] = sum / cast(f32, index + 1)
        }

        return result
    }

    // Returns the sub-pixel offset of frame `frame` of a sequence of `phases` frames, in clip
    // units for an image of `width` by `height` pixels: the Halton points of bases 2 and 3 from
    // index 1, centered on the pixel.
    //
    // The points average to the center of the pixel over the phases. The mean of the first Halton
    // points lies beside it, by a twentieth of a pixel for eight of them: a still image, the mean of
    // its phases, would then slide by as much each time the camera starts or stops.
    //
    // The phases cover the pixel evenly, which is what an accumulation over a few frames converges
    // with.
    func jitterOf(frame: u64, width, height: u32, phases: u32 = JitterPhases)->Vector2
    {
        var mean: Vector2
        if phases <= MaxJitterPhases
        {
            mean = JitterMeans[phases]
        }
        else
        {
            for index in phases
            {
                mean += {halton(index + 1, 2), halton(index + 1, 3)}
            }

            mean /= cast(f32, phases)
        }
        let index = cast(u32, frame % phases) + 1
        let pixel = Vector2{halton(index, 2) - mean.x, halton(index, 3) - mean.y}
        return {pixel.x * 2 / width, pixel.y * 2 / height}
    }

    // Returns `projection` with its image moved by `jitter` clip units: every clip position
    // gains `jitter` times its W, so that the offset is the same at every depth.
    func jittered(projection: Matrix4x4, jitter: Vector2)->Matrix4x4
    {
        var shift = Matrix4x4.createIdentity()
        shift.m[3, 0] = jitter.x
        shift.m[3, 1] = jitter.y
        return projection.multiplied(shift)
    }

    // Starts a frame of `width` by `height` pixels upscaled to `outputWidth` by `outputHeight`,
    // seen through `viewProjection`, without jitter, and returns the transform its passes draw
    // with: jittered when `jitter` is set.
    mtd begin(viewProjection: Matrix4x4, width, height, outputWidth, outputHeight: u32, exposure: f32, jitter: bool, lens = Vector2{})->Matrix4x4
    {
        let phases = jitterPhasesOf(width, height, outputWidth, outputHeight)
        let offset = jitter ? jitterOf(.frameIndex + 1, width, height, phases) : Vector2{}
        .beginProjected(viewProjection, width, height, outputWidth, outputHeight, exposure, offset, phases, lens)
        return jittered(viewProjection, offset)
    }

    // Records the jitter already chosen for this view's culling and draw jobs.
    mtd beginProjected(viewProjection: Matrix4x4, width, height, outputWidth, outputHeight: u32, exposure: f32, jitter: Vector2, jitterPhases: u32, lens = Vector2{}, shift = Vector2{})
    {
        .valid       = .finished and .width == width and .height == height
        .outputValid = .finished and .outputWidth == outputWidth and .outputHeight == outputHeight
        if .finished
        {
            .previousViewProjection = .viewProjection
            .previousJitter         = .jitter
            .previousShift          = .shift
            .previousLens           = .lens
            .previousExposure       = .exposure
        }
        else
        {
            // Without a previous frame, it is this one: nothing moved.
            .previousViewProjection = viewProjection
            .previousJitter         = {}
            .previousShift          = shift
            .previousLens           = lens
            .previousExposure       = exposure
        }

        .frameIndex     += 1
        .finished       = false
        .width          = width
        .height         = height
        .outputWidth    = outputWidth
        .outputHeight   = outputHeight
        .viewProjection = viewProjection
        .lens           = lens
        .shift          = shift
        .exposure       = exposure
        .jitterPhases   = jitterPhases
        .jitter         = jitter
    }

    // Returns the transform instance slot `slot` of `world` had in the previous frame: its
    // current one when the slot held another instance then, or nothing.
    mtd const previousTransform(world: *const RenderWorld, slot: u32)->Matrix4x4
    {
        if let model = .savedTransform(world, slot)
        {
            return deref model
        }

        return world.transforms[slot]
    }

    // Reports whether slot `slot` of `world` held its current instance in the previous frame.
    mtd const hadInstance(world: *const RenderWorld, slot: u32)->bool => .savedTransform(world, slot) != null

    #[Swag.Inline]
    private mtd const savedTransform(world: *const RenderWorld, slot: u32)->maybe *const Matrix4x4
    {
        if not (.valid or .outputValid) or .previousLifetime != world.lifetime
        {
            return null
        }

        // The instances of a still world stand where they stood.
        if world.still
        {
            return slot < world.slotCount() ? ref world.transforms[slot] : null
        }

        if .sparseSnapshot
        {
            if slot >= world.slotCount() or world.meshes[slot] == NoMesh
            {
                return null
            }

            if let placement = .sparseTransforms.tryFind(slot) where placement.value.generation == world.generations[slot]
            {
                return ref placement.value.transform
            }

            return null
        }

        return slot < .previousGenerations.count and .previousGenerations[slot] == world.generations[slot] ?
               ref .previousTransforms[slot] : null
    }

    // Returns the transform from this frame's clip coordinates to the previous frame's, both
    // without jitter, for a point that did not move.
    mtd const reprojection()->Matrix4x4 => .viewProjection.inverted().multiplied(.previousViewProjection)

    // Ends the frame begun last, keeping instance transforms for the next frame.
    // The change log updates only affected slots when it still covers the snapshot.
    mtd finish(world: *const RenderWorld)
        where ends .previousChanges
        where ends .previousChangeMasks
        where ends .previousGenerations
        where ends .previousTransforms
        where ends .sparseTransforms
    {
        let revision = world.placementRevision
        if not revision or revision != .previousRevision or .previousLifetime != world.lifetime
        {
            if world.still
            {
                .forgetTransforms()
                .previousRevision = revision
                .previousLifetime = world.lifetime
                .previousCursor   = world.changeCursor()
                .finished         = true
                return
            }

            let slots = world.slotCount()
            let live  = world.instanceCount()
            // Hysteresis keeps a few additions or retirements at either threshold from
            // rebuilding the storage on successive frames.
            let sparse = slots >= (.sparseSnapshot ? 2048 : 4096) and live <= slots / (.sparseSnapshot ? 8 : 16)
            .previousChanges.clear()
            if sparse
            {
                .rememberSparse(world, live)
            }
            else
            {
                if .sparseSnapshot
                {
                    .sparseTransforms.free()
                }

                .rememberDense(world, slots)
            }

            .sparseSnapshot   = sparse
            .previousRevision = revision
            .previousLifetime = world.lifetime
            .previousCursor   = world.changeCursor()
        }

        .finished = true
    }

    // Releases the instance transforms of the previous frame, in either form.
    private mtd forgetTransforms()
        where ends .previousChanges
        where ends .previousChangeMasks
        where ends .previousGenerations
        where ends .previousTransforms
        where ends .sparseTransforms
    {
        .sparseSnapshot = false
        .sparseTransforms.free()
        .previousTransforms.free()
        .previousGenerations.free()
        .previousChangeMasks.free()
        .previousChanges.free()
    }

    private mtd rememberSparse(world: *const RenderWorld, live: u64)
        where ends .previousChanges
        where ends .previousChangeMasks
        where ends .previousGenerations
        where ends .previousTransforms
        where ends .sparseTransforms
    {
        if not .sparseSnapshot
        {
            .previousTransforms.free()
            .previousGenerations.free()
            .previousChangeMasks.free()
            .previousChanges.free()
        }

        let known = .sparseSnapshot and .previousLifetime == world.lifetime and world.changedSlots(.previousCursor, ref .previousChanges)
        if not known
        {
            .sparseTransforms.free()
            .sparseTransforms.reserve(live * 2)
            for mesh, slot in world.meshes where mesh != NoMesh
            {
                .sparseTransforms[cast(u32, slot)] = {world.transforms[slot], world.generations[slot]}
            }

            return
        }

        for slot in .previousChanges
        {
            if slot < world.slotCount() and world.meshes[slot] != NoMesh
            {
                .sparseTransforms[slot] = {world.transforms[slot], world.generations[slot]}
            }
            else
            {
                .sparseTransforms.remove(slot)
            }
        }

        // Retiring many live slots or churning a few names can leave the hash table
        // much larger than its contents. Repack the live entries without scanning the world.
        if .sparseTransforms.capacity > Math.max(32, live * 4)
        {
            var compact: HashTable!{u32, TemporalPlacement}
            compact.reserve(live * 2)
            for slot, placement in .sparseTransforms
            {
                compact[slot] = placement
            }

            .sparseTransforms = #move compact
        }
    }

    private mtd rememberDense(world: *const RenderWorld, slots: u64)
        where ends .previousChanges
        where ends .previousChangeMasks
        where ends .previousGenerations
        where ends .previousTransforms
    {
        // A retired tail can leave dense storage much larger than the current world.
        if .previousTransforms.capacity > Math.max(1024, slots * 4)
        {
            .previousTransforms.free()
            .previousGenerations.free()
            .previousChanges.free()
            .previousChangeMasks.free()
        }

        let kept  = Math.min(.previousTransforms.count, slots)
        let known = kept != 0 and .previousLifetime == world.lifetime and world.changedSlots(.previousCursor, ref .previousChanges)
        .previousTransforms.resize(slots)
        .previousGenerations.resize(slots)
        if known
        {
            .rememberChangedTransforms(world, kept)
        }

        let first = known ? kept : 0
        if slots > first
        {
            Memory.copy(ref .previousTransforms[first], ref world.transforms[first], (slots - first) * #sizeof(Matrix4x4))
            Memory.copy(ref .previousGenerations[first], ref world.generations[first], (slots - first) * #sizeof(u32))
        }
    }

    // A dense journal can revisit a slot many times. Collect its affected slots before copying
    // their latest transforms, and visit them in slot order to keep the copies local.
    private mtd rememberChangedTransforms(world: *const RenderWorld, kept: u64)
        where ends .previousChangeMasks
    {
        let words = (kept + 63) / 64
        if .previousChanges.count < Math.max(512, words * 8)
        {
            for slot in .previousChanges where slot < kept
            {
                .rememberTransform(world, slot)
            }

            return
        }

        .previousChangeMasks.resize(words)
        Slice.fill(.previousChangeMasks.toSlice(), 0_u64)
        for slot in .previousChanges where slot < kept
        {
            .previousChangeMasks[slot >> 6] |= 1_u64 << (slot & 63)
        }

        for mask, index in .previousChangeMasks where mask
        {
            var bits = mask
            while bits
            {
                .rememberTransform(world, index * 64 + Math.trailingZeros(bits))
                bits &= bits - 1
            }
        }
    }

    #[Swag.Inline]
    private mtd rememberTransform(world: *const RenderWorld, slot: u64)
    {
        .previousTransforms[slot]  = world.transforms[slot]
        .previousGenerations[slot] = world.generations[slot]
    }

    // Forgets the previous frame, as after a cut: the next frame starts every history over.
    mtd reset()
    {
        .finished    = false
        .valid       = false
        .outputValid = false
    }
}
