#global #[Swag.StrictSafety]
//! Format: Matroska sound files, `.mka`.
//! Supported: The first enabled sound track, a default one before the others, with codec delay, discard padding, silence in gaps, clusters of unknown size, and files cut short.
//! Not supported: Choosing another track, chapters, attachments, tags, and writing. The video module reads every track of a file that holds pictures.
//! Role: This file indexes the packets of one sound track for [[Audio.SoundFile.load]].
//
#global namespace Matroska
#global internal

using Core, Core.Errors

private const VideoTrackType = 1_u64

private func readTracks(cursor: *Cursor, tracks: Element)->Array!{Track} fail
{
    var result: #returntype
    try cursor.seek(tracks.data)
    while cursor.position < tracks.end
    {
        let element = try cursor.readElement(tracks.end)
        if element.id == TrackEntryId
        {
            var track: Track
            try track.read(cursor, element)
            result.add(#move track)
        }

        try cursor.seek(element.end)
    }

    return result
}

// Reports whether the first bytes of a file describe a playable sound and no picture track.
func matchesFileHeader(bytes: [..] const u8)->bool
{
    func holdsSoundOnly(head: [..] const u8)->bool fail
    {
        var segment: Segment
        var container = try segment.openContainer(head, prefix: true)
        let cursor    = ref container.cursor
        let end       = container.segment.end
        while not cursor.atEnd(end)
        {
            let element = try cursor.readElement(end)
            if element.isUnknown
            {
                return false
            }

            if element.id == TracksId
            {
                var hasSound: bool
                for track in try readTracks(cursor, element)
                {
                    if track.kind == VideoTrackType
                    {
                        return false
                    }

                    hasSound = hasSound or track.isPlayableAudio()
                }

                return hasSound
            }

            try cursor.seek(element.end)
        }

        return false
    }

    return catch holdsSoundOnly(bytes) orelse false
}

// Adds the blocks of one track to its packet index.
private struct SoundIndexer
{
    segment: Segment     // Its own, for the lace sizes of the block being added.
    track:   Track       // The selected track, which the walk fills.
}

private impl IBlockSink for SoundIndexer
{
    mtd impl wantsMore()->bool => true

    mtd impl takeBlock(cursor: *Cursor, block: Block) fail
        where ends me
        where me apart from cursor
    {
        var read = block
        try Segment.readBlockHeader(cursor, ref read)
        if read.trackNumber == .track.number
        {
            let payload = try .segment.parseLaces(cursor, read)
            let time    = try .segment.timestampNanoseconds(read.clusterTimestamp, read.relative)
            try .track.addSoundBlock(cursor.bytes, payload, .segment.laceSizes.toSlice(), time, read.discardPadding)
        }
    }

    mtd impl hasEnough()->bool => false
}

// Returns the track to play, or fails with the reason there is none.
private func selectTrack(tracks: *Array!{Track})->*Track fail
{
    var selected:    maybe *Track
    var unsupported: string = ""
    for ref track in tracks where track.kind == AudioTrackType and track.isEnabled
    {
        if not track.isPlayableAudio()
        {
            unsupported = unsupported.count ? unsupported : track.codecId.toString()
        }
        else if not selected or (track.isDefault and not selected.isDefault)
        {
            selected = track
        }
    }

    if selected
    {
        return selected
    }

    if unsupported.count
    {
        fail UnsupportedFormatError{Errors.mkString(Format.toString("audio decoder does not support Matroska codec '%'", unsupported))}
    }

    fail InvalidFormatError{"Matroska file has no sound track"}
}

func openFile(path: string)->SoundFile fail
{
    var source    = try ByteSource.openFile(path)
    let region    = try source.mapFile()
    let bytes     = region.bytes()
    var segment: Segment
    var container = try segment.openContainer(bytes)
    let cursor    = ref container.cursor

    // Tracks may legally follow the clusters they describe.
    var tracks:    Array!{Track}
    var clusters:  Array!{Element}
    var hasTracks: bool
    try cursor.seek(container.segment.data)
    while not cursor.atEnd(container.segment.end)
    {
        let element = try segment.readSegmentElement(cursor, container.segment)
        switch element.id
        {
        case InfoId:
            try segment.parseInfo(cursor, element)

        case TracksId where not hasTracks:
            tracks    = try readTracks(cursor, element)
            hasTracks = true

        case ClusterId:
            clusters.add(element)
        }

        try cursor.seek(element.end)
    }

    let track   = try selectTrack(ref tracks)
    var indexer: SoundIndexer
    indexer.segment.segment        = segment.segment
    indexer.segment.timestampScale = segment.timestampScale
    indexer.segment.durationTicks  = segment.durationTicks
    indexer.segment.isCut          = segment.isCut
    indexer.track                  = #move deref track
    for cluster in clusters
    {
        discard try segment.readCluster(cursor, cluster, ref indexer)
    }

    if indexer.track.audioPackets.isEmpty()
    {
        fail InvalidFormatError{"Matroska sound track has no blocks"}
    }

    // Alone, a sound starts at its first sample wherever the segment places it.
    var result = try indexer.track.openSound(path, bytes, Math.max(indexer.track.audioStart, 0))
    result.incomplete = cursor.endsEarly
    return result
}
