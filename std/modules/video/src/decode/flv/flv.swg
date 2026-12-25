//! Format: Flash Video (FLV) container.
//! Supported: The pictures of the first track, every sound track, frame seeking, and the sound alone of a file whose pictures have no decoder.
//! Not supported: Encrypted files and reading a file while it is still recorded; see [index.swg](index.swg) for the codecs.
//! Role: This file opens one Flash Video file and hands its pictures and its sound over.
//
#global namespace Flv
#global internal

using Core, Core.Errors, Pixel, Audio

// Reads a Flash Video file.
//
// Every tag is located when the file opens, so a seek reads nothing but the pictures it decodes. A
// tag cut short or damaged costs the picture or the sound it holds.
#[Swag.NoCopy, Swag.ReflectPublic]
struct Decoder
{
    internal index: TimedIndex!{StreamIndex}
}

// The tracks of a file, or of its beginning, or of the part around a time.
#[Swag.NoCopy]
struct StreamIndex
{
    using stream: TimedStream
    tags:         Index
    reachesEnd:   bool
}

impl StreamIndex
{
    mtd build(source: *ByteSource, isPrefix: bool, options: IndexOptions, cancel: maybe *u32) fail
        where ends .tags
    {
        discard cancel
        .tags.skipsSounds = options.pictureOnly
        try .tags.build(source, isPrefix)
        try .openTracks(source)
    }

    // The header tells what the file holds, and so does a picture track that has no decoder.
    mtd const holdsSoundAlone()->bool
    {
        let pictures = ref .tags.pictures
        return pictures.isFound ? not pictures.unsupported.isEmpty() : .tags.isSoundOnly
    }

    mtd estimateEnd(source: *ByteSource)->f64 fail
    {
        let last   = try .tags.lastTime(source) - .pictures.origin
        let period = .info.frameRate.isValid() ? 1 / .info.frameRate.framesPerSecond() : 0
        return last <= 0 ? 0 : cast(f64, last) / cast(f64, ClockRate) + period
    }

    // Reads the pictures shown from `first` to `last`.
    mtd readPart(source: *ByteSource, window: *StreamIndex, first, last: f64, cancel: maybe *u32)->bool fail
    {
        func timeOf(window: *const StreamIndex, seconds: f64)->s64
            => window.pictures.origin + cast(s64, seconds * cast(f64, ClockRate))

        let position = try window.tags.locate(source, timeOf(window, first), cancel)
        if not position
        {
            return false
        }

        try .tags.buildPart(source, ref window.tags, position, timeOf(window, last))
        .reachesEnd = .tags.position + TagHeaderSize > source.size()
        if .tags.pictures.packets.frames.isEmpty()
        {
            return true
        }

        try .openPictures(source, ref .tags.pictures, ref .info)
        .pictures.origin = window.pictures.origin
        return true
    }

    private mtd openPictures(source: *ByteSource, index: *PictureIndex, info: *StreamInfo) fail
    {
        let samples = ref index.packets.frames
        for ref sample in samples
        {
            .places.add({sample.offset, sample.presentationTime})
        }

        var config: Array!{u8}
        if index.configs.count
        {
            config = index.configs[samples[0].parameterSets - 1]
        }

        if index.kind == .Avc or index.kind == .Hevc
        {
            try Mp4.completeConfiguration(source, samples[0], index.kind, ref config)
        }

        // Pictures ask for the sets of their configuration when it changes along the track.
        var sets: Array!{Array!{u8}}
        if index.configs.count > 1
        {
            for known in index.configs
            {
                sets.add(try Mp4.framedParameterSets(index.kind, known.toSlice()))
            }
        }

        var previous = 0_u32
        for ref sample in samples
        {
            let current = sample.parameterSets
            if sets.isEmpty() or (not sample.isSync and current == previous)
            {
                sample.parameterSets = 0
            }

            previous = current
        }

        let video       = ref .pictures.video
        let frames      = samples.toSlice()
        let undisplayed = index.packets.undisplayed.toSlice()
        var size: PictureGeometry
        if index.kind != .Avc and index.kind != .Hevc
        {
            let first = frames[0].undisplayedBefore ? undisplayed[0] : frames[0]
            try source.seek(first.offset)
            size = try statedPictureSize(index.kind, (try source.peek(first.size))[until first.size])
        }

        if index.kind == .Vp9 and config.count
        {
            video.kind = .Vp9
            try video.vp9.open(frames, [], try Vp9.readConfigurationRecord(config.toSlice()), size.width, size.height, undisplayed)
        }
        else
        {
            video.avc.sampleSets  = sets
            video.hevc.sampleSets = sets
            try video.open(index.kind, config.toSlice(), frames, [], size.width, size.height, undisplayed)
        }

        try .pictures.describe(ClockRate, {}, info)
    }

    // Opens the sound tracks. One that cannot be read is left out.
    private mtd openSounds(source: *ByteSource, index: *Index)
    {
        for track in index.sounds
        {
            var isOpen = false
            if track.isPlayable and source.path().count and not track.sound.isEmpty()
            {
                var failure: Swag.Error
                let sound = catch track.sound.open(source.path(), .pictures.originSeconds()) into failure orelse {}
                if failure.isEmpty()
                {
                    isOpen = true
                    .sounds.add(#move sound)
                    .container.soundTracks.add(cast(u32, .container.tracks.count))
                }
            }

            .container.tracks.add(TrackInfo{id: track.track, kind: .Sound, codecId: track.name, isDefault: not track.track, isPlayable: isOpen, obstacle: isOpen ? .None : track.isPlayable ? .Data : .Codec})
        }
    }

    // Opens what the tags hold.
    private mtd openTracks(source: *ByteSource) fail
    {
        let pictures   = ref .tags.pictures
        let isPlayable = not pictures.packets.frames.isEmpty()
        if isPlayable
        {
            try .openPictures(source, pictures, ref .info)
        }

        if pictures.isFound
        {
            let codec = isPlayable ? String.from(.info.codecName) : pictures.unsupported
            .container.tracks.add(TrackInfo{id: pictures.track, kind: .Picture, codecId: codec, isDefault: true, isPlayable: isPlayable, obstacle: isPlayable ? .None : pictures.unsupported.isEmpty() ? .Data : .Codec})
            for track in pictures.others
            {
                .container.tracks.add(TrackInfo{id: track, kind: .Picture, obstacle: .Unselected})
            }
        }

        .openSounds(source, ref .tags)
        if isPlayable
        {
            return
        }

        if .sounds.isEmpty()
        {
            if not pictures.unsupported.isEmpty()
            {
                fail UnsupportedFormatError{Errors.mkString(Format.toString("video decoder does not support the '%' pictures of this FLV file", pictures.unsupported))}
            }

            for track in .tags.sounds where not track.isPlayable
            {
                fail UnsupportedFormatError{Errors.mkString(Format.toString("sound decoder does not support the '%' sound of this FLV file", track.name))}
            }

            fail InvalidFormatError{"FLV file has no picture and no sound"}
        }

        .info.codecName = "FLV sound"
        .info.unavailablePictureCodec = pictures.unsupported
    }
}

impl IDecoder for Decoder
{
    mtd impl format()->StreamFormat => {"Flash Video", ".flv"}

    mtd impl open(source: *ByteSource)->StreamInfo fail => try .index.open(source)
    mtd impl seekFrame(_: *ByteSource, index: u64) fail => try .index.seekFrame(index)
    mtd impl decodeFrame(source: *ByteSource, target: *Image) fail => try .index.decoding().pictures.video.decodeNext(source, target)
    mtd impl syncFrameAt(index: u64)->u64 => .index.whole.syncRankAt(index)
}

impl IVideoSignatureProbe for Decoder
{
    // Five of the eight bits that say what the file holds are reserved, and zero.
    mtd impl matchesSignature(bytes: [..] const u8)->bool =>
        bytes.count >= 5 and
        Utf8.startsWith(bytes, "FLV") and
        bytes[3] == 1 and
        (bytes[4] & 0xF8) == 0
}

impl IPlanarDecoder for Decoder
{
    mtd impl hasPlanarFrames()->bool => .index.latest().info.frameCount != 0
    mtd impl decodeFramePlanes(source: *ByteSource, target: *PlanarFrame) fail => try .index.decoding().pictures.video.decodeNextPlanes(source, target)
}

impl IDeferredDecoder for Decoder
{
    mtd impl frameCount()->u64        => .index.whole.frameCount()
    mtd impl frameRate()->FrameRate   => .index.whole.frameRate()
    mtd impl durationInSeconds()->f64 => .index.whole.durationInSeconds()
    mtd impl isIndexing()->bool       => .index.whole.isGrowing()
    mtd impl waitForIndex() { .index.whole.waitForIndex() }
    mtd impl requestCancel() { .index.whole.requestCancel() }
}

impl IDeepDecoder for Decoder
{
    mtd impl decodeFrameDeep(source: *ByteSource, target: *DeepFrame) fail => try .index.decoding().pictures.video.decodeNextDeep(source, target)
}

impl ITimedDecoder for Decoder
{
    mtd impl frameTimestamp(index: u64)->f64 => .index.whole.frameTimestamp(index)
    mtd impl frameAtTime(seconds: f64)->u64  => .index.whole.frameAtTime(seconds)
}

impl ITimeSeekDecoder for Decoder
{
    mtd impl seekTime(source: *ByteSource, seconds: f64, position: *FramePosition)->bool fail => try .index.seekTime(source, seconds, position)
    mtd const impl resolvePosition(position: FramePosition)->FramePosition fail => try .index.resolvePosition(position)
}

impl IKeyPictureDecoder for Decoder
{
    mtd impl seekKeyPicture(source: *ByteSource, seconds: f64)->bool fail => try .index.seekKeyPicture(source, seconds)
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

internal impl IPictureOnlyDecoder for Decoder
{
    mtd impl skipOtherTracks() { .index.options.pictureOnly = true }
}

impl ITrackListDecoder for Decoder
{
    mtd impl readTracks(source: *ByteSource)->Array!{TrackInfo} fail => try listTracks!{StreamIndex}(source)
}

internal impl IContainerInfoDecoder for Decoder
{
    mtd const impl containerInfo()->*const ContainerInfo => ref .index.latest().container
}
