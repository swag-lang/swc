//! Format: Color messages of H.264 and H.265 supplemental enhancement information, AV1 metadata, and the same records in containers.
//! Supported: Mastering display, content light level, and alternative transfer characteristics.
//! Role: This file reads the messages that these picture formats share, and keeps those in force.
//
#global #[Swag.StrictSafety]
#global internal

using Core, Pixel

private const MasteringDisplayMessage    = 137_u32
private const ContentLightMessage        = 144_u32
private const AlternativeTransferMessage = 147_u32

const MasteringDisplayBytes = 24_u64
const ContentLightBytes     = 4_u64

// Reads a type or a size of a supplemental message, which a run of 255 extends.
func readSeiNumber(bytes: [..] const u8, offset: *u64)->u32
{
    var result = 0_u32
    while deref offset < bytes.count
    {
        let value = bytes[deref offset]
        deref offset += 1
        result       += value
        if value != 255
        {
            break
        }
    }

    return result
}

// Reads the description of a display: the primaries from green on, the white point, and the two levels.
func readMasteringDisplay(bytes: [..] const u8)->MasteringDisplay
{
    if bytes.count < MasteringDisplayBytes
    {
        return {}
    }

    const Unit  = 0.00002_f32
    const Order = [1_u64, 2, 0, 3]
    var result = MasteringDisplay{isPresent: true}
    for place, index in Order
    {
        result.primaries.x[place] = cast(f32, Math.readBigEndian!{u16}(bytes, index * 4)) * Unit
        result.primaries.y[place] = cast(f32, Math.readBigEndian!{u16}(bytes, index * 4 + 2)) * Unit
    }

    result.maximumLuminance = cast(f32, Math.readBigEndian!{u32}(bytes, 16)) * 0.0001
    result.minimumLuminance = cast(f32, Math.readBigEndian!{u32}(bytes, 20)) * 0.0001
    return result
}

func readContentLight(bytes: [..] const u8)->ContentLight
{
    if bytes.count < ContentLightBytes
    {
        return {}
    }

    return {isPresent: true, maximumLevel: Math.readBigEndian!{u16}(bytes, 0), maximumFrameAverage: Math.readBigEndian!{u16}(bytes, 2)}
}

// Reads the description of a display as AV1 and WebM store it: the primaries from red on, and the white
// point, as fractions of 65536, then the two levels.
func readFixedMasteringDisplay(bytes: [..] const u8)->MasteringDisplay
{
    if bytes.count < MasteringDisplayBytes
    {
        return {}
    }

    const Unit = 1.0_f32 / 65536
    var result = MasteringDisplay{isPresent: true}
    for index in 4_u64
    {
        result.primaries.x[index] = cast(f32, Math.readBigEndian!{u16}(bytes, index * 4)) * Unit
        result.primaries.y[index] = cast(f32, Math.readBigEndian!{u16}(bytes, index * 4 + 2)) * Unit
    }

    result.maximumLuminance = cast(f32, Math.readBigEndian!{u32}(bytes, 16)) / 256
    result.minimumLuminance = cast(f32, Math.readBigEndian!{u32}(bytes, 20)) / 16384
    return result
}

// What the messages before a picture state.
struct ColorMessages
{
    mastering:         MasteringDisplay
    contentLight:      ContentLight
    preferredTransfer: u8 = 2
}

impl ColorMessages
{
    // Reads the messages of one unit, whose header is left out and whose escape bytes are removed.
    mtd read(bytes: [..] const u8)
    {
        var offset = 0_u64
        while offset + 2 < bytes.count
        {
            let kind = readSeiNumber(bytes, ref offset)
            let size = readSeiNumber(bytes, ref offset)
            if size > bytes.count - offset
            {
                break
            }

            let content = bytes[offset until offset + size]
            switch kind
            {
            case MasteringDisplayMessage where size >= MasteringDisplayBytes: .mastering = readMasteringDisplay(content)
            case ContentLightMessage where size >= ContentLightBytes:         .contentLight = readContentLight(content)
            case AlternativeTransferMessage where size: .preferredTransfer = colorCode(content[0])
            }

            offset += size
        }
    }

    // Reads the payload of an AV1 metadata unit. Its type takes one byte for the kinds that matter here.
    mtd readUnitOfAv1(payload: [..] const u8)
    {
        const ContentLightKind = 1_u8
        const MasteringKind    = 2_u8
        if payload.count > ContentLightBytes and payload[0] == ContentLightKind
        {
            .contentLight = readContentLight(payload[1 to])
        }
        else if payload.count > MasteringDisplayBytes and payload[0] == MasteringKind
        {
            .mastering = readFixedMasteringDisplay(payload[1 to])
        }
    }

    // Replaces what `added` states.
    mtd merge(added: *const ColorMessages)
    {
        if added.mastering.isPresent
        {
            .mastering = added.mastering
        }

        if added.contentLight.isPresent
        {
            .contentLight = added.contentLight
        }

        if added.preferredTransfer != 2
        {
            .preferredTransfer = added.preferredTransfer
        }
    }

    mtd const apply(color: *FrameColor)
    {
        color.mastering    = .mastering
        color.contentLight = .contentLight
        if .preferredTransfer != 2
        {
            color.transfer = .preferredTransfer
        }
    }
}

// Tells which messages are in force at each picture of a coded stream.
//
// A message holds from its picture to the next one that starts a sequence.
struct ColorMessageState
{
    setup:   ColorMessages     // Those the configuration of the container holds.
    current: ColorMessages     // Those in force.
    arrived: ColorMessages     // Those read since the last picture started.
    bytes:   Array!{u8}
}

impl ColorMessageState
{
    // Reads one unit of messages, without its header.
    mtd readUnit(unit: [..] const u8)
        where ends .bytes
    {
        unescapeRbsp(ref .bytes, unit)
        .arrived.read(.bytes.toSlice())
    }

    // Keeps the messages read so far for every sequence.
    mtd endSetup()
    {
        .setup   = .arrived
        .current = .arrived
        .arrived = {}
    }

    // Takes over the messages in force after the picture of another decoder.
    mtd inherit(previous: *const ColorMessageState)
    {
        .current = previous.current
        .arrived = previous.arrived
    }

    // Forgets the messages of the part of the stream decoded before.
    mtd restart()
    {
        .current = .setup
        .arrived = {}
    }

    mtd startPicture(startsSequence: bool)
    {
        if startsSequence
        {
            .current = .setup
        }

        .current.merge(ref .arrived)
        .arrived = {}
    }
}
