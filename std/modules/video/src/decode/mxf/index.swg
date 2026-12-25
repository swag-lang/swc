//! Format: Structure of the Material Exchange Format (MXF), SMPTE ST 377-1, and of its generic container, SMPTE ST 379-1 and ST 379-2.
//! Supported: Partitions in any number and any order, essence wrapped by frame or by clip, metadata of the header and the footer, a run-in, and damaged packets.
//! Not supported: Encrypted essence, essence kept in other files, and the edits of a material package.
//! Role: This file finds the essence of every track of one file, and what the metadata states about it.
//
#global namespace Mxf
#global internal

using Core, Core.Errors

// A key and the shortest length.
const MinPacketSize = 17_u64

// Bytes that a file can hold before its first partition, ST 377-1 clause 6.5.
private const MaxRunIn = 65_536_u64

// How much of a damaged file is searched for the next packet.
private const MaxSearchedBytes = 64 * 1024 * 1024_u64

// The most a metadata set and the metadata of one file hold.
private const MaxSetSize  = 1024 * 1024_u64
private const MaxSets     = 16_384_u64
private const MaxElements = 1 << 23_u64
private const MaxTracks   = 256_u64

// Kinds of metadata sets, ST 377-1 annexes A to F.
private const SequenceKind        = 0x0F_u8
private const EssenceDataKind     = 0x23_u8
private const SourcePackageKind   = 0x37_u8
private const TrackKind           = 0x3B_u8
private const FirstDescriptorKind = 0x25_u8
private const LastDescriptorKind  = 0x2F_u8
private const Vc1DescriptorKind   = 0x5F_u8     // SMPTE ST 2037 table 6.
private const ChannelLabelKind    = 0x6B_u8     // SMPTE ST 377-4 table 2, as the next one.
private const GroupLabelKind      = 0x6C_u8

// Properties without a tag of their own: every partition gives them one in its primer pack.
private enum NamedProperty
{
    Vc1Setup           // The VC1InitializationMetadata of SMPTE ST 2037 clause 10.1.
    SubDescriptors     // Sets that complete a descriptor.
    ChannelName        // The position that an audio channel label stands for, SMPTE ST 377-4 clause 6.3.
    ChannelNumber      // The channel it describes, from one on.
    GroupLink          // The soundfield group that the channel belongs to.
    SpokenLanguage
}

private const PropertyCount = 6_u64

// Second halves of their labels. The first ones only tell when the registry took them in.
private const PropertyNames: [PropertyCount][8] u8 = [
    [0x04, 0x01, 0x06, 0x04, 0x01, 0, 0, 0],
    [0x06, 0x01, 0x01, 0x04, 0x06, 0x10, 0, 0],
    [0x01, 0x03, 0x07, 0x01, 0x01, 0, 0, 0],
    [0x01, 0x03, 0x04, 0x0A, 0, 0, 0, 0],
    [0x01, 0x03, 0x07, 0x01, 0x06, 0, 0, 0],
    [0x03, 0x01, 0x01, 0x02, 0x03, 0x15, 0, 0]]

// Kinds of essence items, ST 379-1 table 4 and ST 379-2 table 5. The two numbers are those of a
// content package and of a generic container.
private const PackagePicture  = 0x05_u8
private const PackageSound    = 0x06_u8
private const GenericPicture  = 0x15_u8
private const GenericSound    = 0x16_u8
private const GenericCompound = 0x18_u8

// The structures B and C of SMPTE ST 421 annex J, tables 261 and 263. The second one sets the decoder up.
private const Vc1SetupSize = 16_u64
const Vc1DecoderSetupAt    = 12_u64

// Identifies a metadata set.
struct Identifier
{
    high: u64
    low:  u64
}

impl Identifier
{
    mtd const isSame(other: Identifier)->bool => .high == other.high and .low == other.low
    mtd const isEmpty()->bool => not .high and not .low
}

// The properties that matter here of the sets that have any. Their tags have one meaning whatever
// the set.
#[Swag.NoCopy]
struct MetadataSet
{
    kind:       u8
    identity:   Identifier
    package:    Identifier             // Second half of the identifier of a package, which tells it from the others.
    packageTop: Identifier             // First half.
    descriptor: Identifier             // Of a source package.
    sequence:   Identifier             // Of a track: what it holds.
    children:   Array!{Identifier}     // Tracks of a package, or the descriptors a multiple descriptor holds.
    bodySid:    u32                    // Essence container that holds the essence of a package.
    trackId:    u32                    // Of a track, or the track that a descriptor describes.
    number:     u32                    // Of a track: the end of the key of its essence.
    origin:     s64                    // Edit units before the one where a track starts.
    duration:   s64                    // Edit units of a sequence, or a negative number when nobody knew.
    rate:       FrameRate              // Edit units of a track a second, or samples of a descriptor.
    container:  [16] u8                // Label of the essence container.
    coding:     [16] u8                // Label of the compression.
    soundRate:  FrameRate
    channels:   u32
    sampleBits: u32
    blockAlign: u32

    // The size of the stored pictures, and the part of them that is shown.
    storedWidth:  u32
    storedHeight: u32
    setup:        Array!{u8}     // Setup headers that the stream itself may lack.
    vc1Setup:     Array!{u8}     // What SMPTE ST 421 annex J states about simple and main profile pictures.
    shown:        PictureArea

    // What SMPTE ST 377-4 states about the channels of a sound.
    labels:         Array!{Identifier}     // Of a descriptor.
    channelName:    [16] u8     // Of the label of one channel.
    channelNumber:  u32
    soundGroup:     Identifier
    spokenLanguage: String
}

// The value of one essence packet.
struct Element
{
    offset: u64
    size:   u64
    unit:   u64     // Edit unit of a track wrapped by frame.
}

// The essence of one track.
#[Swag.NoCopy]
struct EssenceTrack
{
    bodySid:  u32
    number:   u32
    elements: Array!{Element}
    isCut:    bool     // The file ends inside the last element.

    // What the metadata states.
    trackId:     u32
    origin:      u64
    duration:    u64     // Edit units, those before `origin` included, or zero.
    rate:        FrameRate
    description: maybe *const MetadataSet
}

impl EssenceTrack
{
    #[Swag.Inline]
    private mtd const item()->u8 => cast(u8, .number >> 24)

    // Tells how the essence is wrapped and coded, ST 379-1 clause 7.1.
    #[Swag.Inline]
    mtd const elementType()->u8 => cast(u8, (.number >> 8) & 0xFF)

    // Takes what the metadata states about `other`, whose sets have to stay.
    mtd describeAs(other: *const EssenceTrack)
        where .description keeps other
    {
        .trackId     = other.trackId
        .origin      = other.origin
        .duration    = other.duration
        .rate        = other.rate
        .description = other.description
    }

    mtd const isPicture()->bool => .item() == PackagePicture or .item() == GenericPicture or .item() == GenericCompound
    mtd const isSound()->bool   => .item() == PackageSound or .item() == GenericSound

    // The sound of type D-10, SMPTE ST 386, has a layout of its own.
    mtd const isD10Sound()->bool => .item() == PackageSound and .elementType() == 0x10

    // Returns the byte of the label of the essence container at `index`, or zero when the label is no
    // public one of SMPTE RP 224.
    mtd const containerByte(index: u64)->u8
    {
        let description = .description
        if not description
        {
            return 0
        }

        let label    = description.container
        let isPublic = label[8] == 0x0D and label[9] == 1 and label[10] == 3 and label[11] == 1 and label[12] == 2
        return isPublic ? label[index] : 0
    }
}

// Follows the edit units of one essence container.
private struct ContainerState
{
    bodySid: u32
    unit:    u64
    seen:    Array!{u32}     // Ends of the keys met in the current unit.
}

struct Packet
{
    isFound: bool
    key:     [16] u8
    body:    u64
    size:    u64
}

#[Swag.NoCopy]
struct Index
{
    tracks:      Array!{*EssenceTrack}     // In the order of the file.
    sets:        Array!{*MetadataSet}
    skipsSounds: bool
    namedTags:   [PropertyCount] u16     // Their tags in the sets of the current partition, or zero.

    containers: Array!{ContainerState}
    current:    u64     // The container that the last partition continues.
    elements:   u64
    origin:     u64     // Where the first partition is, which every position counts from.
    position:   u64     // Of the first packet that was not read.
}

func readInteger(bytes: [..] const u8)->u64
{
    var result = 0_u64
    for byte in bytes
    {
        result = (result << 8) | byte
    }

    return result
}

private func readIdentifier(bytes: [..] const u8)->Identifier => {readInteger(bytes[until 8]), readInteger(bytes[8 until 16])}

func readRate(bytes: [..] const u8)->FrameRate
{
    let numerator   = cast(u32, readInteger(bytes[until 4]))
    let denominator = cast(u32, readInteger(bytes[4 until 8]))
    if not numerator or not denominator or numerator > Swag.S32.Max or denominator > Swag.S32.Max
    {
        return {}
    }

    return catch FrameRate.create(numerator, denominator) orelse {}
}

private func startsKey(bytes: [..] const u8)->bool => bytes.count >= 4 and bytes[0] == 0x06 and bytes[1] == 0x0E and bytes[2] == 0x2B and bytes[3] == 0x34

func isPartition(key: [..] const u8)->bool =>
    key[4] == 2 and
    key[5] == 5 and
    key[8] == 0x0D and
    key[9] == 1 and
    key[10] == 2 and
    key[11] == 1 and
    key[12] == 1 and
    key[13] >= 2 and
    key[13] <= 4

private func isPrimer(key: [..] const u8)->bool =>
    key[4] == 2 and
    key[5] == 5 and
    key[8] == 0x0D and
    key[9] == 1 and
    key[10] == 2 and
    key[11] == 1 and
    key[12] == 1 and
    key[13] == 5

// Reads the key and the length of the packet at `position`.
func readPacket(source: *ByteSource, position: u64)->Packet fail
{
    const KeySize     = 16_u64
    const LongestHead = 25_u64
    var result: #returntype
    try source.seek(position)
    let bytes = try source.peek(Math.min(LongestHead, source.size() - position))
    if not startsKey(bytes)
    {
        return result
    }

    // A length is one byte, or the number of the bytes that state it.
    let first = bytes[KeySize]
    let long  = first & 0x80 ? cast(u64, first & 0x7F) : 0
    if first == 0x80 or long > 8 or KeySize + 1 + long > bytes.count
    {
        return result
    }

    Memory.copy(result.key.buffer, bytes.buffer, KeySize)
    result.isFound = true
    result.body    = position + KeySize + 1 + long
    result.size    = long ? readInteger(bytes[KeySize + 1 until KeySize + 1 + long]) : first
    return result
}

impl Index
{
    mtd opDrop()
    {
        for track in .tracks
        {
            Memory.delete(track)
        }

        for set in .sets
        {
            Memory.delete(set)
        }
    }

    // Tells whether `bytes` holds the start of a file.
    func startsFile(bytes: [..] const u8)->bool
    {
        // The run-in never holds the start of the key that ends it.
        var at = 0_u64
        while at + 16 <= bytes.count and at <= MaxRunIn
        {
            if startsKey(bytes[at to])
            {
                var key: [16] u8
                Memory.copy(key.buffer, bytes.buffer + at, 16)
                return isPartition(key)
            }

            at += 1
        }

        return false
    }

    // Reads every packet of the file. The last one of a prefix is normally cut.
    mtd build(source: *ByteSource, isPrefix: bool) fail
    {
        try .readPackets(source, null, 0, isPrefix)
        .link()
    }

    // Cuts the one element of `track`, which holds a whole clip without start codes, into its edit units. Only the
    // index tables say where they are, SMPTE ST 2037 clause 7.2.
    mtd splitClip(source: *ByteSource, track: *EssenceTrack) fail
        where ends track.elements
    {
        var tables: IndexTables

        // A file that stops before its footer has lost them.
        catch tables.read(source, .origin, track.bodySid, null)
        let offsets = try tables.unitOffsets(source, MaxElements)
        if offsets.isEmpty() or tables.parts.isEmpty()
        {
            fail UnsupportedFormatError{"MXF clip of VC-1 pictures has no index table"}
        }

        // Some writers count from the content of the clip and not from its key.
        let first = tables.parts[0]
        let body  = track.elements[0].offset
        let end   = body + track.elements[0].size
        let start = offsets[0] == first.stream ? body : first.stored
        track.elements.clear()
        for offset, unit in offsets
        {
            if offset < first.stream or offset - first.stream >= end - start
            {
                break
            }

            let place = start + (offset - first.stream)
            if place < body
            {
                break
            }

            // A picture that repeats the one before can take no byte.
            if not track.elements.isEmpty()
            {
                let previous = ref track.elements[track.elements.count - 1]
                if place < previous.offset
                {
                    fail InvalidFormatError{"MXF index table is not in the order of its essence"}
                }

                previous.size = place - previous.offset
            }

            track.elements.add({place, end - place, unit})
        }
    }

    // Reads the packets from `position` on, where the edit unit `unit` of the track `known` starts, up to the
    // first of its elements after the unit `last`. The metadata stays with `known`.
    mtd buildPart(source: *ByteSource, known: *const EssenceTrack, position, unit, last: u64) fail
        where ends .containers
        where ends .tracks
    {
        .skipsSounds = true
        .position    = position
        .containers.add({bodySid: known.bodySid, unit: unit})
        try .readPackets(source, .addTrackLike(known), last, isPrefix: false)
    }

    // Takes `element`, a piece of the one that holds the track `known` whole.
    mtd takeClip(known: *const EssenceTrack, element: Element)
        where ends .tracks
    {
        .addTrackLike(known).elements.add(element)
    }

    private mtd addTrackLike(known: *const EssenceTrack)->*EssenceTrack
    {
        let track = Memory.new!{EssenceTrack}()
        track.bodySid = known.bodySid
        track.number  = known.number
        track.describeAs(known)
        .tracks.add(track)
        return track
    }

    // Reads the packets from `position` on, up to the first element of `track` after the unit `last`.
    private mtd readPackets(source: *ByteSource, track: maybe *const EssenceTrack, last: u64, isPrefix: bool) fail
    {
        var searched = 0_u64
        while .position + MinPacketSize <= source.size()
        {
            if track and not track.elements.isEmpty() and track.elements.back().unit > last
            {
                return
            }

            let packet = try readPacket(source, .position)
            let isKept = packet.isFound and try .take(source, ref packet)
            if isKept
            {
                .position = packet.body + Math.min(packet.size, source.size() - packet.body)
            }
            else if isPrefix and packet.isFound and packet.size > source.size() - packet.body
            {
                return
            }
            else
            {
                .position = try findPacket(source, .position + 1, ref searched)
            }
        }
    }

    // Tells whether `packet` ends where another one starts or the file ends.
    func isWhole(source: *ByteSource, packet: *const Packet)->bool fail
    {
        let left = source.size() - packet.body
        if packet.size > left
        {
            return false
        }

        if left - packet.size < MinPacketSize
        {
            return true
        }

        try source.seek(packet.body + packet.size)
        return startsKey(try source.peek(MinPacketSize))
    }

    // Returns the position of the next packet that another one follows, or the end of the file.
    private func findPacket(source: *ByteSource, start: u64, searched: *u64)->u64 fail
    {
        var position = start
        while position + MinPacketSize <= source.size() and deref searched < MaxSearchedBytes
        {
            try source.seek(position)
            let bytes = try source.peek(MinPacketSize)
            var at    = 0_u64
            while at + MinPacketSize <= bytes.count and not startsKey(bytes[at to])
            {
                at += 1
            }

            let isKey = at + MinPacketSize <= bytes.count
            deref searched += at + 1
            position       += at
            if not isKey
            {
                continue
            }

            // Reading elsewhere costs a whole window of the source.
            deref searched += ByteSource.WindowSize
            let packet = try readPacket(source, position)
            if packet.isFound and try isWhole(source, ref packet)
            {
                return position
            }

            position += 1
        }

        return source.size()
    }

    // Takes what a packet holds. Returns false for one that is damaged.
    private mtd take(source: *ByteSource, packet: *const Packet)->bool fail
    {
        const BodySidOffset = 60_u64
        let key       = packet.key
        let isEssence = (key[8] == 0x0D and key[9] == 1 and key[10] == 3 and key[11] == 1) or
                        (key[8] == 0x0E and key[9] == 4 and key[10] == 3 and key[11] == 1)
        if isEssence and key[12] == 2 and key[13] == 0x7E and key[4] == 2
        {
            fail UnsupportedFormatError{"MXF file is encrypted"}
        }

        if not try isWhole(source, packet)
        {
            // The essence of a whole clip counts up to where the file ends.
            let size   = source.size() - packet.body
            let isClip = isEssence and key[4] == 1 and packet.size > size and .isFirstOfTrack(packet.key)
            if isClip
            {
                try .addEssence(packet.key, packet.body, size, isCut: true)
            }

            return isClip
        }

        if isEssence
        {
            try .addEssence(packet.key, packet.body, packet.size, isCut: false)
            return true
        }

        if isPartition(packet.key)
        {
            if .containers.isEmpty() and .sets.isEmpty()
            {
                .origin = .position
            }

            if packet.size >= BodySidOffset + 4
            {
                try source.seek(packet.body + BodySidOffset)
                .openContainer(try source.readBigEndian!{u32}())
            }

            return true
        }

        if isPrimer(packet.key) and packet.size <= MaxSetSize
        {
            try source.seek(packet.body)
            .readPrimer((try source.peek(packet.size))[until packet.size])
            return true
        }

        // Sets of properties with tags of two bytes.
        if key[4] == 2 and
           key[5] == 0x53 and
           key[8] == 0x0D and
           key[9] == 1 and
           key[10] == 1 and
           key[11] == 1 and
           key[12] == 1 and
           packet.size <= MaxSetSize
        {
            let kind  = key[14]
            let holds = kind == SequenceKind or
                        kind == EssenceDataKind or
                        kind == SourcePackageKind or
                        kind == TrackKind or
                        (kind >= FirstDescriptorKind and kind <= LastDescriptorKind) or
                        (kind >= 0x42 and kind <= 0x5F) or
                        kind == ChannelLabelKind or
                        kind == GroupLabelKind
            if holds and .sets.count < MaxSets
            {
                try source.seek(packet.body)
                .addSet(kind, (try source.peek(packet.size))[until packet.size])
            }
        }

        return true
    }

    // Reads which tags stand for the named properties. The primer pack, ST 377-1 clause 9.2, gives the full label of
    // every tag of a partition.
    private mtd readPrimer(bytes: [..] const u8)
    {
        const HeadSize = 8_u64
        const ItemSize = 18_u64
        Memory.clear(.namedTags.buffer, PropertyCount)
        if bytes.count < HeadSize or readInteger(bytes[4 until HeadSize]) != ItemSize
        {
            return
        }

        var at = HeadSize
        while at + ItemSize <= bytes.count
        {
            for index in PropertyCount where startsKey(bytes[at + 2 to ]) and Slice.equals(bytes[at + 10 until at + ItemSize], PropertyNames[index])
            {
                .namedTags[index] = Math.make16(bytes[at], bytes[at + 1])
            }

            at += ItemSize
        }
    }

    private mtd openContainer(bodySid: u32)
    {
        // A partition without essence keeps the container of the one before, which nothing uses.
        if not bodySid
        {
            return
        }

        for ref container, index in .containers where container.bodySid == bodySid
        {
            .current = index
            return
        }

        .current = .containers.count
        .containers.add({bodySid: bodySid})
    }

    private mtd const isFirstOfTrack(key: [..] const u8)->bool
    {
        let bodySid = .containers.isEmpty() ? 0_u32 : .containers[.current].bodySid
        let number  = Math.make32(key[12], key[13], key[14], key[15])
        for track in .tracks where track.number == number and track.bodySid == bodySid
        {
            return track.elements.count < 2
        }

        return true
    }

    private mtd addEssence(key: [..] const u8, offset, size: u64, isCut: bool) fail
    {
        const EssenceClass = 1_u8
        if .containers.isEmpty()
        {
            .containers.add({})
        }

        // Whatever comes back in the container starts another edit unit.
        let container = ref .containers[.current]
        let number    = Math.make32(key[12], key[13], key[14], key[15])
        if Slice.contains(container.seen.toSlice(), number)
        {
            container.unit += 1
            container.seen.clear()
        }

        if container.seen.count < MaxTracks
        {
            container.seen.add(number)
        }

        if key[4] != EssenceClass or not size
        {
            return
        }

        var track: maybe *EssenceTrack
        for known in .tracks where known.number == number and known.bodySid == container.bodySid
        {
            track = known
            break
        }

        if not track
        {
            let added = Memory.new!{EssenceTrack}()
            added.number  = number
            added.bodySid = container.bodySid
            if .tracks.count == MaxTracks or
               not (added.isPicture() or added.isSound()) or
               (added.isSound() and .skipsSounds)
            {
                Memory.delete(added)
                return
            }

            .tracks.add(added)
            track = added
        }

        if .elements == MaxElements
        {
            fail UnsupportedFormatError{"MXF file exceeds 8388608 essence elements"}
        }

        .elements   += 1
        track.isCut = isCut
        track.elements.add({offset, size, container.unit})
    }

    // Reads the properties of a set. A later partition repeats the sets, and completes them when the
    // header was written before the essence was known.
    private mtd addSet(kind: u8, bytes: [..] const u8)
    {
        let set = Memory.new!{MetadataSet}()
        set.kind = kind
        var at = 0_u64
        while at + 4 <= bytes.count
        {
            let tag  = Math.make16(bytes[at], bytes[at + 1])
            let size = cast(u64, Math.make16(bytes[at + 2], bytes[at + 3]))
            at += 4
            if size > bytes.count - at
            {
                break
            }

            let value = bytes[at until at + size]
            for property in NamedProperty where tag != 0 and tag == .namedTags[cast(u32, property)]
            {
                set.readNamed(property, value)
            }

            set.readProperty(tag, value)
            at += size
        }

        for known, index in .sets where known.kind == kind and known.identity.isSame(set.identity)
        {
            Memory.delete(known)
            .sets[index] = set
            return
        }

        .sets.add(set)
    }

    private mtd const findSet(identity: Identifier)->maybe *const MetadataSet
    {
        for set in .sets where set.identity.isSame(identity)
        {
            return set
        }

        return null
    }

    // Lists what the labels of `description` state about the channels of its sound.
    mtd const channelLabels(description: *const MetadataSet)->Array!{*const MetadataSet}
    {
        var result: #returntype
        for identity in description.labels
        {
            let set = .findSet(identity)
            if set and set.kind == ChannelLabelKind
            {
                result.add(set)
            }
        }

        return result
    }

    // Returns the language that is spoken in the sound of `description`, or nothing. The label of a channel states it,
    // or that of its group.
    mtd const languageOf(description: *const MetadataSet)->String
    {
        for identity in description.labels
        {
            let set = .findSet(identity)
            if set and
               (set.kind == ChannelLabelKind or set.kind == GroupLabelKind) and
               not set.spokenLanguage.isEmpty()
            {
                return String.from(set.spokenLanguage)
            }
        }

        return {}
    }

    // Returns the source package that describes the essence container `bodySid`.
    private mtd const packageOf(bodySid: u32)->maybe *const MetadataSet
    {
        for data in .sets where data.kind == EssenceDataKind and data.bodySid == bodySid
        {
            for set in .sets where set.kind == SourcePackageKind and
                                   set.package.isSame(data.package) and
                                   set.packageTop.isSame(data.packageTop)
            {
                return set
            }
        }

        // The other source packages tell where the material comes from, and hold nothing.
        for set in .sets where set.kind == SourcePackageKind
        {
            let descriptor = .findSet(set.descriptor)
            if descriptor and descriptor.container[13]
            {
                return set
            }
        }

        return null
    }

    // Gives each track what the metadata states about it.
    private mtd link()
    {
        for track in .tracks
        {
            let package = .packageOf(track.bodySid)
            if not package
            {
                continue
            }

            var stated: maybe *const MetadataSet
            for child in package.children
            {
                let set = .findSet(child)
                if set and set.kind == TrackKind and set.number == track.number
                {
                    stated = set
                    break
                }
            }

            if stated
            {
                track.trackId = stated.trackId
                track.rate    = stated.rate
                track.origin  = cast(u64, Math.max(stated.origin, 0))
                let sequence = .findSet(stated.sequence)
                track.duration = sequence ? cast(u64, Math.max(sequence.duration, 0)) : 0
            }

            let descriptor = .findSet(package.descriptor)
            if not descriptor
            {
                continue
            }

            track.description = descriptor
            for child in descriptor.children
            {
                let set = .findSet(child)
                if set and (set.trackId == track.trackId or (not track.description!.trackId and set.isPicture() == track.isPicture()))
                {
                    track.description = set
                    if set.trackId == track.trackId
                    {
                        break
                    }
                }
            }

            if not track.rate.isValid() and track.isPicture()
            {
                track.rate = track.description!.rate
            }
        }
    }
}

// Reads a list of identifiers. It starts with how many there are and the size of one.
private func readIdentifiers(value: [..] const u8)->Array!{Identifier}
{
    const HeadSize = 8_u64
    const ItemSize = 16_u64
    var result: #returntype
    if value.count < HeadSize or readInteger(value[4 until HeadSize]) != ItemSize
    {
        return result
    }

    var at = HeadSize
    while at + ItemSize <= value.count
    {
        result.add(readIdentifier(value[at to]))
        at += ItemSize
    }

    return result
}

impl MetadataSet
{
    mtd const isPicture()->bool => (.kind >= 0x27 and .kind <= 0x29) or .kind == 0x51 or .kind == Vc1DescriptorKind

    // Takes the property `tag`, ST 377-1 annexes A to F.
    private mtd readProperty(tag: u16, value: [..] const u8)
    {
        // The header metadata gives the tags from 8000h on their meaning, ST 377-1 clause 9.2. No label of a public
        // register names this property: writers use one of their own, and it holds an MPEG-4 Part 2 object or layer.
        const FirstDynamicTag = 0x8000_u16
        let isSetup = tag >= FirstDynamicTag and value.count > 4 and readInteger(value[until 3]) == 1
        if isSetup and
           (value[3] <= 0x2F or
            value[3] == Mpeg4.CodeVideoObjectSequence or
            value[3] == Mpeg4.CodeVisualObject)
        {
            .setup.clear()
            .setup.add(value)
        }

        switch value.count
        {
        case 1, 2:
            if tag == 0x3D0A
            {
                .blockAlign = cast(u32, readInteger(value))
            }

        case 4:
            let number = cast(u32, readInteger(value))
            switch tag
            {
            case 0x3F07:         .bodySid = number
            case 0x4801, 0x3006: .trackId = number
            case 0x4804:         .number = number
            case 0x3D07:         .channels = number
            case 0x3D01:         .sampleBits = number
            case 0x3203:         .storedWidth = number
            case 0x3202:         .storedHeight = number
            case 0x3209:         .shown.width = number
            case 0x3208:         .shown.height = number
            case 0x320A:         .shown.x = number
            case 0x320B:         .shown.y = number
            }

        case 8:
            switch tag
            {
            case 0x4B01, 0x3001: .rate = readRate(value)
            case 0x3D03:         .soundRate = readRate(value)
            case 0x4B02:         .origin = cast #bit(s64, readInteger(value))
            case 0x0202:         .duration = cast #bit(s64, readInteger(value))
            }

        case 16:
            switch tag
            {
            case 0x3C0A:         .identity = readIdentifier(value)
            case 0x4701:         .descriptor = readIdentifier(value)
            case 0x4803:         .sequence = readIdentifier(value)
            case 0x3004:         Memory.copy(.container.buffer, value.buffer, 16)
            case 0x3201, 0x3D06: Memory.copy(.coding.buffer, value.buffer, 16)
            }

        case 32:
            if tag == 0x4401 or tag == 0x2701
            {
                .packageTop = readIdentifier(value)
                .package    = readIdentifier(value[16 to])
            }

        default:
            break
        }

        if tag == 0x4403 or tag == 0x3F01
        {
            .children = readIdentifiers(value)
        }
    }

    private mtd readNamed(property: NamedProperty, value: [..] const u8)
    {
        switch property
        {
        case .Vc1Setup:
            if value.count == Vc1SetupSize
            {
                .vc1Setup.clear()
                .vc1Setup.add(value)
            }

        case .SubDescriptors:
            .labels = readIdentifiers(value)

        case .ChannelName:
            if value.count == .channelName.count
            {
                Memory.copy(.channelName.buffer, value.buffer, value.count)
            }

        case .ChannelNumber:
            .channelNumber = value.count == 4 ? cast(u32, readInteger(value)) : 0

        case .GroupLink:
            .soundGroup = value.count == 16 ? readIdentifier(value) : Identifier{}

        case .SpokenLanguage:
            .spokenLanguage.clear()
            for character in value where character != 0
            {
                // An RFC 5646 tag has nothing else.
                if not Latin1.isAsciiLetterOrDigit(character) and character != '-'
                {
                    .spokenLanguage.clear()
                    return
                }

                .spokenLanguage.append(cast(rune, character))
            }
        }
    }
}
