#global private

using Core, Core.Math

// An orbit jump invalidates even the output-sized history. Gentle motion
// keeps it, and the next completed view establishes a fresh reference.
#test
{
    var frame: CameraFrame
    frame.orbit.distance = 6
    var state: TemporalState
    state.followCamera(ref frame)
    state.finished = true
    state.valid = true
    state.outputValid = true
    frame.orbit.distance = 5.9
    state.followCamera(ref frame)
    Swag.require(state.finished and state.valid and state.outputValid)
    frame.orbit.distance = 2
    state.followCamera(ref frame)
    Swag.require(not state.finished and not state.valid and not state.outputValid)
    state.finished = true
    state.followCamera(ref frame)
    Swag.require(state.finished)
    frame.orbit.yaw = Angle.fromDegrees(90)
    state.followCamera(ref frame)
    Swag.require(not state.finished)
    state.finished = true
    frame.explicitCamera = true
    state.followCamera(ref frame)
    Swag.require(not state.finished)
}

// Infinite perspective keeps a finite sky sample behind every surface depth.
#test
{
    var record: Shading.ScreenView
    record.projection = [2, 2, -1, -0.5]
    Swag.require(record.linearDepth(0) == 0.25 and record.linearDepth(0.75) == 1)
    let last  = record.linearDepth(cast #bit (f32, 0x3F7F_FFFF_u32))
    let clear = record.linearDepth(1)
    Swag.require(Math.isFinite(clear) and clear > last)
}

// Every phase of the jitter rebuilds a surface closer to its place than the offset of the rays that leave it. The gather would
// otherwise trace its rays from behind the surface in some of the frames, and the light would pulse.
#test
{
    let eye        = Vector3{31.7, 1.63, -48.2}
    let wall       = Vector3{33.9, 2.1, -51.4}
    let view       = Matrix4x4.createLookAt(eye, {33, 1.9, -52}, {0, 1, 0})
    let projection = Matrix4x4.createPerspective(1.2, 960.0 / 540.0, 0.01, 2000)
    var worst      = 0.0_f32
    for phase in 1_u64 to 8
    {
        let jitter = TemporalState.jitterOf(phase, 960, 540)
        let viewProjection = TemporalState.jittered(view.multiplied(projection), jitter)
        var record: Shading.ScreenView
        record.viewProjection        = ScreenScene.columnsOf(viewProjection)
        record.inverseViewProjection = ScreenScene.columnsOf(viewProjection.inverted())
        record.view                  = ScreenScene.columnsOf(view)
        record.inverseView           = ScreenScene.columnsOf(view.inverted())
        record.projection            = [projection.m[0, 0], projection.m[1, 1], projection.m[2, 2], projection.m[3, 2]]
        record.jitter                = [jitter.x, jitter.y, 0, 0]
        record.camera                = [eye.x, eye.y, eye.z, 0]
        let seen   = record.projectWorld([wall.x, wall.y, wall.z])
        let depth  = -Shading.transform(record.view, [wall.x, wall.y, wall.z, 1]).z
        let stored = cast(f32, (cast(f64, record.projection.w) / depth - record.projection.z + 1) * 0.5)
        let gap    = record.worldPosition(seen.xy, stored) - cast(Shading.F32x3, [wall.x, wall.y, wall.z])
        worst = Math.max(worst, Math.sqrt(Swag.vecDot(gap, gap)))
    }

    Swag.require(worst < 1e-4, Format.toString("% meters", worst))
}

// The stored view reconstructs the same position as the jittered projection, including its lens shift.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var screen: ScreenSpaceLighting
    expect screen.prepare(gpu)
    defer screen.release(gpu)

    let view   = Matrix4x4.createIdentity()
    let point  = Vector3{2, -1.5, -7}
    let jitter = Vector2{0.023, -0.017}
    for kind in [CameraKind.Perspective, .Orthographic]
    {
        let camera = Camera{kind: kind, aspect: 1.5, xMagnify: 5, yMagnify: 3, nearPlane: 0.1, farPlane: 80,
                            xShift: 0.45, yShift: -0.2}
        let projection = camera.projectionMatrix(1.5)
        let raster     = TemporalState.jittered(projection, jitter)
        let lens       = kind == .Orthographic ? Vector2{camera.nearPlane, camera.farPlane - camera.nearPlane} : Vector2{}
        var temporal: TemporalState
        let shift = projectionShift(projection)
        let empty: RenderWorld
        temporal.beginProjected(projection, 96, 64, 96, 64, 1, {}, 8, lens, shift)
        temporal.finish(ref empty)
        temporal.beginProjected(projection, 96, 64, 96, 64, 1, jitter, 8, lens, shift)
        expect screen.writeView(gpu, ref temporal, raster, view, projection, {})
        let bytes = device.contents[screen.views.id - 1].toSlice()
        var record: Shading.ScreenView
        Memory.copy(ref record, bytes.buffer, #sizeof(Shading.ScreenView))
        Swag.require(record.isEyeStill())

        let projected = raster.transformPoint(point) * 0.5 + Vector3{0.5, 0.5, 0.5}
        let texel: Shading.F32x2 = [projected.x, projected.y]
        let space = record.viewPosition(texel, projected.z)
        let world = record.worldFromLinearDepth(texel, -point.z)
        requireVector({space.x, space.y, space.z}, point)
        requireVector({world.x, world.y, world.z}, point)

        let uv: Shading.F32x2 = [projected.x - jitter.x * 0.5, projected.y - jitter.y * 0.5]
        let ray = Shading.FogRay.through(ref record, uv)
        let sample = ray.origin + ray.toward * -point.z
        requireVector({sample.x, sample.y, sample.z}, point)
    }
}

// A stationary hybrid view spends less on routine updates, a moving one less still. A new grid,
// a lighting edit or a moved blocker restores the full configured budget.
#test
{
    var gi: GlobalIllumination
    gi.volume.counts       = [16, 8, 16]
    gi.volume.cascadeCount = 3
    gi.volume.raysPerProbe = 128
    gi.volume.rayBudget    = 131072
    gi.volume.frame        = 43
    gi.gridFrame           = 1
    gi.constants.rays[2]   = gi.volume.rayBudget
    gi.limitSettledUpdates()
    Swag.check(gi.constants.rays[2] == 65536)
    Swag.check(gi.volume.rayBudget == 131072)

    gi.constants.rays[2] = gi.volume.rayBudget
    gi.scrollFrame       = 40
    gi.limitSettledUpdates()
    Swag.check(gi.constants.rays[2] == 32768)

    gi.constants.rays[2] = gi.volume.rayBudget
    gi.lightingFrame     = 43
    gi.limitSettledUpdates()
    Swag.check(gi.constants.rays[2] == 131072)

    gi.volume.frame   = 85
    gi.placementFrame = 44
    gi.limitSettledUpdates()
    Swag.check(gi.constants.rays[2] == 131072)

    gi.volume.frame = 86
    gi.gridFrame    = 86
    gi.limitSettledUpdates()
    Swag.check(gi.constants.rays[2] == 131072)
}

// Streamed batches postpone the restart until a full sweep can finish.
// Camera motion alone and later sweeps must leave the placements intact.
#test
{
    var gi: GlobalIllumination
    gi.volume.counts       = [16, 8, 16]
    gi.volume.cascadeCount = 3
    gi.volume.raysPerProbe = 128
    gi.volume.rayBudget    = 131072
    for frame in 20
    {
        gi.volume.frame = cast(u32, frame) + 1
        gi.settleGeometry(frame < 4 ? 1 : 2)
        Swag.check(gi.constants.cascades[0].origin.w == (frame < 10 ? 0 : 11))
    }

    Swag.check(gi.placementFrame == 11)
}

// A grid that takes one step keeps the probes it shares with the one before; a far jump or a new
// spacing keeps none.
#test
{
    var volume: ProbeVolume
    volume.counts       = [16, 8, 16]
    volume.cascadeCount = 1
    volume.spacing[0]   = 2
    var constants: Shading.ProbeConstants
    volume.fillConstants(ref constants, {}, 1)
    let layout = constants.cascades
    Swag.check(volume.keptProbes(layout) == 2048)

    volume.origins[0] = [-1, 0, 2]
    Swag.check(volume.keptProbes(layout) == 15 * 8 * 14)

    volume.origins[0] = [0, 9, 0]
    Swag.check(volume.keptProbes(layout) == 0)

    volume.origins[0] = [0, 0, 0]
    volume.spacing[0] = 1
    Swag.check(volume.keptProbes(layout) == 0)
}

// A pass cannot give a resource to a field that is typed for another kind of resource; an untyped field takes any.
#test
{
    struct Push
    {
        color:  Shading.Sampled
        output: Shading.Texels!{.R32F}
        fog:    Shading.VolumeTexels!{.Rgba16F}
        noise:  Shading.SampledVolume
        cells:  Shading.Elements!{Shading.F32x4}
        views:  Shading.ConstElements!{u32}
        plain:  u32
    }

    let type = #typeof(Push)
    Swag.require(takesBinding(type, #offsetof(Push.color), .Texture) and takesBinding(type, #offsetof(Push.color), .Depth))
    Swag.require(not takesBinding(type, #offsetof(Push.color), .Storage) and not takesBinding(type, #offsetof(Push.color), .Buffer))
    Swag.require(takesBinding(type, #offsetof(Push.output), .Storage) and not takesBinding(type, #offsetof(Push.output), .Texture))
    Swag.require(takesBinding(type, #offsetof(Push.fog), .Storage) and not takesBinding(type, #offsetof(Push.fog), .Buffer))
    Swag.require(takesBinding(type, #offsetof(Push.noise), .Texture) and not takesBinding(type, #offsetof(Push.noise), .Storage))
    Swag.require(takesBinding(type, #offsetof(Push.cells), .Buffer) and not takesBinding(type, #offsetof(Push.cells), .Texture))
    Swag.require(takesBinding(type, #offsetof(Push.views), .Buffer) and not takesBinding(type, #offsetof(Push.views), .Storage))
    Swag.require(takesBinding(type, #offsetof(Push.plain), .Texture) and takesBinding(type, #offsetof(Push.plain), .Buffer))
}

// A history counts one more sample by frame until it saturates, a clipped one keeps the share of its samples that the clipping left,
// and the weight of a frame never falls below the steady one.
#test
{
    let limit = Shading.MaxHistoryLength
    Swag.require(Shading.historyLength(-1, 1) == 1 and Shading.historyLength(0, 1) == 1)
    Swag.require(Shading.historyLength(1, 1) == 2)
    Swag.require(Shading.historyLength(limit - 1, 1) == limit and Shading.historyLength(limit, 1) == limit)
    Swag.require(Shading.historyLength(20, 0.25) == 6)
    Swag.require(Shading.frameWeight(0.1, 1, 1) == 1)
    Swag.require(Shading.frameWeight(0.1, 4, 1) == 0.25)
    Swag.require(Shading.frameWeight(0.1, 4, 0.5) == 0.5)
    Swag.require(Shading.frameWeight(0.1, limit, 1) == 0.1)

    // Two hits as far as each other blend whole, and a missing distance does not restrict its neighbor.
    Swag.require(Shading.hitAgreement(0, 0) == 1 and
                 Shading.hitAgreement(0, 4) == 1 and
                 Shading.hitAgreement(4, 4) == 1)
    Swag.require(Shading.hitAgreement(1, 2) < 0.001)
}

// Returns the world to clip transform of a camera at `eye` looking at the origin.
func viewProjectionAt(eye: Vector3)->Matrix4x4
{
    let view       = Matrix4x4.createLookAt(eye, {}, {0, 1, 0})
    let projection = Matrix4x4.createPerspective(Angle.fromDegrees(60).radians, 16.0 / 9.0, 0.1, 100)
    return view.multiplied(projection)
}

// Returns a world that knows one mesh of one triangle, and places nothing.
func oneMeshWorld()->RenderWorld
{
    var scene:     Scene
    var primitive: Primitive
    let corners:   [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    let indices:   [3] u32     = [0, 1, 2]
    primitive.positions.add(corners)
    primitive.indices.add(indices)
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    var result: #returntype
    result.extract(ref scene)
    return result
}

// Returns the normalized device coordinates of `point` through `transform`.
func ndcOf(transform: Matrix4x4, point: Vector3)->Vector3 => transform.transformPoint(point)

// The Halton sequence mirrors the digits of the index around the radix point.
#test
{
    Swag.require(TemporalState.halton(0, 2) == 0)
    Swag.require(TemporalState.halton(1, 2) == 0.5)
    Swag.require(TemporalState.halton(2, 2) == 0.25)
    Swag.require(TemporalState.halton(3, 2) == 0.75)
    Swag.require(Math.isEqualEpsilon(TemporalState.halton(1, 3), 1.0 / 3.0, 1e-6))
    Swag.require(Math.isEqualEpsilon(TemporalState.halton(5, 3), 7.0 / 9.0, 1e-6))
}

// The jitter stays within half a pixel, repeats after its phases, and averages to the pixel center
// over them, however many they are.
#test
{
    let width  = 640_u32
    let height = 360_u32
    var sum: Vector2
    for frame in TemporalState.JitterPhases
    {
        let jitter = TemporalState.jitterOf(frame, width, height)
        Swag.require(Math.abs(jitter.x * width * 0.5) < 0.5 and Math.abs(jitter.y * height * 0.5) < 0.5)
        sum += {jitter.x * width * 0.5, jitter.y * height * 0.5}
        let again = TemporalState.jitterOf(frame + TemporalState.JitterPhases, width, height)
        Swag.require(again.x == jitter.x and again.y == jitter.y)
    }

    Swag.require(Math.abs(sum.x) < 1e-4 and Math.abs(sum.y) < 1e-4)

    let counts: [?] u32 = [9, 13, 18, 32, TemporalState.MaxJitterPhases]
    for phases in counts
    {
        var upscaled: Vector2
        for frame in phases
        {
            let jitter = TemporalState.jitterOf(frame, width, height, phases)
            Swag.require(Math.abs(jitter.x * width * 0.5) < 0.5 and Math.abs(jitter.y * height * 0.5) < 0.5)
            upscaled += {jitter.x * width * 0.5, jitter.y * height * 0.5}
        }

        Swag.require(Math.abs(upscaled.x) < 1e-3 and Math.abs(upscaled.y) < 1e-3)
    }
}

// Cached means reproduce the per-frame Halton sum for every supported phase count, and
// counts beyond the reconstruction limit keep the general path.
#test
{
    let width = 640_u32
    let height = 360_u32
    for phases in 1_u32 until TemporalState.MaxJitterPhases + 4
    {
        var mean: Vector2
        for index in phases
        {
            mean += {TemporalState.halton(index + 1, 2), TemporalState.halton(index + 1, 3)}
        }

        mean /= cast(f32, phases)
        for frame in phases
        {
            let index = frame + 1
            let pixel = Vector2{TemporalState.halton(index, 2) - mean.x, TemporalState.halton(index, 3) - mean.y}
            let expected = Vector2{pixel.x * 2 / width, pixel.y * 2 / height}
            let actual = TemporalState.jitterOf(frame, width, height, phases)
            Swag.require(Memory.bytesEqual(ref expected, ref actual))
        }
    }
}

// A jittered projection moves the image by the same clip offset at every depth, and a frame
// without jitter draws with the transform it was given.
#test
{
    let viewProjection      = viewProjectionAt({1, 2, 6})
    let jitter              = Vector2{0.01, -0.02}
    let shifted             = TemporalState.jittered(viewProjection, jitter)
    let points: [3] Vector3 = [{0, 0, 0}, {1, -1, -5}, {-2, 0.5, 3}]
    for point in points
    {
        let plain = ndcOf(viewProjection, point)
        let moved = ndcOf(shifted, point)
        Swag.require(Math.isEqualEpsilon(moved.x - plain.x, jitter.x, 1e-5))
        Swag.require(Math.isEqualEpsilon(moved.y - plain.y, jitter.y, 1e-5))
        Swag.require(Math.isEqualEpsilon(moved.z, plain.z, 1e-6))
    }

    var state: TemporalState
    let drawn = state.begin(viewProjection, 64, 64, 64, 64, 1, false)
    requireMatrix(drawn, viewProjection, 0)
    Swag.require(state.jitter.x == 0 and state.jitter.y == 0)
    let jittered = state.begin(viewProjection, 64, 64, 64, 64, 1, true)
    Swag.require(state.jitter.x != 0 and state.jitter.y != 0)
    requireMatrix(jittered, TemporalState.jittered(viewProjection, state.jitter))
}

// A frame is valid only after a finished frame of the same size; the previous view is the last
// frame's, and reprojection takes a static point from this frame's clip coordinates to the last.
#test
{
    var world: RenderWorld
    var state: TemporalState
    let first  = viewProjectionAt({0, 1, 5})
    let second = viewProjectionAt({0.5, 1, 5})
    discard state.begin(first, 320, 180, 320, 180, 1, false)
    Swag.require(not state.valid)
    requireMatrix(state.previousViewProjection, first, 0)
    state.finish(ref world)

    discard state.begin(second, 320, 180, 320, 180, 0.5, false)
    Swag.require(state.valid and state.outputValid)
    requireMatrix(state.previousViewProjection, first, 0)
    Swag.require(state.previousExposure == 1 and state.exposure == 0.5)

    let point = Vector3{0.3, 0.2, -0.4}
    let clip  = second.transformVector({point.x, point.y, point.z, 1})
    let back  = state.reprojection().transformVector(clip)
    let then  = ndcOf(first, point)
    Swag.require(Math.isEqualEpsilon(back.x / back.w, then.x, 1e-4))
    Swag.require(Math.isEqualEpsilon(back.y / back.w, then.y, 1e-4))

    // A frame of another render size starts the histories of that size over; one of the same
    // output size keeps the previous view for the upscaler's history.
    state.finish(ref world)
    discard state.begin(first, 160, 90, 320, 180, 1, false)
    Swag.require(not state.valid and state.outputValid)
    requireMatrix(state.previousViewProjection, second, 0)

    // A frame of another output size starts over.
    state.finish(ref world)
    discard state.begin(second, 640, 360, 640, 360, 1, false)
    Swag.require(not state.valid and not state.outputValid)
    state.reset()
    discard state.begin(second, 640, 360, 640, 360, 1, false)
    Swag.require(not state.valid and not state.outputValid)
}

// An upscaled frame runs eight jitter phases per output pixel, so that each output pixel still
// receives samples near its center; a frame at its output size runs eight.
#test
{
    Swag.require(TemporalState.jitterPhasesOf(640, 360, 640, 360) == TemporalState.JitterPhases)
    Swag.require(TemporalState.jitterPhasesOf(320, 180, 640, 360) == 32)
    Swag.require(TemporalState.jitterPhasesOf(1, 1, 4096, 4096) == TemporalState.MaxJitterPhases)

    var world: RenderWorld
    var state: TemporalState
    discard state.begin(viewProjectionAt({0, 0, 5}), 320, 180, 640, 360, 1, true)
    Swag.require(state.jitterPhases == 32)
    let first = state.jitter
    for _ in 31
    {
        state.finish(ref world)
        discard state.begin(viewProjectionAt({0, 0, 5}), 320, 180, 640, 360, 1, true)
        Swag.require(state.jitter.x != first.x or state.jitter.y != first.y)
    }

    state.finish(ref world)
    discard state.begin(viewProjectionAt({0, 0, 5}), 320, 180, 640, 360, 1, true)
    Swag.require(state.jitter.x == first.x and state.jitter.y == first.y)
}

// An instance's previous transform is the one the last finished frame saw in its slot, unless
// the slot holds another instance since.
#test
{
    var world = oneMeshWorld()
    var state: TemporalState
    let start = Matrix4x4.createTranslation({1, 0, 0})
    let moved = Matrix4x4.createTranslation({2, 0, 0})
    let first = world.add(0, start)
    discard state.begin(viewProjectionAt({0, 0, 5}), 8, 8, 8, 8, 1, false)
    requireMatrix(state.previousTransform(ref world, first.slot), start, 0)
    state.finish(ref world)

    discard state.begin(viewProjectionAt({1, 0, 5}), 8, 8, 8, 8, 1, false)
    state.finish(ref world)
    world.setTransform(first, moved)
    discard state.begin(viewProjectionAt({0, 0, 5}), 8, 8, 8, 8, 1, false)
    requireMatrix(state.previousTransform(ref world, first.slot), start, 0)
    requireMatrix(world.transforms[first.slot], moved, 0)
    state.finish(ref world)

    // The slot is reused by a new instance: it did not move.
    world.remove(first)
    let second = world.add(0, Matrix4x4.createTranslation({0, 5, 0}))
    Swag.require(second.slot == first.slot)
    discard state.begin(viewProjectionAt({0, 0, 5}), 8, 8, 8, 8, 1, false)
    requireMatrix(state.previousTransform(ref world, second.slot), world.transforms[second.slot], 0)

    // A slot past the previous frame's is new too.
    let third = world.add(0, Matrix4x4.createTranslation({0, 0, 1}))
    requireMatrix(state.previousTransform(ref world, third.slot), world.transforms[third.slot], 0)

    // A replacement can start with the previous occupant's model and a different generation.
    state.finish(ref world)
    let before = world.transforms[second.slot]
    world.remove(second)
    let replacement = world.add(0, before)
    Swag.require(replacement.slot == second.slot and replacement.generation != second.generation)
    discard state.begin(viewProjectionAt({0, 0, 5}), 8, 8, 8, 8, 1, false)
    state.finish(ref world)
    world.setTransform(replacement, moved)
    discard state.begin(viewProjectionAt({0, 0, 5}), 8, 8, 8, 8, 1, false)
    requireMatrix(state.previousTransform(ref world, replacement.slot), before, 0)
}

// A view releases its dense snapshot when only high-numbered instances remain.
#test
{
    var world = oneMeshWorld()
    let identity = Matrix4x4.createIdentity()
    let projection = viewProjectionAt({0, 0, 5})
    var slots: [4096] InstanceHandle
    for ref slot in slots
    {
        deref slot = world.add(0, identity)
    }

    var state: TemporalState
    discard state.begin(projection, 8, 8, 8, 8, 1, false)
    state.finish(ref world)
    Swag.require(state.previousTransforms.count == slots.count)

    let high = slots[slots.count - 1]
    for slot in slots[1 until slots.count - 1]
    {
        world.remove(slot)
    }

    var moved = Matrix4x4.createTranslation({1, 2, 0})
    world.setTransform(high, moved)
    discard state.begin(projection, 8, 8, 8, 8, 1, false)
    requireMatrix(state.previousTransform(ref world, high.slot), identity, 0)
    state.finish(ref world)
    Swag.require(state.previousTransforms.capacity == 0 and state.previousGenerations.capacity == 0)
    Swag.require(state.sparseTransforms.count == 2)

    let prior = moved
    let low = slots[0]
    world.remove(low)
    let reused = world.add(0, moved)
    Swag.require(reused.slot == low.slot and reused.generation != low.generation)
    moved = Matrix4x4.createTranslation({2, 3, 0})
    world.setTransform(high, moved)
    discard state.begin(projection, 8, 8, 8, 8, 1, false)
    Swag.require(not state.hadInstance(ref world, reused.slot))
    requireMatrix(state.previousTransform(ref world, reused.slot), prior, 0)
    requireMatrix(state.previousTransform(ref world, high.slot), prior, 0)
    state.finish(ref world)

    // Losing the journal rebuilds the same sparse snapshot from the current world.
    world.restartChanges()
    let latest = Matrix4x4.createTranslation({3, 4, 0})
    world.setTransform(high, latest)
    state.finish(ref world)
    discard state.begin(projection, 8, 8, 8, 8, 1, false)
    Swag.require(state.hadInstance(ref world, reused.slot))
    requireMatrix(state.previousTransform(ref world, high.slot), latest, 0)

    // Growing above the sparse exit threshold restores the dense representation.
    for _ in slots.count / 8
    {
        discard world.add(0, identity)
    }

    state.finish(ref world)
    Swag.require(state.sparseTransforms.capacity == 0 and state.previousTransforms.count == slots.count)
    world.setTransform(high, moved)
    discard state.begin(projection, 8, 8, 8, 8, 1, false)
    requireMatrix(state.previousTransform(ref world, high.slot), latest, 0)

    while world.slotCount()
    {
        let slot = cast(u32, world.slotCount() - 1)
        world.remove({slot, world.generations[slot]})
    }

    state.finish(ref world)
    Swag.require(state.previousTransforms.capacity == 0 and state.previousGenerations.capacity == 0)
}

// Large temporal updates keep each slot's latest transform and generation across repeated edits,
// reuse and growth. A later update starts with no marks from the earlier one.
#test
{
    var world = oneMeshWorld()
    var instances: [2049] InstanceHandle
    for ref instance, index in instances
    {
        deref instance = world.add(0, Matrix4x4.createTranslation({cast(f32, index), 0, 0}))
    }

    var state: TemporalState
    state.finish(ref world)
    let cursor = world.changeCursor()
    let previousSlots = world.slotCount()
    for edit in 1024
    {
        let slot = 2048 - ((edit % 256) * 8)
        world.setTransform(instances[slot], Matrix4x4.createTranslation({1, cast(f32, edit + 1), 0}))
    }

    let removed = instances[63]
    let oldModel = world.transforms[removed.slot]
    world.remove(removed)
    let replacement = world.add(0, oldModel)
    Swag.require(replacement.slot == removed.slot and replacement.generation != removed.generation)
    let appended = world.add(0, Matrix4x4.createTranslation({4, 5, 6}))
    Swag.require(appended.slot == previousSlots and world.changeCursor().serial - cursor.serial > 512)

    state.finish(ref world)
    Swag.require(state.previousTransforms.count == world.slotCount())
    for slot in world.slotCount()
    {
        requireMatrix(state.previousTransforms[slot], world.transforms[slot], 0)
        Swag.require(state.previousGenerations[slot] == world.generations[slot])
    }

    for edit in 1024
    {
        world.setTransform(instances[64], Matrix4x4.createTranslation({cast(f32, edit), 0, 2}))
    }

    state.finish(ref world)
    let editedSlot = instances[64].slot
    let untouchedSlot = instances[2048].slot
    requireMatrix(state.previousTransforms[editedSlot], world.transforms[editedSlot], 0)
    requireMatrix(state.previousTransforms[untouchedSlot], world.transforms[untouchedSlot], 0)
    Swag.require(state.previousCursor.serial == world.changeCursor().serial)
}

// The hierarchical depth starts at half the next power of two, halves exactly, and ends at one
// texel along the longer axis.
#test
{
    let layout = HzbLayout.of(1920, 1080)
    Swag.require(layout.width == 1024 and layout.height == 1024 and layout.levels == 11)
    Swag.require(layout.levelSize(10).width == 1 and layout.levelSize(10).height == 1)
    Swag.require(HzbLayout.span(0) == 2 and HzbLayout.span(3) == 16)

    let wide = HzbLayout.of(1000, 4)
    Swag.require(wide.width == 512 and wide.height == 2 and wide.levels == 10)
    Swag.require(wide.levelSize(1).width == 256 and wide.levelSize(1).height == 1)
    Swag.require(wide.levelSize(9).width == 1 and wide.levelSize(9).height == 1)

    // Each level covers the whole image: its texels times their span reach past the last texel.
    for level in layout.levels
    {
        let size = layout.levelSize(level)
        Swag.require(size.width * HzbLayout.span(level) >= 1920 and size.height * HzbLayout.span(level) >= 1080)
    }

    let single = HzbLayout.of(1, 1)
    Swag.require(single.width == 1 and single.height == 1 and single.levels == 1)
}

// Returns the visibility of a slice of the hemisphere between two horizons, for a normal at `angle` from the view, by the function of the
// ambient occlusion shader.
func sliceVisibility(angle, low, high: f32)->f32
{
    let sine   = Math.sin(angle)
    let cosine = Math.cos(angle)
    return Shading.integrateHorizon(low, sine, cosine).z + Shading.integrateHorizon(high, sine, cosine).z
}

// The slice integral of ground-truth ambient occlusion: an open slice facing the view sees
// everything, a wall rising to the view direction on one side hides half, and a normal tilted
// toward the open side sees more than one tilted toward the wall. An open slice of a tilted
// normal integrates to `cos n + n sin n`, which the weighting by projected normal length brings
// back to one over the slices.
#test
{
    let halfPi = Math.ConstF32.Pi * 0.5
    Swag.require(Math.isEqualEpsilon(sliceVisibility(0, -halfPi, halfPi), 1, 1e-5))
    Swag.require(Math.isEqualEpsilon(sliceVisibility(0, -halfPi, 0), 0.5, 1e-5))
    Swag.require(sliceVisibility(-0.4, -halfPi, 0) > sliceVisibility(0.4, -halfPi, 0))
    Swag.require(Math.isEqualEpsilon(sliceVisibility(-0.4, -halfPi, 0), 0.76638, 1e-4))

    let open = Math.cos(0.3_f32) + 0.3 * Math.sin(0.3_f32)
    Swag.require(Math.isEqualEpsilon(sliceVisibility(0.3, 0.3 - halfPi, 0.3 + halfPi), open, 1e-5))
}

// The sky fills a missing gather. Dark, supported samples behind a roof limit
// this fill, independently of exposure, coverage premultiplication and GI gain.
#test
{
    let white = Shading.splat3(1)
    Swag.require(Shading.gatheredSkyVisibility([0, 0, 0, 0], white, 1) == 1)
    Swag.require(Shading.gatheredSkyVisibility([0, 0, 0, 1], white, 0) == 1)
    Swag.require(Shading.gatheredSkyVisibility([0, 0, 0, 1], Shading.splat3(0), 1) == 1)
    Swag.require(Shading.gatheredSkyVisibility([0, 0, 0, 0.125], white, 1) == 0.5)
    Swag.require(Shading.gatheredSkyVisibility([0, 0, 0, 0.25], white, 1) == 0)

    for exposure in [0.0625_f32, 1, 16]
    {
        let sky: Shading.F32x3 = [0.25, 0.5, 1]
        for gain in [0.125_f32, 1, 4]
        {
            for coverage in [0.25_f32, 0.5, 0.75, 1]
            {
                var previous = 0.0_f32
                for step in 65
                {
                    let light = cast(f32, step) / 32
                    let rgb = sky * (exposure * gain * coverage * light)
                    let sample: Shading.F32x4 = [rgb.x, rgb.y, rgb.z, coverage]
                    let visible = Shading.gatheredSkyVisibility(sample, sky * exposure, gain)
                    Swag.require(visible >= previous and visible <= 1)
                    if light <= 0.25
                    {
                        Swag.require(Math.isEqualEpsilon(visible, light, 1e-5))
                    }
                    else if light >= 0.5
                    {
                        Swag.require(visible == 1)
                    }

                    previous = visible
                }
            }
        }
    }
}

// Multiple bounces add light back in proportion to the albedo, never past full visibility.
#test
{
    for albedo in [0.0, 0.5, 1.0]
    {
        Swag.require(Math.isEqualEpsilon(Shading.bounceVisibility(1, Shading.splat3(albedo)).x, 1, 1e-3))
        Swag.require(Shading.bounceVisibility(0, Shading.splat3(albedo)).x == 0)
    }

    Swag.require(Math.isEqualEpsilon(Shading.bounceVisibility(0.5, Shading.splat3(0)).x, 0.5, 0.02))
    Swag.require(Shading.bounceVisibility(0.5, Shading.splat3(0.9)).x > Shading.bounceVisibility(0.5, Shading.splat3(0.5)).x)
    Swag.require(Shading.bounceVisibility(0.5, Shading.splat3(0.5)).x > 0.5)
}

// Specular occlusion leaves a lobe inside the open cone whole, hides a lobe outside it, and
// hides more of a lobe as the cone narrows. That of a mirror is whole or hidden.
#test
{
    func specular(cosine, visibility, alpha: f32)->f32
    {
        let mirrored: Shading.F32x3 = [Math.sqrt(1 - cosine * cosine), 0, cosine]
        return Shading.coneVisibility([0, 0, 1], visibility, mirrored, alpha)
    }

    Swag.require(specular(1, 1, 0.1) == 1)
    Swag.require(specular(1, 0.5, 0.1) == 1)
    Swag.require(specular(-1, 0.3, 0.1) == 0)
    let wide   = specular(0.6, 0.8, 0.5)
    let narrow = specular(0.6, 0.3, 0.5)
    Swag.require(wide > narrow and narrow >= 0 and wide <= 1)
    Swag.require(specular(0.9, 0.5, 0) == 1 and specular(0.5, 0.5, 0) == 0)
}

// The half-rate pattern rounds odd dimensions up and never reduces a small frame.
#test
{
    let small = signalSize(.Half, 729, 390)
    Swag.require(small.scale == 1 and small.width == 729 and small.height == 390)
    Swag.require(signalSize(.Half, 958, 1920).scale == 1)
    let half = signalSize(.Half, 1919, 959)
    Swag.require(half.scale == 2 and half.width == 960 and half.height == 480)
    Swag.require(signalSize(.Full, 1920, 1080).scale == 1)
    let glass = transparentSignalSize(.Half, 729, 390)
    Swag.require(glass.columns == 729 and glass.rows == 390)
    let large = transparentSignalSize(.Half, 1920, 1080)
    Swag.require(large.columns >= 853 and large.rows == 480)
}

// Occlusion interpolates between the integer grid rates. Crossing the half-rate threshold
// on either axis does not add work. The other screen-space signals keep their own rates.
#test
{
    let full = occlusionSignalSize(.Full, 1919, 958)
    Swag.require(full.scale == 1 and full.width == 1919 and full.height == 958)
    let small = occlusionSignalSize(.Half, 479, 478)
    Swag.require(small.scale == 1 and small.width == 479 and small.height == 478)

    let below = occlusionSignalSize(.Half, 1919, 958)
    let above = occlusionSignalSize(.Half, 1919, 959)
    Swag.require(below.scale == Shading.FractionalSignalScale and above.scale == 2)
    Swag.require(below.width == 960 and below.height == 480)
    Swag.require(below.width == above.width and below.height == above.height)
    let reflection = reflectionSignalSize(.Half, 1919, 958)
    Swag.require(reflection.width == 960 and reflection.height == 479 and reflection.scale == 2)

    var previous = occlusionSignalSize(.Half, 915, 450)
    for short in 451 to 1024
    {
        let wide = occlusionSignalSize(.Half, 915, short)
        let tall = occlusionSignalSize(.Half, short, 915)
        Swag.require(wide.width == previous.width and wide.height >= previous.height)
        Swag.require(wide.width == tall.height and wide.height == tall.width)
        previous = wide
    }
}

// The first frame with screen-space lighting draws the G-buffer, the linear depth,
// the shared guide at the frame size, the ambient
// occlusion and its history, which blurs it, and copies the lit scene; reflections,
// every level of the hierarchical depth and the test of a camera cut start on the second frame,
// which finds that copy, and diffuse light when asked.
// The recording device checks the state of every resource each pass reads or writes.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    var world: RenderWorld
    renderer.settings.screenSpace.enabled = true
    renderScreenSpace(ref device, ref renderer, 1, 32, 24, ref world)

    Swag.require(livePasses(ref renderer, "g-buffer") == 1)
    Swag.require(livePasses(ref renderer, "linear depth") == 1)
    Swag.require(livePasses(ref renderer, "hierarchical depth") == 0)
    Swag.require(livePasses(ref renderer, "ambient occlusion") == 1)
    Swag.require(livePasses(ref renderer, "signal guide") == 1)
    Swag.require(livePasses(ref renderer, "ambient occlusion blur") == 0)
    Swag.require(livePasses(ref renderer, "ambient occlusion history") == 1)
    Swag.require(livePasses(ref renderer, "camera cut") == 0)
    Swag.require(livePasses(ref renderer, "lit scene copy") == 1)
    Swag.require(livePasses(ref renderer, "reflection trace") == 0)
    Swag.require(renderer.graph.historyCount() == 4)
    Swag.require(renderer.temporal.finished and not renderer.temporal.valid)

    // The recording device has a third color output, which keeps diffuse reflectance.
    var gbuffers = 0
    for desc in device.targetDescs where desc.colorCount == 3
    {
        Swag.require(desc.sampledDepth and desc.samples == 1)
        Swag.require(desc.format == .Rgb10A2 and
                     desc.extraFormats[0] == .Rgba16Float and
                     desc.extraFormats[1] == .Rgba8Srgb)
        gbuffers += 1
    }

    Swag.require(gbuffers == 1)

    renderer.settings.screenSpace.diffuse.enabled = true
    renderScreenSpace(ref device, ref renderer, 2, 32, 24, ref world)
    Swag.require(renderer.temporal.valid)
    Swag.require(livePasses(ref renderer, "reflection trace") == 1)
    Swag.require(livePasses(ref renderer, "reflection resolve") == 1)
    Swag.require(livePasses(ref renderer, "reflections") == 1)
    Swag.require(livePasses(ref renderer, "hierarchical depth") == 2)
    Swag.require(livePasses(ref renderer, "diffuse trace") == 1)
    Swag.require(livePasses(ref renderer, "diffuse blur") == 0)
    Swag.require(livePasses(ref renderer, "indirect diffuse") == 1)
    Swag.require(livePasses(ref renderer, "camera cut") == 1)
    Swag.require(accessOf(ref renderer, "reflection resolve", "camera cut", .Sampled) != null)
    Swag.require(accessOf(ref renderer, "diffuse resolve", "camera cut", .Sampled) != null)
    Swag.require(livePasses(ref renderer, "signal guide") == 1)
    Swag.require(livePasses(ref renderer, "half-resolution signal guide") == 1)
    Swag.require(renderer.graph.historyCount() == 8)

    // Reflections trace and resolve at half resolution, even at this small viewport size.
    // The full-resolution history upsamples their result.
    for pass in renderer.graph.passes where pass.live and pass.kind == .Compute
    {
        for access in renderer.graph.accesses[pass.firstAccess until pass.firstAccess + pass.accessCount] where access.usage == .StorageWrite
        {
            let entry = renderer.graph.resources[access.resource]
            if entry.kind == .Texture and
               entry.history == 0 and
               entry.name != "hierarchical depth" and
               entry.name != "linear depth" and
               entry.name != "camera cut"
            {
                let half = entry.name == "reflection rays" or
                           entry.name == "reflection resolve" or
                           entry.name == "reflection hit distance" or
                           entry.name == "half-resolution signal guide"
                Swag.require(entry.textureDesc.width == (half ? 16 : 32) and
                             entry.textureDesc.height == (half ? 12 : 24),
                             entry.name)
            }

            if entry.kind == .Texture and entry.history != 0 and entry.name == "reflections"
            {
                Swag.require(entry.textureDesc.width == 32 and entry.textureDesc.height == 24, entry.name)
            }
        }
    }
}

// A surface gather takes the place of screen rays even before the first lit history.
// It can run without reflections, and drops back to the screen trace without a volume.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .High})
    var world: RenderWorld
    Swag.require(renderer.settings.screenSpace.diffuse.finalGather == .Adaptive)
    renderer.settings.screenSpace.reflections.enabled = false

    renderScreenSpace(ref device, ref renderer, 1, 33, 25, ref world)
    Swag.require(livePasses(ref renderer, "adaptive final gather") == 1)
    Swag.require(livePasses(ref renderer, "gather history") == 1)
    Swag.require(livePasses(ref renderer, "lit scene copy") == 0)
    Swag.require(livePasses(ref renderer, "diffuse trace") == 0)

    renderer.settings.globalIllumination.enabled = false
    renderScreenSpace(ref device, ref renderer, 2, 33, 25, ref world)
    Swag.require(livePasses(ref renderer, "adaptive final gather") == 0)
    Swag.require(livePasses(ref renderer, "diffuse trace") == 1)
}

// A single-sampled frame with screen-space lighting draws the depth of its opaque draws once, in
// the G-buffer, and copies it into the scene color instead of a depth prepass; a multisampled
// frame keeps its prepass, whose samples the G-buffer does not have.
#test
{
    let counts: [2] u32 = [1, 4]
    for samples in counts
    {
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        var renderer        = expect Renderer.create(gpu, {quality: .Reference})
        var world: RenderWorld
        renderer.settings.screenSpace.enabled = true
        renderer.settings.samples = samples
        renderScreenSpace(ref device, ref renderer, 1, 32, 24, ref world)
        Swag.require(livePasses(ref renderer, "g-buffer") == 1)
        Swag.require(livePasses(ref renderer, "depth copy") == (samples == 1 ? 1 : 0))
        Swag.require(livePasses(ref renderer, "depth prepass") == (samples == 1 ? 0 : 1))
        Swag.require((renderer.screenSpace.depthCopyPipeline.id != 0) == (samples == 1))
        Swag.require(renderer.screenSpace.debugPipeline.id == 0)
        Swag.require(livePasses(ref renderer, "output") == 1)
        renderer.settings.screenSpace.debugView = .MotionVectors
        renderScreenSpace(ref device, ref renderer, 1, 32, 24, ref world)
        Swag.require(renderer.screenSpace.debugPipeline.id != 0)
        Swag.require(livePasses(ref renderer, "screen-space debug view") == 1)
        Swag.require(livePasses(ref renderer, "output") == 0)
    }
}

// Temporal anti-aliasing jitters the projection and resolves the lit scene, multisampled or
// not, into a history after the transparent pass; the output reads it instead of the scene color.
#test
{
    let counts: [2] u32 = [1, 4]
    for samples in counts
    {
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        var renderer        = expect Renderer.create(gpu, {quality: .Reference})
        var world: RenderWorld
        renderer.settings.screenSpace.enabled = true
        renderer.settings.screenSpace.antiAliasing.enabled = true
        renderer.settings.samples = samples
        renderScreenSpace(ref device, ref renderer, 2, 32, 24, ref world)
        Swag.require(livePasses(ref renderer, "anti-aliasing") == 1)
        Swag.require(renderer.temporal.jitter.x != 0 or renderer.temporal.jitter.y != 0)

        var resolved = false
        for pass in renderer.graph.passes where pass.live and pass.name == "output"
        {
            for access in renderer.graph.accesses[pass.firstAccess until pass.firstAccess + pass.accessCount]
            {
                resolved = resolved or renderer.graph.resources[access.resource].name == "anti-aliased scene"
            }
        }

        Swag.require(resolved, "the output reads the anti-aliased scene")
        renderer.settings.screenSpace.antiAliasing.enabled = false
        renderScreenSpace(ref device, ref renderer, 1, 32, 24, ref world)
        Swag.require(livePasses(ref renderer, "anti-aliasing") == 0)
        Swag.require(renderer.temporal.jitter.x == 0 and renderer.temporal.jitter.y == 0)
    }
}

// With transparent draws, the anti-aliasing copies the opaque scene before the transparent pass
// and keeps a reactive mask, which the next frame reads; from the second frame it also reads the
// camera cut flag. Without transparent draws, or with a zero response, it does neither.
#test
{
    for variant in 6
    {
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        var renderer        = expect Renderer.create(gpu, {quality: .Reference})
        renderer.settings.screenSpace.enabled = true
        renderer.settings.screenSpace.antiAliasing.enabled = true
        let upscaling = variant >= 3
        if upscaling
        {
            renderer.settings.resolution.maxScale = 0.5
        }

        if variant % 3 == 2
        {
            renderer.settings.screenSpace.antiAliasing.transparencyResponse = 0
        }

        var scene = screenCube()
        if variant % 3 != 1
        {
            scene.materials[0].alphaMode = .Blend
            scene.meshes[0].primitives[0].material = 0
        }

        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        var camera: OrbitCamera
        camera.fit(scene.bounds())
        let target = expect gpu.createTarget({width: 32, height: 24})
        defer gpu.destroyTarget(target)
        for _ in 2
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        let reactive = variant % 3 == 0
        Swag.require(livePasses(ref renderer, "opaque scene copy") == (reactive ? 1 : 0))
        Swag.require(livePasses(ref renderer, "camera cut") == 1)

        var reads: [3] bool
        let resolve = upscaling ? "temporal upscale" : "anti-aliasing"
        for pass in renderer.graph.passes where pass.live and pass.name == resolve
        {
            for access in renderer.graph.accesses[pass.firstAccess until pass.firstAccess + pass.accessCount]
            {
                let name = renderer.graph.resources[access.resource].name
                reads[0] = reads[0] or name == "opaque scene"
                reads[1] = reads[1] or name == "anti-aliasing reactive mask"
                reads[2] = reads[2] or name == "camera cut"
            }
        }

        Swag.require(reads[0] == reactive and reads[2])

        // The upscaler stores the mask with the weights, without a separate image.
        Swag.require(reads[1] == (reactive and not upscaling))

        if variant == 0
        {
            world.setTransform(world.instanceOf(0), Matrix4x4.createTranslation({100, 0, 0}))
            for frame in 2
            {
                expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
                Swag.require(livePasses(ref renderer, "opaque scene copy") == 0)
                let mask = "anti-aliasing reactive mask"
                Swag.require(accessOf(ref renderer, resolve, mask, .StorageWrite) == null)
                Swag.require((accessOf(ref renderer, resolve, mask, .Sampled) != null) == (frame == 0))
            }
        }
    }
}

// Without the settings asking for it, or on a device without storage textures, a frame has no
// screen-space pass and keeps no history.
#test
{
    for variant in 2
    {
        var device: RecordingDevice
        if variant == 1
        {
            device.featureSet.storageTextures = false
        }

        let gpu: IDevice = ref device
        var renderer     = expect Renderer.create(gpu, {quality: .Reference})
        renderer.settings.screenSpace.enabled = variant == 1
        renderScreenSpace(ref device, ref renderer, 2, 32, 24)
        Swag.require(livePasses(ref renderer, "g-buffer") == 0)
        Swag.require(livePasses(ref renderer, "hierarchical depth") == 0)
        Swag.require(renderer.graph.historyCount() == 0)
        Swag.require(not renderer.temporal.valid)
    }
}

// A frame of another size starts over: its histories are new, so it traces no reflections and
// writes only linear depth until the next frame.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    var world: RenderWorld
    renderer.settings.screenSpace.enabled = true
    renderScreenSpace(ref device, ref renderer, 2, 32, 24, ref world)
    Swag.require(livePasses(ref renderer, "reflection trace") == 1)
    renderScreenSpace(ref device, ref renderer, 1, 40, 30, ref world)
    Swag.require(not renderer.temporal.valid)
    Swag.require(livePasses(ref renderer, "reflection trace") == 0)
    Swag.require(livePasses(ref renderer, "linear depth") == 1)
    Swag.require(livePasses(ref renderer, "hierarchical depth") == 0)
    renderScreenSpace(ref device, ref renderer, 1, 40, 30, ref world)
    Swag.require(livePasses(ref renderer, "hierarchical depth") == 2)
}

// Without ray consumers a jittered frame needs depth but no HDR mip chain.
// Re-enabling reflections must seed the lit history again before tracing.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    var world: RenderWorld
    renderer.settings.screenSpace.enabled = true
    renderer.settings.screenSpace.antiAliasing.enabled = true
    renderer.settings.screenSpace.reflections.enabled  = false
    renderer.settings.screenSpace.occlusion.enabled    = false
    renderScreenSpace(ref device, ref renderer, 2, 97, 73, ref world)

    // The anti-aliased scene, the count of the frames it holds, and the linear depth.
    Swag.require(renderer.graph.historyCount() == 3)
    Swag.require(renderer.screenSpace.antiAliasingPipeline.id != 0 and renderer.screenSpace.gtaoPipeline.id == 0)
    Swag.require(renderer.screenSpace.guidePipeline.id == 0)
    Swag.require(renderer.screenSpace.tracePipelines[0].id == 0 and renderer.screenSpace.tracePipelines[1].id == 0)
    Swag.require(livePasses(ref renderer, "lit scene copy") == 0)
    Swag.require(livePasses(ref renderer, "linear depth") == 1)
    Swag.require(livePasses(ref renderer, "anti-aliasing") == 1)
    for resource in renderer.graph.resources
    {
        Swag.require(resource.name != "lit scene" and resource.name != "hierarchical depth")
    }

    renderer.settings.screenSpace.reflections.enabled = true
    renderScreenSpace(ref device, ref renderer, 2, 97, 73, ref world)
    Swag.require(livePasses(ref renderer, "reflection trace") == 1)
    Swag.require(renderer.screenSpace.guidePipeline.id != 0)
    let trace = renderer.screenSpace.tracePipelines[0].id
    Swag.require(trace != 0)
    renderer.settings.screenSpace.reflections.enabled = false
    renderScreenSpace(ref device, ref renderer, 1, 97, 73, ref world)
    Swag.require(livePasses(ref renderer, "lit scene copy") == 0)
    renderer.settings.screenSpace.reflections.enabled = true
    renderScreenSpace(ref device, ref renderer, 1, 97, 73, ref world)
    Swag.require(renderer.screenSpace.tracePipelines[0].id == trace)
    Swag.require(renderer.temporal.valid and livePasses(ref renderer, "lit scene copy") == 1)
    Swag.require(livePasses(ref renderer, "reflection trace") == 0)
    renderScreenSpace(ref device, ref renderer, 1, 97, 73, ref world)
    Swag.require(livePasses(ref renderer, "reflection trace") == 1)
}

// Every input of the light of the reflections restarts the age that shortens their history: the
// headlight that stands in for the lights, the probes and the reach of the rays. A headlight a
// scene light replaces is none of them.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.solarSky.enabled          = false
    renderer.settings.headlight                 = 1
    renderer.settings.screenSpace.enabled       = true
    renderer.settings.tracedReflections.enabled = true
    var scene = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)

    // Draws two frames and returns the age after the first.
    let ageAfterEdit = func|ref renderer, ref camera, target|(world: *const RenderWorld)->u32
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
        let result = renderer.screenSpace.reflectionAge
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
        Swag.require(renderer.screenSpace.reflectionAge == result + 1, "an unchanged frame restarts the reflections")
        return result
    }

    discard ageAfterEdit(ref world)
    Swag.require(ageAfterEdit(ref world) > 0)
    renderer.settings.headlight *= 0.5
    Swag.require(ageAfterEdit(ref world) == 0, "the headlight does not restart the reflections")
    renderer.settings.tracedReflections.distance *= 0.5
    Swag.require(ageAfterEdit(ref world) == 0, "the reach of the rays does not restart the reflections")
    renderer.settings.globalIllumination.enabled = true
    Swag.require(ageAfterEdit(ref world) == 0, "the probes do not restart the reflections")
    Swag.require(cast #bit (u32, renderer.globalIllumination.constants.params[3]) == renderer.globalIllumination.lightingFrame)
    renderer.settings.globalIllumination.enabled = false
    Swag.require(ageAfterEdit(ref world) == 0, "the end of the probes does not restart the reflections")
    discard world.addLight(Light{kind: .Point, intensity: 10}, Matrix4x4.createTranslation({0, 5, 0}))
    Swag.require(ageAfterEdit(ref world) == 0)
    renderer.settings.headlight *= 0.5
    Swag.require(ageAfterEdit(ref world) > 0, "a headlight that lights nothing restarts the reflections")
}

// Draws a frame of `world` and returns the radius its occlusion pass searched.
func occlusionReach(device: *RecordingDevice, renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle)->f32
{
    let start = device.submissions.count
    expect renderer.render(world, camera, target, {0, 0, 0, 1})
    for ref submission in device.submissions.toSlice()[start until device.submissions.count]
    {
        var pipeline = 0_u64
        for command in submission.commands
        {
            if command.kind == .SetPipeline
            {
                pipeline = command.pipeline.id
            }
            else if command.kind == .SetPushConstants and pipeline == renderer.screenSpace.gtaoPipeline.id
            {
                return cast(*const Shading.GtaoPush, ref submission.uniforms[command.dataOffset]).radius
            }
        }
    }

    return -1
}

// The ambient occlusion keeps its configured reach until the probes are first updated, and only
// then leaves the light beyond their near field to them.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.solarSky.enabled                    = false
    renderer.settings.screenSpace.enabled                 = true
    renderer.settings.screenSpace.occlusion.enabled       = true
    renderer.settings.screenSpace.occlusion.radius        = 1000
    renderer.settings.globalIllumination.useRadianceCache = false
    var scene = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)

    Swag.require(occlusionReach(ref device, ref renderer, ref world, camera, target) == 1000)
    renderer.settings.globalIllumination.enabled = true
    let pending = occlusionReach(ref device, ref renderer, ref world, camera, target)
    Swag.require(renderer.globalIllumination.active and not renderer.globalIllumination.updated)
    Swag.require(pending == 1000, "the occlusion lost its reach to probes that hold no light")

    expect renderer.upload(ref scene)
    let updated = occlusionReach(ref device, ref renderer, ref world, camera, target)
    Swag.require(renderer.globalIllumination.updated)
    Swag.require(updated == 0.5_f32 * renderer.globalIllumination.volume.spacing[0])
}
