//! Format: MPEG program streams, and MPEG-1 and MPEG-2 video elementary streams.
//! Supported: MPEG-1 and MPEG-2 pictures of 4:2:0 and 4:2:2 sampling from the first video stream, with their closed captions, the subpictures of DVD video without their palette, and the linear PCM of DVD video, AC-3, DTS Core, MPEG Layer II and III, and ADTS AAC sound beside it, across clock breaks and joined programs.
//! Not supported: Other picture codecs, MPEG Layer I sound, the palette that a disc keeps in another file, scrambled packets, and DVD navigation.
//! Role: This file owns opening, seeking and media dispatch for both forms of the stream.
//
#global namespace MpegPs
#global internal

using Core, Core.Errors, Pixel, Audio

// How far before the end of a file to look for the time of its last pictures.
private const TailSearchBytes = 4 * 1024 * 1024_u64

// How often the pass over a file looks whether it is still wanted.
private const CancelCheckPackets = 4096_u32

// A program stream or a bare video stream, or the beginning of one.
//
// Neither form has an index. Building this one walks the start codes once and keeps the
// position and the time of every picture and sound frame; payloads stay in the file.
#[Swag.NoCopy]
struct StreamIndex
{
    video:     Mpeg2.Mpeg2Stream
    layouts:   Array!{StreamLayout}     // One for each elementary stream, in order of appearance.
    pictures:  ByteSource     // Presents the video stream of a program.
    sounds:    Array!{SoundFile}
    captions:  Array!{Subtitle.Track}            // Closed captions of the pictures.
    subtitles: Array!{Subtitle.PictureTrack}     // They read the file through `layouts`, which stays in place.
    isProgram: bool
    start:     s64     // Presentation time of the first picture, in nanoseconds.
    end:       s64     // When the last picture leaves the screen.
    info:      StreamInfo
}

impl StreamIndex
{
    mtd build(source: *ByteSource, isPrefix: bool, options: IndexOptions, cancel: maybe *u32) fail
    {
        .isProgram = try .beginsWithPack(source)
        var marks: [..] const Mpeg2.TimeMark = []
        if .isProgram
        {
            try .readProgram(source, cancel)
            let video = .videoLayout()
            if not video
            {
                fail UnsupportedFormatError{"MPEG program stream has no video stream"}
            }

            video.cancel = cancel
            .pictures    = try source.openLayout(video, .ReadWrite | .Delete)
            marks        = video.marks.toSlice()
        }

        var index: Mpeg2.PictureIndex
        index.isCaptioned = not options.pictureOnly
        try index.read(.pictureSource(source))
        if isPrefix and not index.keepWholeGroups()
        {
            fail InvalidFormatError{"MPEG video stream prefix holds no whole group of pictures"}
        }

        index.schedule(marks)
        .start = index.start
        .end   = index.end
        let rate = index.averageRate()
        .captions = index.captions.decode(index.displaySeconds().toSlice(), .endInSeconds())
        try .video.open(index.setup.toSlice(), #move index.frames)

        // A sound track reopens the file by its path, which a stream in memory does not have.
        if .isProgram and not options.pictureOnly and source.path().count
        {
            .openSounds(source, index.shifts.toSlice())
        }

        if .isProgram and not options.pictureOnly
        {
            .openSubtitles(source, index.shifts.toSlice())
        }

        for ref layout in .layouts
        {
            layout.cancel = null
        }

        let display = pictureDisplaySize(.video.width, .video.height, .video.sampleAspectWidth, .video.sampleAspectHeight)
        .info = {
            width: .video.width,
            height: .video.height,
            displayWidth: display.width,
            displayHeight: display.height,
            sampleAspectWidth: .video.sampleAspectWidth,
            sampleAspectHeight: .video.sampleAspectHeight,
            codecName: Mpeg2.codecName(index.sequence.isMpeg1),
            frameRate: rate,
            frameCount: .video.frames.count}
    }

    // Whether the first start code opens a pack.
    mtd beginsWithPack(source: *ByteSource)->bool fail
    {
        const HeadBytes = 64 * 1024_u64
        let head  = try source.peek(Math.min(source.size(), HeadBytes))
        let bytes = head[until Math.min(head.count, HeadBytes)]
        let at    = Mpeg2.nextStartCode(bytes, 0)
        return at < bytes.count and bytes[at + 3] == CodePack
    }

    // Sorts the packets of the program into its streams. Those that start past `limit` are left out.
    mtd readProgram(source: *ByteSource, cancel: maybe *u32, limit = Swag.U64.Max) fail
    {
        var slots:  [256] u32
        var reader: PacketReader
        var packet: Packet
        var count = 0_u32
        while source.position() < limit and try reader.next(source, ref packet)
        {
            count += 1
            if count % CancelCheckPackets == 0
            {
                try checkCancelled(cancel)
            }

            let slot = ref slots[packet.streamId]
            if not deref slot
            {
                .layouts.add({streamId: packet.streamId})
                deref slot = cast(u32, .layouts.count)
            }

            .layouts[(deref slot) - 1].append(packet)
        }
    }

    mtd videoLayout()->maybe *StreamLayout
    {
        for ref layout in .layouts where layout.streamId >= CodeFirstVideo and layout.streamId <= CodeLastVideo
        {
            return layout
        }

        return null
    }

    // Opens every sound stream the audio module decodes. The others stay out of the track list.
    private mtd openSounds(source: *ByteSource, shifts: [..] const s64)
    {
        for ref layout in .layouts where layout.streamId < CodeFirstVideo
        {
            var sound: SoundIndex
            var stream  = catch source.openLayout(layout, .ReadWrite | .Delete) orelse {}
            let isSound = catch sound.build(ref stream, layout, shifts) orelse false
            if not isSound
            {
                continue
            }

            var track: Swag.Error
            var file = catch sound.open(source.path(), layout, .start) into track orelse {}
            if not track.value()
            {
                .sounds.add(#move file)
            }
        }
    }

    // Lists the units of every stream of subpictures.
    private mtd openSubtitles(source: *ByteSource, shifts: [..] const s64)
    {
        for ref layout in .layouts where (layout.streamId & 0xE0) == SubstreamPicture
        {
            var track: Subtitle.PictureTrack
            track.format = .VobSub
            track.path   = source.path()
            track.layout = layout
            track.setup.add(cast([..] const u8, Format.toString("size: %x%", .video.width, .video.height).toString()))
            catch .readUnits(source, layout, shifts, ref track)
            track.closeCues()
            if track.cueCount()
            {
                .subtitles.add(#move track)
            }
        }
    }

    // Adds the units of one stream, each of which starts in a packet that states its time.
    private mtd const readUnits(source: *ByteSource, layout: *StreamLayout, shifts: [..] const s64, track: *Subtitle.PictureTrack) fail
    {
        const SizeBytes = 2_u64
        var stream = try source.openLayout(layout, .ReadWrite | .Delete)
        var unit: Array!{u8}
        for mark in layout.marks where mark.offset + SizeBytes <= layout.count
        {
            try stream.seek(mark.offset)
            let head    = try stream.peek(SizeBytes)
            let size    = cast(u64, Math.make16(head[0], head[1]))
            let isKnown = mark.epoch < shifts.count and shifts[mark.epoch] != NoDisplaySampleTime
            if size <= SizeBytes or size > layout.count - mark.offset or not isKnown
            {
                continue
            }

            unit.resize(size)
            try stream.readExact(unit.toSlice())
            let time = cast(f64, mark.time + shifts[mark.epoch] - .start) / cast(f64, Mpeg2.TimesPerSecond)
            discard track.addPacket(unit.toSlice(), mark.offset, size, time, 0)
        }
    }

    // Returns what the pictures are read from, given the stored bytes.
    mtd pictureSource(source: *ByteSource)->*ByteSource => .isProgram ? ref .pictures : source

    // Returns when the last pictures of `source` end, from the last time a program states for
    // them, or zero for a bare stream, which states none.
    mtd estimateEnd(source: *ByteSource)->f64 fail
    {
        let video = .videoLayout()
        if not .isProgram or not video
        {
            return 0
        }

        try source.seek(source.size() - Math.min(source.size(), TailSearchBytes))
        var reader: PacketReader
        var packet: Packet
        var last = 0_s64
        while try reader.next(source, ref packet)
        {
            if packet.streamId == video.streamId and packet.hasTime
            {
                last = packet.time
            }
        }

        let period = 1 / .info.frameRate.framesPerSecond()
        return cast(f64, last) / cast(f64, ClockRate) - cast(f64, .start) / cast(f64, Mpeg2.TimesPerSecond) + period
    }

    // A program without pictures is indexed whole at once.
    mtd const holdsSoundAlone()->bool => false

    mtd const endInSeconds()->f64            => cast(f64, .end - .start) / cast(f64, Mpeg2.TimesPerSecond)
    mtd const syncRankAt(rank: u64)->u64     => .video.IPictureTrack.syncRankAt(rank)
    mtd const frameTimestamp(rank: u64)->f64 => cast(f64, .video.IPictureTrack.presentationTimeAtRank(rank) - .start) / cast(f64, Mpeg2.TimesPerSecond)

    mtd const frameAtTime(seconds: f64)->u64
    {
        let count = .video.frames.count
        let time  = seconds * cast(f64, Mpeg2.TimesPerSecond) + cast(f64, .start)
        if not (seconds >= 0)
        {
            return 0
        }

        if time >= cast(f64, .end)
        {
            return count
        }

        var low  = 0_u64
        var high = count
        while low < high
        {
            let middle = low + (high - low) / 2
            if cast(f64, .video.IPictureTrack.presentationTimeAtRank(middle)) <= time
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low ? low - 1 : 0
    }
}

// Reads a program stream, or the bare video stream some files of the same extensions hold. The
// pictures of a long file are available before all of it has been read.
#[Swag.NoCopy, Swag.ReflectPublic]
struct Decoder
{
    options: IndexOptions
    index:   ProgressiveIndex!{StreamIndex}
}

impl IDecoder for Decoder
{
    mtd impl format()->StreamFormat => {"MPEG-1/2 program or video stream", ".mpg;.mpeg;.vob;.m2p;.m2v;.m1v;.mpv"}

    mtd impl open(source: *ByteSource)->StreamInfo fail
    {
        try .index.open(source, .options)
        return .index.streamInfo()
    }

    mtd impl seekFrame(_: *ByteSource, index: u64) fail
    {
        let stream = try .index.select(index)
        stream.video.IPictureTrack.seekTo(index)
    }

    mtd impl decodeFrame(source: *ByteSource, target: *Image) fail
    {
        let stream = .index.decoding()
        try stream.video.IPictureDecoder.decodeNext(stream.pictureSource(source), target)
    }

    mtd impl syncFrameAt(index: u64)->u64 => .index.syncRankAt(index)
}

impl IDeferredDecoder for Decoder
{
    mtd impl frameCount()->u64        => .index.frameCount()
    mtd impl frameRate()->FrameRate   => .index.frameRate()
    mtd impl durationInSeconds()->f64 => .index.durationInSeconds()
    mtd impl isIndexing()->bool       => .index.isGrowing()
    mtd impl requestCancel() { .index.requestCancel() }
}

impl IPlanarDecoder for Decoder
{
    mtd impl hasPlanarFrames()->bool => true

    mtd impl decodeFramePlanes(source: *ByteSource, target: *PlanarFrame) fail
    {
        let stream = .index.decoding()
        try stream.video.IPictureDecoder.decodeNextPlanes(stream.pictureSource(source), target)
    }
}

impl ITimedDecoder for Decoder
{
    mtd impl frameTimestamp(index: u64)->f64 => .index.frameTimestamp(index)
    mtd impl frameAtTime(seconds: f64)->u64  => .index.frameAtTime(seconds)
}

impl IAudioDecoder for Decoder
{
    mtd impl audioTrackCount()->u32 => cast(u32, .index.latest().sounds.count)

    mtd impl audioTrack(index: u32)->maybe *const SoundFile
    {
        let stream = .index.latest()
        return index < stream.sounds.count ? ref stream.sounds[index] : null
    }
}

impl ISubtitleDecoder for Decoder
{
    mtd const impl subtitleTrackCount()->u32 => cast(u32, .index.latest().captions.count)

    mtd const impl subtitleTrack(index: u32)->maybe *const Subtitle.Track
    {
        let stream = .index.latest()
        return index < stream.captions.count ? ref stream.captions[index] : null
    }
}

impl IPictureSubtitleDecoder for Decoder
{
    mtd const impl pictureSubtitleTrackCount()->u32 => cast(u32, .index.latest().subtitles.count)

    mtd const impl pictureSubtitleTrack(index: u32)->maybe *const Subtitle.PictureTrack
    {
        let stream = .index.latest()
        return index < stream.subtitles.count ? ref stream.subtitles[index] : null
    }
}

impl IPictureOnlyDecoder for Decoder
{
    mtd impl skipOtherTracks() { .options.pictureOnly = true }
}

impl IVideoSignatureProbe for Decoder
{
    mtd impl matchesSignature(bytes: [..] const u8)->bool
    {
        return bytes.count >= 12 and
               bytes[0] == 0 and
               bytes[1] == 0 and
               bytes[2] == 1 and
               (bytes[3] == CodePack or bytes[3] == Mpeg2.CodeSequenceHeader)
    }
}
