//! Format: MPEG-2 transport stream program tables, ISO/IEC 13818-1 clause 2.4.4.
//! Supported: Program association and program map sections with their checksum, over several packets and several sections, and the descriptors that name a codec or a language.
//! Not supported: Conditional access tables and the service information of a broadcast.
//! Role: This file tells which packets belong to which program and what they carry.
//
#global #[Swag.StrictSafety]
#global namespace MpegTs
#global internal

using Core, Core.Errors, Audio

const ProgramAssociationPid = 0_u32
const NullPid  = 0x1FFF_u32
const PidCount = 0x2000_u64

private const AssociationTable = 0_u8
private const ProgramMapTable  = 2_u8
private const StuffingTable    = 0xFF_u8

// Table identifier, length, five bytes before the content and four bytes of checksum.
private const MinSectionBytes = 12_u64

// The non-reflected CRC-32 of clause 2.4.4. It is zero over a section that ends with it.
func sectionChecksum(bytes: [..] const u8)->u32
{
    const Polynomial = 0x04C1_1DB7_u32

    var result = Swag.U32.Max
    for value in bytes
    {
        result ^= cast(u32, value) << 24
        for _ in 8
        {
            result = (result & 0x8000_0000) != 0 ? (result << 1) ^ Polynomial : result << 1
        }
    }

    return result
}

// Collects the sections one packet identifier carries.
struct SectionReader
{
    bytes:         Array!{u8}             // The section being collected, and what follows it.
    sections:      Array!{Array!{u8}}     // Intact long sections of the last packet, whole.
    isOpen:        bool
    hasContinuity: bool
    continuity:    u8
}

impl SectionReader
{
    // Takes one packet and leaves the sections it completes in `sections`.
    mtd accept(packet: *const Packet)
        where ends .sections
        where ends .bytes
        where .sections apart from packet
        where .bytes apart from packet
    {
        .sections.clear()
        if packet.hasError or packet.isScrambled or not packet.payload.count
        {
            .isOpen = .isOpen and not packet.hasError
            return
        }

        if .hasContinuity and packet.continuity == .continuity and not packet.discontinuity
        {
            // A repeated packet adds nothing.
            return
        }

        if not .hasContinuity or packet.continuity != ((.continuity + 1) & 15)
        {
            .isOpen = false
        }

        .hasContinuity = true
        .continuity    = packet.continuity

        var payload = packet.payload
        if packet.startsUnit
        {
            // The first byte tells how much of the payload still belongs to the open section.
            let pointer = 1 + cast(u64, payload[0])
            if pointer > payload.count
            {
                .isOpen = false
                return
            }

            .extend(payload[1 until pointer])
            payload = payload[pointer until payload.count]
            .bytes.clear()
            .isOpen = true
        }

        .extend(payload)
    }

    private mtd extend(payload: [..] const u8)
    {
        if not .isOpen
        {
            return
        }

        .bytes.add(payload)
        var offset = 0_u64
        while .isOpen and .bytes.count - offset >= 3
        {
            if .bytes[offset] == StuffingTable
            {
                .isOpen = false
                break
            }

            let size = 3 + (((cast(u64, .bytes[offset + 1]) & 15) << 8) | .bytes[offset + 2])
            if .bytes.count - offset < size
            {
                break
            }

            let section = .bytes.toSlice()[offset until offset + size]
            let isLong  = (section[1] & 0x80) != 0
            if isLong and size >= MinSectionBytes and not sectionChecksum(section)
            {
                var whole: Array!{u8}
                whole.add(section)
                .sections.add(#move whole)
            }

            offset += size
        }

        .bytes.remove(0, offset)
    }
}

private const VbiTeletextDescriptor = 0x46_u8
private const TeletextDescriptor    = 0x56_u8
private const SubtitlingDescriptor  = 0x59_u8

// What a stream of a program carries.
enum TrackCodec
{
    Other     // Nothing this reader shows or plays, such as data.
    Avc
    Hevc
    Vc1
    MpegVideo     // MPEG-1 or MPEG-2 video.
    UnsupportedVideo
    Sound        // Sound the audio module may decode, in `Track.encoding`.
    Subtitle     // Subtitle pictures, in `Track.subtitleFormat`.
    Teletext     // Pages of teletext, some of which hold subtitles.
}

struct Track
{
    pid:      u32
    codec:    TrackCodec
    encoding: SoundFileEncoding
    isGuess:  bool     // The table does not tell whether the stream holds this sound.
    part:     u8       // Extension of the stream identifier of its packets, when others hold something else, or zero.
    language: String
    name:     String     // Name of the codec, or what the table states about an unknown one.

    subtitleFormat: Subtitle.PictureFormat
    services:       Array!{u8}     // Content of the subtitling or teletext descriptor.
}

impl Track
{
    mtd const isPicture()->bool => .codec == .Avc or
                                   .codec == .Hevc or
                                   .codec == .Vc1 or
                                   .codec == .MpegVideo or
                                   .codec == .UnsupportedVideo
    mtd const isSupportedPicture()->bool => .codec == .Avc or .codec == .Hevc or .codec == .Vc1 or .codec == .MpegVideo
}

struct Program
{
    number:   u32
    mapPid:   u32
    clockPid: u32
    hasMap:   bool
    isGone:   bool     // A later association table no longer lists it.
    tracks:   Array!{Track}
}

impl Program
{
    // Returns the first picture track, preferring one that can be decoded.
    mtd const pictureTrack()->maybe *const Track
    {
        for ref track in .tracks where track.isSupportedPicture()
        {
            return track
        }

        for ref track in .tracks where track.isPicture()
        {
            return track
        }

        return null
    }

    mtd const hasSound()->bool
    {
        for ref track in .tracks where track.codec == .Sound
        {
            return true
        }

        return false
    }
}

// The programs of a stream, in the order its association table lists them.
struct ProgramTable
{
    association: SectionReader
    maps:        Array!{SectionReader}     // One reader per program, at the same index.
    programs:    Array!{Program}
    seen:        [4] u64     // Sections of the association table already read, one bit each.
    lastSection: u32
    hasAny:      bool
}

impl ProgramTable
{
    // Takes one packet and reports whether it changed a program.
    mtd accept(packet: *const Packet)->bool
        where ends .association.sections
        where ends .maps
        where ends .programs
        where ends .association.bytes
        where .association.sections apart from packet
        where .association.bytes apart from packet
        where .maps apart from packet
    {
        if packet.pid == ProgramAssociationPid
        {
            .association.accept(packet)
            var changes = false
            for ref section in .association.sections
            {
                changes = .readAssociation(section.toSlice()) or changes
            }

            return changes
        }

        // Several programs may share the packets of their maps.
        var changes = false
        for index in .programs.count where .programs[index].mapPid == packet.pid
        {
            .maps[index].accept(packet)
            for ref section in .maps[index].sections
            {
                changes = readMap(section.toSlice(), ref .programs[index]) or changes
            }
        }

        return changes
    }

    // Reports whether every program of the association table has its map.
    mtd const isComplete()->bool
    {
        if not .hasAny
        {
            return false
        }

        for section in .lastSection + 1
        {
            if not (.seen[section >> 6] & (1_u64 << (section & 63)))
            {
                return false
            }
        }

        for ref program in .programs where not program.hasMap and not program.isGone
        {
            return false
        }

        return true
    }

    private mtd readAssociation(section: [..] const u8)->bool
    {
        let isCurrent = (section[5] & 1) != 0
        if section[0] != AssociationTable or not isCurrent
        {
            return false
        }

        // A table of one section is complete by itself: what it leaves out is over.
        let isWhole = not section[6] and not section[7]
        var changes = false
        if isWhole
        {
            for ref program in .programs where not program.isGone and not isListed(section, program.number)
            {
                program.isGone = true
                changes        = true
            }
        }

        let number = cast(u32, section[6])
        .seen[number >> 6] |= 1_u64 << (number & 63)
        .lastSection       = section[7]
        .hasAny            = true

        var offset = 8_u64
        while offset + 4 <= section.count - 4
        {
            let program = cast(u32, Math.make16(section[offset], section[offset + 1]))
            let pid     = cast(u32, Math.make16(section[offset + 2], section[offset + 3])) & 0x1FFF
            offset += 4

            // Program zero names the network table, which describes no program.
            if program and .addProgram(program, pid)
            {
                changes = true
            }
        }

        return changes
    }

    private mtd addProgram(number, mapPid: u32)->bool
    {
        for ref program, index in .programs where program.number == number
        {
            if program.mapPid == mapPid and not program.isGone
            {
                return false
            }

            program.isGone = false
            program.mapPid = mapPid
            .maps[index]   = {}
            return true
        }

        .programs.add({number: number, mapPid: mapPid})
        .maps.add({})
        return true
    }
}

private func isListed(section: [..] const u8, number: u32)->bool
{
    var offset = 8_u64
    while offset + 4 <= section.count - 4
    {
        if Math.make16(section[offset], section[offset + 1]) == number
        {
            return true
        }

        offset += 4
    }

    return false
}

// Reads the map of `program` and reports whether it differs from the one it had.
private func readMap(section: [..] const u8, program: *Program)->bool
{
    let isCurrent = (section[5] & 1) != 0
    let number    = cast(u32, Math.make16(section[3], section[4]))
    if section[0] != ProgramMapTable or not isCurrent or number != program.number
    {
        return false
    }

    let end      = section.count - 4
    let clockPid = cast(u32, Math.make16(section[8], section[9])) & 0x1FFF
    var offset   = 12 + (cast(u64, Math.make16(section[10], section[11])) & 0x0FFF)
    if offset > end
    {
        return false
    }

    let isDisc = registrationOf(section[12 until offset]) == "HDMV"
    var tracks: Array!{Track}
    while offset + 5 <= end
    {
        let kind   = section[offset]
        let pid    = cast(u32, Math.make16(section[offset + 1], section[offset + 2])) & 0x1FFF
        let length = cast(u64, Math.make16(section[offset + 3], section[offset + 4])) & 0x0FFF
        offset += 5
        if length > end - offset
        {
            return false
        }

        let descriptors = section[offset until offset + length]
        var track       = describeTrack(kind, descriptors, isDisc)
        track.pid      = pid
        track.name     = codecName(kind, descriptors, ref track)
        track.language = languageOf(descriptors)
        tracks.add(#move track)
        offset += length
    }

    if program.hasMap and program.clockPid == clockPid and sameTracks(ref program.tracks, ref tracks)
    {
        return false
    }

    program.clockPid = clockPid
    program.tracks   = #move tracks
    program.hasMap   = true
    return true
}

private func sameTracks(a, b: *const Array!{Track})->bool
{
    if a.count != b.count
    {
        return false
    }

    for ref track, index in deref a
    {
        let other = ref b[index]
        if track.pid != other.pid or track.codec != other.codec or track.encoding != other.encoding
        {
            return false
        }
    }

    return true
}

private func soundTrack(encoding: SoundFileEncoding)->Track => {codec: .Sound, encoding: encoding}

// Names what a track carries.
private func codecName(kind: u8, descriptors: [..] const u8, track: *const Track)->String
{
    let registration = registrationOf(descriptors)
    switch track.codec
    {
    case .Avc:
        return String.from("H.264 / AVC")

    case .Hevc:
        return String.from("H.265 / HEVC")

    case .Vc1:
        return String.from("VC-1")

    case .MpegVideo:
        return String.from(Mpeg2.codecName(kind == 0x01))

    case .Subtitle:
        return String.from(track.subtitleFormat == .Pgs ? "PGS" : "DVB subtitles")

    case .Teletext:
        return String.from("Teletext")

    case .Sound where track.isGuess:
        return kind == 0x83 ? String.from("TrueHD") : Format.toString("stream type 0x%{X}", kind)

    case .Sound:
        return String.from(track.encoding == .Mp3 ? "MPEG audio" : soundName(track.encoding))

    case .UnsupportedVideo, .Other:
        switch kind
        {
        case 0x10: return String.from("MPEG-4 Part 2")
        case 0x21: return String.from("JPEG 2000")
        case 0x33: return String.from("H.266 / VVC")
        case 0x42: return String.from("AVS")
        case 0xD1: return String.from("Dirac")
        case 0xD2: return String.from("AVS2")
        case 0xD4: return String.from("AVS3")
        }

        return registration.count ? Text.decode(registration, .Windows1252) : Format.toString("stream type 0x%{X}", kind)
    }
}

// Names a sound encoding of transport and program streams.
func soundName(encoding: SoundFileEncoding)->string
{
    switch encoding
    {
    case .Mp2:     return "MPEG Layer II"
    case .Mp3:     return "MP3"
    case .AacLc:   return "AAC"
    case .AacLatm: return "AAC (LATM)"
    case .Ac3:     return "AC-3"
    case .Eac3:    return "E-AC-3"
    case .Dts:     return "DTS"
    default:       return "PCM"
    }
}

// Maps a stream type, and the descriptors that refine it, to a codec.
private func describeTrack(kind: u8, descriptors: [..] const u8, isDisc: bool)->Track
{
    switch kind
    {
    case 0x01, 0x02:
        return {codec: .MpegVideo}

    case 0x1B:
        return {codec: .Avc}

    case 0x24:
        return {codec: .Hevc}

    case 0xEA:
        return {codec: .Vc1}

    case 0x03, 0x04:
        return soundTrack(.Mp3)

    case 0x0F:
        return soundTrack(.AacLc)

    case 0x11:
        return soundTrack(.AacLatm)

    case 0x81:
        return soundTrack(.Ac3)

    case 0x87:
        return soundTrack(.Eac3)

    case 0x8A:
        return soundTrack(.Dts)

    // MPEG-4 part 2, JPEG 2000, the AVS family, VVC, and the private type of Dirac.
    case 0x10, 0x21, 0x33, 0x42, 0xD1, 0xD2, 0xD4:
        return {codec: .UnsupportedVideo}

    // Blu-ray gives these private types a meaning of its own; the core of DTS-HD is plain DTS.
    // Multiplexers also write the first one without the disc registration.
    case 0x82:
        return soundTrack(.Dts)

    // The frames of a TrueHD stream lie between those of an AC-3 one, for the players that lack its decoder.
    case 0x83 where isDisc:
        return {codec: .Sound, encoding: .Ac3, isGuess: true, part: 0x76}

    case 0x85, 0x86 where isDisc:
        return soundTrack(.Dts)

    case 0x84 where isDisc:
        return soundTrack(.Eac3)

    case 0x90 where isDisc:
        return {codec: .Subtitle, subtitleFormat: .Pgs}

    case 0x06:
        let registration = registrationOf(descriptors)
        if registration == "AC-3" or hasDescriptor(descriptors, 0x6A)
        {
            return soundTrack(.Ac3)
        }

        if registration == "EAC3" or hasDescriptor(descriptors, 0x7A)
        {
            return soundTrack(.Eac3)
        }

        if registration == "DTS1" or
           registration == "DTS2" or
           registration == "DTS3" or
           hasDescriptor(descriptors, 0x7B)
        {
            return soundTrack(.Dts)
        }

        if let services = findDescriptor(descriptors, SubtitlingDescriptor)
        {
            var result = Track{codec: .Subtitle, subtitleFormat: .Dvb}
            result.services.add(services)
            return result
        }

        for tag in [TeletextDescriptor, VbiTeletextDescriptor]
        {
            if let pages = findDescriptor(descriptors, tag)
            {
                var result = Track{codec: .Teletext}
                result.services.add(pages)
                return result
            }
        }

        if registration == "HEVC"
        {
            return {codec: .Hevc}
        }

        if registration == "VC-1"
        {
            return {codec: .Vc1}
        }

        if registration == "AV01"
        {
            return {codec: .UnsupportedVideo}
        }

        // Discs have no type for AAC, and FFmpeg writes it without a name there.
        return isDisc and not descriptors.count ? {codec: .Sound, encoding: .AacLc, isGuess: true} : {}

    default:
        return {}
    }
}

// Returns the content of the first descriptor named `tag`, or `null`.
private func findDescriptor(descriptors: [..] const u8, tag: u8)->maybe [..] const u8
{
    var offset = 0_u64
    while offset + 2 <= descriptors.count
    {
        let size = cast(u64, descriptors[offset + 1])
        if size > descriptors.count - offset - 2
        {
            break
        }

        if descriptors[offset] == tag
        {
            return descriptors[offset + 2 until offset + 2 + size]
        }

        offset += 2 + size
    }

    return null
}

private func hasDescriptor(descriptors: [..] const u8, tag: u8)->bool => findDescriptor(descriptors, tag) != null

private func registrationOf(descriptors: [..] const u8)->string
{
    let content = findDescriptor(descriptors, 0x05)
    return content and content.count >= 4 ? cast(string, content[until 4]) : ""
}

private func languageOf(descriptors: [..] const u8)->String
{
    let content = findDescriptor(descriptors, 0x0A)
    if not content or content.count < 3
    {
        return {}
    }

    for value in content[until 3]
    {
        let isLetter = (value | 0x20) >= 'a' and (value | 0x20) <= 'z'
        if not isLetter
        {
            return {}
        }
    }

    return String.from(cast(string, content[until 3]))
}
