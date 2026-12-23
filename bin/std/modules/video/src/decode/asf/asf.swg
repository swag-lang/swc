//! Format: Advanced Systems Format (ASF), the container of Windows Media files.
//! Supported: VC-1 and Windows Media Video 9 pictures, the sound tracks whose codec std/audio decodes, frame seeking, and the sound alone of a file whose pictures have no decoder.
//! Not supported: Files protected by Windows Media DRM, older Windows Media Video pictures, Windows Media Audio, scripts, and markers.
//! Role: This file opens one Windows Media file and hands its pictures and its sound over.
//
#global namespace Asf
#global internal

using Core, Core.Errors, Pixel, Audio

// Reads a Windows Media file.
//
// Every packet is read when the file opens, so a seek reads nothing but the pictures it decodes.
// A sound track without a decoder is described and left out.
#[Swag.NoCopy, Swag.ReflectPublic]
struct Decoder
{
    internal
    {
        index:       Index          // Its layouts tell where the pictures and the sounds lie in the file.
        stream:      ByteSource     // The pictures on their own.
        pictures:    TimedPictures
        sounds:      Array!{SoundFile}
        container:   ContainerInfo
        pictureOnly: bool
    }
}

private impl Decoder
{
    mtd openPictures(source: *ByteSource, stream: *const Stream, info: *StreamInfo) fail
    {
        let pictures = ref .index.pictures
        .stream = try source.openLayout(ref pictures.objects.layout, .ReadWrite | .Delete)
        var setup = stream.config
        if Mpeg2.nextStartCode(setup.toSlice(), 0) == setup.count and Video.upperFourCc(stream.compression) == AdvancedCode
        {
            // Some writers only keep the headers in the first picture.
            let first = pictures.samples[0]
            let count = Math.min(first.size, Vc1.MaxSetupSize)
            try .stream.seek(first.offset)
            let window = (try .stream.peek(count))[until count]
            setup.clear()
            setup.add(window[until Vc1.setupSize(window)])
        }

        // Packets state times in the order they are stored in.
        var decoder: Vc1.PictureDecoder
        decoder.containerWidth  = stream.width
        decoder.containerHeight = stream.height
        try decoder.configure(setup.toSlice())
        var isReference: Array!{bool}
        var isOrdered = true
        for ref sample, index in pictures.samples
        {
            let count = Math.min(sample.size, Vc1.MaxSetupSize)
            try .stream.seek(sample.offset)
            let window  = (try .stream.peek(count))[until count]
            let summary = catch Vc1.summarizeSample(ref decoder.sequence, window) orelse {isSync: sample.isSync, isReference: true}
            isReference.add(summary.isReference)

            // Some writers mark every picture.
            sample.isSync = sample.isSync and summary.isSync
            isOrdered     = isOrdered and (not index or sample.presentationTime >= pictures.samples[index - 1].presentationTime)
        }

        if isOrdered
        {
            Vc1.reorderTimes(ref pictures.samples, isReference.toSlice())
        }

        try .pictures.video.open(.Vc1, setup.toSlice(), pictures.samples.toSlice(), [], stream.width, stream.height)
        var rate: FrameRate
        const Second = 10_000_000_u64
        if stream.frameTime and stream.frameTime <= Second
        {
            rate = try FrameRate.create(cast(u32, Second), cast(u32, stream.frameTime))
        }

        try .pictures.describe(ClockRate, rate, info)
        if stream.aspectWidth and
           stream.aspectHeight and
           stream.aspectWidth <= Swag.U16.Max and
           stream.aspectHeight <= Swag.U16.Max
        {
            info.sampleAspectWidth  = stream.aspectWidth
            info.sampleAspectHeight = stream.aspectHeight
            let display = pictureDisplaySize(info.width, info.height, stream.aspectWidth, stream.aspectHeight)
            info.displayWidth  = display.width
            info.displayHeight = display.height
        }
    }

    // Opens the sound tracks. One that cannot be read is left out.
    mtd openSounds(source: *ByteSource)
    {
        for track in .index.sounds
        {
            var isOpen = false
            if track.isPlayable and source.path().count and not track.marks.isEmpty()
            {
                var failure: Swag.Error
                let sound = catch track.open(source, .pictures.originSeconds()) into failure orelse {}
                if failure.isEmpty()
                {
                    isOpen = true
                    .sounds.add(#move sound)
                    .container.soundTracks.add(cast(u32, .container.tracks.count))
                }
            }

            let obstacle = isOpen ? TrackObstacle.None : track.isPlayable ? .Data : track.obstacle
            .container.tracks.add(TrackInfo{
                obstacle: obstacle,
                id: track.number,
                kind: .Sound,
                codecId: track.name,
                language: .languageOf(track.language),
                isDefault: track == .index.sounds[0],
                isPlayable: isOpen})
        }
    }

    mtd const languageOf(index: u32)->String => index < .index.header.languages.count ? .index.header.languages[index] : String{}
}

private const AdvancedCode = 0x31435657_u32

impl IDecoder for Decoder
{
    mtd impl format()->StreamFormat => {"Windows Media", ".wmv;.asf"}

    mtd impl open(source: *ByteSource)->StreamInfo fail
    {
        .index.skipsSounds = .pictureOnly
        try .index.build(source)

        var info:        StreamInfo
        var unsupported: String
        let chosen     = .index.pictures.stream
        let isPlayable = chosen != null and not .index.pictures.samples.isEmpty()
        if isPlayable
        {
            try .openPictures(source, unwrap chosen, ref info)
        }

        for ref stream in .index.header.streams where stream.kind == .Picture
        {
            let isPlaying = isPlayable and stream.number == chosen!.number
            let codec     = isPlaying ? String.from(info.codecName) : pictureCodecName(stream.compression)
            let obstacle  = isPlaying ? TrackObstacle.None :
                            stream.isEncrypted ? .Protection :
                            not Video.isVc1FourCc(stream.compression) ? .Codec :
                            isPlayable ? .Unselected : .Data
            .container.tracks.add(TrackInfo{id: stream.number, kind: .Picture, codecId: codec, language: .languageOf(stream.language), isDefault: isPlaying, isPlayable: isPlaying, obstacle: obstacle})
            if unsupported.isEmpty()
            {
                unsupported = codec
            }
        }

        .openSounds(source)
        if isPlayable
        {
            return info
        }

        if .sounds.isEmpty()
        {
            if chosen
            {
                fail InvalidFormatError{"ASF file has no whole picture"}
            }

            if not unsupported.isEmpty()
            {
                fail UnsupportedFormatError{Errors.mkString(Format.toString("video decoder does not support the '%' pictures of this ASF file", unsupported))}
            }

            for track in .index.sounds where not track.isPlayable
            {
                fail UnsupportedFormatError{Errors.mkString(Format.toString("sound decoder does not support the '%' sound of this ASF file", track.name))}
            }

            fail InvalidFormatError{"ASF file has no picture and no sound"}
        }

        info.codecName = "Windows Media sound"
        info.unavailablePictureCodec = unsupported
        return info
    }

    mtd impl seekFrame(_: *ByteSource, index: u64) fail
    {
        if index >= .pictures.video.frameCount()
        {
            fail BadParameterError{"ASF frame index exceeds the frame count"}
        }

        .pictures.video.seekTo(index)
    }

    mtd impl decodeFrame(_: *ByteSource, target: *Image) fail => try .pictures.video.decodeNext(ref .stream, target)
    mtd impl syncFrameAt(index: u64)->u64 => .pictures.video.syncRankAt(index)
}

impl IVideoSignatureProbe for Decoder
{
    mtd impl matchesSignature(bytes: [..] const u8)->bool => isObject(bytes, HeaderObject)
}

impl IPlanarDecoder for Decoder
{
    mtd impl hasPlanarFrames()->bool => .pictures.video.frameCount() != 0
    mtd impl decodeFramePlanes(_: *ByteSource, target: *PlanarFrame) fail => try .pictures.video.decodeNextPlanes(ref .stream, target)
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
