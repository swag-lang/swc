//! Format: MPEG-2 transport stream packets, ISO/IEC 13818-1 clause 2.4.
//! Supported: Packets of 188 bytes, alone or stored with a 4-byte arrival time or 16 parity bytes, resynchronization, adaptation fields, continuity, duplicated packets, and PES headers.
//! Not supported: Descrambling and parity correction.
//! Role: This file turns stored bytes into packets, and the packets of one identifier into elementary stream bytes.
//
#global #[Swag.StrictSafety]
#global namespace MpegTs
#global internal

using Core, Core.Errors

const PacketBytes = 188_u64
const SyncByte    = 0x47_u8

// Ticks per second of the clock that presentation times count in, clause 2.4.3.7.
const ClockRate = 90_000_u32

// A presentation time or a clock base is a 33-bit counter.
const ClockModulo = 1_s64 << 33

// How the packets lie in the file.
struct Framing
{
    start:  u64     // Offset of the first sync byte.
    stride: u64     // Distance between two sync bytes, zero when no packet was found.
}

// Reports whether a sync byte opens `bytes` and the packet header after it carries something.
private func isPacketStart(bytes: [..] const u8)->bool =>
    bytes.count >= 4 and bytes[0] == SyncByte and (bytes[3] & 0x30) != 0

// Finds the packets that start within one packet of the beginning of `bytes`, or further on
// when `searches` allows the stream to follow other bytes.
//
// A sync byte is an ordinary value elsewhere, so five of them must repeat at one distance. A
// shorter stream shows fewer, and then every packet it could hold must have one.
func findFraming(bytes: [..] const u8, searches: bool)->Framing
{
    const Strides: [3] u64 = [188, 192, 204]
    const Wanted = 5_u64

    let last = searches ? bytes.count : Math.min(bytes.count, Strides[2])
    for start in last where isPacketStart(bytes[start until bytes.count])
    {
        for stride in Strides
        {
            if bytes.count - start < PacketBytes
            {
                break
            }

            let available = (bytes.count - start - PacketBytes) / stride + 1
            let count     = Math.min(available, Wanted)
            if count < 2
            {
                continue
            }

            var matches = 1_u64
            while matches < count and isPacketStart(bytes[start + matches * stride until bytes.count])
            {
                matches += 1
            }

            if matches == count
            {
                return {start, stride}
            }
        }
    }

    return {}
}

// One transport packet, reduced to what a reader of a stored stream uses.
struct Packet
{
    position:      u64      // Offset of the sync byte in the stored bytes.
    pid:           u32      // Identifier of the stream the packet belongs to.
    continuity:    u8       // Four-bit counter of the packets of that stream with a payload.
    hasError:      bool     // The receiver marked the packet, or its layout is impossible.
    startsUnit:    bool     // A PES packet or a section starts in the payload.
    isScrambled:   bool
    discontinuity: bool     // The counter and the clock may legitimately jump here.
    hasClock:      bool
    clock:         u64     // Program clock base, 33 bits.
    #[Swag.View]
    payload:       [..] const u8 = []     // Payload, empty when the packet has none.
}

impl Packet
{
    func parse(bytes: [..] const u8, position: u64)->Packet
        where result from bytes
    {
        with var result: #returntype
        {
            .position    = position
            .pid         = ((cast(u32, bytes[1]) & 0x1F) << 8) | bytes[2]
            .continuity  = bytes[3] & 15
            .hasError    = (bytes[1] & 0x80) != 0
            .startsUnit  = (bytes[1] & 0x40) != 0
            .isScrambled = (bytes[3] & 0xC0) != 0
            .payload     = bytes[0 until 0]
        }

        let control = (bytes[3] >> 4) & 3
        var offset  = 4_u64
        if control & 2
        {
            let length = cast(u64, bytes[4])
            offset = 5 + length
            if offset > PacketBytes
            {
                result.hasError = true
                return result
            }

            if length
            {
                result.discontinuity = (bytes[5] & 0x80) != 0
                if bytes[5] & 0x10 and length >= 7
                {
                    result.hasClock = true
                    result.clock    = (cast(u64, Math.make32(bytes[6], bytes[7], bytes[8], bytes[9])) << 1) | (bytes[10] >> 7)
                }
            }
        }

        if control & 1
        {
            result.payload = bytes[offset until PacketBytes]
        }

        return result
    }
}

// Walks the packets of a stored stream through one bounded buffer.
//
// The walk depends on nothing but the bytes and the packet it starts from, so a second walk
// started from any packet of the first one meets the same packets.
struct PacketReader
{
    framing:    Framing
    storedSize: u64     // Bytes to walk. A recording may still be growing after them.
    position:   u64     // Offset of the next sync byte.
    chunkBytes: u64 = 1024 * 1024_u64     // Bytes read from the source at once.
    resyncs:    u32     // How often the packets were lost and found again.
    chunk:      Array!{u8}
    chunkStart: u64
}

impl PacketReader
{
    // Reads the next intact packet. It borrows the buffer until the next call.
    mtd next(source: *ByteSource)->struct {hasPacket: bool, packet: Packet} fail
        where ends .chunk
        where result from .chunk
    {
        let stride = .framing.stride
        while .position < .storedSize and .storedSize - .position >= PacketBytes
        {
            let start = .position
            let bytes = try .bytesAt(source, start, Math.min(stride + 1, .storedSize - start))

            // When bytes went missing inside this packet, the next sync byte is not where this
            // one puts it, and the end of the payload is not to be trusted.
            if bytes[0] == SyncByte and (bytes.count <= stride or bytes[stride] == SyncByte)
            {
                .position += stride
                return {true, Packet.parse(bytes, start)}
            }

            .resyncs += 1
            try .resynchronize(source)
        }

        return {false, Packet{}}
    }

    // Reports whether the stored bytes end inside a packet.
    mtd const endsInsidePacket()->bool => .position < .storedSize

    // Moves to the next sync byte that two more confirm, as far as the stream reaches.
    private mtd resynchronize(source: *ByteSource) fail
    {
        let stride = .framing.stride
        .position += 1
        while .storedSize - .position >= PacketBytes
        {
            let bytes  = try .bytesAt(source, .position, Math.min(2 * stride + 1, .storedSize - .position))
            let offset = Slice.findLinear(bytes[until Math.min(stride, bytes.count)], SyncByte)
            if offset == Swag.U64.Max
            {
                .position += Math.min(stride, bytes.count)
                continue
            }

            if offset
            {
                .position += offset
                continue
            }

            if (bytes.count <= stride or bytes[stride] == SyncByte) and
               (bytes.count <= 2 * stride or bytes[2 * stride] == SyncByte)
            {
                return
            }

            .position += 1
        }
    }

    private mtd bytesAt(source: *ByteSource, start, count: u64)->[..] const u8 fail
        where ends .chunk
        where result from .chunk
    {
        let isHeld = start >= .chunkStart and start + count <= .chunkStart + .chunk.count
        if not isHeld
        {
            let size = Math.min(Math.max(.chunkBytes, count), .storedSize - start)
            .chunk.resize(size)
            defer #fail .chunk.clear()
            try source.readStored(start, .chunk.toSlice())
            .chunkStart = start
        }

        let offset = start - .chunkStart
        return .chunk.toSlice()[offset until offset + count]
    }
}

private enum PayloadState
{
    Idle        // Waiting for the start of a PES packet.
    Header      // Collecting a PES header.
    Payload     // Delivering elementary stream bytes.
}

// The size field of a PES packet that lasts until the next one starts.
const UnboundedPayload = Swag.U32.Max

// Elementary stream bytes delivered by one packet.
struct PayloadSpan
{
    #[Swag.View]
    bytes:      [..] const u8 = []
    resumeAt:   u64      // Packet from which a new walk delivers these bytes again.
    remaining:  u32      // Payload left in the PES packet before that packet.
    startsUnit: bool     // The bytes are the first ones of a PES packet.
    hasTime:    bool     // That PES packet states a presentation time.
    time:       u64      // The presentation time, 33 bits.
    follows:    bool     // No byte is known to be missing before these.
}

// Extracts the elementary stream one packet identifier carries in PES packets, clause 2.4.3.6.
struct PayloadReader
{
    extension:   u8     // The only extension of the stream identifier to deliver, or zero for every packet.
    state:       PayloadState
    remaining:   u32
    header:      [264] u8     // Nine fixed bytes and at most 255 more.
    headerCount: u64

    hasPrevious:   bool
    continuity:    u8
    previous:      [PacketBytes] u8     // Last payload, which a duplicated packet repeats.
    previousCount: u64

    seenResyncs: u32
    isBroken:    bool     // Bytes went missing since the last delivery.
    isScrambled: bool     // Some payload was scrambled.
    unitPacket:  u64      // The packet the current PES header starts in.
}

impl PayloadReader
{
    // Continues in the middle of a PES packet, at a packet another walk delivered bytes from.
    mtd resume(remaining: u32)
    {
        .state     = .Payload
        .remaining = remaining
    }

    // Reports whether the last PES packet states more bytes than it delivered.
    mtd const isUnfinished()->bool => .state == .Header or (.state == .Payload and .remaining != UnboundedPayload and .remaining != 0)

    // Takes one packet of the stream and reports whether it delivers bytes.
    mtd accept(packet: *const Packet, resyncs: u32, span: *PayloadSpan)->bool
        where span keeps packet.payload
        where span.bytes keeps packet.payload
    {
        if resyncs != .seenResyncs
        {
            .seenResyncs = resyncs
            .interrupt()
        }

        if packet.hasError
        {
            .interrupt()
            return false
        }

        if not packet.payload.count
        {
            if packet.discontinuity
            {
                .hasPrevious = false
            }

            return false
        }

        if .hasPrevious and not packet.discontinuity
        {
            if packet.continuity == .continuity and .repeatsPrevious(packet.payload)
            {
                return false
            }

            if packet.continuity != ((.continuity + 1) & 15)
            {
                .interrupt()
            }
        }

        .hasPrevious   = true
        .continuity    = packet.continuity
        .previousCount = packet.payload.count
        Slice.copy(.previous[until packet.payload.count], packet.payload)

        if packet.isScrambled
        {
            .isScrambled = true
            .interrupt()
            return false
        }

        var bytes = packet.payload
        if packet.startsUnit
        {
            if .isUnfinished()
            {
                .isBroken = true
            }

            .state       = .Header
            .headerCount = 0
            .unitPacket  = packet.position
        }

        deref span = {bytes: bytes[0 until 0], resumeAt: packet.position, remaining: .remaining}
        if .state == .Header
        {
            if not .readHeader(ref bytes, span)
            {
                return false
            }

            span.startsUnit = true
            span.resumeAt   = .unitPacket
        }

        if .state != .Payload
        {
            return false
        }

        if .remaining != UnboundedPayload
        {
            let count = Math.min(bytes.count, .remaining)
            bytes      = bytes[until count]
            .remaining -= cast(u32, count)
        }

        if not bytes.count and not span.startsUnit
        {
            return false
        }

        span.bytes   = bytes
        span.follows = not .isBroken
        .isBroken    = false
        return true
    }

    private mtd const repeatsPrevious(payload: [..] const u8)->bool =>
        Slice.equals(payload, .previous[until .previousCount])

    // Records a loss. A PES header with a hole in it cannot be read any further.
    private mtd interrupt()
    {
        .isBroken = true
        if .state == .Header
        {
            .state = .Idle
        }
    }

    // Returns the extension of the stream identifier in the header, clause 2.4.3.7, or zero.
    private mtd const extensionId()->u8
    {
        const PrivateData = 0x80_u8
        const PackHeader  = 0x40_u8
        const Sequence    = 0x20_u8
        const BufferSize  = 0x10_u8
        const SecondFlag  = 0x01_u8
        const FixedBytes  = 9_u64
        let flags = .header[7]
        if not (flags & 1)
        {
            return 0
        }

        // The fields before the extension, in the order of their flags.
        var at = FixedBytes + (flags & 0x80 ? (flags & 0x40 ? 10_u64 : 5) : 0)
        at += flags & 0x20 ? 6 : 0
        at += flags & 0x10 ? 3 : 0
        at += flags & 0x08 ? 1 : 0
        at += flags & 0x04 ? 1 : 0
        at += flags & 0x02 ? 2 : 0
        let end = FixedBytes + .header[8]
        if at >= end
        {
            return 0
        }

        let parts = .header[at]
        at += 1 + (parts & PrivateData ? 16_u64 : 0)
        if parts & PackHeader and at < end
        {
            at += 1 + cast(u64, .header[at])
        }

        at += parts & Sequence ? 2 : 0
        at += parts & BufferSize ? 2 : 0

        // A clear first bit says that the second byte is an identifier.
        let isStated = parts & SecondFlag and at + 1 < end and not (.header[at + 1] & 0x80)
        return isStated ? .header[at + 1] : 0
    }

    // Moves header bytes out of `bytes`, and reports when the header is complete.
    private mtd readHeader(bytes: *[..] const u8, span: *PayloadSpan)->bool
    {
        const FixedBytes = 9_u64

        var needed = .headerCount < FixedBytes ? FixedBytes : FixedBytes + .header[8]
        while .headerCount < needed
        {
            let source = deref bytes
            let count  = Math.min(needed - .headerCount, source.count)
            if not count
            {
                return false
            }

            Slice.copy(.header[.headerCount until .headerCount + count], source[until count])
            .headerCount += count
            deref bytes  = source[count until source.count]
            if .headerCount == FixedBytes
            {
                needed = FixedBytes + .header[8]
            }
        }

        // Video, audio and private streams have the optional header that starts with the bits 10.
        // The few identifiers without it carry maps, padding and control data.
        let hasPrefix = .header[0] == 0 and .header[1] == 0 and .header[2] == 1
        if not hasPrefix or (.header[6] & 0xC0) != 0x80
        {
            .interrupt()
            return false
        }

        if .extension and .extensionId() != .extension
        {
            .state = .Idle
            return false
        }

        if .header[6] & 0x30
        {
            .isScrambled = true
            .interrupt()
            return false
        }

        let extra  = 3 + cast(u32, .header[8])
        let length = Math.make16(.header[4], .header[5])
        if length and length < extra
        {
            .interrupt()
            return false
        }

        .state     = .Payload
        .remaining = length ? length - extra : UnboundedPayload

        let hasMarkers = (.header[9] & 0x21) == 0x21 and (.header[11] & 1) == 1 and (.header[13] & 1) == 1
        if .header[7] & 0x80 and .header[8] >= 5 and hasMarkers
        {
            span.hasTime = true
            span.time    = (cast(u64, (.header[9] >> 1) & 7) << 30) |
                           (cast(u64, .header[10]) << 22) |
                           (cast(u64, .header[11] >> 1) << 15) |
                           (cast(u64, .header[12]) << 7) |
                           cast(u64, .header[13] >> 1)
        }

        return true
    }
}
