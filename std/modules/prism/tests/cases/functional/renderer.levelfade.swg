#global private

using Core, Core.Math

// Four levels of detail, finest first: their errors cover a pixel at a scale of 100, 25 and
// about 6 local units per pixel.
func fadeLevels()->[4] GpuMeshLevel
{
    var result: [4] GpuMeshLevel
    result[1].error = 0.01
    result[2].error = 0.04
    result[3].error = 0.16
    return result
}

// A draw takes the coarsest resident level whose error covers at most the pixels allowed; it
// takes a finer level at once, and a coarser one only when that level's error stays within the
// hysteresis share, so that a draw at a threshold keeps its level.
#test
{
    let levels = fadeLevels()
    let slice  = levels[0 until 4]

    // Without a current level: the coarsest within one pixel, the finest resident at least.
    Swag.require(chooseLevel(slice, 0, NoLevel, 5, 1, 0.25) == 3)
    Swag.require(chooseLevel(slice, 0, NoLevel, 10, 1, 0.25) == 2)
    Swag.require(chooseLevel(slice, 0, NoLevel, 200, 1, 0.25) == 0)
    Swag.require(chooseLevel(slice, 2, NoLevel, 200, 1, 0.25) == 2)
    Swag.require(chooseLevel(slice, 0, NoLevel, 5, 0, 0.25) == 0)
    let flat: [3] GpuMeshLevel = [{}, {}, {}]
    Swag.require(chooseLevel(flat[0 until 3], 0, 2, 5, 0, 0.25) == 0)
    Swag.require(chooseLevel(flat[0 until 3], 1, 2, 5, 0, 0.25) == 1)

    // At 5.5 units a pixel, level 3 covers 0.88 pixels: within one, not within three quarters,
    // so a draw of level 2 keeps it; at 4.5 (0.72 pixels) it moves.
    Swag.require(chooseLevel(slice, 0, 2, 5.5, 1, 0.25) == 2)
    Swag.require(chooseLevel(slice, 0, 2, 4.5, 1, 0.25) == 3)
    Swag.require(chooseLevel(slice, 0, 2, 5.5, 1, 0) == 3)

    // Finer at once: at 6.5, level 3 covers 1.04 pixels.
    Swag.require(chooseLevel(slice, 0, 3, 6.5, 1, 0.25) == 2)

    // A current level no longer resident gives way to the finest resident one the screen needs.
    Swag.require(chooseLevel(slice, 3, 1, 200, 1, 0.25) == 3)
}

// A change of level crossfades over the duration: the outgoing level keeps the pixels the
// incoming one does not take, the share of the incoming one growing each frame until it alone
// is drawn. A change back during a crossfade reverses it from where it stands, a duration of
// zero switches at once, an evicted level ends a crossfade, and a draw no frame drew is forgotten.
#test
{
    let levels = fadeLevels()
    let slice  = levels[0 until 4]
    var fades: LevelFades
    fades.duration = 4
    fades.unit     = .Frames

    // First seen far away: the coarsest level, without a crossfade.
    fades.beginFrame()
    var choice = fades.advance(1, slice, 0, 5, 1)
    Swag.require(choice.level == 3 and choice.next == NoLevel and fades.fading == 0)

    // A clock that just started has no elapsed time. The incoming level
    // stays pending until the next nonzero step, with no second full draw.
    fades.unit = .Seconds
    fades.beginFrame()
    choice = fades.advance(1, slice, 0, 10, 1)
    Swag.require(choice.level == 3 and choice.next == NoLevel and fades.fading == 1)
    fades.unit = .Frames

    // Closer: level 2 fades in over four frames.
    for frame in 1 until 4
    {
        fades.beginFrame()
        choice = fades.advance(1, slice, 0, 10, 1)
        Swag.require(choice.level == 3 and choice.next == 2 and fades.fading == 1)
        Swag.require(Math.abs(choice.fade - cast(f32, frame) / 4) < 1e-5, "the crossfade does not advance by a quarter a frame")
    }

    fades.beginFrame()
    choice = fades.advance(1, slice, 0, 10, 1)
    Swag.require(choice.level == 2 and choice.next == NoLevel and fades.fading == 0)

    // Within the hysteresis band nothing changes, frame after frame.
    for _ in 8
    {
        fades.beginFrame()
        choice = fades.advance(1, slice, 0, 5.5, 1)
        Swag.require(choice.level == 2 and choice.next == NoLevel)
    }

    // Away again, then back before the end: the crossfade turns around from its half.
    fades.beginFrame()
    discard fades.advance(1, slice, 0, 4, 1)
    fades.beginFrame()
    choice = fades.advance(1, slice, 0, 4, 1)
    Swag.require(choice.level == 2 and choice.next == 3 and Math.abs(choice.fade - 0.5) < 1e-5)
    fades.beginFrame()
    choice = fades.advance(1, slice, 0, 10, 1)
    Swag.require(choice.level == 3 and choice.next == 2 and Math.abs(choice.fade - 0.75) < 1e-5, "the reversed crossfade did not continue")
    fades.beginFrame()
    choice = fades.advance(1, slice, 0, 10, 1)
    Swag.require(choice.level == 2 and choice.next == NoLevel)

    // Level 2 evicted during a crossfade toward it: the draw stays on what remains.
    fades.beginFrame()
    discard fades.advance(1, slice, 0, 4, 1)
    fades.beginFrame()
    choice = fades.advance(1, slice, 3, 4, 1)
    Swag.require(choice.level == 3 and choice.next == NoLevel)

    // Not drawn for a frame: forgotten, and seen again at its level without a crossfade.
    fades.beginFrame()
    fades.beginFrame()
    Swag.require(fades.transitions.count == 0)
    choice = fades.advance(1, slice, 0, 200, 1)
    Swag.require(choice.level == 0 and choice.next == NoLevel)

    // Each draw keeps its own state; no duration switches at once.
    fades.duration = 0
    fades.beginFrame()
    discard fades.advance(1, slice, 0, 200, 1)
    choice = fades.advance(2, slice, 0, 5, 1)
    Swag.require(choice.level == 3)
    fades.beginFrame()
    choice = fades.advance(1, slice, 0, 4, 1)
    Swag.require(choice.level == 3 and choice.next == NoLevel and fades.fading == 0)
}

// A delivery must not replace the portion of the silhouette already drawn by the intermediate level.
#test
{
    var levels: [3] GpuMeshLevel
    levels[0].error = 0.6
    levels[1].error = 1.2
    levels[2].error = 2
    var fades: LevelFades
    fades.unit     = .Frames
    fades.duration = 8

    fades.beginFrame()
    let coarse = fades.advance(1, levels, 2, 1, 1)
    Swag.require(coarse.level == 2 and coarse.next == NoLevel)
    for _ in 3
    {
        fades.beginFrame()
        discard fades.advance(1, levels, 1, 1, 1)
    }

    fades.beginFrame()
    let half = fades.advance(1, levels, 1, 1, 1)
    Swag.require(half.level == 2 and half.next == 1 and half.fade == 0.5)

    fades.beginFrame()
    fades.step = 0
    let delivered = fades.advance(1, levels, 0, 1, 1)
    Swag.require(delivered.level == half.level and delivered.next == half.next and delivered.fade == half.fade)
    fades.beginFrame()
    let continuing = fades.advance(1, levels, 0, 1, 1)
    Swag.require(continuing.level == 2 and continuing.next == 1 and continuing.fade == 0.875)
    fades.beginFrame()
    let settled = fades.advance(1, levels, 0, 1, 1)
    Swag.require(settled.level == 1 and settled.next == NoLevel)
    fades.beginFrame()
    let finalFade = fades.advance(1, levels, 0, 1, 1)
    Swag.require(finalFade.level == 1 and finalFade.next == 0 and finalFade.fade == 0.125)

    // A close camera cut must still leave levels whose error is plainly visible at once.
    fades.beginFrame()
    let cut = fades.advance(1, levels, 0, 4, 1)
    Swag.require(cut.level == 0 and cut.next == NoLevel)
}

// Returns a streamed primitive of four levels of `bytes` bytes each, finest first, seen where a
// local unit covers `scale` pixels, holding the levels from `resident` on.
func plannedMesh(bytes: [4] u64, scale: f32, resident: u32, seen: bool = true)->StreamedMesh
{
    let levels = fadeLevels()
    var result: StreamedMesh
    result.stage    = .Levels
    result.scale    = scale
    result.seen     = seen
    result.resident = resident
    result.drawn    = NoLevel
    for level in 4
    {
        result.levels.add(StreamedMeshLevel{error: levels[level].error, indexCount: 3, bytes: bytes[level]})
    }

    return result
}

// The memory plan keeps the coarsest level of every primitive whatever the budget, then gives
// the finer levels by need, most needed first: the level whose absence would cost the most pixels.
// A resident level counts twice, so over the budget the least needed resident level goes first,
// never a coarsest one. A level finer than the screen needs is not kept for a primitive the
// frame drew, and one the frame did not draw keeps its levels until their memory goes to others.
#test
{
    let bytes: [4] u64 = [800, 400, 200, 100]
    var streaming      = MeshStreaming.create(null, false)
    defer Memory.delete(streaming)

    // Near (level 0 wanted) and farther (level 2 wanted), nothing resident beyond the coarsest.
    streaming.meshes.add(plannedMesh(bytes, 200, 3))
    streaming.meshes.add(plannedMesh(bytes, 25, 3))
    streaming.active.add(0)
    streaming.active.add(1)
    let near = ref streaming.meshes[0]
    let far  = ref streaming.meshes[1]

    // Needs: near level 2 is 32 pixels, level 1 8, level 0 2; far level 2 is 4 pixels.
    streaming.plan(1000)
    Swag.require(near.target == 1 and far.target == 2, "the plan did not give the levels by need")
    streaming.plan(Swag.U64.Max)
    Swag.require(near.target == 0 and far.target == 2, "a level finer than the screen needs was planned")
    Swag.require(streaming.clusterBudget == Swag.U64.Max - 1800 and streaming.planScratch.keys.isEmpty())
    streaming.plan(1800)
    Swag.require(near.target == 0 and far.target == 2 and not streaming.clusterBudget)
    streaming.plan(150)
    Swag.require(not streaming.clusterBudget and streaming.planScratch.keys.isEmpty())
    Swag.require(near.target == 3 and far.target == 3, "a budget below the coarsest levels must keep them")

    // Every level of the near one resident: its level 0, needed least, is the one evicted.
    near.resident = 0
    far.resident  = 2
    streaming.plan(1000)
    Swag.require(near.target == 1 and far.target == 2, "the plan did not evict the least needed level")

    // Seen from farther (level 2 is enough) and drawn at level 2: levels 0 and 1 are released
    // when the budget needs them, or once the screen has not needed them for a while. A draw still showing level 1 keeps it.
    // They stay resident for `RetainedPlans` plans after the screen needed them, then go.
    near.scale = 25
    near.drawn = 2
    streaming.plan(Swag.U64.Max)
    Swag.require(near.target == 0, "the levels the screen needed a moment ago were released at once")
    for _ in MeshStreaming.RetainedPlans
    {
        streaming.plan(Swag.U64.Max)
    }

    Swag.require(near.target == 2)
    near.drawn = 1
    streaming.plan(Swag.U64.Max)
    Swag.require(near.target == 1)

    // Unseen, a primitive keeps its resident levels while the budget holds them, and loses them
    // first when it does not.
    near.seen     = false
    near.resident = 0
    streaming.plan(Swag.U64.Max)
    Swag.require(near.target == 0)
    streaming.plan(1000)
    Swag.require(near.target == 1 and far.target == 2, "an unseen primitive must lose its levels first")
}

// A generated scene to drive the level logic through camera paths: pieces of eight levels of
// detail at different distances, seen by a camera that moves along a distance per frame. Each
// frame draws every visible piece through `LevelFades`, then plans and loads as the renderer
// does: deliveries first, the memory plan, the requests for the levels it gives and the drop of
// those finer. A level takes `RigLatency` frames to arrive at least, and the loader reads
// `bandwidth` bytes a frame, the most urgent load first.
const RigLevels  = 8
const RigPixels  = 1000_f32     // Pixels one local unit covers at a distance of one.
const RigAllowed = 1_f32        // Pixels a level's error may cover.
const RigLatency = 2_u32
const RigPlain   = 4_f32     // Pixels a level covers beyond which it is plainly too coarse.

// A load in flight: level `level` of piece `piece`.
struct RigLoad
{
    piece:     u32
    level:     u32
    remaining: u64
    age:       u32
    priority:  f32
}

// A piece of the scene, `offset` units behind the camera's distance.
struct RigPiece
{
    offset:  f32
    radius:  f32  = 0.5
    visible: bool = true
    held:    [RigLevels] bool     // The levels on the GPU, as the loads delivered them.
}

// What the camera drew of one piece in one frame.
struct RigSample
{
    level: u32 = NoLevel     // Level drawn, or faded from.
    next:  u32 = NoLevel     // Level it fades toward.
    fade:  f32
    error: f32      // Pixels the error of the coarser level drawn covers.
    shown: f32      // Pixels the error of the level that covers most of the pixels covers.
    gap:   bool     // Whether a level drawn is not on the GPU.
    drawn: bool
}

#[Swag.NoCopy]
struct LodRig
{
    streaming: maybe *MeshStreaming
    fades:     LevelFades
    levels:    [RigLevels] GpuMeshLevel
    bytes:     [RigLevels] u64
    pieces:    Array!{RigPiece}
    loads:     Array!{RigLoad}
    samples:   Array!{RigSample}     // Frame after frame, each of the pieces.
    bandwidth: u64 = 40000
    budget:    u64 = Swag.U64.Max
    frames:    u32
    requested: u32     // Levels asked for since the start.
    dropped:   u32     // Levels dropped since the start.
}

impl LodRig
{
    // Returns the level `level` error: none for the finest, then doubling from 0.003 units, so
    // that level 7 stays within one pixel where a unit covers five.
    func errorOf(level: u32)->f32 => level ? 0.0015_f32 * cast(f32, 1 << level) : 0

    // Starts a scene of pieces at `offsets` units behind the camera, each holding its coarsest
    // level and streaming through `proxy` and coarser at all times.
    mtd start(offsets: [..] const f32, proxy: u32 = RigLevels - 1)
    {
        .streaming      = MeshStreaming.create(null, false)
        .fades.unit     = .Frames
        .fades.duration = 15
        for level in RigLevels
        {
            .levels[level].error = errorOf(cast(u32, level))
            .bytes[level]        = 64000_u64 >> level
        }

        for offset, index in offsets
        {
            var piece: RigPiece
            piece.offset = offset
            piece.held[RigLevels - 1] = true
            .pieces.add(piece)

            var streamed: StreamedMesh
            streamed.stage    = .Levels
            streamed.resident = RigLevels - 1
            streamed.drawn    = NoLevel
            streamed.proxy    = proxy
            for level in RigLevels
            {
                streamed.levels.add(StreamedMeshLevel{error: .levels[level].error, indexCount: 3, bytes: .bytes[level]})
            }

            .streams().meshes.add(streamed)
            .streams().active.add(cast(u32, index))
        }
    }

    mtd streams()->*MeshStreaming => unwrap .streaming

    mtd drop()
    {
        Memory.delete(.streams())
    }

    // The pixels one local unit covers for piece `index`, the camera being `distance` away.
    mtd const scaleOf(index: u32, distance: f32)->f32
    {
        let piece = .pieces[index]
        return RigPixels / Math.max(distance + piece.offset - piece.radius, 0.0001_f32)
    }

    // Draws one frame with the camera at `distance`, then streams.
    mtd step(distance: f32)
    {
        .fades.beginFrame()
        let slice = .levels[0 until RigLevels]
        for index in .pieces.count
        {
            var sample: RigSample
            let piece = ref .pieces[index]
            if not piece.visible
            {
                .samples.add(sample)
                continue
            }

            let scale  = .scaleOf(cast(u32, index), distance)
            let choice = .fades.advance(cast(u64, index), slice, .streams().meshes[index].resident, scale, RigAllowed)
            sample.drawn = true
            sample.level = choice.level
            sample.next  = choice.next
            sample.fade  = choice.fade
            sample.gap   = not piece.held[choice.level] or (choice.next != NoLevel and not piece.held[choice.next])
            sample.error = .levels[choice.level].error * scale
            sample.shown = sample.error
            if choice.next != NoLevel
            {
                sample.error = Math.max(sample.error, .levels[choice.next].error * scale)
                sample.shown = choice.fade < 0.5 ? sample.shown : .levels[choice.next].error * scale
            }

            .samples.add(sample)

            let streamed = ref .streams().meshes[index]
            streamed.seen     = true
            streamed.scale    = Math.max(streamed.scale, scale)
            streamed.coverage = 0.1
            streamed.drawn    = Math.min(streamed.drawn, choice.next != NoLevel ? Math.min(choice.level, choice.next) : choice.level)
        }

        .deliver()
        .streams().plan(.budget)
        .request()
        .release()

        for ref streamed in .streams().meshes
        {
            streamed.scale    = 0
            streamed.coverage = 0
            streamed.seen     = false
            streamed.drawn    = NoLevel
        }
    }

    // The loader: reads the most urgent loads within the bandwidth; a level delivered becomes the
    // finest resident one when it is finer than it, as `writeLevel` does.
    mtd deliver()
    {
        var room = .bandwidth
        var done: Array!{u32}
        for ref load in .loads
        {
            load.age += 1
        }

        while room
        {
            var best = NoLevel
            for index in .loads.count where .loads[index].age >= RigLatency and .loads[index].remaining
            {
                if best == NoLevel or .loads[index].priority > .loads[best].priority
                {
                    best = cast(u32, index)
                }
            }

            if best == NoLevel
            {
                break
            }

            let load = ref .loads[best]
            let part = Math.min(room, load.remaining)
            load.remaining -= part
            room -= part
        }

        var index = 0_u64
        while index < .loads.count
        {
            let load = .loads[index]
            if load.remaining
            {
                index += 1
                continue
            }

            .pieces[load.piece].held[load.level] = true
            let streamed = ref .streams().meshes[load.piece]
            streamed.resident = Math.min(streamed.resident, load.level)
            .loads.removeAt(index)
        }
    }

    // Asks for the levels the plan gives each piece and it does not hold, and forgets the loads
    // of the finer ones, as `updateLevels` does.
    mtd request()
    {
        for index in .pieces.count
        {
            let streamed = ref .streams().meshes[index]
            var load     = 0_u64
            while load < .loads.count
            {
                if .loads[load].piece == index and .loads[load].level < streamed.target
                {
                    .loads.removeAt(load)
                    continue
                }

                load += 1
            }

            for level in streamed.target until streamed.resident
            {
                var asked = false
                for ref other in .loads where other.piece == index and other.level == level
                {
                    other.priority = .streams().levelPriority(streamed, cast(u32, level))
                    asked = true
                }

                if not asked
                {
                    .loads.add({piece: cast(u32, index), level: cast(u32, level), remaining: .bytes[level], priority: .streams().levelPriority(streamed, cast(u32, level))})
                    .requested += 1
                }
            }
        }
    }

    // Drops the levels finer than the plan gives, as `dropMeshLevels` does.
    mtd release()
    {
        for index in .pieces.count
        {
            let streamed = ref .streams().meshes[index]
            if streamed.resident >= streamed.target
            {
                continue
            }

            for level in streamed.resident until streamed.target
            {
                .pieces[index].held[level] = false
                .dropped += 1
            }

            streamed.resident = streamed.target
        }
    }

    // Returns the sample of piece `index` in frame `frame`.
    mtd const sample(frame, index: u32)->RigSample => .samples[frame * cast(u32, .pieces.count) + index]

    // Returns the bytes of the levels held.
    mtd const heldBytes()->u64
    {
        var total = 0_u64
        for piece in .pieces
        {
            for level in RigLevels where piece.held[level]
            {
                total += .bytes[level]
            }
        }

        return total
    }

    // Returns the finest level piece `index` drew in frame `frame`.
    mtd const finest(frame, index: u32)->u32
    {
        let s = .sample(frame, index)
        return s.next != NoLevel ? Math.min(s.level, s.next) : s.level
    }

    // Draws `frames` frames at a distance moving geometrically from `start` to `end`.
    mtd glide(start, end: f32, frames: u32)
    {
        for frame in frames
        {
            let along = cast(f32, frame + 1) / cast(f32, frames)
            .step(start * Math.pow(end / start, along))
        }
    }

    // Draws `frames` frames at a fixed distance.
    mtd hold(distance: f32, frames: u32)
    {
        for _ in frames
        {
            .step(distance)
        }
    }
}

// Pieces a few units apart, the nearest first.
const RigOffsets: [6] f32 = [0, 1.5, 4, 9, 20, 45]

// A camera gliding in and out of the scene: every level is drawn and resident whenever it is
// needed, never one missing, and each draw stays within a small excess of the pixels allowed
// while the loads keep up with the motion.
#test
{
    var rig: LodRig
    rig.start(RigOffsets[0 until 6])
    defer rig.drop()

    rig.hold(160, 6)
    rig.glide(160, 3, 240)
    rig.hold(3, 20)
    rig.glide(3, 160, 240)

    var worst      = 0_f32
    var worstFrame = 0_u32
    for frame in cast(u32, rig.samples.count / rig.pieces.count) where frame >= 20
    {
        for index in rig.pieces.count
        {
            let s = rig.sample(frame, cast(u32, index))
            Swag.require(not s.gap, "a smooth glide drew a level that is not on the GPU")
            if s.error > worst
            {
                worst      = s.error
                worstFrame = frame
            }
        }
    }

    Console.printf("smooth glide: worst error % pixels at frame %, % levels asked for, % dropped\n", worst, worstFrame, rig.requested, rig.dropped)
    Swag.require(worst <= RigAllowed * 1.5, "a smooth glide drew a level far coarser than the screen allows")
}

// A camera jumping from far to near: the draws keep the levels they had, never a coarser one, and
// reach the detail the screen needs within the time the loads take.
#test
{
    var rig: LodRig
    rig.start(RigOffsets[0 until 6])
    defer rig.drop()

    // Close first, so that the pieces hold their fine levels, then far enough to need less.
    rig.hold(3, 40)
    rig.hold(60, MeshStreaming.RetainedPlans + 20)
    let before   = cast(u32, rig.samples.count / rig.pieces.count) - 1
    let farBytes = rig.heldBytes()
    rig.hold(3, 40)
    let owed = rig.heldBytes() - farBytes

    let jump    = before + 1
    var settled = 0_u32
    for index in rig.pieces.count
    {
        let level = cast(u32, index)
        Swag.require(rig.finest(jump, level) <= rig.finest(before, level), "a jump toward the camera drew a coarser level than before")
        Swag.require(rig.finest(jump, level) < RigLevels - 1 or rig.finest(before, level) == RigLevels - 1, "a jump toward the camera fell back to the coarsest level")
    }

    var plain = 0_u32
    for frame in 40
    {
        var worst  = 0_f32
        var coarse = false
        for index in rig.pieces.count
        {
            let s = rig.sample(jump + cast(u32, frame), cast(u32, index))
            Swag.require(not s.gap, "a jump drew a level that is not on the GPU")
            worst  = Math.max(worst, s.error)
            coarse = coarse or s.shown > RigAllowed * RigPlain
        }

        if coarse
        {
            plain += 1
        }

        if worst <= RigAllowed * 1.5 and not settled
        {
            settled = cast(u32, frame) + 1
        }
    }

    Console.printf("far to near jump: settled after % frames, % frames of plainly coarse draws, % bytes owed\n", settled, plain, owed)

    // A draw may wait for the data it needs, and the outgoing level carries the first half of the
    // crossfade: once the loads are done, a plainly coarse level does not stay longer.
    let waiting = cast(u32, (owed + rig.bandwidth - 1) / rig.bandwidth) + RigLatency + 2 + cast(u32, rig.fades.duration) / 2 + 1
    Swag.require(plain <= waiting, "a jump kept drawing a plainly coarse level after its loads")

    // The loads read the bytes the jump asks for at the loader's pace, then the last crossfade ends.
    let readable = cast(u32, (owed + rig.bandwidth - 1) / rig.bandwidth) + RigLatency + cast(u32, rig.fades.duration) + 2
    Swag.require(settled and settled <= readable, "a jump did not settle within the time of its loads")
}

// A camera jumping near and far every few frames: a piece that leaves for a moment and comes back
// finds its fine levels still resident when the memory holds them, so that going back and forth
// draws no coarse level and loads nothing again.
#test
{
    var rig: LodRig
    rig.start(RigOffsets[0 until 6])
    defer rig.drop()

    rig.hold(3, 60)
    let loaded = rig.requested
    for _ in 6
    {
        rig.hold(80, 8)
        rig.hold(3, 8)
    }

    var coarse = 0_u32
    let frames = cast(u32, rig.samples.count / rig.pieces.count)
    for frame in 60 until frames
    {
        for index in rig.pieces.count
        {
            let s = rig.sample(frame, cast(u32, index))
            Swag.require(not s.gap, "a back and forth drew a level that is not on the GPU")
            if s.shown > RigAllowed * RigPlain
            {
                coarse += 1
            }
        }
    }

    Console.printf("back and forth: % coarse draws, % levels asked for again, % dropped\n", coarse, rig.requested - loaded, rig.dropped)
    Swag.require(coarse == 0, "a back and forth drew a coarse level over resident detail")
    Swag.require(rig.requested == loaded, "a back and forth loaded levels again that the memory could hold")
}

// A camera stepping back for a while and returning: while the memory holds them, the levels the
// pieces had keep resident after the view stops needing them, as the clusters do for
// `RetainedPlans` plans, so that the return draws their detail at once and loads nothing.
#test
{
    var rig: LodRig
    rig.start(RigOffsets[0 until 6])
    defer rig.drop()

    rig.hold(3, 60)
    rig.hold(90, 30)
    let loaded = rig.requested
    let before = cast(u32, rig.samples.count / rig.pieces.count)
    rig.hold(3, 30)

    var plain = 0_u32
    for frame in before until before + 30
    {
        for index in rig.pieces.count
        {
            let s = rig.sample(frame, cast(u32, index))
            Swag.require(not s.gap, "a return drew a level that is not on the GPU")
            if s.shown > RigAllowed * RigPlain
            {
                plain += 1
            }
        }
    }

    Console.printf("step back and return: % plainly coarse draws, % levels asked for again, % dropped\n", plain, rig.requested - loaded, rig.dropped)
    Swag.require(plain == 0, "a return drew a plainly coarse level over detail the memory could have kept")
    Swag.require(rig.requested == loaded, "a return loaded levels again that the memory could have kept")
}

// A tight memory budget with a camera that glides and jumps: the levels held stay within it, but
// for the coarsest of every piece, no draw shows a level that is not on the GPU, and the pieces
// the camera is nearest to are the first to get their detail.
#test
{
    var rig: LodRig
    rig.start(RigOffsets[0 until 6])
    defer rig.drop()
    rig.budget = 300000

    var fixed = 0_u64
    for _ in 6
    {
        fixed += rig.bytes[RigLevels - 1]
    }

    rig.hold(100, 20)
    rig.glide(100, 3, 120)
    rig.hold(3, 20)
    rig.hold(100, 10)
    rig.hold(5, 10)
    rig.glide(5, 30, 60)
    rig.hold(2, 30)

    let frames = cast(u32, rig.samples.count / rig.pieces.count)
    for frame in frames
    {
        for index in rig.pieces.count
        {
            let s = rig.sample(frame, cast(u32, index))
            Swag.require(not s.gap, "a tight budget drew a level that is not on the GPU")
            Swag.require(s.level != NoLevel, "a tight budget left a piece undrawn")
        }
    }

    Swag.require(rig.heldBytes() <= rig.budget, "the levels held went beyond the memory budget")
    Console.printf("tight budget: % bytes held of %, nearest piece level %, farthest level %\n", rig.heldBytes(), rig.budget, rig.finest(frames - 1, 0), rig.finest(frames - 1, 5))
    Swag.require(rig.finest(frames - 1, 0) <= rig.finest(frames - 1, 5), "a nearer piece drew a coarser level than a farther one")
}

// Pieces leave the view while the camera moves and come back after a jump: they draw again
// without a gap, from the levels they kept or their coarsest one.
#test
{
    var rig: LodRig
    rig.start(RigOffsets[0 until 6])
    defer rig.drop()
    rig.budget = 300000

    rig.hold(4, 40)
    for ref piece in rig.pieces
    {
        piece.visible = false
    }

    rig.hold(4, 10)
    rig.glide(4, 40, 30)
    for ref piece in rig.pieces
    {
        piece.visible = true
    }

    rig.hold(4, 30)
    let frames = cast(u32, rig.samples.count / rig.pieces.count)
    for frame in frames
    {
        for index in rig.pieces.count
        {
            let s = rig.sample(frame, cast(u32, index))
            Swag.require(not s.gap, "a piece back in view drew a level that is not on the GPU")
        }
    }
}

// A replacement in the same slot must neither keep the old level in the
// hysteresis band nor continue its crossfade.
#test
{
    let levels = fadeLevels()
    let slice  = levels[0 until 4]
    var fades: LevelFades
    fades.duration   = 4
    fades.unit       = .Frames
    fades.hysteresis = 0.25
    fades.beginFrame()
    discard fades.advance(1, slice, 0, 10, 1, 1)
    fades.beginFrame()
    let fresh = fades.advance(1, slice, 0, 5.5, 1, 2)
    Swag.require(fresh.level == 3 and fresh.next == NoLevel)
    fades.beginFrame()
    discard fades.advance(1, slice, 0, 10, 1, 2)
    fades.beginFrame()
    let replaced = fades.advance(1, slice, 0, 5.5, 1, 3)
    Swag.require(replaced.level == 3 and replaced.next == NoLevel)
}

#test
{
    let large = 1.8446744e19_f32
    let tiny  = 2.3283064e-10_f32
    Swag.require(largestScale(Matrix4x4.createScale({large, tiny, tiny})) == large)
    Swag.require(largestScale(Matrix4x4.createScale({tiny, tiny, tiny})) == tiny)
    var bounds: Bounds
    bounds.add({1000000, 0, 0})
    bounds.add({1000000.0625, 1, 1})
    let box = WorldBox.from(bounds).transformed(Matrix4x4.createTranslation({-1000000, 0, 0}))
    Swag.require(box.center.x + box.extent.x >= 0.0625 and box.center.x - box.extent.x <= 0)

    var model = Matrix4x4.createScale({1.035, 1, 1})
    model.m[3, 0] = -1034999.9375
    bounds.add({999999.9375, 0, 0})
    let thin = WorldBox.from(bounds).transformed(model)
    Swag.require(thin.center.x + thin.extent.x >= model.transformPoint(bounds.max).x)
    Swag.require(thin.center.x - thin.extent.x <= model.transformPoint(bounds.min).x)
}
