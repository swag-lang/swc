//! Format: Index tables, partition packs and random index pack of the Material Exchange Format (MXF), SMPTE ST 377-1 clauses 7, 11 and 12.
//! Supported: Edit units of a constant size, edit units listed one by one, tables that count longer units than the track, key pictures, and essence spread over many partitions.
//! Not supported: Slices and position tables, which place the elements inside an edit unit.
//! Role: This file finds where an edit unit is stored without reading what comes before. The caller has to check what it finds.
//
#global #[Swag.StrictSafety]
#global namespace Mxf
#global internal

using Core, Core.Errors

// A longer list of partitions is damaged.
private const MaxPartitions = 65_536_u64
private const MaxSegments   = 16_384_u64

// Essence that one partition holds.
private struct EssencePart
{
    stream: u64     // Offset of its first byte in the essence container.
    stored: u64     // The same place in the file.
}

// Edit units that follow one another, whose places a segment gives.
private struct IndexSegment
{
    start:     u64
    count:     u64     // Zero for all of them, when they have a constant size.
    unitBytes: u64     // Constant size of an edit unit, or zero.
    entries:   u64     // Place in the file of the first entry.
    entrySize: u64
}

// Where the edit units of one essence container are.
#[Swag.NoCopy]
struct IndexTables
{
    isRead:   bool                     // The file was searched for them.
    rate:     FrameRate                // Units of the tables a second, when they state it.
    parts:    Array!{EssencePart}      // In stream order.
    segments: Array!{IndexSegment}     // In the order of the units.
}

private struct PartitionPack
{
    previous:    u64
    footer:      u64
    headerBytes: u64
    indexBytes:  u64
    bodyOffset:  u64
    bodySid:     u32
    end:         u64     // Of the pack in the file.
}

private func hasEnd(packet: *const Packet, end: [..] const u8)->bool
{
    for byte, index in end where packet.key[8 + index] != byte
    {
        return false
    }

    return packet.isFound
}

private func isFill(packet: *const Packet)->bool         => hasEnd(packet, [3, 1, 2, 0x10])
private func isIndexSegment(packet: *const Packet)->bool => packet.key[4] == 2 and packet.key[5] == 0x53 and hasEnd(packet, [0x0D, 1, 2, 1, 1, 0x10])
private func isRandomIndex(packet: *const Packet)->bool  => packet.key[4] == 2 and packet.key[5] == 5 and hasEnd(packet, [0x0D, 1, 2, 1, 1, 0x11])

private func readPack(source: *ByteSource, position: u64)->PartitionPack fail
{
    const PackSize = 64_u64
    let packet = try readPacket(source, position)
    if not packet.isFound or
       not isPartition(packet.key) or
       packet.size < PackSize or
       packet.size > source.size() - packet.body
    {
        fail InvalidFormatError{"MXF partition pack is missing"}
    }

    try source.seek(packet.body)
    let bytes = (try source.peek(PackSize))[until PackSize]
    let size  = source.size()
    return {
        previous: Math.min(readInteger(bytes[16 until 24]), size),
        footer: Math.min(readInteger(bytes[24 until 32]), size),
        headerBytes: readInteger(bytes[32 until 40]),
        indexBytes: readInteger(bytes[40 until 48]),
        bodyOffset: readInteger(bytes[52 until 60]),
        bodySid: cast(u32, readInteger(bytes[60 until 64])),
        end: packet.body + packet.size}
}

// Lists the partitions of the file, which starts at `origin`: from the random index pack at its end, or
// from the footer back when it has none.
private func listPartitions(source: *ByteSource, origin: u64)->Array!{u64} fail
{
    const EntrySize   = 12_u64
    const LengthSize  = 4_u64
    const MaxPackSize = MaxPartitions * EntrySize + 64
    var result: #returntype
    let size = source.size()
    try source.seek(size - LengthSize)
    let length = cast(u64, try source.readBigEndian!{u32}())
    if length > LengthSize and length <= Math.min(size, MaxPackSize)
    {
        let packet = try readPacket(source, size - length)
        if isRandomIndex(packet) and packet.size == size - packet.body and packet.size >= LengthSize
        {
            for index in (packet.size - LengthSize) / EntrySize
            {
                try source.seek(packet.body + index * EntrySize + 4)
                result.add(Math.min(origin + Math.min(try source.readBigEndian!{u64}(), size), size))
            }

            return result
        }
    }

    var position = Math.min(origin + (try readPack(source, origin)).footer, size)
    while position > origin and result.count < MaxPartitions
    {
        result.insertAt(0, position)
        let previous = origin + (try readPack(source, position)).previous
        if previous >= position
        {
            break
        }

        position = previous
    }

    result.insertAt(0, origin)
    return result
}

impl IndexTables
{
    // Reads the partitions that hold the essence `bodySid`, and the segments that index it.
    mtd read(source: *ByteSource, origin: u64, bodySid: u32, cancel: maybe *u32) fail
        where ends .parts
        where ends .segments
        where ends source.window
    {
        .isRead = true
        for position in try listPartitions(source, origin)
        {
            try checkCancelled(cancel)
            var problem: Swag.Error
            let pack = catch readPack(source, position) into problem orelse {}
            if not problem.isEmpty()
            {
                continue
            }

            // Fill between the parts is not counted.
            var at = try skipFill(source, pack.end)
            if pack.headerBytes > source.size() - at
            {
                continue
            }

            at = try skipFill(source, at + pack.headerBytes)
            if pack.indexBytes
            {
                at = try .readSegments(source, at, pack.indexBytes, bodySid)
            }

            if pack.bodySid == bodySid and bodySid
            {
                .parts.add({pack.bodyOffset, at})
            }
        }

        .parts.sort(func(a, b) => a.stream <=> b.stream)
        .segments.sort(func(a, b) => a.start <=> b.start)
    }

    private func skipFill(source: *ByteSource, start: u64)->u64 fail
    {
        var position = start
        while position + MinPacketSize <= source.size()
        {
            let packet = try readPacket(source, position)
            if not isFill(packet) or packet.size > source.size() - packet.body
            {
                break
            }

            position = packet.body + packet.size
        }

        return position
    }

    // Reads the segments stored from `start` on. Returns where they end.
    private mtd readSegments(source: *ByteSource, start, size: u64, bodySid: u32)->u64 fail
    {
        let end      = start + Math.min(size, source.size() - start)
        var position = start
        while position + MinPacketSize <= end
        {
            let packet = try readPacket(source, position)
            if not packet.isFound or packet.size > source.size() - packet.body
            {
                break
            }

            if isIndexSegment(packet) and .segments.count < MaxSegments
            {
                catch .readSegment(source, packet, bodySid)
            }

            position = packet.body + packet.size
        }

        return try skipFill(source, Math.max(position, end))
    }

    private mtd readSegment(source: *ByteSource, packet: *const Packet, bodySid: u32) fail
    {
        var segment: IndexSegment
        var rate:    FrameRate
        var sid      = 0_u32
        var listed   = 0_u64
        var position = packet.body
        let end      = packet.body + packet.size
        while position + 4 <= end
        {
            try source.seek(position)
            let tag  = try source.readBigEndian!{u16}()
            let size = cast(u64, try source.readBigEndian!{u16}())
            let body = position + 4
            if size > end - body
            {
                break
            }

            let value = (try source.peek(Math.min(size, 8)))[until Math.min(size, 8)]
            switch tag
            {
            case 0x3F0B:
                rate = readRate(value)

            case 0x3F05:
                segment.unitBytes = readInteger(value)

            case 0x3F07:
                sid = cast(u32, readInteger(value))

            case 0x3F0C:
                segment.start = readInteger(value)

            case 0x3F0D:
                segment.count = readInteger(value)

            case 0x3F0A:
                if size >= 8
                {
                    listed = readInteger(value[until 4])
                    segment.entrySize = readInteger(value[4 until 8])
                    segment.entries   = body + 8
                    if segment.entrySize < EntrySize or listed > (size - 8) / segment.entrySize
                    {
                        listed = 0
                    }
                }
            }

            position = body + size
        }

        if sid != bodySid
        {
            return
        }

        if not segment.unitBytes
        {
            segment.count = segment.count ? Math.min(segment.count, listed) : listed
            if not segment.count
            {
                return
            }
        }

        .rate = rate

        // Later partitions repeat what the ones before state.
        for ref known in .segments where known.start == segment.start
        {
            if segment.count > known.count and known.count
            {
                deref known = segment
            }

            return
        }

        .segments.add(segment)
    }

    // Temporal offset, key frame offset, flags and stream offset of an entry.
    private const EntrySize = 11_u64

    // Finds the last key picture stored at `unit` or before it. Returns its unit and its place in the file.
    mtd const findKey(source: *ByteSource, unit: u64)->struct { isFound: bool, unit, position: u64 } fail
        where ends source.window
    {
        let entry = try .findUnit(source, unit)
        if not entry.isFound or not entry.keyDistance
        {
            return {entry.isFound, unit, entry.position}
        }

        if entry.keyDistance > unit
        {
            return {false, 0, 0}
        }

        let key = try .findUnit(source, unit - entry.keyDistance)
        return {key.isFound, unit - entry.keyDistance, key.position}
    }

    mtd const findUnit(source: *ByteSource, unit: u64)->struct { isFound: bool, position, keyDistance: u64 } fail
        where ends source.window
    {
        for segment in .segments where unit >= segment.start and (not segment.count or unit - segment.start < segment.count)
        {
            if segment.unitBytes
            {
                if segment.unitBytes > source.size() or unit > source.size() / segment.unitBytes
                {
                    break
                }

                // Every unit before has the same size.
                return .place(source, unit * segment.unitBytes, 0)
            }

            try source.seek(segment.entries + (unit - segment.start) * segment.entrySize)
            let bytes    = try source.peek(EntrySize)
            let distance = cast(s32, cast #bit(s8, bytes[1]))
            return .place(source, readInteger(bytes[3 until 11]), cast(u64, Math.max(-distance, 0)))
        }

        return {false, 0, 0}
    }

    // Returns the edit units of a track of `rate` that one unit of the tables counts. Writers of long pieces state a
    // rounded rate, ST 381-2 clause 7.3.
    mtd const unitsPerEntry(rate: FrameRate)->u64
    {
        if not .rate.isValid() or not rate.isValid()
        {
            return 1
        }

        return cast(u64, Math.max(Math.round(rate.framesPerSecond() / .rate.framesPerSecond()), 1))
    }

    // Lists where every edit unit starts in the essence container, up to `limit` of them.
    mtd const unitOffsets(source: *ByteSource, limit: u64)->Array!{u64} fail
        where ends source.window
    {
        var result: #returntype
        for segment in .segments where segment.start == result.count
        {
            // Units of a constant size go on up to the end of the essence.
            var count = segment.count
            if segment.unitBytes
            {
                let room = source.size() / segment.unitBytes + 1
                count = count ? Math.min(count, room) : room
            }

            for index in Math.min(count, limit - result.count)
            {
                if segment.unitBytes
                {
                    result.add((segment.start + index) * segment.unitBytes)
                    continue
                }

                try source.seek(segment.entries + index * segment.entrySize)
                result.add(readInteger((try source.peek(EntrySize))[3 until EntrySize]))
            }
        }

        return result
    }

    private mtd const place(source: *const ByteSource, offset, keyDistance: u64)->struct { isFound: bool, position, keyDistance: u64 }
    {
        var result: #returntype
        for part in .parts where part.stream <= offset and offset - part.stream < source.size() - part.stored
        {
            result = {true, part.stored + (offset - part.stream), keyDistance}
        }

        return result
    }
}
