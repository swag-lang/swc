//! Format: List of key pictures that some writers store in the `onMetaData` script tag of Flash Video (FLV) files.
//! Supported: The `keyframes` object with its `times` and `filepositions`, among any other AMF 0 values.
//! Not supported: AMF 3 values, which end the search, and every other property.
//! Role: This file reads where the writer says the key pictures are. The caller has to check it.
//
#global #[Swag.StrictSafety]
#global namespace Flv
#global internal

using Core, Core.Errors

// A key picture as the list states it.
struct Keyframe
{
    position: u64     // Of its tag in the file.
    time:     s64     // In milliseconds.
}

// Values of the Action Message Format, AMF 0 specification chapter 2.
private struct AmfReader
{
    bytes: [..] const u8
    at:    u64
}

private impl AmfReader
{
    const NumberMarker = 0_u8
    const StringMarker = 2_u8
    const ObjectMarker = 3_u8
    const MapMarker    = 8_u8
    const ArrayMarker  = 10_u8

    // How deep values can hold others.
    const MaxDepth = 16_u32

    mtd take(count: u64)->[..] const u8 fail
    {
        if count > .bytes.count - .at
        {
            fail InvalidFormatError{"FLV metadata is truncated"}
        }

        .at += count
        return .bytes[.at - count until .at]
    }

    mtd readCount()->u64 fail
    {
        let bytes = try .take(4)
        return Math.make32(bytes[0], bytes[1], bytes[2], bytes[3])
    }

    mtd readName()->[..] const u8 fail
    {
        let size = try .take(2)
        return try .take(Math.make16(size[0], size[1]))
    }

    mtd readMarker()->u8 fail => (try .take(1))[0]

    // Reads the name of the next property of an object. An empty one ends the object.
    mtd nextProperty()->[..] const u8 fail
    {
        const EndMarker = 9_u8
        let name = try .readName()
        if not name.count and .at < .bytes.count and .bytes[.at] == EndMarker
        {
            .at += 1
        }

        return name
    }

    // Opens the properties of a value with `marker`. Returns false when it has none.
    mtd openProperties(marker: u8)->bool fail
    {
        const TypedMarker = 16_u8
        switch marker
        {
        case ObjectMarker:
            return true

        case MapMarker:
            discard try .take(4)
            return true

        case TypedMarker:
            discard try .readName()
            return true

        default:
            return false
        }
    }

    mtd skipValue(depth: u32 = 0) fail
    {
        if depth == MaxDepth
        {
            fail InvalidFormatError{"FLV metadata is nested too deeply"}
        }

        let marker = try .readMarker()
        if try .openProperties(marker)
        {
            while (try .nextProperty()).count
            {
                try .skipValue(depth + 1)
            }

            return
        }

        switch marker
        {
        case NumberMarker:
            discard try .take(8)

        case 1:
            discard try .take(1)     // A boolean.

        case StringMarker:
            discard try .readName()

        case 5, 6:
            break     // Null and undefined.

        case 7:
            discard try .take(2)     // A reference.

        case 11:
            discard try .take(10)     // A date.

        case 12, 15:
            discard try .take(try .readCount())     // A long string and XML.

        case ArrayMarker:
            for try .readCount()
            {
                try .skipValue(depth + 1)
            }

        default:
            fail UnsupportedFormatError{"FLV metadata holds an unknown value"}
        }
    }

    // Reads an array of numbers.
    mtd readNumbers()->Array!{f64} fail
    {
        var result: #returntype
        if try .readMarker() != ArrayMarker
        {
            fail InvalidFormatError{"FLV key picture list is no array"}
        }

        for try .readCount()
        {
            if try .readMarker() != NumberMarker
            {
                fail InvalidFormatError{"FLV key picture list holds something else than numbers"}
            }

            var bits = 0_u64
            for byte in try .take(8)
            {
                bits = (bits << 8) | byte
            }

            result.add(cast #bit(f64, bits))
        }

        return result
    }
}

// Reads the list from the content of a script tag. Returns nothing when there is none.
func readKeyframes(bytes: [..] const u8)->Array!{Keyframe} fail
{
    var result: #returntype
    var reader     = AmfReader{bytes: bytes}
    let isMetadata = try reader.readMarker() == AmfReader.StringMarker and cast(string, try reader.readName()) == "onMetaData"
    if not isMetadata or not try reader.openProperties(try reader.readMarker())
    {
        return result
    }

    while true
    {
        let name = try reader.nextProperty()
        if not name.count
        {
            return result
        }

        if cast(string, name) == "keyframes"
        {
            break
        }

        try reader.skipValue()
    }

    if not try reader.openProperties(try reader.readMarker())
    {
        return result
    }

    var times, positions: Array!{f64}
    while true
    {
        let name = try reader.nextProperty()
        if not name.count
        {
            break
        }

        if cast(string, name) == "times"
        {
            times = try reader.readNumbers()
        }
        else if cast(string, name) == "filepositions"
        {
            positions = try reader.readNumbers()
        }
        else
        {
            try reader.skipValue()
        }
    }

    // Some writers state one more of one than of the other.
    const MaxTime     = 1e9_f64
    const MaxPosition = 1e15_f64
    var previous = Keyframe{}
    for index in Math.min(times.count, positions.count)
    {
        let time     = times[index]
        let position = positions[index]
        if not (time >= 0 and time <= MaxTime and position >= 0 and position <= MaxPosition)
        {
            continue
        }

        let entry = Keyframe{cast(u64, position), cast(s64, Math.round(time * 1000))}
        if entry.time < previous.time or entry.position < previous.position
        {
            continue
        }

        previous = entry
        result.add(entry)
    }

    return result
}
