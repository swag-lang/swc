#global internal
#global namespace Viewers.Model

using Core

// How long a neutral view keeps its picture before it draws it at full size, then before it stops.
private const DetailDelayMs = 250_u64
private const RestDelayMs   = 600_u64
private const RestFrames    = 6_u32

// A resting view still draws now and then, to show what an importer or a cook finished meanwhile.
private const RestPeriodMs = 500_u64

// Follows how long nothing changed in a view.
//
// Neutral lighting accumulates nothing over the frames, so a picture that stands still is final. Drawing it again only heats the
// machine, which slows down the next movement.
struct Stillness
{
    detailed:   bool     // Draws at full size, whatever the frame time.
    resting:    bool
    camera:     u64      // Revision of the camera of the last frame.
    resources:  u64      // What the renderer held for the last frame.
    since:      u64      // When the last change was seen, in milliseconds.
    frames:     u32      // Frames shown since then.
    restedAt:   u64
    nextAt:     u64
    resumedFor: u64      // Milliseconds of rest that the clock of the materials skips.
}

impl Stillness
{
    // Returns the time without the rests, so that animated materials resume where they stopped.
    mtd const clock(now: u64)->u64 => (.resting ? .restedAt : now) - .resumedFor

    // Forgets the stillness after a change of the picture.
    mtd wake(now: u64)
    {
        .rouse(now)
        .detailed = false
    }

    // Returns whether the view needs another frame. `camera` and `resources` identify what it would show.
    mtd advance(now, camera, resources: u64)->bool
    {
        if .camera != camera
        {
            .camera = camera
            .wake(now)
        }

        if .resources != resources
        {
            .resources = resources
            .rouse(now)
        }

        let calm = now - .since
        if not .detailed
        {
            if calm >= DetailDelayMs
            {
                .detailed = true
                .rouse(now)
            }

            return true
        }

        if not .resting and calm >= RestDelayMs and .frames >= RestFrames
        {
            .resting  = true
            .restedAt = now
            .nextAt   = now + RestPeriodMs
        }

        if not .resting
        {
            return true
        }

        if now < .nextAt
        {
            return false
        }

        .nextAt = now + RestPeriodMs
        return true
    }

    // Puts off the rest, and keeps the size of the picture.
    mtd rouse(now: u64)
    {
        if .resting
        {
            .resumedFor += now - .restedAt
            .resting = false
        }

        .since  = now
        .frames = 0
    }
}

impl ModelView
{
    mtd wake() => .stillness.wake(Time.monotonicMilliseconds())

    // Returns whether the view has something new to draw.
    mtd needsFrame()->bool
    {
        let now = Time.monotonicMilliseconds()
        if .stale or
           not .settings.neutralLighting or
           .renderView() != .None or
           .isAnimationPlaying() or
           .preparing or
           .partial or
           .isProfiling()
        {
            .stillness.wake(now)
            return true
        }

        // Residency changes until the levels that the camera needs arrived.
        let memory = .view!.memoryReport()
        var held = memory.meshResident * 31 + memory.clusterPayload
        held = held * 31 + memory.imageResident
        held = held * 31 + memory.meshMissing + memory.imageMissing + memory.imageCoarse + memory.imageWaitingCook
        if memory.meshMissing or memory.imageSettled < memory.imageVisible or .view.cookStats().isWorking()
        {
            // What was read reaches the device with the frames, so a rest now would hold it back. The size stays: the full one asks for
            // finer textures, and leaving it for them would ask for the coarse ones again.
            .stillness.rouse(now)
        }

        return .stillness.advance(now, .cameraRevision, held) or .view.isHudAnimating()
    }

    private mtd isProfiling()->bool
    {
        let phase = .view!.profileStatus().phase
        return phase == .Starting or phase == .Recording or phase == .Stopping
    }
}
