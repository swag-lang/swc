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
    for 8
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
    Swag.require(streaming.clusterBudget == Swag.U64.Max - 1800 and streaming.keys.isEmpty())
    streaming.plan(1800)
    Swag.require(near.target == 0 and far.target == 2 and not streaming.clusterBudget)
    streaming.plan(150)
    Swag.require(not streaming.clusterBudget and streaming.keys.isEmpty())
    Swag.require(near.target == 3 and far.target == 3, "a budget below the coarsest levels must keep them")

    // Every level of the near one resident: its level 0, needed least, is the one evicted.
    near.resident = 0
    far.resident  = 2
    streaming.plan(1000)
    Swag.require(near.target == 1 and far.target == 2, "the plan did not evict the least needed level")

    // Seen from farther (level 2 is enough) and drawn at level 2: levels 0 and 1 are released
    // whatever the budget. A draw still showing level 1 keeps it.
    near.scale = 25
    near.drawn = 2
    streaming.plan(Swag.U64.Max)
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
