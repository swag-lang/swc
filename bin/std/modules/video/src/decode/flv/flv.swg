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
    internal
    {
        pictures:    TimedPictures
        sounds:      Array!{SoundFile}
        container:   ContainerInfo
        pictureOnly: bool
    }
}

private impl Decoder
{
    mtd openPictures(source: *ByteSource, index: *PictureIndex, info: *StreamInfo) fail
    {
        let samples = ref index.packets.frames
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
    mtd openSounds(source: *ByteSource, index: *Index)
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
}

impl IDecoder for Decoder
{
    mtd impl format()->StreamFormat => {"Flash Video", ".flv"}

    mtd impl open(source: *ByteSource)->StreamInfo fail
    {
        var index = Index{skipsSounds: .pictureOnly}
        try index.build(source)

        var info: StreamInfo
        let pictures   = ref index.pictures
        let isPlayable = not pictures.packets.frames.isEmpty()
        if isPlayable
        {
            try .openPictures(source, pictures, ref info)
        }

        if pictures.isFound
        {
            let codec = isPlayable ? String.from(info.codecName) : pictures.unsupported
            .container.tracks.add(TrackInfo{id: pictures.track, kind: .Picture, codecId: codec, isDefault: true, isPlayable: isPlayable, obstacle: isPlayable ? .None : pictures.unsupported.isEmpty() ? .Data : .Codec})
            for track in pictures.others
            {
                .container.tracks.add(TrackInfo{id: track, kind: .Picture, obstacle: .Unselected})
            }
        }

        .openSounds(source, ref index)
        if isPlayable
        {
            return info
        }

        if .sounds.isEmpty()
        {
            if not pictures.unsupported.isEmpty()
            {
                fail UnsupportedFormatError{Errors.mkString(Format.toString("video decoder does not support the '%' pictures of this FLV file", pictures.unsupported))}
            }

            for track in index.sounds where not track.isPlayable
            {
                fail UnsupportedFormatError{Errors.mkString(Format.toString("sound decoder does not support the '%' sound of this FLV file", track.name))}
            }

            fail InvalidFormatError{"FLV file has no picture and no sound"}
        }

        info.codecName = "FLV sound"
        info.unavailablePictureCodec = pictures.unsupported
        return info
    }

    mtd impl seekFrame(_: *ByteSource, index: u64) fail
    {
        if index >= .pictures.video.frameCount()
        {
            fail BadParameterError{"FLV frame index exceeds the frame count"}
        }

        .pictures.video.seekTo(index)
    }

    mtd impl decodeFrame(source: *ByteSource, target: *Image) fail => try .pictures.video.decodeNext(source, target)
    mtd impl syncFrameAt(index: u64)->u64 => .pictures.video.syncRankAt(index)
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
    mtd impl hasPlanarFrames()->bool => .pictures.video.frameCount() != 0
    mtd impl decodeFramePlanes(source: *ByteSource, target: *PlanarFrame) fail => try .pictures.video.decodeNextPlanes(source, target)
}

impl IDeepDecoder for Decoder
{
    mtd impl decodeFrameDeep(source: *ByteSource, target: *DeepFrame) fail => try .pictures.video.decodeNextDeep(source, target)
}

impl ITimedDecoder for Decoder
{
    mtd impl frameTimestamp(index: u64)->f64 => .pictures.timeOf(index)
    mtd impl frameAtTime(seconds: f64)->u64  => .pictures.rankAt(seconds)
}

impl IAudioDecoder for Decoder
{
    mtd impl audioTrackCount()->u32 => cast(u32, .sounds.count)
    mtd impl audioTrack(index: u32)->maybe *const SoundFile => index < .sounds.count ? ref .sounds[index] : null
}

internal impl IPictureOnlyDecoder for Decoder
{
    mtd impl skipOtherTracks()
    {
        .pictureOnly = true
    }
}

internal impl IContainerInfoDecoder for Decoder
{
    mtd const impl containerInfo()->*const ContainerInfo => ref .container
}
