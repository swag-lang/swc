//! Format: Movies of ISO Base Media files, MP4 and QuickTime.
//! Supported: Classic and fragmented files, a movie box before or after the media data, and files cut short.
//! Role: This file walks the top-level boxes for any set of tracks: the sound of this module, or the pictures, sound, and text of the video module. Its names are public for that module and left out of the documentation.
//
#global #[Swag.StrictSafety]
#global namespace Mp4
#global public

using Core, Core.Errors

private const MovieHeaderId = fourCc('m'_u32, 'v'_u32, 'h'_u32, 'd'_u32)

// What a movie says for all of its tracks.
#[Swag.NoDoc]
struct Movie
{
    public
    {
        fileTypeBox:      Box     // The first file-type box, or an empty one.
        isQuickTime:      bool
        trackIds:         Array!{u32}     // Every declared track, kept or not.
        fragmentDefaults: Array!{FragmentDefaults}
        hasMovie:         bool
        hasFragments:     bool
        lacksFragment:    bool     // The source ends inside a fragment, which is left out.
        movieTimescale:   u32
    }
}

// The tracks that a reader keeps of a movie.
#[Swag.NoDoc]
interface IMovieTracks
{
    // Reads the movie box, whose children end at `end`. What it says for all of the tracks goes to `movie`.
    mtd parseMovie(movie: *Movie, source: *ByteSource, end: u64) fail
        where ends me
        where ends movie.trackIds
        where ends movie.fragmentDefaults
        where ends source.window

    // Returns the track that keeps the samples of `trackId`, or null when the reader leaves it out.
    mtd findTrack(trackId: u32)->maybe *Track

    // Moves the samples that the movie box describes in front of those of its fragments.
    //
    // A writer can keep the first samples in classic tables and fragment only what follows.
    mtd startFragments(source: *ByteSource) fail
        where ends me
        where ends source.window

    // Returns whether complete fragments already hold something to play.
    mtd hasFragmentSamples()->bool

    // Leaves out the samples that a source cut short does not hold any more.
    mtd trimToSource(sourceSize: u64) fail
        where ends me
}

// Whether the box at the current position is media data that runs past the end of the source.
private func isCutMediaData(source: *ByteSource)->bool fail
{
    let start = source.position()
    defer catch source.seek(start) {}
    let compactSize = try source.readBigEndian!{u32}()
    if (try source.readBigEndian!{u32}()) != MediaDataId
    {
        return false
    }

    let size = compactSize == 1 and source.remaining() >= 8 ? try source.readBigEndian!{u64}() : cast(u64, compactSize)
    return size > source.size() - start
}

#[Swag.NoDoc]
impl Movie
{
    // Walks the top-level boxes. `tracks` reads the movie box, and receives the samples of the fragments.
    mtd parseBoxes(source: *ByteSource, tracks: IMovieTracks) fail
        where ends .trackIds
        where ends .fragmentDefaults
        where ends tracks
        where ends source.window
    {
        var pending:   Array!{FragmentTrackSamples}
        var hasPending  = false
        var mediaData: Box
        var interrupted = false
        while source.position() < source.size()
        {
            let start     = source.position()
            let remaining = source.size() - start
            if remaining < BoxHeaderSize
            {
                if not tracks.hasFragmentSamples()
                {
                    fail InvalidFormatError{"MP4 stream has a partial box header"}
                }

                interrupted = true
                break
            }

            // The writer patches `moof` when complete and declares `mdat` before its payload.
            // Its optional final `mfra` may also be cut. A partial final box cannot invalidate
            // fragments already indexed.
            if tracks.hasFragmentSamples()
            {
                let declared = try source.readBigEndian!{u32}()
                let kind     = try source.readBigEndian!{u32}()
                try source.seek(start)
                var incomplete = false
                if declared == 1 and
                   (kind == FragmentId or kind == MediaDataId or kind == FragmentRandomAccessId)
                {
                    incomplete = remaining < 16
                    if not incomplete
                    {
                        try source.seek(start + BoxHeaderSize)
                        incomplete = (try source.readBigEndian!{u64}()) > remaining
                    }

                    try source.seek(start)
                }
                else if declared >= BoxHeaderSize and
                        declared > remaining and
                        (kind == FragmentId or kind == MediaDataId or kind == FragmentRandomAccessId)
                {
                    incomplete = true
                }

                if (kind == FragmentId or kind == MediaDataId or kind == FragmentRandomAccessId) and
                   ((kind == FragmentId and not declared) or
                    incomplete)
                {
                    .lacksFragment = kind != FragmentRandomAccessId
                    interrupted    = true
                    break
                }
            }

            // A download that stopped, or a copy, can end inside the media data its tables describe.
            if .hasMovie and not .hasFragments and (try isCutMediaData(source))
            {
                try tracks.trimToSource(source.size())
                interrupted = true
                break
            }

            let box = try readBox(source, source.size())
            if hasPending and
               box.kind != MediaDataId and
               box.kind != ParsedFreeBoxId and
               box.kind != WideBoxId
            {
                fail InvalidFormatError{"MP4 movie fragment is not followed by media data"}
            }

            switch box.kind
            {
            case FileTypeId:
                try .parseFileType(source, box)

            case MovieId:
                .hasMovie = true
                try tracks.parseMovie(me, source, box.end)

            case FragmentId:
                if not .hasMovie or hasPending
                {
                    fail InvalidFormatError{"MP4 movie fragment is out of order"}
                }

                if not .hasFragments
                {
                    try tracks.startFragments(source)
                    .hasFragments = true
                }

                pending    = try .parseFragments(source, start, box.end, tracks)
                hasPending = pending.count != 0

                // QuickTime recordings describe the media data they have just written.
                if hasPending and mediaData.holds(pending[0].samples[0].offset)
                {
                    try .addFragments(ref pending, mediaData, tracks)
                    hasPending = false
                }

            case MediaDataId:
                if hasPending
                {
                    try .addFragments(ref pending, box, tracks)
                    hasPending = false
                }

                mediaData = box
            }

            try source.seek(box.end)
        }

        if hasPending and not tracks.hasFragmentSamples()
        {
            fail InvalidFormatError{"MP4 movie fragment has no complete media-data box"}
        }

        if not interrupted and not hasPending and source.position() != source.size()
        {
            fail InvalidFormatError{"MP4 stream has trailing bytes outside a box"}
        }

        if not .hasMovie
        {
            fail InvalidFormatError{"MP4 stream has no movie box"}
        }
    }

    // Keeps the place of the first file type, and tells QuickTime files from the others.
    mtd parseFileType(source: *ByteSource, box: Box) fail
        where ends source.window
    {
        if .fileTypeBox.kind
        {
            return
        }

        .fileTypeBox = box
        .isQuickTime = box.end - box.data >= #sizeof(u32) and (try source.readBigEndian!{u32}()) == QuickTimeBrandId
    }

    // Reads a child of the movie box that is not a track.
    mtd parseMovieBox(source: *ByteSource, box: Box) fail
        where ends .fragmentDefaults
        where ends source.window
    {
        if box.kind == FragmentDefaultsId
        {
            try .parseFragmentDefaults(source, box.end)
        }
        else if box.kind == MovieHeaderId
        {
            let version = try readFullBox(source)
            if version > 1
            {
                fail UnsupportedFormatError{"MP4 movie-header version is unsupported"}
            }

            let prefix = version == 1 ? 16_u64 : 8_u64
            if box.end - source.position() < prefix + 4
            {
                fail InvalidFormatError{"MP4 movie header has no timescale"}
            }

            try source.skip(prefix)
            .movieTimescale = try source.readBigEndian!{u32}()
        }
    }
}
