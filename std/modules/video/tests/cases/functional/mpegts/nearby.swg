#global private

using Core, Core.Errors

const PacketBytes    = 188_u64
const FixtureName    = "ffmpeg-ts-avc-open-gop-wrap.ts"
const FixtureFrames  = 40_u64
const FixtureTicks   = FixtureFrames * 3600     // It has 25 pictures a second, and a clock of 90 kHz.
const FixtureSeconds = 1.6
const FixtureLead    = 1920.0 / 90_000.0     // The sound starts before the pictures.

// Writes copies of the fixture that continue each other, clocks and packet counters included.
struct ClockedCopies
{
    piece:    Array!{u8}
    counters: [8192] u8
    padding:  u64     // Empty packets after each copy, which set the byte rate.
}

impl ClockedCopies
{
    func create()->ClockedCopies => {piece: expect File.readAllBytes(videoFixturePath(FixtureName))}

    // Adds `ticks` to the 33 bits stored from `at` in the way of a presentation time.
    private func moveTime(bytes: *Array!{u8}, at: u64, ticks: u64)
    {
        let high = cast(u64, (bytes[at] >> 1) & 7) << 30
        let mid  = cast(u64, bytes[at + 1]) << 22 | cast(u64, bytes[at + 2] >> 1) << 15
        let time = (high + mid + (cast(u64, bytes[at + 3]) << 7 | cast(u64, bytes[at + 4] >> 1)) + ticks) & ((1 << 33_u64) - 1)
        bytes[at]     = (bytes[at] & 0xF1) | cast(u8, (time >> 30) << 1)
        bytes[at + 1] = cast(u8, (time >> 22) & 0xFF)
        bytes[at + 2] = cast(u8, (((time >> 15) & 0x7F) << 1) | 1)
        bytes[at + 3] = cast(u8, (time >> 7) & 0xFF)
        bytes[at + 4] = cast(u8, ((time & 0x7F) << 1) | 1)
    }

    // Returns the bytes one copy takes.
    mtd const stride()->u64 => .piece.count + .padding * PacketBytes

    // Appends one copy whose clock runs `ticks` later than in the fixture.
    mtd append(bytes: *Array!{u8}, ticks: u64)
    {
        let start = bytes.count
        bytes.add(.piece.toSlice())
        var at = start
        while at < bytes.count
        {
            let pid     = (cast(u64, bytes[at + 1] & 0x1F) << 8) | bytes[at + 2]
            let control = bytes[at + 3] >> 4 & 3
            var body    = at + 4
            if control & 1
            {
                bytes[at + 3]  = (bytes[at + 3] & 0xF0) | .counters[pid]
                .counters[pid] = (.counters[pid] + 1) & 15
            }

            if control & 2
            {
                if bytes[body] >= 7 and bytes[body + 1] & 0x10
                {
                    let clock = at + 6
                    let value = cast(u64, Math.make32(bytes[clock], bytes[clock + 1], bytes[clock + 2], bytes[clock + 3])) << 1 | bytes[clock + 4] >> 7
                    let moved = (value + ticks) & ((1 << 33_u64) - 1)
                    for index in 4_u64
                    {
                        bytes[clock + index] = cast(u8, moved >> cast(u32, 25 - 8 * index) & 0xFF)
                    }

                    bytes[clock + 4] = (bytes[clock + 4] & 0x7F) | cast(u8, (moved & 1) << 7)
                }

                body += cast(u64, bytes[body]) + 1
            }

            // Pictures and sound start their PES packets with the same nine bytes.
            if control & 1 and
               bytes[at + 1] & 0x40 and
               not bytes[body] and
               not bytes[body + 1] and
               bytes[body + 2] == 1 and
               bytes[body + 3] >= 0xC0
            {
                if bytes[body + 7] & 0x80
                {
                    moveTime(bytes, body + 9, ticks)
                }

                if bytes[body + 7] & 0x40
                {
                    moveTime(bytes, body + 14, ticks)
                }
            }

            at += PacketBytes
        }

        for _ in .padding
        {
            var packet: [PacketBytes] u8
            packet[0] = 0x47
            packet[1] = 0x1F
            packet[2] = 0xFF
            packet[3] = 0x10
            bytes.add(packet)
        }
    }
}

struct TemporaryFile
{
    path: String
}

impl TemporaryFile
{
    func create()->TemporaryFile
    {
        let name = Format.toString("video-nearby-%.ts", Guid128.random())
        return {Path.combine(Env.getSpecialDirectory(.Temp), name)}
    }

    mtd opDrop() { discard catch File.delete(.path) }
}

func requireHash(picture: *const PlanarFrame, hashes: *const Array!{u8}, index: u64)
{
    var hash: Hash.Sha256
    hash.reset()
    hash.update(picture.luma.toSlice())
    hash.update(picture.chromaB.toSlice())
    hash.update(picture.chromaR.toSlice())
    let words  = hash.finalize()
    let wanted = index % FixtureFrames
    for frame in FixtureFrames
    {
        let at    = frame * 32
        let first = Math.make32(hashes[at], hashes[at + 1], hashes[at + 2], hashes[at + 3])
        if words[0] == first
        {
            Swag.require(frame == wanted, Format.toString("picture % stands at %, which is %", frame, index, wanted))
            return
        }
    }

    Swag.require(false, Format.toString("no picture of the fixture stands at %", index))
}

// A picture near the end of a capture of several gigabytes needs neither its rank nor the bytes before
// it. The middle of each one is a hole, which takes no room on the disk. The clock of the last ones starts
// over once or twice there.
#static if #os == Swag.TargetOs.Linux
{
    func requireNearEnd(fileBytes: u64)
    {
        const EdgeBytes = 12 * 1024 * 1024_u64

        var copies = ClockedCopies.create()
        var head, tail: Array!{u8}
        copies.padding = 2_600
        let perEdge = EdgeBytes / copies.stride() + 1
        for index in perEdge
        {
            copies.append(ref head, index * FixtureTicks)
        }

        // The clock at the end is the one a recording without the hole would have there.
        let size  = perEdge * copies.stride()
        let total = fileBytes / copies.stride()
        for index in perEdge
        {
            copies.append(ref tail, (total - perEdge + index) * FixtureTicks)
        }

        let file = TemporaryFile.create()
        scope
        {
            var stream = expect File.open(file.path, .Create, .ReadWrite, .Zero)
            expect stream.writeAll(head.toSlice())
            expect stream.writeAllAt(total * copies.stride() - size, tail.toSlice())
        }

        let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-ts-avc-open-gop-wrap.sha256"))

        // Held, the index cannot reach the end of the file before the answers that do not have it.
        Atomic.exchange(ref g_HoldIndexing, 1)
        defer Atomic.exchange(ref g_HoldIndexing, 0)
        var reader = expect Reader.open(file.path)
        let end    = cast(f64, total) * FixtureSeconds
        Swag.require(Math.abs(reader.durationInSeconds() - end) < 0.1)

        var picture: PlanarFrame
        for back in [1.0, 20.52, 30.0, 3.3, 0.0]
        {
            let seconds  = end - back
            let position = expect reader.decodeFramePlanesNear(ref picture, seconds)
            let rank     = cast(u64, Math.round((position.seconds - FixtureLead) * 25))
            Swag.require(position.isProvisional and position.index != 0)
            Swag.require(Math.abs(position.seconds - Math.min(seconds, end - 0.04 + FixtureLead)) < 0.041)
            requireHash(ref picture, ref hashes, rank)
            Swag.require((expect reader.resolvePosition(position)).isProvisional)
        }

        // The pictures of the beginning have their rank, and the way back to them is open.
        let early = expect reader.decodeFramePlanesNear(ref picture, 3.23)
        Swag.require(not early.isProvisional and early.index == 80)
        requireHash(ref picture, ref hashes, 80)
        Swag.require(not reader.frameCount())
        reader.requestCancel()
    }

    #test
    {
        const Gigabyte = 1024 * 1024 * 1024_u64
        for size in [16_u64, 38, 85]
        {
            requireNearEnd(size * Gigabyte)
        }
    }
}

// A position keeps naming its picture when the index gives it a rank.
#test
{
    var copies = ClockedCopies.create()
    var bytes: Array!{u8}
    var count: u64
    while bytes.count < 40 * 1024 * 1024
    {
        copies.append(ref bytes, count * FixtureTicks)
        count += 1
    }

    let file = TemporaryFile.create()
    expect File.writeAllBytes(file.path, bytes.toSlice())
    let hashes = expect File.readAllBytes(videoFixturePath("ffmpeg-ts-avc-open-gop-wrap.sha256"))
    var reader = expect Reader.open(file.path)
    var positions: [6] FramePosition
    var picture:   PlanarFrame
    let total  = count * FixtureFrames
    for index in cast(u32, positions.count)
    {
        let position = ref positions[index]

        // Between two pictures, the one before is on screen.
        let rank    = total * (index + 5) / 11
        let seconds = (cast(f64, rank) + 0.5) / 25 + FixtureLead
        deref position = expect reader.decodeFramePlanesNear(ref picture, seconds)
        requireHash(ref picture, ref hashes, rank)
        Swag.require(Math.abs((position.seconds - FixtureLead) * 25 - cast(f64, rank)) < 0.01)
    }

    reader.waitForIndex()

    for position, index in positions
    {
        let final = expect reader.resolvePosition(position)
        Swag.require(not final.isProvisional and final.index == total * (index + 5) / 11)
        Swag.require(final.seconds == reader.frameTimestamp(final.index))
        Swag.require((expect reader.resolvePosition(final)).index == final.index)
    }

    // The whole index is there: a time has a rank at once.
    let last = expect reader.decodeFramePlanesNear(ref picture, 1.0e9)
    Swag.require(not last.isProvisional and last.index == total - 1)
    var image: Pixel.Image
    let first = expect reader.decodeFrameNear(ref image, -5)
    Swag.require(not first.isProvisional and not first.index and image.width == 128)
}

// Every copy starts the clock again here, so times are estimates. The picture still gets its own rank.
#test
{
    let piece = expect File.readAllBytes(videoFixturePath(FixtureName))
    var bytes: Array!{u8}
    while bytes.count < 40 * 1024 * 1024
    {
        bytes.add(piece.toSlice())
    }

    let file = TemporaryFile.create()
    expect File.writeAllBytes(file.path, bytes.toSlice())
    var reader = expect Reader.open(file.path)
    let end    = cast(f64, bytes.count / piece.count) * FixtureSeconds
    var pictures:  [5] PlanarFrame
    var positions: [5] FramePosition
    for index in positions.count
    {
        let position = ref positions[index]
        let seconds  = end * (0.35 + 0.16 * cast(f64, index))
        deref position = expect reader.decodeFramePlanesNear(ref pictures[index], seconds)
        Swag.require(Math.abs(position.seconds - seconds) < end / 50)
    }

    reader.waitForIndex()

    var picture: PlanarFrame
    for position, index in positions
    {
        let final = expect reader.resolvePosition(position)
        Swag.require(not final.isProvisional)
        Swag.require(Math.abs(cast(f64, final.index) / 25 - position.seconds) < end / 50)
        expect reader.decodeFramePlanesInto(ref picture, final.index)
        Swag.require(picture.luma.toSlice() == pictures[index].luma.toSlice())
        Swag.require(not position.isProvisional or position.storedAt / piece.count == final.index / FixtureFrames, Format.toString("% of % is %, %", position.storedAt, piece.count, final.index, position.seconds))
    }
}

// A stream whose container numbers its pictures has no provisional position.
#test
{
    var reader   = expect Reader.open(videoFixturePath("ffmpeg-mpeg4.mp4"))
    var picture: PlanarFrame
    let position = expect reader.decodeFramePlanesNear(ref picture, reader.frameTimestamp(3))
    Swag.require(not position.isProvisional and
                 position.index == 3 and
                 position.seconds == reader.frameTimestamp(3))
    let last = expect reader.decodeFramePlanesNear(ref picture, 1000)
    Swag.require(last.index == reader.frameCount() - 1)
}
