//! Format: Segments of Matroska files.
//! Supported: The EBML header, the seek table, the timing information, clusters of unknown size, block groups, and Xiph, fixed, and EBML lacing.
//! Not supported: Cues, chapters, attachments, and tags, which the video module reads.
//! Role: This file walks a segment down to its blocks. The video module indexes pictures, sound and subtitles through it, so the types are public and left out of the documentation.
//
#global #[Swag.StrictSafety]
#global namespace Matroska
#global public

using Core, Core.Errors

// The offset that stands for an element the seek table does not name.
#[Swag.NoDoc]
const NoOffset = Swag.U64.Max

// Container root resolved once from the EBML header.
#[Swag.NoDoc]
struct Container
{
    public
    {
        cursor:  Cursor
        segment: Element
    }
}

// Absolute locations advertised by the segment seek head.
#[Swag.NoDoc]
struct MetadataTargets
{
    public
    {
        info:   u64 = NoOffset
        tracks: u64 = NoOffset
        cues:   u64 = NoOffset
    }
}

// One block of a cluster, with what the group around it states.
#[Swag.NoDoc]
struct Block
{
    public
    {
        element:          Element     // The block itself, whose identifier tells whether it stands alone.
        clusterTimestamp: u64
        isKey:            bool     // The container does not say that the block refers to another one.
        durationTicks:    u64
        discardPadding:   s64
        additional:       Element     // Data beside the block whose meaning its codec defines, or empty.

        trackNumber: u64
        relative:    s16     // Time of the block in the cluster, in ticks.
        flags:       u8
    }
}

// Takes the blocks of a cluster in the order the file stores them.
#[Swag.NoDoc]
interface IBlockSink
{
    // Returns whether the walk goes on. It is asked before every element.
    mtd wantsMore()->bool

    // Indexes a block, whose header [[Audio.Matroska.Segment.readBlockHeader]] reads.
    mtd takeBlock(cursor: *Cursor, block: Block) fail
        where ends me
        where me apart from cursor

    // Returns whether the blocks taken so far are all the caller needs of this cluster.
    mtd hasEnough()->bool
}

// The timing and the root element of a segment.
#[Swag.NoDoc]
struct Segment
{
    public
    {
        segment:        Element
        timestampScale: u64 = 1_000_000     // Nanoseconds of one tick.
        durationTicks:  f64
        isCut:          bool            // The stream can end inside an element.
        laceSizes:      Array!{u64}     // Packet sizes of the last block whose lacing was read.
    }
}

#[Swag.NoDoc]
impl Segment
{
    // Reads elements of the segment, whose last one may be incomplete.
    mtd const openCursor(bytes: [..] const u8)->Cursor
        where result from bytes => Cursor{bytes: bytes, isCut: .isCut}

    mtd openContainer(bytes: [..] const u8, prefix = false)->Container fail
        where result from bytes
    {
        var result: #returntype = Container{Cursor.open(bytes), {}}
        if not bytes.count
        {
            fail InvalidFormatError{"Matroska stream is empty"}
        }

        let header = try result.cursor.readElement(bytes.count)
        if header.id != EbmlId or (prefix and header.isUnknown)
        {
            fail InvalidFormatError{"Matroska stream has no EBML header"}
        }

        try .parseHeader(ref result.cursor, header)
        try result.cursor.seek(header.end)

        var hasSegment: bool
        while result.cursor.position < bytes.count
        {
            let element = try result.cursor.readElement(bytes.count, allowCutSegment: true)
            if element.id == SegmentId
            {
                // A recording that stopped, or a download, can end before its segment does.
                .isCut              = not prefix and element.isUnknown
                result.cursor.isCut = .isCut
                result.segment      = element
                hasSegment          = true
                break
            }

            try result.cursor.seek(element.end)
        }

        if not hasSegment
        {
            fail InvalidFormatError{"Matroska stream has no segment"}
        }

        return result
    }

    private mtd parseHeader(cursor: *Cursor, header: Element) fail
    {
        var docType: String
        try cursor.seek(header.data)
        while cursor.position < header.end
        {
            let element = try cursor.readElement(header.end)
            if element.id == DocTypeId
            {
                docType = try cursor.readString(element)
            }

            try cursor.seek(element.end)
        }

        if docType != "matroska" and docType != "webm"
        {
            fail InvalidFormatError{"EBML document type is not Matroska or WebM"}
        }
    }

    mtd parseSeekHead(cursor: *Cursor, seekHead, segment: Element)->MetadataTargets fail
    {
        var result: #returntype
        try cursor.seek(seekHead.data)
        while cursor.position < seekHead.end
        {
            let element = try cursor.readElement(seekHead.end)
            if element.id == SeekId
            {
                var targetId, relative:     u64
                var hasTarget, hasPosition: bool
                try cursor.seek(element.data)
                while cursor.position < element.end
                {
                    let field = try cursor.readElement(element.end)
                    switch field.id
                    {
                    case SeekTargetId:
                        targetId  = try cursor.readUnsigned(field)
                        hasTarget = true

                    case SeekPositionId:
                        relative    = try cursor.readUnsigned(field)
                        hasPosition = true
                    }

                    try cursor.seek(field.end)
                }

                if hasTarget and hasPosition
                {
                    if relative > segment.end - segment.data
                    {
                        // What a cut stream lost cannot be read, and is not needed to play the rest.
                        if .isCut
                        {
                            try cursor.seek(element.end)
                            continue
                        }

                        fail InvalidFormatError{"Matroska seek position exceeds the segment"}
                    }

                    let absolute = segment.data + relative
                    if targetId == InfoId
                    {
                        result.info = absolute
                    }
                    else if targetId == TracksId
                    {
                        result.tracks = absolute
                    }
                    else if targetId == CuesId
                    {
                        result.cues = absolute
                    }
                }
            }

            try cursor.seek(element.end)
        }

        return result
    }

    mtd parseInfo(cursor: *Cursor, info: Element) fail
    {
        try cursor.seek(info.data)
        while cursor.position < info.end
        {
            let element = try cursor.readElement(info.end)
            switch element.id
            {
            case TimestampScaleId: .timestampScale = try cursor.readUnsigned(element)
            case DurationId:       .durationTicks = try cursor.readFloat(element)
            }

            try cursor.seek(element.end)
        }

        try .validateInfoTiming()
    }

    // Reject declared durations that cannot fit the nanosecond timeline used for seeking.
    mtd validateInfoTiming() fail
    {
        if not .timestampScale or .timestampScale > cast(u64, Swag.S64.Max)
        {
            fail InvalidFormatError{"Matroska timestamp scale exceeds the supported range"}
        }

        if not Math.isFinite(.durationTicks) or .durationTicks < 0
        {
            fail InvalidFormatError{"Matroska duration is not finite and non-negative"}
        }

        if .durationTicks > 0 and .durationTicks >= cast(f64, Swag.U64.Max) / cast(f64, .timestampScale)
        {
            fail InvalidFormatError{"Matroska duration exceeds the supported timestamp range"}
        }
    }

    // Closes an unknown-size Cluster at the next Segment child rather than consuming the whole
    // Segment. Cluster payloads are ordinary EBML children, so their declared sizes are skipped
    // before testing the next identifier; bytes inside a Block cannot look like a boundary.
    private mtd boundUnknownCluster(cursor: *Cursor, cluster: Element, segmentEnd: u64)->Element fail
    {
        if cluster.id != ClusterId or not cluster.isUnknown
        {
            return cluster
        }

        var position = cluster.data
        while position < segmentEnd
        {
            try cursor.seek(position)
            if cursor.atEnd(segmentEnd)
            {
                return Element{cluster.id, cluster.data, position, true}
            }

            let child = try cursor.readElement(segmentEnd)
            if child.id == SeekHeadId or
               child.id == InfoId or
               child.id == TracksId or
               child.id == ClusterId or
               child.id == CuesId or
               child.id == AttachmentsId or
               child.id == ChaptersId or
               child.id == TagsId
            {
                return Element{cluster.id, cluster.data, position, true}
            }

            if child.isUnknown
            {
                fail InvalidFormatError{"Matroska Cluster contains an unknown-size child"}
            }

            position = child.end
        }

        return Element{cluster.id, cluster.data, segmentEnd, true}
    }

    // Reads a Segment child and resolves an unknown-size Cluster to its next level-one sibling.
    mtd readSegmentElement(cursor: *Cursor, segment: Element)->Element fail
    {
        let element = try cursor.readElement(segment.end)
        return try .boundUnknownCluster(cursor, element, segment.end)
    }

    // Gives the blocks of a cluster to `sink` in one forward pass, and returns the cluster timestamp in
    // ticks. `completed` is false when the sink stopped the walk.
    //
    // Muxers normally put Timestamp before the first block, so blocks are given as their
    // headers are encountered. Matroska does not require that order: blocks seen first are kept
    // as tiny element descriptors until Timestamp arrives. This avoids a full preliminary
    // pass over every block header and the repeated cursor jumps it would impose on a mapped file.
    mtd const readCluster(cursor: *Cursor, cluster: Element, sink: IBlockSink)->struct { completed: bool, timestamp: u64 } fail
        where ends sink
        where sink apart from cursor
    {
        var clusterTimestamp = 0_u64
        var hasTimestamp: bool
        var pending:      Array!{Element}
        try cursor.seek(cluster.data)
        while cursor.position < cluster.end
        {
            if not sink.wantsMore()
            {
                return {false, 0}
            }

            // Damage in one cluster loses the blocks after it, and the next cluster starts afresh.
            var damage: Swag.Error
            let element = catch cursor.readElement(cluster.end) into damage orelse {}
            if damage.value() != null
            {
                break
            }

            if element.id == ClusterTimestampId
            {
                clusterTimestamp = try cursor.readUnsigned(element)
                hasTimestamp     = true
                if not try giveBlocks(cursor, pending.toSlice(), clusterTimestamp, sink)
                {
                    return {false, 0}
                }

                pending.clear()
            }
            else if element.id == SimpleBlockId or element.id == BlockGroupId
            {
                if hasTimestamp
                {
                    try giveBlock(cursor, element, clusterTimestamp, sink)
                }
                else
                {
                    pending.add(element)
                }
            }

            try cursor.seek(element.end)
            if sink.hasEnough()
            {
                break
            }
        }

        // A cluster that omits the mandatory Timestamp element starts at zero.
        if not try giveBlocks(cursor, pending.toSlice(), clusterTimestamp, sink)
        {
            return {false, 0}
        }

        return {true, clusterTimestamp}
    }

    private func giveBlocks(cursor: *Cursor, elements: [..] const Element, clusterTimestamp: u64, sink: IBlockSink)->bool fail
        where ends sink
        where sink apart from cursor
    {
        for element in elements
        {
            if not sink.wantsMore()
            {
                return false
            }

            try giveBlock(cursor, element, clusterTimestamp, sink)
        }

        return true
    }

    // Gives a block that stands alone, or the one of a group if it has any.
    private func giveBlock(cursor: *Cursor, element: Element, clusterTimestamp: u64, sink: IBlockSink) fail
        where ends sink
        where sink apart from cursor
    {
        var block = Block{element: element, clusterTimestamp: clusterTimestamp, isKey: true}
        if element.id == BlockGroupId and not try readGroup(cursor, element, ref block)
        {
            return
        }

        try sink.takeBlock(cursor, block)
    }

    // Returns the data beside a block whose meaning its codec defines, or an empty element.
    private func readAdditional(cursor: *Cursor, additions: Element)->Element fail
    {
        const CodecDefined = 1_u64
        try cursor.seek(additions.data)
        while cursor.position < additions.end
        {
            let more = try cursor.readElement(additions.end)
            if more.id == BlockMoreId
            {
                var result: Element
                var kind = CodecDefined
                try cursor.seek(more.data)
                while cursor.position < more.end
                {
                    let element = try cursor.readElement(more.end)
                    if element.id == BlockAdditionalId
                    {
                        result = element
                    }
                    else if element.id == BlockAddIdId
                    {
                        kind = try cursor.readUnsigned(element)
                    }

                    try cursor.seek(element.end)
                }

                if kind == CodecDefined
                {
                    return result
                }
            }

            try cursor.seek(more.end)
        }

        return {}
    }

    private func readGroup(cursor: *Cursor, group: Element, block: *Block)->bool fail
    {
        var hasBlock: bool
        try cursor.seek(group.data)
        while cursor.position < group.end
        {
            let element = try cursor.readElement(group.end)
            switch element.id
            {
            case BlockId:
                block.element = element
                hasBlock      = true

            case ReferenceBlockId:
                block.isKey = false

            case BlockDurationId:
                block.durationTicks = try cursor.readUnsigned(element)

            case DiscardPaddingId:
                block.discardPadding = try cursor.readSigned(element)

            case BlockAdditionsId:
                block.additional = try readAdditional(cursor, element)
            }

            try cursor.seek(element.end)
        }

        return hasBlock
    }

    // Reads the track number, the time and the flags a block starts with. The cursor is then at its lacing.
    func readBlockHeader(cursor: *Cursor, block: *Block) fail
    {
        let end = block.element.end
        try cursor.seek(block.element.data)
        block.trackNumber = try cursor.readVintValue(end).value
        if end - cursor.position < 3
        {
            fail InvalidFormatError{"Matroska block header is truncated"}
        }

        let timeBits = (cast(u16, (try cursor.readByte(end))) << 8) | (try cursor.readByte(end))
        block.relative = cast #bit (s16, timeBits)
        block.flags    = try cursor.readByte(end)
    }

    // Converts a cluster-relative timestamp to signed nanoseconds with overflow checks.
    mtd timestampNanoseconds(clusterTimestamp: u64, relative: s16)->s64 fail
    {
        if clusterTimestamp > cast(u64, Swag.S64.Max)
        {
            fail InvalidFormatError{"Matroska cluster timestamp exceeds the supported range"}
        }

        let clusterTicks = cast(s64, clusterTimestamp)
        if relative > 0 and clusterTicks > Swag.S64.Max - relative
        {
            fail InvalidFormatError{"Matroska block timestamp exceeds the supported range"}
        }

        let ticks = clusterTicks + relative
        if ticks > 0 and ticks > Swag.S64.Max / cast(s64, .timestampScale)
        {
            fail InvalidFormatError{"Matroska block timestamp exceeds the supported range"}
        }

        if ticks < 0 and ticks < Swag.S64.Min / cast(s64, .timestampScale)
        {
            fail InvalidFormatError{"Matroska block timestamp exceeds the supported range"}
        }

        return ticks * cast(s64, .timestampScale)
    }

    // Reads the lacing header and retains one byte size per payload.
    mtd parseLaces(cursor: *Cursor, block: Block)->u64 fail
        where ends .laceSizes
    {
        let end  = block.element.end
        let mode = (block.flags >> 1) & 3
        .laceSizes.clear()
        if mode == 0
        {
            if cursor.position >= end
            {
                fail InvalidFormatError{"Matroska block has no payload"}
            }

            .laceSizes.add(end - cursor.position)
            return cursor.position
        }

        let count = cast(u32, (try cursor.readByte(end))) + 1
        if count < 2
        {
            fail InvalidFormatError{"Matroska lacing needs at least two payloads"}
        }

        switch mode
        {
        case 1:
            var known = 0_u64
            for _ in count - 1
            {
                var size = 0_u64
                for
                {
                    let part = try cursor.readByte(end)
                    size += part
                    if part != 255
                    {
                        break
                    }
                }

                .laceSizes.add(size)
                if known > Swag.U64.Max - size
                {
                    fail InvalidFormatError{"Matroska Xiph lace size exceeds the supported range"}
                }

                known += size
            }

            if known >= end - cursor.position
            {
                fail InvalidFormatError{"Matroska Xiph lacing exceeds its block payload"}
            }

            .laceSizes.add(end - cursor.position - known)

        case 2:
            let remaining = end - cursor.position
            if remaining % count
            {
                fail InvalidFormatError{"Matroska fixed lacing does not divide its block payload"}
            }

            let size = remaining / count
            if not size
            {
                fail InvalidFormatError{"Matroska fixed lace has no payload"}
            }

            for _ in count
            {
                .laceSizes.add(size)
            }

        case 3:
            let first = try cursor.readVintValue(end)
            if not first.value
            {
                fail InvalidFormatError{"Matroska EBML lace has no payload"}
            }

            .laceSizes.add(first.value)
            var known    = first.value
            var previous = cast(s64, first.value)
            for _ in 1 until count - 1
            {
                let delta = try cursor.readSignedVint(end)
                if (delta > 0 and previous > Swag.S64.Max - delta) or (delta < 0 and previous < Swag.S64.Min - delta)
                {
                    fail InvalidFormatError{"Matroska EBML lace size exceeds the supported range"}
                }

                let size = previous + delta
                if size <= 0
                {
                    fail InvalidFormatError{"Matroska EBML lace has no payload"}
                }

                .laceSizes.add(cast(u64, size))
                let unsignedSize = cast(u64, size)
                if known > Swag.U64.Max - unsignedSize
                {
                    fail InvalidFormatError{"Matroska EBML lace size exceeds the supported range"}
                }

                known    += unsignedSize
                previous = size
            }

            if known >= end - cursor.position
            {
                fail InvalidFormatError{"Matroska EBML lacing exceeds its block payload"}
            }

            .laceSizes.add(end - cursor.position - known)

        default:
            fail InvalidFormatError{"Matroska block uses an unknown lacing mode"}
        }

        return cursor.position
    }
}
