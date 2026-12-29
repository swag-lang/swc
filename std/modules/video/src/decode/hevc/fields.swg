#global #[Swag.StrictSafety]
//! Format: H.265/HEVC field pictures.
//! Supported: The two fields of a frame, each coded as a picture, found from the picture timing messages and paired in display order.
//! Not supported: Interlaced frames coded whole, which are shown as they are.
//! Role: This file tells which pictures of a stream are fields, and which two make a frame.
//
#global namespace Hevc
#global internal

using Core, Core.Errors

private const PictureTimingMessage = 1_u32

// Stands for the `pic_struct` of a picture that is not a field.
const WholePicture = 0xFF_u8

// A frame as its two fields make it, or a picture of its own.
struct FieldPair
{
    rank:          u32     // Display rank of its first picture.
    isField:       bool
    isBottomFirst: bool
    isAlone:       bool     // The other field is missing.
}

// Returns `pic_struct` from the picture timing message among `messages`, clause D.2.3, or zero
// when there is none.
func readPictureStructure(messages: [..] const u8)->struct { isFound: bool, structure: u8 }
{
    var offset = 0_u64
    while offset + 2 < messages.count
    {
        var fields: [2] u32
        for ref field in fields
        {
            while offset < messages.count and messages[offset] == 0xFF
            {
                deref field += 255
                offset      += 1
            }

            if offset >= messages.count
            {
                return {false, 0}
            }

            deref field += messages[offset]
            offset      += 1
        }

        if fields[0] == PictureTimingMessage and fields[1] and offset < messages.count
        {
            return {true, messages[offset] >> 4}
        }

        offset += fields[1]
    }

    return {false, 0}
}

// Pairs the fields of pictures. `order` lists the samples in display order, and `structures` holds
// the `pic_struct` of every sample, table D.2. Returns nothing when no picture is a field.
func pairFields(order: [..] const u32, structures: [..] const u8)->Array!{FieldPair}
{
    const TopField              = 1_u8
    const BottomField           = 2_u8
    const TopWithPreviousBottom = 9_u8
    const BottomWithPreviousTop = 10_u8
    const TopWithNextBottom     = 11_u8
    const BottomWithNextTop     = 12_u8

    var result:   #returntype
    var hasField: bool
    for structure in structures where structure != WholePicture
    {
        hasField = true
        break
    }

    if not hasField
    {
        return result
    }

    var rank = 0_u64
    while rank < order.count
    {
        let first  = structures[order[rank]]
        let second = rank + 1 < order.count ? structures[order[rank + 1]] : WholePicture
        var pair   = FieldPair{rank: cast(u32, rank), isField: first != WholePicture}
        if pair.isField
        {
            // A field that lost its message is the opposite of its neighbor.
            let isFirstBottom  = first == BottomField or first == BottomWithPreviousTop or first == BottomWithNextTop
            let isFirstTop     = first == TopField or first == TopWithPreviousBottom or first == TopWithNextBottom
            let isSecondBottom = second == BottomField or second == BottomWithPreviousTop
            let isSecondTop    = second == TopField or second == TopWithPreviousBottom
            let isSecondFirst  = second == TopWithNextBottom or second == BottomWithNextTop
            pair.isBottomFirst = isFirstBottom or (not isFirstTop and isSecondTop)
            pair.isAlone       = second == WholePicture or
                                 isSecondFirst or
                                 first == TopWithPreviousBottom or
                                 first == BottomWithPreviousTop or
                                 (pair.isBottomFirst ? isSecondBottom : isSecondTop)
        }

        result.add(pair)
        rank += pair.isField and not pair.isAlone ? 2 : 1
    }

    return result
}

// Returns the rate of the frames of a stream that shows `rate` fields per second.
func frameRateOfFields(rate: FrameRate)->FrameRate fail
{
    let isEven = not (rate.numeratorValue & 1)
    if not isEven and rate.denominatorValue > Swag.U32.Max / 2
    {
        fail UnsupportedFormatError{"H.265 field rate exceeds the frame-rate range"}
    }

    return try FrameRate.create(isEven ? rate.numeratorValue / 2 : rate.numeratorValue, isEven ? rate.denominatorValue : rate.denominatorValue * 2)
}

// Tells which samples of a container are fields.
#[Swag.NoCopy]
struct FieldReader
{
    prefix:      Array!{u8}     // Bytes the container took off the front of every sample.
    head:        Array!{u8}
    rbsp:        Array!{u8}
    lengthSize:  u32
    codesFields: bool     // The pictures of the track are fields.
}

impl FieldReader
{
    // Reads the parameter sets of a track. One that cannot be read has no fields: opening its
    // pictures states what is wrong.
    mtd configure(config, prefix: [..] const u8)
        where ends .prefix
        where waits
    {
        var probe: Decoder
        .codesFields = false
        .lengthSize  = catch readConfigurationArrays(ref probe, config) orelse 0
        .prefix.clear()
        .prefix.add(prefix)
        if .lengthSize
        {
            for ref sequence in probe.sps where sequence.valid and sequence.fieldSequence
            {
                .codesFields = true
                break
            }
        }
    }

    // Returns the `pic_struct` of a sample, or zero when it does not say which field it is.
    mtd readSample(source: *ByteSource, sample: SampleEntry)->u8
        where ends .head
        where ends .rbsp
        where ends source.window
    {
        // Parameter sets and messages precede the picture. Its own bytes are not read.
        const MaxHeadBytes = 16 * 1024_u64

        .head.clear()
        .head.add(.prefix.toSlice())
        if not sample.isDeflated
        {
            let start = .head.count
            .head.resize(start + Math.min(sample.size, MaxHeadBytes))
            var problem: Swag.Error
            catch source.seek(sample.offset) into problem
            if problem.isEmpty()
            {
                catch source.readExact(.head.toSlice()[start until .head.count]) into problem
            }

            // The decoder reports the sample when its turn comes.
            if not problem.isEmpty()
            {
                return 0
            }
        }

        let bytes = .head.toSlice()
        var at    = 0_u64
        while at + .lengthSize + 2 < bytes.count
        {
            var size = 0_u64
            for _ in .lengthSize
            {
                size = (size << 8) | bytes[at]
                at   += 1
            }

            let end  = Math.min(at + size, bytes.count)
            let kind = (cast(u32, bytes[at]) >> 1) & 63
            if size <= 2 or isVideoCodingNal(kind)
            {
                break
            }

            if kind == NalPrefixSei
            {
                unescapeRbsp(ref .rbsp, bytes[at + 2 until end])
                let found = readPictureStructure(.rbsp.toSlice())
                if found.isFound
                {
                    return found.structure
                }
            }

            at = end
        }

        return 0
    }
}
