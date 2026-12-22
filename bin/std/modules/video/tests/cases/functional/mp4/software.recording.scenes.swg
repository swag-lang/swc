#global private

using Swag, Core, Pixel

// Blurred random patches of a scene, moved sideways by `shift`.
func scenePicture(width, height, scene, shift: s32)->Image
{
    var rgb: Array!{u8}
    rgb.resize(cast(u64, width) * cast(u64, height) * 3)
    for y in height
    {
        for x in width
        {
            // Two rounds of mixing, so that the shades of one scene say nothing of the next.
            var hash = cast(u32, (x + shift) / 24 + (y / 24) * 64 + scene * 8_192)
            for 2
            {
                hash = cast #wrap (u32, cast(u64, hash ^ (hash >> 15)) * 2_654_435_761)
            }

            let shade = cast(u8, (hash >> 24) / 2 + 60)
            let at    = (cast(u64, y) * cast(u64, width) + cast(u64, x)) * 3
            for channel in 3_u64
            {
                rgb[at + channel] = shade
            }
        }
    }

    return Image.create(width, height, .RGB8, rgb.toSlice())
}

// Under rate control a new scene starts a new group, and a scene that moves does not.
#test
{
    const Width  = 256
    const Height = 192
    let path = videoTempPath("software-recording-scenes", "mp4")
    defer discard catch File.delete(path)
    let clock    = expect Timebase.create(90_000)
    let rate     = expect FrameRate.create(30, 1)
    let pacer    = expect FramePacer.create(rate, 30, clock.ticksPerSecond())
    let control: Mp4.SoftwareVideoRateControl = {targetBitsPerSecond: 800_000, reservoirBits: 800_000}
    var recorder = expect Mp4.SoftwareRecording.createVideoOnly(path, Width, Height, clock.ticksPerSecond(), sliceCount: 2, rateControl: ref control)
    for index in 24
    {
        let picture = scenePicture(Width, Height, index / 9, index * 5)
        expect recorder.addFrame(ref picture, expect pacer.slotAt(cast(u64, index)))
    }

    expect recorder.end()

    // The first picture and the two new scenes are key pictures, and nothing else is.
    var cursor = expect Mp4.FragmentedPacketCursor.open(path)
    var packet: Mp4.FragmentedCursorPacket
    var index  = 0_u64
    while expect cursor.nextPacket(ref packet)
    {
        Swag.require(packet.info.isKeyFrame == (index % 9 == 0))
        index += 1
    }

    Swag.require(index == 24)
}

// Missed slots are those the pacer reports, not the pictures held on purpose, and every accepted
// slot is timed.
#test
{
    let path = videoTempPath("software-recording-counters", "mp4")
    defer discard catch File.delete(path)
    let clock    = expect Timebase.create(90_000)
    let rate     = expect FrameRate.create(30, 1)
    var pacer    = expect FramePacer.create(rate, 30, clock.ticksPerSecond())
    var recorder = expect Mp4.SoftwareRecording.createVideoOnly(path, 64, 64, clock.ticksPerSecond(), quantizationQp: 28)
    let picture  = scenePicture(64, 64, 0, 0)
    Swag.require(recorder.videoEncodeLatency().seconds == 0 and recorder.peakVideoEncodeLatency().seconds == 0)

    var slot: FrameSlot
    for tick in [0_u64, 1, 4]
    {
        Swag.require(expect pacer.tryAccept(tick, ref slot))
        for missed in slot.index - slot.skippedFrames until slot.index
        {
            expect recorder.repeatLastFrame(expect pacer.slotAt(missed))
        }

        expect recorder.addFrame(ref picture, slot)
        Swag.require(recorder.videoEncodeLatency().seconds > 0)
        Swag.require(recorder.peakVideoEncodeLatency().seconds >= recorder.videoEncodeLatency().seconds)
    }

    expect recorder.repeatLastFrame(expect pacer.slotAt(5))
    Swag.require(recorder.videoFrameCount() == 6)
    Swag.require(recorder.repeatedFrameCount() == 3)
    Swag.require(recorder.droppedFrameCount() == 2)

    // A refused slot changes no counter.
    var rejected: Swag.Error
    discard catch recorder.addFrame(ref picture, slot) into rejected
    Swag.require(not rejected.isEmpty())
    Swag.require(recorder.droppedFrameCount() == 2 and recorder.videoFrameCount() == 6)
    expect recorder.end()
}
