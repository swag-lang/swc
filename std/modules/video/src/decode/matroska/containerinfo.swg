//! Format: Matroska/EBML chapters, attached files, and track descriptions.
//! Supported: Nested chapters of every edition with their first title, the mark of ordered editions and of chapters that play another file, and attached files as byte ranges.
//! Not supported: The file and the edition such a chapter names, and the further titles of a chapter.
//! Role: This file fills the container description a reader publishes. A malformed list is left out whole, and the media plays without it.
//
#global namespace Matroska
#global internal

using Core, Core.Errors, Audio.Matroska

private const EditionEntryId        = 0x45B9_u32
private const EditionFlagDefaultId  = 0x45DB_u32
private const EditionFlagHiddenId   = 0x45BD_u32
private const EditionFlagOrderedId  = 0x45DD_u32
private const ChapterAtomId         = 0xB6_u32
private const ChapterUidId          = 0x73C4_u32
private const ChapterTimeStartId    = 0x91_u32
private const ChapterTimeEndId      = 0x92_u32
private const ChapterFlagHiddenId   = 0x98_u32
private const ChapterFlagEnabledId  = 0x4598_u32
private const ChapterSegmentUidId   = 0x6E67_u32
private const SegmentUidId          = 0x73A4_u32
private const ChapterDisplayId      = 0x80_u32
private const ChapterStringId       = 0x85_u32
private const ChapterLanguageId     = 0x437C_u32
private const ChapterLanguageIetfId = 0x437D_u32
private const AttachedFileId        = 0x61A7_u32
private const FileDescriptionId     = 0x467E_u32
private const FileNameId            = 0x466E_u32
private const FileMediaTypeId       = 0x4660_u32
private const FileDataId            = 0x465C_u32
private const FileUidId             = 0x46AE_u32

private const MaxEditions  = 256_u32
private const MaxSeekHeads = 8_u64

private func readText(cursor: *Cursor, element: Element)->String fail
{
    // Zeros after a string are padding.
    var size = element.end - element.data
    while size and not cursor.bytes[element.data + size - 1]
    {
        size -= 1
    }

    return containerText(cursor.bytes[element.data until element.data + size])
}

// Locates the chapter and attachment lists of a segment without reading its clusters.
private struct ContainerLists
{
    info:        Element
    chapters:    Element
    attachments: Element
    seekHeads:   Array!{u64}     // Seek tables found and not yet read; one may name another.
}

private impl ContainerLists
{
    // Keeps `element` when it is a list this file reads, or a seek table that may name one.
    mtd note(element: Element, offset: u64)
    {
        switch element.id
        {
        case InfoId where not .info.id:               .info = element
        case ChaptersId where not .chapters.id:       .chapters = element
        case AttachmentsId where not .attachments.id: .attachments = element
        case SeekHeadId where .seekHeads.count < MaxSeekHeads and not Slice.contains(.seekHeads.toSlice(), offset): .seekHeads.add(offset)
        }
    }

    // Reads the element a seek table places at `offset` of the stream.
    mtd follow(cursor: *Cursor, segment: Element, offset: u64) fail
    {
        try cursor.seek(offset)
        .note(try cursor.readElement(segment.end), offset)
    }

    mtd readSeekHead(cursor: *Cursor, segment: Element, offset: u64) fail
    {
        try cursor.seek(offset)
        let head = try cursor.readElement(segment.end)
        while cursor.position < head.end
        {
            let entry = try cursor.readElement(head.end)
            var target, relative = 0_u64
            while entry.id == SeekId and cursor.position < entry.end
            {
                let field = try cursor.readElement(entry.end)
                switch field.id
                {
                case SeekTargetId:   target = try cursor.readUnsigned(field)
                case SeekPositionId: relative = try cursor.readUnsigned(field)
                }

                try cursor.seek(field.end)
            }

            let isListed = target == InfoId or
                           target == ChaptersId or
                           target == AttachmentsId or
                           target == SeekHeadId
            if isListed and relative < segment.end - segment.data
            {
                // One stale entry says nothing about the others.
                discard catch .follow(cursor, segment, segment.data + relative)
            }

            try cursor.seek(entry.end)
        }
    }

    mtd find(cursor: *Cursor, segment: Element) fail
    {
        try cursor.seek(segment.data)
        while not cursor.atEnd(segment.end)
        {
            let offset  = cursor.position
            let element = try cursor.readElement(segment.end)
            if element.id == ClusterId
            {
                break
            }

            .note(element, offset)
            try cursor.seek(element.end)
        }

        var next = 0_u64
        while next < .seekHeads.count
        {
            discard catch .readSeekHead(cursor, segment, .seekHeads[next])
            next += 1
        }
    }

    // Returns the identity of the segment, or nothing when it states none.
    mtd readSegmentUid(cursor: *Cursor)->[..] const u8 fail
    {
        try cursor.seek(.info.data)
        while cursor.position < .info.end
        {
            let element = try cursor.readElement(.info.end)
            if element.id == SegmentUidId
            {
                return cursor.bytes[element.data until element.end]
            }

            try cursor.seek(element.end)
        }

        return []
    }
}

private func readChapterDisplay(cursor: *Cursor, display: Element, chapter: *ChapterInfo) fail
{
    try cursor.seek(display.data)
    while cursor.position < display.end
    {
        let element = try cursor.readElement(display.end)
        switch element.id
        {
        case ChapterStringId: chapter.title = try readText(cursor, element)
        case ChapterLanguageId, ChapterLanguageIetfId: chapter.language = try readText(cursor, element)
        }

        try cursor.seek(element.end)
    }
}

// Reads one chapter and those nested in it.
//
// The fields of a chapter may follow its nested chapters, so its entry is reserved first. `segmentUid` is
// the identity of this file, which a chapter can name too.
private func readChapter(cursor: *Cursor, atom: Element, segmentUid: [..] const u8, edition, depth: u32, chapters: *Array!{ChapterInfo}) fail
{
    if depth >= MaxChapterDepth or chapters.count >= MaxChapters
    {
        fail UnsupportedFormatError{"Matroska chapters exceed the supported count or nesting"}
    }

    let index = chapters.count
    chapters.add(ChapterInfo{edition: edition, depth: depth, startSeconds: -1, endSeconds: -1, isEnabled: true})
    var hasDisplay: bool
    try cursor.seek(atom.data)
    while cursor.position < atom.end
    {
        let element = try cursor.readElement(atom.end)
        let chapter = ref chapters[index]
        switch element.id
        {
        case ChapterUidId:
            chapter.id = try cursor.readUnsigned(element)

        case ChapterTimeStartId:
            chapter.startSeconds = cast(f64, (try cursor.readUnsigned(element))) / 1_000_000_000.0

        case ChapterTimeEndId:
            chapter.endSeconds = cast(f64, (try cursor.readUnsigned(element))) / 1_000_000_000.0

        case ChapterFlagHiddenId:
            chapter.isHidden = (try cursor.readUnsigned(element)) != 0

        case ChapterFlagEnabledId:
            chapter.isEnabled = (try cursor.readUnsigned(element)) != 0

        case ChapterSegmentUidId:
            chapter.isElsewhere = not Slice.equals(cursor.bytes[element.data until element.end], segmentUid)

        case ChapterDisplayId where not hasDisplay:
            try readChapterDisplay(cursor, element, chapter)
            hasDisplay = true

        case ChapterAtomId:
            try readChapter(cursor, element, segmentUid, edition, depth + 1, chapters)
        }

        try cursor.seek(element.end)
    }

    if chapters[index].startSeconds < 0
    {
        fail InvalidFormatError{"Matroska chapter has no start time"}
    }

    // The chapters nested in one that plays another file are in that file too.
    if chapters[index].isElsewhere
    {
        for ref nested in chapters.toSlice()[index + 1 until chapters.count]
        {
            nested.isElsewhere = true
        }
    }
}

private func readChapters(cursor: *Cursor, list: Element, segmentUid: [..] const u8)->Array!{ChapterInfo} fail
{
    // The default edition, or the first one, comes first whatever its place in the file.
    var editions:   Array!{Element}
    var hasDefault: bool
    try cursor.seek(list.data)
    while cursor.position < list.end
    {
        let entry = try cursor.readElement(list.end)
        if entry.id == EditionEntryId
        {
            if editions.count >= MaxEditions
            {
                fail UnsupportedFormatError{"Matroska file has too many chapter editions"}
            }

            var isDefault: bool
            while cursor.position < entry.end
            {
                let element = try cursor.readElement(entry.end)
                if element.id == EditionFlagDefaultId
                {
                    isDefault = (try cursor.readUnsigned(element)) != 0
                }

                try cursor.seek(element.end)
            }

            if isDefault and not hasDefault
            {
                editions.insertAt(0, entry)
                hasDefault = true
            }
            else
            {
                editions.add(entry)
            }
        }

        try cursor.seek(entry.end)
    }

    var result: #returntype
    for entry, edition in editions
    {
        let first = result.count
        var isHidden, isOrdered: bool
        try cursor.seek(entry.data)
        while cursor.position < entry.end
        {
            let element = try cursor.readElement(entry.end)
            switch element.id
            {
            case EditionFlagHiddenId:  isHidden = (try cursor.readUnsigned(element)) != 0
            case EditionFlagOrderedId: isOrdered = (try cursor.readUnsigned(element)) != 0
            case ChapterAtomId:        try readChapter(cursor, element, segmentUid, cast(u32, edition), 0, ref result)
            }

            try cursor.seek(element.end)
        }

        for ref chapter in result.toSlice()[first until result.count]
        {
            chapter.isHidden  = chapter.isHidden or isHidden
            chapter.isOrdered = isOrdered
        }
    }

    return result
}

private func readAttachments(cursor: *Cursor, list: Element)->Array!{AttachmentInfo} fail
{
    var result: #returntype
    try cursor.seek(list.data)
    while cursor.position < list.end
    {
        let entry = try cursor.readElement(list.end)
        if entry.id == AttachedFileId
        {
            if result.count >= MaxAttachments
            {
                fail UnsupportedFormatError{"Matroska file has too many attachments"}
            }

            var attachment: AttachmentInfo
            while cursor.position < entry.end
            {
                let element = try cursor.readElement(entry.end)
                switch element.id
                {
                case FileUidId:
                    attachment.id = try cursor.readUnsigned(element)

                case FileNameId:
                    attachment.name = try readText(cursor, element)

                case FileMediaTypeId:
                    attachment.mediaType = try readText(cursor, element)

                case FileDescriptionId:
                    attachment.description = try readText(cursor, element)

                case FileDataId:
                    attachment.offset    = element.data
                    attachment.sizeBytes = element.end - element.data
                }

                try cursor.seek(element.end)
            }

            result.add(#move attachment)
        }

        try cursor.seek(entry.end)
    }

    return result
}

impl Layout
{
    // Describes every declared track, in file order.
    mtd const describeTracks()->Array!{TrackInfo}
    {
        var result: #returntype
        for ref track, index in .tracks where not .audioOnly or index != .selectedVideo
        {
            if index >= MaxDescribedTracks
            {
                break
            }

            with let info = result.emplaceInitAddress()
            {
                .id        = track.uid
                .codecId   = containerText(track.codecId.toSlice())
                .title     = containerText(track.name.toSlice())
                .language  = containerText(track.language.toSlice())
                .isDefault = track.isDefault
                .isForced  = track.isForced
                .setObstacle(track.obstacle())
                switch track.kind
                {
                case VideoTrackType:    .kind = .Picture
                case AudioTrackType:    .kind = .Sound
                case SubtitleTrackType: .kind = .Subtitle
                }
            }
        }

        return result
    }

    // Describes the tracks this layout selected, and the chapters and attachments of its segment.
    mtd describeContainer(bytes: [..] const u8)->ContainerInfo
    {
        var result: #returntype
        result.tracks = .describeTracks()
        for index in .audioTracks
        {
            result.soundTracks.add(cast(u32, index))
        }

        for index in .subtitleTracks
        {
            result.subtitleTracks.add(cast(u32, index))
        }

        for index in .pictureSubtitleTracks
        {
            result.pictureSubtitleTracks.add(cast(u32, index))
        }

        var cursor = .openCursor(bytes)
        var lists: ContainerLists
        discard catch lists.find(ref cursor, .segment)
        if not lists.chapters.id
        {
            lists.chapters = .lateChapters
        }

        if not lists.attachments.id
        {
            lists.attachments = .lateAttachments
        }

        if lists.chapters.id
        {
            let segmentUid = catch lists.readSegmentUid(ref cursor) orelse []
            result.chapters = catch readChapters(ref cursor, lists.chapters, segmentUid) orelse {}
            result.closeChapters(.durationTicks * cast(f64, .timestampScale) / 1_000_000_000.0)
        }

        if lists.attachments.id
        {
            result.attachments = catch readAttachments(ref cursor, lists.attachments) orelse {}
        }

        return result
    }
}

impl IContainerInfoDecoder for Decoder
{
    mtd const impl containerInfo()->*const ContainerInfo
    {
        let index = .fileIndex
        return index and Atomic.get(cast #unconst(*u32, ref index.hasLateLists)) ? ref index.lateContainer : ref .container
    }
}

impl IOrderedDecoder for Decoder
{
    mtd impl keepStoredOrder()
    {
        .storedOrder = true
    }
}

impl ITrackListDecoder for Decoder
{
    mtd impl readTracks(source: *ByteSource)->Array!{TrackInfo} fail
    {
        let region = try source.mapFile()
        var layout:  Layout
        var refusal: Swag.Error
        discard catch layout.parseMetadata(region.bytes(), readCues: false) into refusal

        // A file without anything to play is refused once all its tracks were read.
        if refusal.value() and not layout.hasTrackTable
        {
            fail refusal.value()
        }

        return layout.describeTracks()
    }
}
