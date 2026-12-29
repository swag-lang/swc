//! Format: Annex B start-code-delimited byte streams.
//! Supported: Three-byte start codes, optional zero bytes, and file or memory sources.
//! Not supported: Interpretation of codec-specific network abstraction layer headers.
//! Role: This file locates byte ranges without retaining coded payloads.
//
#global #[Swag.StrictSafety]
#global internal

using Core, Core.Errors

const MaxAnnexAccessUnit = 64 * 1024 * 1024_u64
const MaxAnnexFrames     = 1_048_576_u64

struct AnnexBNal
{
    start:   u64     // First zero of the run before the start code's final one.
    payload: u64     // First byte after the start code.
    size:    u64     // Payload bytes before any trailing zeros.
}

// The units of an indexed stream that no sample keeps, because their slice headers are damaged.
//
// Which picture they belonged to is unknown. The sample before them ends where they start: when they
// were part of it, it lacks slices and its decode says so.
struct AnnexBGap
{
    start: u64     // First byte left out.
    end:   u64     // First byte after them, or zero when nothing is left out.
}

impl AnnexBGap
{
    mtd const isEmpty()->bool => not .end

    // Leaves `unit` out, together with everything since the first unit left out.
    mtd add(unit: AnnexBNal)
    {
        if .isEmpty()
        {
            .start = unit.start
        }

        .end = unit.payload + unit.size
    }
}

// A parameter set that takes effect at one sample of a start-code-delimited stream.
struct AnnexPictureSet
{
    offset: u64
    sample: u32
    size:   u16
    key:    u16     // Tells the sets that replace each other from the others, zero when only one set changes.
}

impl AnnexPictureSet
{
    // Returns the last definition of the set `key` in `sets`, which has one.
    func definition(sets: [..] const AnnexPictureSet, key: u32)->AnnexPictureSet
    {
        var index = sets.count - 1
        while index and sets[index].key != key
        {
            index -= 1
        }

        return sets[index]
    }

    // Returns how many entries of `sets`, which is in stream order, take effect by `sample`.
    func countAt(sets: [..] const AnnexPictureSet, sample: u64)->u64
    {
        var first = 0_u64
        var end   = sets.count
        while first < end
        {
            let middle = first + (end - first) / 2
            if sets[middle].sample <= sample
            {
                first = middle + 1
            }
            else
            {
                end = middle
            }
        }

        return first
    }

    // Keeps the last definition of each key, in key order: a picture set reads the sequence set it
    // refers to, whose key is lower.
    func latestByKey(sets: [..] const AnnexPictureSet)->Array!{AnnexPictureSet}
    {
        var latest: #returntype
        var index = sets.count
        while index
        {
            index -= 1
            let entry    = sets[index]
            var position = latest.count
            while position and latest[position - 1].key > entry.key
            {
                position -= 1
            }

            if not position or latest[position - 1].key != entry.key
            {
                latest.insertAt(position, entry)
            }
        }

        return latest
    }
}

struct AnnexBScanner
{
    start:   u64
    payload: u64
    hasNext: bool
}

impl AnnexBScanner
{
    mtd open(source: *ByteSource, start = 0_u64) fail
        where ends source.window
    {
        try source.seek(start)
        let boundary = try .findBoundary(source)
        if not boundary.hasCode or boundary.end != start
        {
            fail InvalidFormatError{"Annex B stream has no leading start code"}
        }

        .start   = start
        .payload = source.position()
        .hasNext = true
    }

    // Reads one range while allowing another caller to reposition the source between units.
    mtd next(source: *ByteSource, unit: *AnnexBNal)->bool fail
        where ends source.window
    {
        if not .hasNext
        {
            return false
        }

        try source.seek(.payload)
        let boundary = try .findBoundary(source)
        if boundary.end <= .payload
        {
            fail InvalidFormatError{"Annex B stream has an empty network abstraction layer unit"}
        }

        deref unit = {.start, .payload, boundary.end - .payload}
        .start     = boundary.end
        .payload   = source.position()
        .hasNext   = boundary.hasCode
        return true
    }

    // Finds the next start code across read windows. The position returned excludes the
    // preceding zero run even when some of it was in the previous window.
    private mtd findBoundary(source: *ByteSource)->struct { end: u64, hasCode: bool } fail
    {
        var precedingZeros = 0_u64
        while not source.isAtEnd()
        {
            let first  = source.position()
            let bytes  = try source.peek(1)
            var offset = 0_u64
            while offset < bytes.count
            {
                let relative = Slice.findLinear(bytes[offset until bytes.count], 1_u8)
                if relative == Swag.U64.Max
                {
                    break
                }

                let index = offset + relative
                var start = index
                while start and bytes[start - 1] == 0
                {
                    start -= 1
                }

                let zeros = index - start + (start == 0 ? precedingZeros : 0)
                if zeros >= 2
                {
                    try source.skip(index + 1)
                    return {first + index - zeros, true}
                }

                offset = index + 1
            }

            var end = bytes.count
            while end and bytes[end - 1] == 0
            {
                end -= 1
            }

            precedingZeros = bytes.count - end + (end == 0 ? precedingZeros : 0)
            try source.skip(bytes.count)
        }

        return {source.position() - precedingZeros, false}
    }
}

// Copies a stored Annex B access unit into the same packet representation as the containers.
func packAnnexAccessUnit(bytes: [..] const u8, packet: *Array!{u8}) fail
    where ends packet.buffer
{
    var source = ByteSource.openMemory(bytes)
    var scanner: AnnexBScanner
    try scanner.open(ref source)

    packet.clear()
    var unit: AnnexBNal
    while try scanner.next(ref source, ref unit)
    {
        appendAnnexNal(packet, bytes[unit.payload until unit.payload + unit.size])
    }
}

// Appends one unit to the same four-byte length framing used by container samples.
func appendAnnexNal(packet: *Array!{u8}, bytes: [..] const u8)
    where ends packet.buffer
{
    packet.addBigEndian(cast(u32, bytes.count))
    packet.add(bytes)
}
