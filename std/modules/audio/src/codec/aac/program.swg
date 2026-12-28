//! Format: Program configuration elements of MPEG-4 AAC, ISO/IEC 14496-3 clause 4.5.1.2.
//! Supported: The channel elements of a program with up to eight channels, in decoder configurations and in access units.
//! Not supported: Mixdown weights, data and comments, which are skipped, and the matrix mixdown.
//! Role: This file reads the elements that code the channels of a stream, and places these channels at the positions of WAVE.
//
#global #[Swag.StrictSafety]
#global namespace Aac
#global internal

using Core, Core.Errors

// Identifiers of the elements of an access unit, table 4.71.
const SingleElement   = 0_u32
const PairElement     = 1_u32
const CouplingElement = 2_u32
const BassElement     = 3_u32
const DataElement     = 4_u32
const ProgramElement  = 5_u32
const FillElement     = 6_u32
const EndElement      = 7_u32

// The channels that one element of an access unit codes.
struct ChannelElement
{
    first: s32     // First channel, counted in the order of the elements.
    count: s32
    kind:  u32
    tag:   u32     // Tells elements of one kind apart.
}

// The elements that code the channels of a stream, when its channel configuration does not name them.
struct Program
{
    elements:     [MaxChannels] ChannelElement
    elementCount: u32
    groups:       [4] u32     // Number of elements in front, at the sides, at the back, and for the low frequencies.
    channels:     u32
    speakerMask:  u32     // WAVE positions, or zero when they cannot express the program.
    sources:      [MaxChannels] u8     // The coded channel for each one of the output.
}

impl Program
{
    // Reads a program configuration element, table 4.2, after its identifier.
    //
    // `aligned` is what was left to read at the start of the structure that holds the element, whose bytes
    // the comment at the end is aligned to.
    func read(reader: *BitReader, aligned: u64)->Program fail
    {
        const MixdownBits = 4_s32
        const MatrixBits  = 3_s32
        const TagBits     = 4_s32

        discard reader.get(TagBits)     // Tag of the program.
        discard reader.get(2)           // Profile.
        discard reader.get(4)           // Sample rate.
        let front     = reader.get(4)
        let side      = reader.get(4)
        let back      = reader.get(4)
        let bass      = reader.get(2)
        let data      = reader.get(3)
        let couplings = reader.get(4)
        for _ in 2
        {
            if reader.get1()
            {
                discard reader.get(MixdownBits)
            }
        }

        if reader.get1()
        {
            discard reader.get(MatrixBits)
        }

        var result: #returntype
        result.groups = [front, side, back, bass]
        var ends: [3] u32
        for group in 3
        {
            for _ in result.groups[group]
            {
                let kind = reader.get1() ? PairElement : SingleElement
                try result.addElement(kind, reader.get(TagBits))
            }

            ends[group] = result.elementCount
        }

        for _ in bass
        {
            try result.addElement(BassElement, reader.get(TagBits))
        }

        for _ in data
        {
            discard reader.get(TagBits)
        }

        for _ in couplings
        {
            discard reader.get(1 + TagBits)
        }

        discard reader.get(cast(s32, (8 - (aligned - reader.left()) % 8) % 8))
        for _ in reader.get(8)
        {
            discard reader.get(8)
        }

        if reader.overrun
        {
            fail InvalidFormatError{"AAC program configuration is truncated"}
        }

        if not result.channels
        {
            fail InvalidFormatError{"AAC program configuration has no channels"}
        }

        result.place(ends)
        return result
    }

    // Whether both have the same elements in the same groups.
    mtd const matches(other: *const Program)->bool => .groups == other.groups and .elements == other.elements

    private mtd addElement(kind, tag: u32) fail
    {
        let count = kind == PairElement ? 2_u32 : 1
        if .channels + count > MaxChannels
        {
            fail UnsupportedFormatError{"audio decoder supports AAC programs of up to eight channels"}
        }

        .elements[.elementCount] = {cast(s32, .channels), cast(s32, count), kind, tag}
        .elementCount += 1
        .channels     += count
    }

    // Finds the output place of every channel. `ends` are the ends of the front, side and back elements.
    //
    // The front goes from the center outwards, the sides from the front to the back, and the back from the
    // outside to the center.
    private mtd place(ends: [3] u32)
    {
        const Center          = 0x0004_u32
        const Bass            = 0x0008_u32
        const Back            = 0x0100_u32
        const Fronts: [2] u32 = [0x0001, 0x0002]
        const Inners: [4] u32 = [0x0040, 0x0080, 0x0001, 0x0002]
        const Sides:  [2] u32 = [0x0200, 0x0400]
        const Backs:  [2] u32 = [0x0010, 0x0020]
        const Deep:   [4] u32 = [0x0200, 0x0400, 0x0010, 0x0020]

        let front      = .groupChannels(0, ends[0])
        let side       = .groupChannels(ends[0], ends[1])
        let back       = .groupChannels(ends[1], ends[2])
        let none: [..] const u32 = []
        let frontNames = front / 2 == 1 ? Fronts[to] : front / 2 == 2 ? Inners[to] : none

        // A pair that is alone behind the front is at the back, whichever of the two groups it is in.
        let sideNames = side != 2 ? none : back ? Sides[to] : Backs[to]
        let backNames = back / 2 == 1 ? Backs[to] : back / 2 == 2 and not side ? Deep[to] : none

        var positions: Array!{u32}
        .nameGroup(ref positions, 0, ends[0], frontNames, Center, isFront: true)
        .nameGroup(ref positions, ends[0], ends[1], sideNames, 0)
        .nameGroup(ref positions, ends[1], ends[2], backNames, Back)
        for index in ends[2] until .elementCount
        {
            positions.add(index == ends[2] ? Bass : 0)
        }

        // An encoder that does not put the center first did not follow the order of the standard, and it does not
        // name the groups right either. FFmpeg does so with six channels and more, in the order of WAVE.
        var layout       = ChannelLayout.arrange(positions.toSlice())
        let isOutOfOrder = front & 1 and .elements[0].kind != SingleElement
        if isOutOfOrder and not layout.order.isEmpty()
        {
            layout = {}
        }

        .speakerMask = layout.speakerMask
        for channel in .channels
        {
            .sources[channel] = layout.order.isEmpty() ? cast(u8, channel) : layout.order[channel]
        }
    }

    private mtd const groupChannels(begin, end: u32)->u32
    {
        var result: u32
        for index in begin until end
        {
            result += cast(u32, .elements[index].count)
        }

        return result
    }

    // Adds the positions of a group of elements. `names` are those of its pairs, and `center` that of the
    // channel left when it has an odd number of them: the first single one in front, and the last elsewhere.
    private mtd const nameGroup(positions: *Array!{u32}, begin, end: u32, names: [..] const u32, center: u32, isFront = false)
    {
        var centerIndex = end
        if .groupChannels(begin, end) & 1
        {
            for index in begin until end where .elements[index].kind == SingleElement
            {
                centerIndex = index
                if isFront
                {
                    break
                }
            }
        }

        var next: u32
        for index in begin until end
        {
            if index == centerIndex
            {
                positions.add(center)
                continue
            }

            // Two single channels make a pair when they follow each other.
            let count   = cast(u32, .elements[index].count)
            let isKnown = next + count <= names.count and not (count == 2 and next & 1)
            for channel in count
            {
                positions.add(isKnown ? names[next + channel] : 0)
            }

            next += count
        }
    }
}
