#global private

using Core, Core.Errors, Audio

const AvcName  = "ffmpeg-ts-avc-open-gop-wrap"
const HevcName = "ffmpeg-ts-hevc-cra"
const TwoName  = "ffmpeg-ts-two-programs"

const Packet = 188_u64

const ProgramMapPid = 0x1000_u32
const PicturePid    = 0x100_u32
const SoundPid      = 0x101_u32

func fixtureBytes(name: string)->Array!{u8}  => expect File.readAllBytes(videoFixturePath(Format.toString("%.ts", name)))
func fixtureHashes(name: string)->Array!{u8} => expect File.readAllBytes(videoFixturePath(Format.toString("%.sha256", name)))

func requireHash(picture: *const PlanarFrame, hashes: *const Array!{u8}, index: u64)
{
    var hash: Hash.Sha256
    hash.reset()
    hash.update(picture.luma.toSlice())
    hash.update(picture.chromaB.toSlice())
    hash.update(picture.chromaR.toSlice())
    for word, at in hash.finalize()
    {
        let offset = index * 32 + at * 4
        Swag.require(word == Math.make32(hashes[offset], hashes[offset + 1], hashes[offset + 2], hashes[offset + 3]))
    }
}

func pidOf(bytes: [..] const u8, at: u64)->u32 => cast(u32, Math.make16(bytes[at + 1], bytes[at + 2])) & 0x1FFF

// Returns the offset of packet `index` of the stream `pid`.
func packetOf(bytes: [..] const u8, pid: u32, index: u64)->u64
{
    var at    = 0_u64
    var count = 0_u64
    while at < bytes.count
    {
        if pidOf(bytes, at) == pid
        {
            if count == index
            {
                return at
            }

            count += 1
        }

        at += Packet
    }

    Swag.require(false)
    return 0
}

func requireOpenError(bytes: *const Array!{u8}, message: string)
{
    var rejected: Swag.Error
    discard catch Reader.openMemory("stream.ts", bytes.toSlice()) into rejected
    Swag.require(rejected.value() != null)
    Swag.require(Core.Errors.message(rejected.value()) == message)
}

// Rewrites the stream type of a track in every program map, with its checksum.
func retypeTrack(bytes: *Array!{u8}, pid: u32, kind: u8)
{
    var at = 0_u64
    while at < bytes.count
    {
        if pidOf(bytes.toSlice(), at) == ProgramMapPid
        {
            let section = at + 5
            let size    = 3 + (((cast(u64, bytes[section + 1]) & 15) << 8) | bytes[section + 2])
            var entry   = section + 12 + (((cast(u64, bytes[section + 10]) & 15) << 8) | bytes[section + 11])
            while entry < section + size - 4
            {
                if pidOf(bytes.toSlice(), entry) == pid
                {
                    bytes[entry] = kind
                }

                entry += 5 + (((cast(u64, bytes[entry + 3]) & 15) << 8) | bytes[entry + 4])
            }

            let checksum = MpegTs.sectionChecksum(bytes.toSlice()[section until section + size - 4])
            for index in 4_u64
            {
                bytes[section + size - 4 + index] = cast(u8, ((checksum >> (24 - 8 * cast(u32, index))) & 255))
            }
        }

        at += Packet
    }
}

// Open groups, whose leading pictures refer to the group before, across a wrap of the 33-bit clock.
#test
{
    var reader = expect Reader.open(videoFixturePath(Format.toString("%.ts", AvcName)))
    let hashes = fixtureHashes(AvcName)
    Swag.require(reader.frameCount() == 40 and hashes.count == 40 * 32)
    Swag.require(reader.width() == 128 and reader.height() == 96)
    Swag.require(reader.frameRate() == expect FrameRate.create(25, 1))
    Swag.require(reader.streamInfo().codecName == "H.264 / AVC")
    Swag.require(reader.programCount() == 1 and reader.program(0).number == 1)
    Swag.require(reader.program(0).hasPictures and reader.program(0).soundTrackCount == 1)
    Swag.require(reader.program(1).number == 0)
    Swag.require(reader.syncFrameAt(1) == 10 and reader.syncFrameAt(30) == 30 and reader.syncFrameAt(31) == 40)

    // The sound starts one AAC frame before the pictures, and with it the timeline.
    let first = 1920.0 / 90_000
    var picture: PlanarFrame
    for index in reader.frameCount()
    {
        let time = first + cast(f64, index) / 25
        Swag.require(Math.abs(reader.frameTimestamp(index) - time) < 1e-9)
        Swag.require(reader.frameAtTime(time + 0.001) == index)
        expect reader.decodeFramePlanesInto(ref picture, index)
        requireHash(ref picture, ref hashes, index)
    }

    Swag.require(reader.frameAtTime(0) == 0 and reader.frameAtTime(first + 1.601) == 40)

    // Frames 8, 9, 18 and 19 lead the random access picture stored before them.
    for index in [31_u64, 9, 8, 10, 39, 18, 20, 19, 0, 29, 28]
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        requireHash(ref picture, ref hashes, index)
        var fresh = expect Reader.open(videoFixturePath(Format.toString("%.ts", AvcName)), pictureOnly: true)
        Swag.require(fresh.audioTrackCount() == 0 and fresh.frameTimestamp(index) == reader.frameTimestamp(index))
        expect fresh.decodeFramePlanesInto(ref picture, index)
        requireHash(ref picture, ref hashes, index)
    }
}

// The sound track plays through its scattered packets: a 440 Hz tone at a steady level.
#test
{
    var reader = expect Reader.open(videoFixturePath(Format.toString("%.ts", AvcName)))
    Swag.require(reader.audioTrackCount() == 1)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .AacLc and sound.sampleRateHz() == 48_000 and sound.numChannels() == 1)
    Swag.require(sound.language() == "fra" and sound.timelineStartSeconds() == 0)
    Swag.require(sound.sampleFrameCount() == 77_824)

    var samples: Array!{s16}
    samples.resize(48_000)
    expect sound.decodePcm16(9600, samples.toSlice())
    var crossings = 0_u32
    for index in 1_u64 until samples.count where samples[index - 1] < 0 and samples[index] >= 0
    {
        crossings += 1
    }

    Swag.require(crossings >= 439 and crossings <= 441)
}

// CRA pictures with skipped leading pictures, from every starting point and from memory.
#test
{
    let bytes  = fixtureBytes(HevcName)
    let hashes = fixtureHashes(HevcName)
    var reader = expect Reader.openMemory("stream.ts", bytes.toSlice())
    Swag.require(reader.frameCount() == 24 and reader.frameRate() == expect FrameRate.create(24, 1))
    Swag.require(reader.streamInfo().codecName == "H.265 / HEVC")
    Swag.require(reader.syncFrameAt(1) == 8 and reader.syncFrameAt(17) == 24)
    Swag.require(reader.audioTrackCount() == 0)

    var picture: PlanarFrame
    for index in reader.frameCount()
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        requireHash(ref picture, ref hashes, index)
        var fresh = expect Reader.openMemory("stream.ts", bytes.toSlice())
        expect fresh.decodeFramePlanesInto(ref picture, index)
        requireHash(ref picture, ref hashes, index)
    }

    // Without what precedes the second CRA, its leading pictures are gone.
    let middle = packetOf(bytes.toSlice(), PicturePid, 20)
    var tail   = expect Reader.openMemory("stream.ts", bytes.toSlice()[middle until bytes.count])
    let count  = tail.frameCount()
    Swag.require(count == 16 or count == 8)
    for index in count
    {
        expect tail.decodeFramePlanesInto(ref picture, index)
        requireHash(ref picture, ref hashes, 24 - count + index)
    }
}

// Packets stored with an arrival time or with parity, and packets behind unrelated bytes.
#test
{
    let bytes  = fixtureBytes(AvcName)
    let hashes = fixtureHashes(AvcName)
    for form in 3
    {
        let before = form == 0 ? 4_u64 : 0_u64
        let after  = form == 1 ? 16_u64 : 0_u64
        var stored: Array!{u8}
        if form == 2
        {
            for index in 1000
            {
                stored.add(cast(u8, index % 71))
            }
        }

        var at = 0_u64
        while at < bytes.count
        {
            for before
            {
                stored.add(0x47)
            }

            stored.add(bytes.toSlice()[at until at + Packet])
            for after
            {
                stored.add(0x5A)
            }

            at += Packet
        }

        var format: StreamFormat
        Swag.require(Reader.tryDetectFormat(stored.toSlice(), ref format) == (form != 2))
        var reader = expect Reader.openMemory(form == 2 ? "stream.ts" : "stream", stored.toSlice())
        Swag.require(reader.frameCount() == 40)
        var picture: PlanarFrame
        for index in [0_u64, 25, 39]
        {
            expect reader.decodeFramePlanesInto(ref picture, index)
            requireHash(ref picture, ref hashes, index)
        }
    }
}

// Each program has its own pictures and sound.
#test
{
    let path   = videoFixturePath(Format.toString("%.ts", TwoName))
    let hashes = fixtureHashes(TwoName)
    var first  = expect Reader.open(path)
    Swag.require(first.programCount() == 2 and first.program(0).number == 10 and first.program(1).number == 20)
    Swag.require(first.program(0).soundTrackCount == 1 and first.program(1).soundTrackCount == 0)
    Swag.require(first.width() == 96 and first.frameCount() == 10 and first.audioTrackCount() == 1)
    Swag.require((unwrap first.audioTrack(0)).sampleEncoding() == .Mp3)
    var picture: PlanarFrame
    for index in 10_u64
    {
        expect first.decodeFramePlanesInto(ref picture, index)
        requireHash(ref picture, ref hashes, index)
    }

    var second = expect Reader.open(path, program: 20)
    Swag.require(second.width() == 64 and second.frameCount() == 10 and second.audioTrackCount() == 0)
    expect second.decodeFramePlanesInto(ref picture, 9)

    var rejected: Swag.Error
    discard catch Reader.open(path, program: 30) into rejected
    Swag.require(rejected.value() is BadParameterError)
    discard catch Reader.open(videoFixturePath("ffmpeg-hevc-annexb-renewed-pps.hevc"), program: 1) into rejected
    Swag.require(rejected.value() is BadParameterError)
}

// A stream that follows another one restarts every counter, and the timeline goes on.
#test
{
    for name in [AvcName, HevcName]
    {
        var bytes  = fixtureBytes(name)
        let hashes = fixtureHashes(name)
        let once   = hashes.count / 32
        let copy   = bytes
        bytes.add(copy.toSlice())
        var reader = expect Reader.openMemory("stream.ts", bytes.toSlice())
        Swag.require(reader.frameCount() == once * 2)
        let rate = reader.frameRate().framesPerSecond()
        var picture: PlanarFrame
        for index in once * 2
        {
            Swag.require(Math.abs(reader.frameTimestamp(index) - reader.frameTimestamp(0) - cast(f64, index) / rate) < 1e-9)
            expect reader.decodeFramePlanesInto(ref picture, index)
            requireHash(ref picture, ref hashes, index % once)
        }

        expect reader.decodeFramePlanesInto(ref picture, once + 1)
        requireHash(ref picture, ref hashes, 1)
    }
}

// Pictures that miss bytes are left out up to the next random access picture. The others keep
// their content and their time.
#test
{
    let bytes  = fixtureBytes(AvcName)
    let hashes = fixtureHashes(AvcName)
    let whole  = expect Reader.openMemory("stream.ts", bytes.toSlice())
    let at     = packetOf(bytes.toSlice(), PicturePid, 40)
    for form in 4
    {
        var damaged: Array!{u8}
        damaged.add(bytes.toSlice()[until at])
        switch form
        {
        case 0:

            // A lost packet.
            damaged.add(bytes.toSlice()[at + Packet until bytes.count])

        case 1:

            // Bytes lost inside a packet.
            damaged.add(bytes.toSlice()[at + 50 until bytes.count])

        case 2:

            // A packet the receiver marked as wrong.
            damaged.add(bytes.toSlice()[at until bytes.count])
            damaged[at + 1] |= 0x80

        default:

            // A repeated packet, which loses nothing.
            damaged.add(bytes.toSlice()[at until at + Packet])
            damaged.add(bytes.toSlice()[at until bytes.count])
        }

        var reader = expect Reader.openMemory("stream.ts", damaged.toSlice())
        let count  = reader.frameCount()
        Swag.require(form == 3 ? count == 40 : count >= 20 and count < 40)
        var picture: PlanarFrame
        var original = 0_u64
        for index in count
        {
            while whole.frameTimestamp(original) + 1e-9 < reader.frameTimestamp(index)
            {
                original += 1
            }

            Swag.require(Math.abs(whole.frameTimestamp(original) - reader.frameTimestamp(index)) < 1e-9)
            expect reader.decodeFramePlanesInto(ref picture, index)
            requireHash(ref picture, ref hashes, original)
        }

        Swag.require(original == 39)
    }
}

// Lost sound becomes silence, and the sound after it stays on its time.
#test
{
    let bytes = fixtureBytes(AvcName)
    var damaged: Array!{u8}
    let first = packetOf(bytes.toSlice(), SoundPid, 15)
    let last  = packetOf(bytes.toSlice(), SoundPid, 27)
    var at    = 0_u64
    while at < bytes.count
    {
        if at < first or at >= last or pidOf(bytes.toSlice(), at) != SoundPid
        {
            damaged.add(bytes.toSlice()[at until at + Packet])
        }

        at += Packet
    }

    let path = videoTempPath("lost-sound", "ts")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, damaged.toSlice())
    let whole  = expect Reader.open(videoFixturePath(Format.toString("%.ts", AvcName)))
    let reader = expect Reader.open(path)
    Swag.require(reader.frameCount() == 40 and reader.audioTrackCount() == 1)
    let a = unwrap whole.audioTrack(0)
    let b = unwrap reader.audioTrack(0)
    Swag.require(a.sampleFrameCount() == b.sampleFrameCount())

    // Both ends decode alike; an AAC packet overlaps the next one, so the edges of the gap do not.
    var expected, actual: Array!{s16}
    expected.resize(8192)
    actual.resize(8192)
    var silent = false
    for start in [0_u64, 77_824 - 8192]
    {
        expect a.decodePcm16(start, expected.toSlice())
        expect b.decodePcm16(start, actual.toSlice())
        Swag.require(Memory.compare(expected.storage(), actual.storage(), 8192 * #sizeof(s16)) == 0)
    }

    var block: [1024] s16
    for index in 76_u64
    {
        expect b.decodePcm16(index * 1024, block)
        var peak = 0_s32
        for value in block
        {
            peak = Math.max(peak, Math.abs(cast(s32, value)))
        }

        silent = silent or peak == 0
    }

    Swag.require(silent)
}

// Times missing from the stream follow from the display order.
#test
{
    for name in [AvcName, HevcName]
    {
        var bytes = fixtureBytes(name)
        let copy  = bytes
        let whole = expect Reader.openMemory("stream.ts", copy.toSlice())
        var at    = 0_u64
        var count = 0_u64
        while at < bytes.count
        {
            let hasField = (bytes[at + 3] & 0x20) != 0
            let pes      = at + 4 + (hasField ? 1 + cast(u64, bytes[at + 4]) : 0)
            if pidOf(bytes.toSlice(), at) == PicturePid and bytes[at + 1] & 0x40
            {
                if count
                {
                    bytes[pes + 7] &= 0x3F
                    for index in cast(u64, bytes[pes + 8])
                    {
                        bytes[pes + 9 + index] = 0xFF
                    }
                }

                count += 1
            }

            at += Packet
        }

        let reader = expect Reader.openMemory("stream.ts", bytes.toSlice())
        Swag.require(reader.frameCount() == whole.frameCount())
        for index in reader.frameCount()
        {
            Swag.require(Math.abs(reader.frameTimestamp(index) - whole.frameTimestamp(index)) < 1e-9)
        }
    }
}

// What the reader does not decode is named instead of shown wrongly.
#test
{
    var bytes = fixtureBytes(AvcName)
    retypeTrack(ref bytes, PicturePid, 0x02)
    requireOpenError(ref bytes, "MPEG transport stream carries MPEG-1 or MPEG-2 video, which is not supported")
    retypeTrack(ref bytes, PicturePid, 0xEA)
    requireOpenError(ref bytes, "MPEG transport stream carries pictures in an unsupported video codec")

    // A track of private data leaves the sound, which memory streams do not expose but accept.
    retypeTrack(ref bytes, PicturePid, 0x06)
    let sound = expect Reader.openMemory("stream.ts", bytes.toSlice())
    Swag.require(sound.frameCount() == 0)
    var rejected: Swag.Error
    discard catch Reader.openMemory("stream.ts", bytes.toSlice(), pictureOnly: true) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)

    // A map that does not match its checksum is not a map.
    bytes = fixtureBytes(AvcName)
    var at = 0_u64
    while at < bytes.count
    {
        if pidOf(bytes.toSlice(), at) == ProgramMapPid
        {
            bytes[at + 20] ^= 1
        }

        at += Packet
    }

    requireOpenError(ref bytes, "MPEG transport stream has no program with pictures or sound")

    // Scrambled pictures.
    bytes = fixtureBytes(AvcName)
    at    = 0
    while at < bytes.count
    {
        if pidOf(bytes.toSlice(), at) == PicturePid
        {
            bytes[at + 3] |= 0x80
        }

        at += Packet
    }

    requireOpenError(ref bytes, "MPEG transport stream program is scrambled")

    // Pictures in one codec and parameter sets of another size at the splice.
    bytes = fixtureBytes(TwoName)
    let other = fixtureBytes(AvcName)
    bytes.add(other.toSlice())
    requireOpenError(ref bytes, "MPEG transport stream replaces its program")

    var nothing: Array!{u8}
    requireOpenError(ref nothing, "MPEG transport stream has no synchronized packets")
    nothing.resize(4096)
    requireOpenError(ref nothing, "MPEG transport stream has no synchronized packets")
    Swag.require(not Reader.tryDetectFormat(nothing.toSlice()))
    Memory.set(nothing.storage(), 0x47, nothing.count)
    Swag.require(not Reader.tryDetectFormat(nothing.toSlice()))
}

// Every prefix of a stream opens with fewer pictures or fails; none reads past its end.
#test
{
    let bytes = fixtureBytes(TwoName)
    var size  = 0_u64
    while size < bytes.count
    {
        var rejected: Swag.Error
        var reader = catch Reader.openMemory("stream.ts", bytes.toSlice()[until size]) into rejected orelse {}
        if not rejected.value()
        {
            Swag.require(reader.frameCount() != 0 and reader.frameCount() <= 10)
        }

        size += 401
    }
}
