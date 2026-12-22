//! Format: MPEG program streams, and MPEG-1 and MPEG-2 video elementary streams.
//! Supported: MPEG-1 and MPEG-2 pictures of 4:2:0 and 4:2:2 sampling from the first video stream, with the linear PCM of DVD video, AC-3, DTS Core, MPEG Layer II and III, and ADTS AAC sound beside it, across clock breaks and joined programs.
//! Not supported: Other picture codecs, MPEG Layer I and II, linear PCM, subpictures, scrambled packets, and DVD navigation.
//! Role: This file owns opening, seeking and media dispatch for both forms of the stream.
//
#global namespace MpegPs
#global internal

using Core, Core.Errors, Pixel, Audio

// Reads a program stream, or the bare video stream some files of the same extensions hold.
//
// Neither form has an index. Opening walks the start codes of the whole file once and keeps the
// position and the time of every picture and sound frame; payloads stay in the file.
#[Swag.NoCopy, Swag.ReflectPublic]
struct Decoder
{
    stream:      Mpeg2.Mpeg2Stream
    layouts:     Array!{StreamLayout}     // One for each elementary stream, in order of appearance.
    pictures:    ByteSource     // Presents the video stream of a program.
    sounds:      Array!{SoundFile}
    isProgram:   bool
    pictureOnly: bool
    start:       s64     // Presentation time of the first picture, in nanoseconds.
    end:         s64     // When the last picture leaves the screen.
}

impl Decoder
{
    // Whether the first start code opens a pack.
    private mtd beginsWithPack(source: *ByteSource)->bool fail
    {
        const HeadBytes = 64 * 1024_u64
        let head  = try source.peek(Math.min(source.size(), HeadBytes))
        let bytes = head[until Math.min(head.count, HeadBytes)]
        let at    = Mpeg2.nextStartCode(bytes, 0)
        return at < bytes.count and bytes[at + 3] == CodePack
    }

    // Sorts the packets of the program into its streams.
    private mtd readProgram(source: *ByteSource) fail
    {
        var slots:  [256] u32
        var reader: PacketReader
        var packet: Packet
        while try reader.next(source, ref packet)
        {
            let slot = ref slots[packet.streamId]
            if not deref slot
            {
                .layouts.add({streamId: packet.streamId})
                deref slot = cast(u32, .layouts.count)
            }

            .layouts[(deref slot) - 1].append(packet)
        }
    }

    private mtd videoLayout()->maybe *StreamLayout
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

    private mtd pictureSource(source: *ByteSource)->*ByteSource => .isProgram ? ref .pictures : source
}

impl IDecoder for Decoder
{
    mtd impl format()->StreamFormat => {"MPEG-1/2 program or video stream", ".mpg;.mpeg;.vob;.m2p;.m2v;.m1v;.mpv"}

    mtd impl open(source: *ByteSource)->StreamInfo fail
    {
        .isProgram = try .beginsWithPack(source)
        var marks: [..] const Mpeg2.TimeMark = []
        if .isProgram
        {
            try .readProgram(source)
            let video = .videoLayout()
            if not video
            {
                fail UnsupportedFormatError{"MPEG program stream has no video stream"}
            }

            .pictures = try source.openLayout(video, .ReadWrite | .Delete)
            marks     = video.marks.toSlice()
        }

        var index: Mpeg2.PictureIndex
        try index.read(.pictureSource(source))
        index.schedule(marks)
        .start = index.start
        .end   = index.end
        let rate = index.averageRate()
        try .stream.open(index.setup.toSlice(), #move index.frames)

        // A sound track reopens the file by its path, which a stream in memory does not have.
        if .isProgram and not .pictureOnly and source.path().count
        {
            .openSounds(source, index.shifts.toSlice())
        }

        let display = pictureDisplaySize(.stream.width, .stream.height, .stream.sampleAspectWidth, .stream.sampleAspectHeight)
        return {
            width: .stream.width,
            height: .stream.height,
            displayWidth: display.width,
            displayHeight: display.height,
            sampleAspectWidth: .stream.sampleAspectWidth,
            sampleAspectHeight: .stream.sampleAspectHeight,
            codecName: Mpeg2.codecName(index.sequence.isMpeg1),
            frameRate: rate,
            frameCount: .stream.frames.count}
    }

    mtd impl seekFrame(_: *ByteSource, index: u64) fail
    {
        if index >= .stream.frames.count
        {
            fail BadParameterError{"MPEG video frame index exceeds the frame count"}
        }

        .stream.seekTo(index)
    }

    mtd impl decodeFrame(source: *ByteSource, target: *Image) fail => try .stream.decodeNext(.pictureSource(source), target)

    mtd impl syncFrameAt(index: u64)->u64 => .stream.syncRankAt(index)
}

impl IPlanarDecoder for Decoder
{
    mtd impl hasPlanarFrames()->bool => true

    mtd impl decodeFramePlanes(source: *ByteSource, target: *PlanarFrame) fail
    {
        try .stream.decodeNextPlanes(.pictureSource(source), target)
    }
}

impl ITimedDecoder for Decoder
{
    mtd impl frameTimestamp(index: u64)->f64
    {
        return cast(f64, .stream.presentationTimeAtRank(index) - .start) / cast(f64, Mpeg2.TimesPerSecond)
    }

    mtd impl frameAtTime(seconds: f64)->u64
    {
        let count = .stream.frames.count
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
            if cast(f64, .stream.presentationTimeAtRank(middle)) <= time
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

impl IAudioDecoder for Decoder
{
    mtd impl audioTrackCount()->u32 => cast(u32, .sounds.count)

    mtd impl audioTrack(index: u32)->maybe *const SoundFile => index < .sounds.count ? ref .sounds[index] : null
}

impl IPictureOnlyDecoder for Decoder
{
    mtd impl skipOtherTracks() { .pictureOnly = true }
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
