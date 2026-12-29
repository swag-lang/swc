//! Format: Closed captions inside coded pictures, ANSI/CTA-608-E and ANSI/CTA-708-E.
//! Supported: The `cc_data` of ATSC A/53 in MPEG-2 user data and in H.264 and H.265 supplemental messages, the SCTE 20 form, and the caption blocks of DVD groups.
//! Not supported: Extended data services.
//! Role: This file takes caption bytes out of the pictures and gives them to the two decoders in display order.
//
#global #[Swag.StrictSafety]
#global internal
#global namespace Subtitle

using Core

// What a caption pair belongs to, as `cc_type` numbers it.
enum CaptionKind: u8
{
    FirstField      // Line 21 of the first field.
    SecondField     // Line 21 of the second field.
    PacketData      // More of a digital caption packet.
    PacketStart     // The first two bytes of one.
}

impl CaptionKind
{
    // Returns the kind that the low bits of a flag byte number.
    func from(flags: u8)->CaptionKind
    {
        switch flags & 3
        {
        case 0:  return .FirstField
        case 1:  return .SecondField
        case 2:  return .PacketData
        default: return .PacketStart
        }
    }
}

// Two caption bytes, and which frame shows them.
struct CaptionPair
{
    kind:    CaptionKind
    first:   u8
    second:  u8
    delay:   u8      // Frames after the picture that carries them.
    picture: u32     // The picture, in the order of the container.
}

// Frames per second of the pairs that one DVD group carries for the frames after it.
private const LineFrameRate = 30_000.0 / 1001.0

// Bounds the pairs of a stream that is not what it claims to be.
private const MaxPairs = 32 * 1_048_576_u64

// Collects the caption bytes of a stream while its pictures are indexed.
struct CaptionData
{
    pairs:     Array!{CaptionPair}
    picture:   u32      // The picture the next bytes belong to.
    isPresent: bool     // The pictures reserve space for captions, even if it holds nothing yet.
}

impl CaptionData
{
    private mtd add(kind: CaptionKind, first, second: u8, delay: u8 = 0)
    {
        .isPresent = true

        // Broadcasts fill the space they reserve with pairs of nothing.
        let isAnalog  = kind == .FirstField or kind == .SecondField
        let isPadding = isAnalog and ((first | second) & 0x7F) == 0
        if not isPadding and .pairs.count < MaxPairs
        {
            .pairs.add({kind, first, second, delay, .picture})
        }
    }

    // Reads the pairs of one field that a track of its own stores, one for each frame.
    mtd addFieldPairs(kind: CaptionKind, bytes: [..] const u8)
        where ends .pairs
    {
        for index in Math.min(bytes.count / 2, 256_u64)
        {
            .add(kind, bytes[index * 2], bytes[index * 2 + 1], cast(u8, index))
        }
    }

    // Reads the payload of `user_data_type_code` 3, ATSC A/53 part 4, clause 6.2.3.1.
    private mtd addTriplets(bytes: [..] const u8)
    {
        // A count with a flag that says whether to use it, and a reserved byte come first.
        if bytes.count < 2 or not (bytes[0] & 0x40)
        {
            return
        }

        for index in cast(u64, bytes[0] & 31)
        {
            let at = 2 + index * 3
            if at + 3 > bytes.count
            {
                break
            }

            if bytes[at] & 4
            {
                .add(CaptionKind.from(bytes[at]), bytes[at + 1], bytes[at + 2])
            }
        }
    }

    // Reads an identified block of user data, which H.264 and H.265 share with MPEG-2.
    private mtd addIdentified(bytes: [..] const u8)
    {
        const IdentifierSize = 5_u64
        if bytes.count > IdentifierSize and
           bytes[0] == 'G' and
           bytes[1] == 'A' and
           bytes[2] == '9' and
           bytes[3] == '4' and
           bytes[4] == 3
        {
            .addTriplets(bytes[IdentifierSize until bytes.count])
        }
    }

    // Reads the supplemental messages of one unit, whose header and escapes are removed.
    mtd addMessages(bytes: [..] const u8)
        where ends .pairs
    {
        const RegisteredUserData = 4_u64
        var at = 0_u64
        while at + 2 < bytes.count
        {
            var fields: [2] u64
            for ref field in fields
            {
                while at < bytes.count and bytes[at] == 0xFF
                {
                    deref field += 0xFF
                    at += 1
                }

                if at == bytes.count
                {
                    return
                }

                deref field += bytes[at]
                at += 1
            }

            if fields[1] > bytes.count - at
            {
                return
            }

            // The United States, and the provider code of ATSC.
            let payload = bytes[at until at + fields[1]]
            if fields[0] == RegisteredUserData and
               payload.count > 3 and
               payload[0] == 0xB5 and
               payload[1] == 0 and
               payload[2] == 0x31
            {
                .addIdentified(payload[3 until payload.count])
            }

            at += fields[1]
        }
    }

    // Reads the user data of an MPEG-2 picture or group, without its start code.
    mtd addUserData(bytes: [..] const u8)
        where ends .pairs
    {
        if bytes.count >= 11 and
           bytes[0] == 'C' and
           bytes[1] == 'C' and
           bytes[2] == 1 and
           bytes[3] == 0xF8
        {
            .addGroup(bytes)
            return
        }

        if bytes.count >= 3 and bytes[0] == 3 and (bytes[1] & 0x7F) == 1
        {
            .addLine21(bytes[2 until bytes.count])
            return
        }

        .addIdentified(bytes)
    }

    // Reads the pairs that a DVD puts in front of a group, for each of its frames.
    private mtd addGroup(bytes: [..] const u8)
    {
        var at      = 5_u64
        var fields  = 0_u32
        let maximum = (cast(u32, bytes[4] >> 1) & 31) * 2 + (bytes[4] & 1)
        while fields < maximum and at + 3 <= bytes.count and (bytes[at] & 0xFE) == 0xFE
        {
            .add(bytes[at] & 1 ? .FirstField : .SecondField, bytes[at + 1], bytes[at + 2], cast(u8, fields / 2))
            fields += 1
            at     += 3
        }
    }

    // Reads the pairs of SCTE 20, which come with the lowest bit first.
    private mtd addLine21(bytes: [..] const u8)
    {
        var reader: BitReader
        reader.init(bytes)
        for _ in reader.read(5)
        {
            // The priority, then the field, and the line of the field.
            discard reader.read(2)
            let field = reader.read(2)
            discard reader.read(5)
            let first  = Math.reverse(cast(u8, reader.read(8)))
            let second = Math.reverse(cast(u8, reader.read(8)))
            discard reader.bit()
            if reader.overran
            {
                return
            }

            // A frame shown for three fields has two of the first.
            if field
            {
                .add(field == 2 ? .SecondField : .FirstField, first, second)
            }
        }
    }

    // Forgets the bytes of the pictures from `count` on, which the index left out.
    mtd keepPictures(count: u64)
        where ends .pairs
    {
        while not .pairs.isEmpty() and .pairs.back().picture >= count
        {
            discard .pairs.popBack()
        }
    }

    // Decodes the pairs into one track for each caption service that shows something.
    //
    // `times` holds when each picture is shown, in seconds, or a negative time when it is not. The
    // last cue ends at `end`.
    mtd decode(times: [..] const f64, end: f64)->Array!{Track}
    {
        var order: Array!{struct { time: f64, index: u64 }}
        for pair, index in .pairs where pair.picture < times.count and times[pair.picture] >= 0
        {
            order.add({times[pair.picture] + cast(f64, pair.delay) / LineFrameRate, index})
        }

        // Pictures are stored before those they are predicted from are shown.
        order.sort(func(a, b)->s32 { return a.time != b.time ? a.time <=> b.time : a.index <=> b.index })

        var fields:  [2] LineDecoder
        var digital: ServiceDecoder
        for entry in order
        {
            let pair = .pairs[entry.index]
            switch pair.kind
            {
            case .FirstField, .SecondField: fields[cast(u32, pair.kind)].accept(entry.time, pair.first, pair.second)
            case .PacketStart: digital.startPacket(entry.time, pair.first, pair.second)
            case .PacketData:  digital.addToPacket(entry.time, pair.first, pair.second)
            }
        }

        var result: #returntype
        for ref field, index in fields
        {
            for ref channel, rank in field.channels
            {
                channel.finish(end)
                channel.cues.moveTo(ref result, Core.Format.toString("CC%", index * 2 + rank + 1))
            }
        }

        digital.finish(end)
        for ref service in digital.services
        {
            service.cues.moveTo(ref result, Core.Format.toString("DTVCC %", service.number))
        }

        return result
    }
}

// Turns what a caption screen shows over time into cues.
//
// Text appears two characters at a time. A cue starts with the first of them and ends when the
// screen is cleared, replaced or scrolled, so a line is read whole and not letter by letter.
struct CaptionCues
{
    track:   Track
    start:   f64
    isShown: bool     // Something is on screen since `start`.
}

impl CaptionCues
{
    // The screen is about to show more than it does.
    mtd touch(time: f64)
    {
        if not .isShown
        {
            .isShown = true
            .start   = time
        }
    }

    // The screen, which shows `text`, is about to change into something else at `time`.
    mtd cut(time: f64, text: string)
        where ends .track.cues
        where ends .track.voiceAnnotations
        where ends .track.textStorage
    {
        if .isShown and text.count and time > .start
        {
            .track.addShownCue(.start, time, text)
        }

        .isShown = false
    }

    mtd moveTo(tracks: *Array!{Track}, name: String)
        where ends tracks
        where ends .track
    {
        if .track.cues.isEmpty()
        {
            return
        }

        .track.describe(name.toString(), .ClosedCaption)
        tracks.add(#move .track)
    }
}

// Adds a line of a caption screen to `text`, without the spaces that place it.
func addCaptionLine(text: *String, line: string)
    where ends text.buffer
{
    let content = Latin1.trim(line)
    if content.count
    {
        if not text.isEmpty()
        {
            text.append('\n'_rune)
        }

        deref text += content
    }
}
