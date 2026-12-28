//! Format: Movie fragments of ISO Base Media files.
//! Supported: Fragments of several tracks, shared sample defaults, 32- and 64-bit decode times, and fragments that state no time.
//! Not supported: Fragments that use a sample entry other than the first one.
//! Role: This file reads the samples that a movie fragment adds to its tracks. Its names are public for the video module and left out of the documentation.
//
#global #[Swag.StrictSafety]
#global namespace Mp4
#global public

using Core, Core.Errors

// One complete sample described by a movie fragment.
#[Swag.NoDoc]
struct FragmentSample
{
    public
    {
        offset:           u64
        size:             u32
        decodeTime:       u64
        presentationTime: s64
        duration:         u32
        isKeyFrame:       bool
    }
}

#[Swag.NoDoc]
impl FragmentSample
{
    mtd const endTime()->u64 => .decodeTime + .duration
}

// The samples a movie fragment adds to one track.
#[Swag.NoDoc]
struct FragmentTrackSamples
{
    public
    {
        trackId: u32
        samples: Array!{FragmentSample}
    }
}

#[Swag.NoDoc]
impl FragmentTrackSamples
{
    // Fails on a sample without bytes or duration, which only text may have.
    mtd const checkMediaSamples() fail
    {
        for sample in .samples where not sample.size or not sample.duration
        {
            fail InvalidFormatError{"MP4 fragment sample size or duration is invalid"}
        }
    }
}

// What the samples of a fragmented track share unless their fragment or run says otherwise.
#[Swag.NoDoc]
struct FragmentDefaults
{
    public
    {
        trackId:  u32
        duration: u32
        size:     u32
        flags:    u32
    }
}

// Tracks keep the first of their sample descriptions, which fragments number from one.
private func checkFragmentDescription(index: u32) fail
{
    if index != 1
    {
        fail UnsupportedFormatError{"MP4 fragment uses another sample description than the first one"}
    }
}

// Appends the samples of one track run, and leaves `offset` and `decodeTime` at its end.
private func readFragmentRun(source: *ByteSource, end: u64, shared: *const FragmentDefaults, base: u64, offset, decodeTime: *u64, samples: *Array!{FragmentSample}, hasSignedOffsets: bool) fail
{
    const HasDataOffset  = 0x0001_u32
    const HasFirstFlags  = 0x0004_u32
    const HasDuration    = 0x0100_u32
    const HasSize        = 0x0200_u32
    const HasFlags       = 0x0400_u32
    const HasComposition = 0x0800_u32
    const NonSyncSample  = 0x0001_0000_u32
    const MaxSamples     = 65_536_u64
    if end - source.position() < 8
    {
        fail InvalidFormatError{"MP4 fragment run is incomplete"}
    }

    let header  = try source.readBigEndian!{u32}()
    let version = header >> 24
    let fields  = header & 0x00FF_FFFF
    if version > 1 or fields & ~(HasDataOffset | HasFirstFlags | HasDuration | HasSize | HasFlags | HasComposition) != 0
    {
        fail UnsupportedFormatError{"MP4 fragment sample fields are unsupported"}
    }

    let count = try source.readBigEndian!{u32}()
    if not count or samples.count + count > MaxSamples
    {
        fail UnsupportedFormatError{"MP4 fragment sample count is outside the supported range"}
    }

    let leading   = Swag.countOnes(fields & (HasDataOffset | HasFirstFlags))
    let perSample = Swag.countOnes(fields & (HasDuration | HasSize | HasFlags | HasComposition))
    if (cast(u64, count) * perSample + leading) * 4 > end - source.position()
    {
        fail InvalidFormatError{"MP4 fragment run has incomplete samples"}
    }

    if fields & HasDataOffset
    {
        let displacement = cast #bit(s32, try source.readBigEndian!{u32}())
        if displacement < 0 or cast(u64, displacement) > Swag.U64.Max - base
        {
            fail InvalidFormatError{"MP4 fragment sample offset is invalid"}
        }

        deref offset = base + cast(u64, displacement)
    }

    let firstFlags = fields & HasFirstFlags ? try source.readBigEndian!{u32}() : shared.flags
    samples.reserve(samples.count + count)
    for index in count
    {
        let duration = fields & HasDuration ? try source.readBigEndian!{u32}() : shared.duration
        let size     = fields & HasSize ? try source.readBigEndian!{u32}() : shared.size
        let flags    = fields & HasFlags ? try source.readBigEndian!{u32}() : (index ? shared.flags : firstFlags)
        let stored   = fields & HasComposition ? try source.readBigEndian!{u32}() : 0_u32
        if size > Swag.U64.Max - deref offset
        {
            fail InvalidFormatError{"MP4 fragment sample size or duration is invalid"}
        }

        if deref decodeTime > cast(u64, Swag.S64.Max)
        {
            fail UnsupportedFormatError{"MP4 fragment decode time exceeds the supported range"}
        }

        // Version 0 makes composition offsets unsigned, except in QuickTime files.
        let composition = version or hasSignedOffsets ? cast(s64, cast #bit(s32, stored)) : cast(s64, stored)
        let decode      = cast(s64, deref decodeTime)
        if (composition < 0 and -composition > decode) or
           (composition > 0 and decode > Swag.S64.Max - composition)
        {
            fail InvalidFormatError{"MP4 fragment presentation time is outside the supported range"}
        }

        samples.add({deref offset, size, deref decodeTime, decode + composition, duration, (flags & NonSyncSample) == 0})
        deref offset     += size
        deref decodeTime += duration
    }
}

#[Swag.NoDoc]
impl Movie
{
    // Reads the sample defaults the movie declares for each of its fragmented tracks.
    mtd parseFragmentDefaults(source: *ByteSource, end: u64) fail
        where ends .fragmentDefaults
        where ends source.window
    {
        while source.position() + BoxHeaderSize <= end
        {
            let box = try readBox(source, end)
            if box.kind == TrackDefaultsId
            {
                const DefaultsSize = 24_u64
                if box.end - source.position() < DefaultsSize
                {
                    fail InvalidFormatError{"MP4 fragment track defaults are truncated"}
                }

                discard try readFullBox(source)
                let trackId = try source.readBigEndian!{u32}()
                try checkFragmentDescription(try source.readBigEndian!{u32}())
                .fragmentDefaults.add({trackId, try source.readBigEndian!{u32}(), try source.readBigEndian!{u32}(), try source.readBigEndian!{u32}()})
            }

            try source.seek(box.end)
        }
    }

    // Reads the samples of the only track of a movie fragment.
    mtd parseFragment(source: *ByteSource, start, end: u64, tracks: IMovieTracks)->FragmentTrackSamples fail
        where ends source.window
    {
        var parts = try .parseFragments(source, start, end, tracks)
        if parts.count > 1
        {
            fail UnsupportedFormatError{"MP4 packet reading supports one track per movie fragment"}
        }

        if parts.isEmpty()
        {
            fail InvalidFormatError{"MP4 movie fragment lacks a complete track run"}
        }

        try parts[0].checkMediaSamples()
        return #move parts[0]
    }

    // Reads the samples a movie fragment adds to its tracks. A track it leaves empty is left out.
    mtd parseFragments(source: *ByteSource, start, end: u64, tracks: IMovieTracks)->Array!{FragmentTrackSamples} fail
        where ends source.window
    {
        var result: #returntype
        var found = false

        // A track that names no data origin is counted from the end of the track before it.
        var origin = start
        while source.position() + BoxHeaderSize <= end
        {
            let box = try readBox(source, end)
            if box.kind == FragmentTrackId
            {
                var fragment = try .parseFragmentTrack(source, start, box.end, ref origin, tracks)
                found = true
                if fragment.samples.count
                {
                    result.add(#move fragment)
                }
            }

            try source.seek(box.end)
        }

        if source.position() != end
        {
            fail InvalidFormatError{"MP4 movie fragment ends with a partial box"}
        }

        if not found
        {
            fail InvalidFormatError{"MP4 movie fragment has no track run"}
        }

        return result
    }

    // Reads the runs of one track, and moves `origin` past the last of them.
    mtd parseFragmentTrack(source: *ByteSource, start, end: u64, origin: *u64, tracks: IMovieTracks)->FragmentTrackSamples fail
        where ends source.window
    {
        var hasHeader = false
        var hasTime   = false
        var result:     #returntype
        var shared:     FragmentDefaults
        var decodeTime: u64

        // Data offsets count from here. A run without one follows the run before it.
        var base   = deref origin
        var offset = base
        while source.position() + BoxHeaderSize <= end
        {
            let box = try readBox(source, end)
            switch box.kind
            {
            case FragmentTrackHeaderId:
                if hasHeader
                {
                    fail InvalidFormatError{"MP4 fragment track header is incomplete or repeated"}
                }

                shared    = try .readFragmentHeader(source, start, box.end, ref base)
                offset    = base
                hasHeader = true

            case FragmentDecodeTimeId:
                if hasTime or box.end - source.position() < 8
                {
                    fail InvalidFormatError{"MP4 fragment decode time is incomplete or repeated"}
                }

                let version = try readFullBox(source)
                if version > 1
                {
                    fail UnsupportedFormatError{"MP4 fragment decode-time version is unsupported"}
                }

                if version == 1 and box.end - source.position() < 8
                {
                    fail InvalidFormatError{"MP4 fragment decode time is incomplete or repeated"}
                }

                decodeTime = version == 1 ? try source.readBigEndian!{u64}() : cast(u64, try source.readBigEndian!{u32}())
                hasTime    = true

            case FragmentRunId:
                if not hasHeader
                {
                    fail InvalidFormatError{"MP4 movie fragment lacks a complete track run"}
                }

                // Without a time of its own, a fragment follows the samples its track already has.
                if not hasTime
                {
                    let track = tracks.findTrack(shared.trackId)
                    decodeTime = track and track.fragments.count ? track.fragments.back().endTime() : 0
                    hasTime    = true
                }

                try readFragmentRun(source, box.end, ref shared, base, ref offset, ref decodeTime, ref result.samples, .isQuickTime)
            }

            try source.seek(box.end)
        }

        if source.position() != end
        {
            fail InvalidFormatError{"MP4 track fragment ends with a partial box"}
        }

        if not hasHeader
        {
            fail InvalidFormatError{"MP4 movie fragment lacks a complete track run"}
        }

        deref origin   = offset
        result.trackId = shared.trackId
        return result
    }

    // Reads which track a fragment extends and what its samples share. An explicit data origin replaces `base`.
    mtd readFragmentHeader(source: *ByteSource, start, end: u64, base: *u64)->FragmentDefaults fail
        where ends source.window
    {
        const HasDataOrigin         = 0x01_u32
        const HasDescription        = 0x02_u32
        const HasDuration           = 0x08_u32
        const HasSize               = 0x10_u32
        const HasFlags              = 0x20_u32
        const IsEmpty               = 0x0001_0000_u32
        const StartsAtMovieFragment = 0x0002_0000_u32
        if end - source.position() < 8
        {
            fail InvalidFormatError{"MP4 fragment track header is incomplete or repeated"}
        }

        let header = try source.readBigEndian!{u32}()
        let track  = try source.readBigEndian!{u32}()
        if not track or
           header & ~(HasDataOrigin |
                      HasDescription |
                      HasDuration |
                      HasSize |
                      HasFlags |
                      IsEmpty |
                      StartsAtMovieFragment) != 0
        {
            fail UnsupportedFormatError{"MP4 fragment track header is unsupported"}
        }

        let fields = Swag.countOnes(header & (HasDescription | HasDuration | HasSize | HasFlags)) + (header & HasDataOrigin ? 2_u32 : 0)
        if end - source.position() < cast(u64, fields) * 4
        {
            fail InvalidFormatError{"MP4 fragment track header is incomplete or repeated"}
        }

        var result = FragmentDefaults{trackId: track}
        for defaults in .fragmentDefaults where defaults.trackId == track
        {
            result = defaults
        }

        if header & StartsAtMovieFragment
        {
            deref base = start
        }

        if header & HasDataOrigin
        {
            deref base = try source.readBigEndian!{u64}()
        }

        if header & HasDescription
        {
            try checkFragmentDescription(try source.readBigEndian!{u32}())
        }

        if header & HasDuration
        {
            result.duration = try source.readBigEndian!{u32}()
        }

        if header & HasSize
        {
            result.size = try source.readBigEndian!{u32}()
        }

        if header & HasFlags
        {
            result.flags = try source.readBigEndian!{u32}()
        }

        return result
    }

    mtd validateFragmentSample(sample: FragmentSample, box: Box) fail
    {
        if sample.offset < box.data or
           sample.offset > box.end or
           sample.size > box.end - sample.offset
        {
            fail InvalidFormatError{"MP4 fragment sample runs outside its media-data box"}
        }
    }

    // Takes the samples of one movie fragment, all stored in `mediaData`.
    mtd addFragments(fragments: *Array!{FragmentTrackSamples}, mediaData: Box, tracks: IMovieTracks) fail
        where ends fragments
        where ends tracks
    {
        for ref fragment in deref fragments
        {
            try .addFragment(fragment, mediaData, tracks)
        }

        fragments.clear()
    }

    mtd addFragment(fragment: *const FragmentTrackSamples, mediaData: Box, tracks: IMovieTracks) fail
        where ends tracks
    {
        for sample in fragment.samples
        {
            try .validateFragmentSample(sample, mediaData)
        }

        let track = tracks.findTrack(fragment.trackId)
        if not track
        {
            if not Slice.contains(.trackIds.toSlice(), fragment.trackId)
            {
                fail UnsupportedFormatError{"MP4 fragment refers to an unsupported track"}
            }

            return
        }

        if not track.hasEmptySamples
        {
            try fragment.checkMediaSamples()
        }

        if track.hasPictures and track.fragments.isEmpty() and not fragment.samples[0].isKeyFrame
        {
            fail InvalidFormatError{"MP4 fragmented video must start with a key frame"}
        }

        // A recorder can cut a fragment short and write its end again in the next one, which then
        // replaces the pictures from its own start.
        if track.hasPictures and fragment.samples[0].isKeyFrame
        {
            track.dropFragmentSamplesFrom(fragment.samples[0].decodeTime)
        }

        for sample in fragment.samples
        {
            if track.fragments.count and sample.decodeTime < track.fragments.back().endTime()
            {
                // Sound and text that go back repeat what the track already holds.
                if sample.decodeTime <= track.fragments.back().decodeTime
                {
                    if track.hasPictures
                    {
                        fail InvalidFormatError{"MP4 fragment decode times overlap"}
                    }

                    continue
                }
            }

            try track.addFragmentSample(sample)
        }
    }
}
