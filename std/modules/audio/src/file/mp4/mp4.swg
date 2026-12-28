//! Format: MP4 sound files, `.m4a` and `.m4b`.
//! Supported: The first enabled sound track that this module decodes, in classic and fragmented files, with edit lists or the priming of an `iTunSMPB` tag, and files cut short.
//! Not supported: Choosing another track, chapters, other tags, protected sound, and writing. The video module reads every track of a file.
//! Role: This file indexes the packets of one sound track for [[Audio.SoundFile.load]].
//
#global #[Swag.StrictSafety]
#global namespace Mp4
#global internal

using Core, Core.Errors

private const UserDataId = fourCc('u'_u32, 'd'_u32, 't'_u32, 'a'_u32)

// The brands that sound files start with. Any other can belong to a film.
private const SoundBrands: [2] string = ["M4A ", "M4B "]

// Reports whether the first bytes of a file say that it is an MP4 file of sound.
func matchesFileHeader(bytes: [..] const u8)->bool
{
    return bytes.count >= 12 and
           cast(string, bytes[4 until 8]) == "ftyp" and
           Slice.contains(SoundBrands, cast(string, bytes[8 until 12]))
}

// The sound tracks of a movie.
private struct SoundMovie
{
    tracks:      Array!{Track}
    gapless:     GaplessTag
    unsupported: u32     // Name of the first sound that this module does not decode.
}

impl IMovieTracks for SoundMovie
{
    mtd impl parseMovie(movie: *Movie, source: *ByteSource, end: u64) fail
        where ends movie.trackIds
        where ends .tracks
        where ends source.window
        where ends movie.fragmentDefaults
    {
        while source.position() + BoxHeaderSize <= end
        {
            let box = try readBox(source, end)
            if box.kind == TrackId
            {
                var track: Track
                track.hasSignedOffsets = movie.isQuickTime
                try readTrackBoxes(source, TrackId, box.end, ref track)
                try track.completeTables(source.size())
                movie.trackIds.add(track.id)
                if track.handler == AudioHandlerId and track.hasDescription
                {
                    if not track.isDecodedSound()
                    {
                        .unsupported = .unsupported ? .unsupported : track.codec
                    }
                    else if track.hasTooManySamples
                    {
                        fail UnsupportedFormatError{"MP4 sample count exceeds the supported range"}
                    }
                    else
                    {
                        .tracks.add(#move track)
                    }
                }
            }
            else if box.kind == UserDataId
            {
                .gapless = catch readGaplessTag(source, box.end) orelse {}
            }
            else
            {
                try movie.parseMovieBox(source, box)
            }

            try source.seek(box.end)
        }
    }

    mtd impl findTrack(trackId: u32)->maybe *Track
    {
        for ref track in .tracks where track.id == trackId
        {
            return track
        }

        return null
    }

    mtd impl startFragments(source: *ByteSource) fail
        where ends .tracks
    {
        for ref track in .tracks
        {
            try track.moveSamplesToFragments(source)
        }
    }

    mtd impl hasFragmentSamples()->bool
    {
        for ref track in .tracks where track.fragments.count
        {
            return true
        }

        return false
    }

    mtd impl trimToSource(sourceSize: u64) fail
        where ends .tracks
    {
        for ref track in .tracks
        {
            try track.trimToSource(sourceSize)
        }
    }
}

private impl SoundMovie
{
    // Returns the track to play, or fails with the reason there is none.
    mtd selectTrack()->*Track fail
    {
        var selected: maybe *Track
        for ref track in .tracks where not track.sizes.isEmpty()
        {
            if not selected or (track.isEnabled and not selected.isEnabled)
            {
                selected = track
            }
        }

        if selected
        {
            return selected
        }

        if .unsupported and .tracks.isEmpty()
        {
            fail UnsupportedFormatError{Errors.mkString(Format.toString("audio decoder does not support MP4 codec '%'", describeId(.unsupported)))}
        }

        fail InvalidFormatError{"MP4 file has no sound track with samples"}
    }
}

func openFile(path: string)->SoundFile fail
{
    var source = try ByteSource.openFile(path)
    var movie:  Movie
    var sounds: SoundMovie
    try movie.parseBoxes(ref source, ref sounds)

    // Alone, a sound starts with its first sample wherever the edit list places it.
    let track = try sounds.selectTrack()
    var {isOpen, sound} = try track.openSound(ref source, movie.movieTimescale, 0, sounds.gapless)
    if not isOpen
    {
        fail InvalidFormatError{"MP4 edit list leaves out every sample of the sound"}
    }

    sound.timelineStart = 0
    sound.incomplete    = sound.incomplete or movie.lacksFragment
    return sound
}
