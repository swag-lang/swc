//! Format: MPEG-1 system streams and MPEG-2 program streams (ISO/IEC 11172-1 and 13818-1).
//! Supported: Packs, packetized elementary stream headers of both generations, the private substreams of DVD video, and clocks that wrap or restart.
//! Not supported: Scrambled packets and the program stream map and directory, which are passed over.
//! Role: This file finds the payload of every packet and the time it states.
//
#global #[Swag.StrictSafety]
#global namespace MpegPs
#global internal

using Core, Core.Errors

// Start codes of the system layer, by their last byte.
const CodeProgramEnd     = 0xB9_u8
const CodePack           = 0xBA_u8
const CodePrivateStream1 = 0xBD_u8
const CodeFirstAudio     = 0xC0_u8
const CodeLastAudio      = 0xDF_u8
const CodeFirstVideo     = 0xE0_u8
const CodeLastVideo      = 0xEF_u8

// The substreams a DVD packs in its first private stream, by the byte that opens each payload.
const SubstreamAc3 = 0x80_u8
const SubstreamDts = 0x88_u8
const SubstreamPcm = 0xA0_u8

// The first of the 32 streams of subpictures.
const SubstreamPicture = 0x20_u8

const ClockRate    = 90_000_s64
const ClockModulus = 1_s64 << 33

// A clock reference comes at least every 0.7 second. One that moves farther than this, or back,
// belongs to another recording.
private const MaxClockStep = 10 * ClockRate

// The payload of one packet that carries sound or pictures.
struct Packet
{
    streamId: u8      // The start code, or the substream byte of a private packet.
    samples:  u8      // What a linear PCM packet states of its samples.
    offset:   u64     // Position of the payload in the source.
    size:     u64
    hasTime:  bool
    time:     s64     // Presentation time in clock ticks, without wrapping.
    epoch:    u32     // Which clock states it.
}

// Walks the packets of a program stream.
struct PacketReader
{
    clock:    s64     // The last clock reference, without wrapping.
    hasClock: bool
    epoch:    u32
}

// Reads the 33 bits of a time, spread over five bytes with marker bits between them.
private func readTime(bytes: [..] const u8)->s64
{
    let high   = cast(s64, (bytes[0] >> 1) & 7)
    let middle = cast(s64, Math.make16(bytes[1], bytes[2]) >> 1)
    let low    = cast(s64, Math.make16(bytes[3], bytes[4]) >> 1)
    return (high << 30) | (middle << 15) | low
}

impl PacketReader
{
    // Finds the next packet of sound or pictures from the cursor of `source`. Returns false at
    // the end of the program.
    mtd next(source: *ByteSource, packet: *Packet)->bool fail
        where ends source.window
    {
        while source.remaining() >= 6
        {
            let start = source.position()
            let head  = try source.peek(6)
            let code  = head[3]
            if head[0] or head[1] or head[2] != 1 or code < CodeProgramEnd
            {
                try skipToStartCode(source)
                continue
            }

            switch code
            {
            case CodeProgramEnd:

                // Programs joined end to end go on after it.
                try source.skip(4)
                continue

            case CodePack:
                try .readPack(source)
                continue

            default:
                break
            }

            let end = Math.min(start + 6 + Math.make16(head[4], head[5]), source.size())
            if code == CodePrivateStream1 or (code >= CodeFirstAudio and code <= CodeLastVideo)
            {
                deref packet    = {}
                packet.streamId = code
                if try .readHeader(source, end, packet)
                {
                    try source.seek(end)
                    return true
                }
            }

            try source.seek(end)
        }

        return false
    }

    // Reads a pack header, clauses 2.4.3.2 of ISO/IEC 11172-1 and 2.5.3.3 of ISO/IEC 13818-1.
    private mtd readPack(source: *ByteSource) fail
    {
        if source.remaining() < 14
        {
            try source.skip(source.remaining())
            return
        }

        let head = try source.peek(14)
        if (head[4] & 0xC0) == 0x40
        {
            // MPEG-2 spreads the same 33 bits over other positions and adds a finer count.
            let bits = (cast(s64, Math.make32(head[4], head[5], head[6], head[7])) << 8) | head[8]
            let high = (bits >> 35) & 7
            let rest = ((bits >> 19) & 0x7FFF) << 15 | ((bits >> 3) & 0x7FFF)
            .observe((high << 30) | rest)
            try source.skip(Math.min(14 + cast(u64, head[13] & 7), source.remaining()))
            return
        }

        if (head[4] & 0xF0) != 0x20
        {
            fail UnsupportedFormatError{"MPEG program stream pack belongs to an unknown generation"}
        }

        .observe(readTime(head[4 until 9]))
        try source.skip(12)
    }

    // Follows the clock, and starts a new epoch where it breaks.
    private mtd observe(raw: s64)
    {
        if not .hasClock
        {
            .hasClock = true
            .clock    = raw
            return
        }

        let step = .distance(raw)
        if step < 0 or step > MaxClockStep
        {
            .epoch += 1
            .clock = raw
            return
        }

        .clock += step
    }

    // The shortest way from the clock to a counter value around their modulus.
    private mtd const distance(raw: s64)->s64
    {
        let forward = (raw - .clock) & (ClockModulus - 1)
        return forward >= ClockModulus / 2 ? forward - ClockModulus : forward
    }

    // Reads the header of one packet, which the cursor precedes. Returns false for a packet
    // without a usable payload.
    private mtd readHeader(source: *ByteSource, end: u64, packet: *Packet)->bool fail
    {
        try source.skip(6)
        let size = end - source.position()

        // The stuffing of MPEG-1 bounds its header: sixteen bytes, a buffer size and two times.
        const MaxHeader = 16 + 2 + 10_u64
        if not size
        {
            return false
        }

        var bytes = (try source.peek(Math.min(size, MaxHeader)))
        bytes = bytes[until Math.min(size, bytes.count)]
        var at = 0_u64
        if (bytes[0] & 0xC0) == 0x80
        {
            if size < 3
            {
                return false
            }

            if bytes[0] & 0x30
            {
                fail UnsupportedFormatError{"MPEG program stream is scrambled"}
            }

            at = 3 + cast(u64, bytes[2])
            if bytes[1] & 0x80 and size >= 8
            {
                .setTime(packet, bytes[3 until 8])
            }
        }
        else
        {
            while at < bytes.count and at < 16 and bytes[at] == 0xFF
            {
                at += 1
            }

            if at + 2 < bytes.count and (bytes[at] & 0xC0) == 0x40
            {
                at += 2
            }

            if at >= bytes.count
            {
                return false
            }

            let kind = bytes[at] >> 4
            if kind == 2 or kind == 3
            {
                if at + 5 > bytes.count
                {
                    return false
                }

                .setTime(packet, bytes[at until at + 5])
                at += kind == 2 ? 5 : 10
            }
            else
            {
                at += 1
            }
        }

        if at >= size
        {
            return false
        }

        packet.offset = source.position() + at
        packet.size   = size - at
        return packet.streamId != CodePrivateStream1 or (try readSubstream(source, packet))
    }

    private mtd setTime(packet: *Packet, bytes: [..] const u8)
    {
        // A time far from the clock contradicts it, and would stretch the timeline.
        let raw    = readTime(bytes)
        let offset = .hasClock ? .distance(raw) : 0
        packet.hasTime = Math.abs(offset) <= MaxClockStep
        packet.epoch   = .epoch
        packet.time    = .hasClock ? .clock + offset : raw
    }

    // Names the substream of a private packet and takes its own header off the payload.
    private func readSubstream(source: *ByteSource, packet: *Packet)->bool fail
    {
        try source.seek(packet.offset)
        let head = try source.peek(Math.min(packet.size, 7_u64))
        if packet.size >= 2 and head[0] == 0x0B and head[1] == 0x77
        {
            // Multiplexes other than DVD store AC-3 frames without naming a substream.
            packet.streamId = SubstreamAc3
            return true
        }

        // A frame count and the position of the first frame follow the name of a sound stream. Linear
        // PCM adds three bytes that describe its samples.
        let isPicture = (head[0] & 0xE0) == SubstreamPicture
        let skipped   = isPicture ? 1_u64 : (head[0] & 0xF8) == SubstreamPcm ? 7_u64 : 4_u64
        if packet.size <= skipped
        {
            return false
        }

        packet.streamId = head[0]
        packet.samples  = skipped == 7 ? head[5] : 0
        packet.offset   += skipped
        packet.size     -= skipped
        return true
    }
}

// Passes over bytes no packet accounts for, up to the next start code of the system layer.
private func skipToStartCode(source: *ByteSource) fail
{
    try source.skip(1)
    while source.remaining() >= Mpeg2.StartCodeSize
    {
        let bytes = try source.peek(Mpeg2.StartCodeSize)
        let at    = Mpeg2.nextStartCode(bytes, 0)
        if at >= bytes.count
        {
            try source.skip(bytes.count - (Mpeg2.StartCodeSize - 1))
            continue
        }

        try source.skip(at)
        if bytes[at + 3] >= CodeProgramEnd
        {
            return
        }

        try source.skip(Mpeg2.StartCodeSize)
    }

    try source.skip(source.remaining())
}
