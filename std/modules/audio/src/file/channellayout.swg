//! Format: Channel layouts that containers state beside uncompressed sound.
//! Supported: The layout tags, bitmaps and channel labels of Core Audio, for CAF and QuickTime, and the `chnl` box of ISO/IEC 14496-12, versions 0 and 1.
//! Not supported: Positions that WAVE has no name for, sound objects, and coordinates.
//! Role: This file turns a stated layout into WAVE positions, and into the order that puts the channels in that of WAVE.
//
#global #[Swag.StrictSafety]
#global internal

using Core

// WAVE speaker positions, whose values order the channels.
private const Left       = 0x0001_u32
private const Right      = 0x0002_u32
private const Center     = 0x0004_u32
private const Bass       = 0x0008_u32
private const BackLeft   = 0x0010_u32
private const BackRight  = 0x0020_u32
private const FrontLeft  = 0x0040_u32     // Between the left and the center.
private const FrontRight = 0x0080_u32
private const Back       = 0x0100_u32
private const SideLeft   = 0x0200_u32
private const SideRight  = 0x0400_u32

private const KnownPositions = 0x0003_FFFF_u32

// Where the channels of a sound are.
struct ChannelLayout
{
    speakerMask: u32            // WAVE positions, or zero when they are not known.
    order:       Array!{u8}     // The stored channel for each one in WAVE order. Empty when they are in that order.
    isUnmapped:  bool           // A layout is stated that WAVE positions cannot express.
}

impl ChannelLayout
{
    // Places channels at `positions`, in stored order. A position of zero has no name in WAVE.
    func arrange(positions: [..] const u32)->ChannelLayout
    {
        var result: #returntype
        var mask = 0_u32
        for position in positions
        {
            if Swag.countOnes(position) != 1 or position & ~KnownPositions or mask & position
            {
                result.isUnmapped = true
                return result
            }

            mask |= position
        }

        result.speakerMask = mask
        var isOrdered = true
        for bit in 32 where mask & (1_u32 << bit)
        {
            let stored = Slice.findLinear(positions, 1_u32 << bit)
            isOrdered = isOrdered and stored == result.order.count
            result.order.add(cast(u8, stored))
        }

        if isOrdered
        {
            result.order.clear()
        }

        return result
    }

    // Returns the positions for a sound whose decoder already gives the channels in WAVE order.
    mtd const decodedMask()->u32 => .order.isEmpty() ? .speakerMask : 0
}

private struct TaggedLayout
{
    tag:       u32
    count:     u32
    positions: [9] u32
}

// Layouts that Core Audio names by a number. The channel count is in the low half of the whole tag.
private const TaggedLayouts = [
    TaggedLayout{100, 1, [Center, 0, 0, 0, 0, 0, 0, 0, 0]},
    TaggedLayout{101, 2, [Left, Right, 0, 0, 0, 0, 0, 0, 0]},
    TaggedLayout{102, 2, [Left, Right, 0, 0, 0, 0, 0, 0, 0]},
    TaggedLayout{103, 2, [Left, Right, 0, 0, 0, 0, 0, 0, 0]},
    TaggedLayout{106, 2, [Left, Right, 0, 0, 0, 0, 0, 0, 0]},
    TaggedLayout{108, 4, [Left, Right, BackLeft, BackRight, 0, 0, 0, 0, 0]},
    TaggedLayout{109, 5, [Left, Right, BackLeft, BackRight, Center, 0, 0, 0, 0]},
    TaggedLayout{110, 6, [Left, Right, BackLeft, BackRight, Center, Back, 0, 0, 0]},
    TaggedLayout{111, 8, [Left, Right, BackLeft, BackRight, Center, Back, SideLeft, SideRight, 0]},
    TaggedLayout{113, 3, [Left, Right, Center, 0, 0, 0, 0, 0, 0]},
    TaggedLayout{114, 3, [Center, Left, Right, 0, 0, 0, 0, 0, 0]},
    TaggedLayout{115, 4, [Left, Right, Center, Back, 0, 0, 0, 0, 0]},
    TaggedLayout{116, 4, [Center, Left, Right, Back, 0, 0, 0, 0, 0]},
    TaggedLayout{117, 5, [Left, Right, Center, BackLeft, BackRight, 0, 0, 0, 0]},
    TaggedLayout{118, 5, [Left, Right, BackLeft, BackRight, Center, 0, 0, 0, 0]},
    TaggedLayout{119, 5, [Left, Center, Right, BackLeft, BackRight, 0, 0, 0, 0]},
    TaggedLayout{120, 5, [Center, Left, Right, BackLeft, BackRight, 0, 0, 0, 0]},
    TaggedLayout{121, 6, [Left, Right, Center, Bass, BackLeft, BackRight, 0, 0, 0]},
    TaggedLayout{122, 6, [Left, Right, BackLeft, BackRight, Center, Bass, 0, 0, 0]},
    TaggedLayout{123, 6, [Left, Center, Right, BackLeft, BackRight, Bass, 0, 0, 0]},
    TaggedLayout{124, 6, [Center, Left, Right, BackLeft, BackRight, Bass, 0, 0, 0]},
    TaggedLayout{125, 7, [Left, Right, Center, Bass, BackLeft, BackRight, Back, 0, 0]},
    TaggedLayout{126, 8, [Left, Right, Center, Bass, BackLeft, BackRight, FrontLeft, FrontRight, 0]},
    TaggedLayout{127, 8, [Center, FrontLeft, FrontRight, Left, Right, BackLeft, BackRight, Bass, 0]},
    TaggedLayout{128, 8, [Left, Right, Center, Bass, SideLeft, SideRight, BackLeft, BackRight, 0]},
    TaggedLayout{129, 8, [Left, Right, BackLeft, BackRight, Center, Bass, FrontLeft, FrontRight, 0]},
    TaggedLayout{131, 3, [Left, Right, Back, 0, 0, 0, 0, 0, 0]},
    TaggedLayout{132, 4, [Left, Right, BackLeft, BackRight, 0, 0, 0, 0, 0]},
    TaggedLayout{133, 3, [Left, Right, Bass, 0, 0, 0, 0, 0, 0]},
    TaggedLayout{134, 4, [Left, Right, Bass, Back, 0, 0, 0, 0, 0]},
    TaggedLayout{135, 5, [Left, Right, Bass, BackLeft, BackRight, 0, 0, 0, 0]},
    TaggedLayout{136, 4, [Left, Right, Center, Bass, 0, 0, 0, 0, 0]},
    TaggedLayout{137, 5, [Left, Right, Center, Bass, Back, 0, 0, 0, 0]},
    TaggedLayout{138, 5, [Left, Right, BackLeft, BackRight, Bass, 0, 0, 0, 0]},
    TaggedLayout{139, 6, [Left, Right, BackLeft, BackRight, Center, Back, 0, 0, 0]},
    TaggedLayout{140, 7, [Left, Right, SideLeft, SideRight, Center, BackLeft, BackRight, 0, 0]},
    TaggedLayout{141, 6, [Center, Left, Right, BackLeft, BackRight, Back, 0, 0, 0]},
    TaggedLayout{142, 7, [Center, Left, Right, BackLeft, BackRight, Back, Bass, 0, 0]},
    TaggedLayout{143, 7, [Center, Left, Right, SideLeft, SideRight, BackLeft, BackRight, 0, 0]},
    TaggedLayout{144, 8, [Center, Left, Right, SideLeft, SideRight, BackLeft, BackRight, Back, 0]},
    TaggedLayout{149, 2, [Center, Bass, 0, 0, 0, 0, 0, 0, 0]},
    TaggedLayout{150, 3, [Left, Center, Right, 0, 0, 0, 0, 0, 0]},
    TaggedLayout{151, 4, [Left, Center, Right, Back, 0, 0, 0, 0, 0]},
    TaggedLayout{152, 4, [Left, Center, Right, Bass, 0, 0, 0, 0, 0]},
    TaggedLayout{153, 4, [Left, Right, Back, Bass, 0, 0, 0, 0, 0]},
    TaggedLayout{154, 5, [Left, Center, Right, Back, Bass, 0, 0, 0, 0]},
    TaggedLayout{183, 8, [Center, Left, Right, SideLeft, SideRight, BackLeft, BackRight, Bass, 0]},
    TaggedLayout{185, 4, [Left, Right, BackLeft, BackRight, 0, 0, 0, 0, 0]},
    TaggedLayout{186, 5, [Left, Right, Center, BackLeft, BackRight, 0, 0, 0, 0]},
    TaggedLayout{187, 6, [Left, Right, Center, Bass, BackLeft, BackRight, 0, 0, 0]},
    TaggedLayout{188, 7, [Left, Right, Center, Bass, Back, SideLeft, SideRight, 0, 0]},
    TaggedLayout{189, 8, [Left, Right, Center, Bass, BackLeft, BackRight, SideLeft, SideRight, 0]}]

// Returns the WAVE position of a Core Audio channel label. The surround pair is at the back, unless
// another pair is behind it.
private func labelPosition(label: u32, hasRearPair: bool)->u32
{
    const RearLeft  = 33_u32
    const RearRight = 34_u32
    const Mono      = 42_u32
    switch label
    {
    case 5 where hasRearPair: return SideLeft
    case 6 where hasRearPair: return SideRight
    case RearLeft:            return BackLeft
    case RearRight:           return BackRight
    case Mono:                return Center
    }

    // The first eighteen labels are the WAVE positions.
    return label >= 1 and label <= 18 ? 1_u32 << (label - 1) : 0
}

// Reads the layout of a Core Audio `chan` record, which starts with the layout tag.
//
// The result is empty when the record states nothing, or describes another number of channels.
func coreAudioLayout(record: [..] const u8, channels: u32)->ChannelLayout
{
    const HeaderSize = 12_u64
    const LabelSize  = 20_u64
    const UsesLabels = 0_u32
    const UsesBitmap = 0x0001_0000_u32
    const Unordered  = 147_u32     // Channels without a position.
    const UnknownTag = 0xFFFF_u32
    if record.count < HeaderSize
    {
        return {}
    }

    let tag = Math.readBigEndian!{u32}(record, 0)
    if tag == UsesBitmap
    {
        let mask = Math.readBigEndian!{u32}(record, 4)
        if Swag.countOnes(mask) != channels
        {
            return {}
        }

        return mask & ~KnownPositions ? ChannelLayout{isUnmapped: true} : ChannelLayout{speakerMask: mask}
    }

    if tag == UsesLabels
    {
        let count = cast(u64, Math.readBigEndian!{u32}(record, 8))
        if count != channels or count > (record.count - HeaderSize) / LabelSize
        {
            return {}
        }

        var labels: Array!{u32}
        labels.reserve(count)
        for index in count
        {
            labels.add(Math.readBigEndian!{u32}(record, HeaderSize + index * LabelSize))
        }

        return labelledLayout(labels.toSlice())
    }

    let name = tag >> 16
    if (tag & 0xFFFF) != channels or name == Unordered or name == UnknownTag
    {
        return {}
    }

    for layout in TaggedLayouts where layout.tag == name
    {
        return layout.count == channels ? ChannelLayout.arrange(layout.positions[until layout.count]) : ChannelLayout{}
    }

    return {isUnmapped: true}
}

private func labelledLayout(labels: [..] u32)->ChannelLayout
{
    const RearLeft = 33_u32
    const Unused   = 0_u32
    const Unknown  = 0xFFFF_FFFF_u32
    let hasRearPair = Slice.contains(labels, RearLeft)
    var isStated    = false
    for ref label in labels
    {
        isStated    = isStated or (deref label != Unused and deref label != Unknown)
        deref label = labelPosition(deref label, hasRearPair)
    }

    return isStated ? ChannelLayout.arrange(labels) : ChannelLayout{}
}

// Returns the WAVE position of an output channel position of ISO/IEC 23091-3. The surround pair is at the
// back, unless another pair is behind it.
private func codePointPosition(code: u32, hasRearPair: bool)->u32
{
    switch code
    {
    case 0:
        return Left

    case 1:
        return Right

    case 2:
        return Center

    case 3:
        return Bass

    case 4:
        return hasRearPair ? SideLeft : BackLeft

    case 5:
        return hasRearPair ? SideRight : BackRight

    case 6:
        return FrontLeft

    case 7:
        return FrontRight

    case 8:
        return BackLeft

    case 9:
        return BackRight

    case 10:
        return Back

    case 13:
        return SideLeft

    case 14:
        return SideRight

    case 17:
        return 0x1000     // Above the left, the right and the center.

    case 18:
        return 0x4000

    case 19:
        return 0x2000

    case 20:
        return 0x8000     // The same at the back.

    case 21:
        return 0x2_0000

    case 22:
        return 0x1_0000

    case 25:
        return 0x0800     // Above the listener.

    default:
        return 0
    }
}

private struct CodedLayout
{
    configuration: u32
    count:         u32
    codes:         [8] u32
}

// Channel configurations of ISO/IEC 23091-3, as positions in their order.
private const CodedLayouts = [
    CodedLayout{1, 1, [2, 0, 0, 0, 0, 0, 0, 0]},
    CodedLayout{2, 2, [0, 1, 0, 0, 0, 0, 0, 0]},
    CodedLayout{3, 3, [2, 0, 1, 0, 0, 0, 0, 0]},
    CodedLayout{4, 4, [2, 0, 1, 10, 0, 0, 0, 0]},
    CodedLayout{5, 5, [2, 0, 1, 4, 5, 0, 0, 0]},
    CodedLayout{6, 6, [2, 0, 1, 4, 5, 3, 0, 0]},
    CodedLayout{7, 8, [2, 6, 7, 0, 1, 4, 5, 3]},
    CodedLayout{9, 3, [0, 1, 10, 0, 0, 0, 0, 0]},
    CodedLayout{10, 4, [0, 1, 4, 5, 0, 0, 0, 0]},
    CodedLayout{11, 7, [2, 0, 1, 4, 5, 10, 3, 0]},
    CodedLayout{12, 8, [2, 0, 1, 4, 5, 8, 9, 3]},
    CodedLayout{14, 8, [2, 0, 1, 4, 5, 3, 17, 18]}]

private func codedLayout(codes: [..] const u32)->ChannelLayout
{
    const RearLeft = 8_u32
    let hasRearPair = Slice.contains(codes, RearLeft)
    var positions: Array!{u32}
    for code in codes
    {
        positions.add(codePointPosition(code, hasRearPair))
    }

    return ChannelLayout.arrange(positions.toSlice())
}

// Reads the layout of a `chnl` box, which starts with its version and flags.
//
// The result is empty when the box states nothing, or describes another number of channels.
func isoLayout(record: [..] const u8, channels: u32)->ChannelLayout
{
    const HasChannels      = 1_u32
    const HasObjects       = 2_u32
    const ExplicitPosition = 126_u32
    var reader = ByteSource.openMemory(record)
    let header = catch reader.readBigEndian!{u32}() orelse Swag.U32.Max
    if header >> 24 > 1
    {
        return {}
    }

    // Version 1 adds the channel count, and an order that only sound fields use.
    let isNew     = header >> 24 == 1
    let structure = cast(u32, catch reader.readByte() orelse 0)
    let kinds     = isNew ? structure >> 4 : structure
    if kinds & HasObjects
    {
        return {isUnmapped: true}
    }

    if isNew
    {
        discard catch reader.readByte() orelse 0
    }

    if not (kinds & HasChannels)
    {
        return {}
    }

    let configuration = cast(u32, catch reader.readByte() orelse 0)
    if configuration
    {
        // The omitted channels are one bit for each, in the order of the configuration.
        var omitted    = 0_u64
        let hasOmitted = not isNew or (catch reader.readByte() orelse 0) & 1
        if hasOmitted
        {
            omitted = catch reader.readBigEndian!{u64}() orelse 0
        }

        for layout in CodedLayouts where layout.configuration == configuration
        {
            var codes: Array!{u32}
            for code, index in layout.codes[until layout.count] where not ((omitted >> index) & 1)
            {
                codes.add(code)
            }

            return codes.count == channels ? codedLayout(codes.toSlice()) : ChannelLayout{}
        }

        return {isUnmapped: true}
    }

    let count = isNew ? cast(u32, catch reader.readByte() orelse 0) : channels
    if count != channels or count > reader.remaining()
    {
        return {}
    }

    var codes: Array!{u32}
    for _ in count
    {
        let code = cast(u32, catch reader.readByte() orelse 0)
        if code == ExplicitPosition
        {
            return {isUnmapped: true}
        }

        codes.add(code)
    }

    return codedLayout(codes.toSlice())
}
