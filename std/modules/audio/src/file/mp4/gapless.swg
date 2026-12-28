//! Format: The `iTunSMPB` tag of MP4 sound files.
//! Supported: The priming, the padding and the length that it states, at the rate of the codec or twice that rate.
//! Not supported: The other fields, which only serve a player that starts in the middle.
//! Role: This file reads what an encoder adds around the sound, for files that have no edit list to leave it out.
//
#global #[Swag.StrictSafety]
#global namespace Mp4
#global public

using Core, Core.Errors

private const MetaId     = fourCc('m'_u32, 'e'_u32, 't'_u32, 'a'_u32)
private const ItemListId = fourCc('i'_u32, 'l'_u32, 's'_u32, 't'_u32)
private const FreeFormId = fourCc('-'_u32, '-'_u32, '-'_u32, '-'_u32)
private const NameId     = fourCc('n'_u32, 'a'_u32, 'm'_u32, 'e'_u32)
private const DataId     = fourCc('d'_u32, 'a'_u32, 't'_u32, 'a'_u32)

// Sample frames that an encoder adds around the sound. Empty when nothing states them.
#[Swag.NoDoc]
struct GaplessTag
{
    public
    {
        priming: u64
        padding: u64
        length:  u64     // Sample frames of the sound alone.
    }
}

#[Swag.NoDoc]
impl GaplessTag
{
    // Reads the text of the tag, which is a list of hexadecimal numbers. The first one is always zero.
    func parse(text: string)->GaplessTag
    {
        var numbers: [4] u64
        var count  = 0_u64
        var digits = 0_u64
        for byte in cast([..] const u8, text)
        {
            let value = byte >= '0'_u8 and byte <= '9'_u8 ? byte - '0'_u8 :
                        byte >= 'A'_u8 and byte <= 'F'_u8 ? byte - 'A'_u8 + 10 :
                        byte >= 'a'_u8 and byte <= 'f'_u8 ? byte - 'a'_u8 + 10 : 0xFF_u8
            if value == 0xFF
            {
                count  += cast(u64, digits != 0)
                digits = 0
                if count == numbers.count
                {
                    break
                }

                continue
            }

            digits += 1
            if digits > 16
            {
                return {}
            }

            numbers[count] = (numbers[count] << 4) | value
        }

        count += cast(u64, digits != 0 and count < numbers.count)
        if count < numbers.count or
           numbers[1] > Swag.U32.Max or
           numbers[2] > Swag.U32.Max or
           numbers[3] > Swag.S64.Max
        {
            return {}
        }

        return {numbers[1], numbers[2], numbers[3]}
    }

    // Leaves what the tag states out of a sound. A tag that does not describe the whole sound changes nothing.
    mtd const trim(packets: *SoundPackets, options: *PacketStreamOptions)
        where ends packets.packets
    {
        // The tag of HE-AAC can count at half of the decoded rate.
        let total = .priming + .length + .padding
        let scale = total ? packets.frameCount / total : 0
        if not .length or scale < 1 or scale > 2 or packets.frameCount != total * scale
        {
            return
        }

        var trailing = .padding * scale
        while trailing and trailing >= packets.packets.back().sampleFrameCount
        {
            let frames = packets.packets.back().sampleFrameCount
            packets.packets.removeBack()
            packets.frameCount -= frames
            trailing -= frames
        }

        options.leadingTrimFrames  = .priming * scale
        options.trailingTrimFrames = trailing
    }
}

// Reads the tag from the user data of a movie, which ends at `end`. The result is empty when it has none.
#[Swag.NoDoc]
func readGaplessTag(source: *ByteSource, end: u64)->GaplessTag fail
    where ends source.window
{
    let meta = try findChild(source, end, MetaId)
    if not meta.kind or meta.end - meta.data < FullBoxSize
    {
        return {}
    }

    try source.seek(meta.data + FullBoxSize)
    let list = try findChild(source, meta.end, ItemListId)
    if not list.kind
    {
        return {}
    }

    try source.seek(list.data)
    while source.position() + BoxHeaderSize <= list.end
    {
        let item = try readBox(source, list.end)
        if item.kind == FreeFormId
        {
            let tag = try readItem(source, item.end)
            if tag.length
            {
                return tag
            }
        }

        try source.seek(item.end)
    }

    return {}
}

private func readItem(source: *ByteSource, end: u64)->GaplessTag fail
{
    const DataHeaderSize = 8_u64     // The type of the value, and its language.
    const MaxTextSize    = 1024_u64
    let start = source.position()
    let name  = try findChild(source, end, NameId)
    if not name.kind or try readText(source, name, FullBoxSize, MaxTextSize) != "iTunSMPB"
    {
        return {}
    }

    try source.seek(start)
    let data = try findChild(source, end, DataId)
    return data.kind ? GaplessTag.parse((try readText(source, data, DataHeaderSize, MaxTextSize)).toString()) : GaplessTag{}
}

private func readText(source: *ByteSource, box: Box, headerSize, maxSize: u64)->String fail
{
    var result: #returntype
    if box.end - box.data <= headerSize
    {
        return result
    }

    var bytes: Array!{u8}
    bytes.resize(Math.min(box.end - box.data - headerSize, maxSize))
    try source.seek(box.data + headerSize)
    try source.readExact(bytes.toSlice())
    result.append(cast(string, bytes.toSlice()))
    return result
}

// Finds a box between the current position and `end`, and returns an empty one when there is none.
private func findChild(source: *ByteSource, end: u64, kind: u32)->Box fail
{
    while source.position() + BoxHeaderSize <= end
    {
        let box = try readBox(source, end)
        if box.kind == kind
        {
            return box
        }

        try source.seek(box.end)
    }

    return {}
}
