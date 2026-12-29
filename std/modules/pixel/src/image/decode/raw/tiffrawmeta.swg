//! Role: Reads the model and stored CFA pattern of TIFF-based camera RAW files.

#global namespace Raw
#global #[Swag.StrictSafety]

using Core, Core.Errors

internal func readTiffRawText(reader: *const Reader, entry: u64)->string fail
{
    if not entry or reader.read16(entry + 2) != 2
    {
        return ""
    }

    let field = try reader.entryData(entry, 1)
    if field.count > 64
    {
        return ""
    }

    var length = cast(u64, field.count)
    while length and (not reader.bytes[field.offset + length - 1] or reader.bytes[field.offset + length - 1] == ' ')
    {
        length -= 1
    }

    return cast(string, reader.bytes[field.offset until field.offset + length])
}

internal func readTiffBayerPattern(fields: *const DngSensorIfd)->[4] u8 fail
{
    let repeat  = try fields.field(33421)
    let pattern = try fields.field(33422)
    if repeat.count != 2 or
       pattern.count != 4 or
       try repeat.readInteger(0) != 2 or
       try repeat.readInteger(1) != 2
    {
        fail UnsupportedFormatError{"Camera RAW needs a 2×2 Bayer mosaic"}
    }

    var cfa:         [4] u8
    var counts:      [3] u32
    var greenParity: u32
    for index in 4_u32
    {
        let channel = try pattern.readInteger(index)
        if channel >= counts.count
        {
            fail UnsupportedFormatError{"Camera RAW mosaic uses a non-RGB sample"}
        }

        cfa[index]      = cast(u8, channel)
        counts[channel] += 1
        if channel == 1
        {
            greenParity += (index & 1) ^ (index >> 1)
        }
    }

    if counts[0] != 1 or counts[1] != 2 or counts[2] != 1 or greenParity == 1
    {
        fail UnsupportedFormatError{"Camera RAW mosaic has no Bayer channel pattern"}
    }

    return cfa
}
