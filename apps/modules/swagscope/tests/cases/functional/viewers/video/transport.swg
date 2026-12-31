#global #[Swag.StrictSafety]
#global private

using Core, Gui, Video, Viewers

// One extension names TypeScript sources and MPEG transport streams, and the bytes decide.
#test
{
    let registry = createViewerPluginRegistry()
    let clip     = scopeTestFixturePath("ts/mpeg2-clip.ts")
    let source   = scopeTestFixturePath("ts/area.ts")
    Swag.require(registry.choices(clip)[0].key == "video")
    Swag.require(registry.choices(source)[0].key == "code")
    Swag.require(registry.previewReader(clip, clip, "") == "video")
    Swag.require(registry.previewReader(source, source, "") == "code")
}

const ClipFrames = 10_u64
const ClipTicks  = ClipFrames * 3600     // It has 25 pictures a second, and a clock of 90 kHz.

// Returns `ts/mpeg2-clip.ts` repeated `count` times, as one recording of which this part starts with
// copy `first`. The `padding` empty packets after each copy set the byte rate.
func recordingPart(first, count: u64, padding = 0_u64)->Array!{u8}
{
    let clip = expect File.readAllBytes(scopeTestFixturePath("ts/mpeg2-clip.ts"))
    var result: Array!{u8}
    result.reserve((clip.count + padding * 188) * count)
    var counters: [8192] u8
    for copy in count
    {
        let ticks = (first + copy) * ClipTicks
        let start = result.count
        result.add(clip.toSlice())
        for packet in clip.count / 188
        {
            let at      = start + packet * 188
            let pid     = (cast(u64, result[at + 1] & 0x1F) << 8) | result[at + 2]
            let control = result[at + 3] >> 4 & 3
            var body    = at + 4
            if control & 1
            {
                result[at + 3] = (result[at + 3] & 0xF0) | counters[pid]
                counters[pid]  = (counters[pid] + 1) & 15
            }

            if control & 2
            {
                if result[body] >= 7 and result[body + 1] & 0x10
                {
                    let clock = Math.make32(result[at + 6], result[at + 7], result[at + 8], result[at + 9]) + cast(u32, ticks / 2)
                    for index in 4_u64
                    {
                        result[at + 6 + index] = cast(u8, (clock >> cast(u32, 24 - 8 * index)) & 0xFF)
                    }
                }

                body += cast(u64, result[body]) + 1
            }

            // The first packet of a picture states when to show it, and when to decode it.
            if control & 1 and
               result[at + 1] & 0x40 and
               Slice.equals(result[body until body + 4], [0_u8, 0, 1, 0xE0])
            {
                let stated = result[body + 7]
                if stated & 0x80
                {
                    moveClock(ref result, body + 9, ticks)
                }

                if stated & 0x40
                {
                    moveClock(ref result, body + 14, ticks)
                }
            }
        }

        for _ in padding
        {
            var packet: [188] u8
            packet[0] = 0x47
            packet[1] = 0x1F
            packet[2] = 0xFF
            packet[3] = 0x10
            result.add(packet)
        }
    }

    return result
}

// Adds `ticks` to the presentation or decoding time stored from `at`.
func moveClock(bytes: *Array!{u8}, at: u64, ticks: u64)
{
    let high = cast(u64, bytes[at] >> 1 & 7) << 30 |
               cast(u64, bytes[at + 1]) << 22 |
               cast(u64, bytes[at + 2] >> 1) << 15
    let time = (high | cast(u64, bytes[at + 3]) << 7 | cast(u64, bytes[at + 4] >> 1)) + ticks
    bytes[at]     = (bytes[at] & 0xF1) | cast(u8, (time >> 30 & 7) << 1)
    bytes[at + 1] = cast(u8, time >> 22 & 0xFF)
    bytes[at + 2] = cast(u8, (time >> 15 & 0x7F) << 1 | 1)
    bytes[at + 3] = cast(u8, time >> 7 & 0xFF)
    bytes[at + 4] = cast(u8, (time & 0x7F) << 1 | 1)
}

// A jump far into a recording that is still being read shows its picture at once. The clock waits there
// for the picture to have its rank. The middle of this file is a hole, which takes no room on the disk.
#static if #os == Swag.TargetOs.Linux
{
    #test
    {
        const Copies    = 100_000_u64
        const EdgeCount = 100_u64
        const Padding   = 884_u64     // With the packets of a copy, the file holds 17 GB.

        let path = Testing.tempFilePath("scope-recording-", ".ts")
        defer discard catch File.delete(path)
        scope
        {
            let tail   = recordingPart(Copies - EdgeCount, EdgeCount, Padding)
            var stream = expect File.open(path, .Create, .ReadWrite, .Zero)
            expect stream.writeAll(recordingPart(0, EdgeCount, Padding).toSlice())
            expect stream.writeAllAt(tail.count / EdgeCount * (Copies - EdgeCount), tail.toSlice())
        }

        var host: Testing.HeadlessHost
        host.setup(640, 360)
        let view = assume cast(*Film.Panel, openTestViewer(Film.viewerPlugin(), ref host.root, path).view)
        waitForVideoFrame(view)
        Swag.require(not view.provisional.isProvisional)
        let seconds = view.video.durationInSeconds() - 25
        Swag.require(seconds > 39_000)

        view.playing = true
        view.seekSeconds(seconds)
        waitForVideoFrame(view)
        Swag.require(view.provisional.isProvisional and not view.hasFailure and view.playing)
        Swag.require(Math.abs(view.provisional.seconds - seconds) < 0.05)

        // Nothing follows this picture yet: once its decode has ended, the producer takes no other.
        let shown = view.frameIndex
        Threading.waitUntil("the decode in flight to end", func|view|()->bool
        {
            Sync.scopedLock(ref view.queueLock)
            return view.inFlight == 0
        })

        Swag.require(view.awaitsIndex and not view.produceOne())
        view.updatePlayback()
        Swag.require(view.provisional.isProvisional and view.frameIndex == shown and view.ready.isEmpty())
        Swag.require(Math.abs(view.currentSeconds() - seconds) < 0.05)

        // The way back is open.
        view.seekSeconds(4)
        waitForVideoFrame(view)
        Swag.require(not view.provisional.isProvisional and view.frameIndex == 100)
    }
}

// Playback goes on by itself from where the jump went.
#test
{
    const Copies = 6_000_u64
    let path = Testing.tempFilePath("scope-recording-", ".ts")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, recordingPart(0, Copies).toSlice())

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    let view = assume cast(*Film.Panel, openTestViewer(Film.viewerPlugin(), ref host.root, path).view)
    waitForVideoFrame(view)
    view.playing = true
    view.seekFrame(59_000)
    waitForVideoFrame(view)
    Threading.waitUntil("the recording to be indexed and played past the jump", func|view|()->bool
    {
        view.updatePlayback()
        return view.video.frameCount() != 0 and not view.awaitingFrame and view.frameIndex >= 59_003
    })

    Swag.require(view.video.frameCount() == Copies * ClipFrames)
    Swag.require(not view.provisional.isProvisional and not view.hasFailure)
    Swag.require(view.frameIndex >= 59_003 and view.frameIndex < 59_900)
}
