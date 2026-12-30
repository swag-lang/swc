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
        for ref owner, rank in .index.sounds
        {
            let track  = owner.getMutable()
            var isOpen = false
            if track.isPlayable and source.path().count and not track.payload.marks.isEmpty()
            {
                var failure: Swag.Error
                let sound = catch track.payload.open(source, ref track.objects.layout, ref track.sound, .pictures.originSeconds()) into failure orelse {}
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
                language: .index.header.languageOf(track.language),
                isDefault: rank == 0,
                isPlayable: isOpen})
        }
    }
}

private const AdvancedCode = 0x31435657_u32

impl IDecoder for Decoder
{
    mtd impl format()->StreamFormat => {"Windows Media", ".wmv;.asf"}

    mtd impl open(source: *ByteSource)->StreamInfo fail
    {
        .index.skipsSounds = .pictureOnly
        try .index.readHeader(source)
        try .index.readPackets(source)

        var info: StreamInfo
        let chosen     = .index.pictureStream()
        let isPlayable = chosen != null and not .index.pictures.samples.isEmpty()
        if isPlayable
        {
            try .openPictures(source, unwrap chosen, ref info)
        }

        .container.tracks = .index.listPictures(isPlayable ? chosen : null)
        let unsupported = .container.tracks.isEmpty() ? String{} : .container.tracks[0].codecId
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

            for ref owner in .index.sounds where not owner.get().isPlayable
            {
                fail UnsupportedFormatError{Errors.mkString(Format.toString("sound decoder does not support the '%' sound of this ASF file", owner.get().name))}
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

impl ITrackListDecoder for Decoder
{
    // The header describes every stream.
    mtd impl readTracks(source: *ByteSource)->Array!{TrackInfo} fail
    {
        var index: Index
        try index.readHeader(source)
        var result = index.listPictures(index.pictureStream())
        for ref owner, rank in index.sounds
        {
            let sound = owner.get()
            result.add(TrackInfo{
                obstacle: sound.obstacle,
                id: sound.number,
                kind: .Sound,
                codecId: sound.name,
                language: index.header.languageOf(sound.language),
                isDefault: rank == 0,
                isPlayable: sound.isPlayable})
        }

        return result
    }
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
