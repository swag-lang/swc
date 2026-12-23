//! Format: Material Exchange Format (MXF) container, operational patterns 1a and Atom.
//! Supported: The pictures of the first track that has a decoder, linear PCM and A-law sound of every track, frame seeking, and the sound alone of a file whose pictures have no decoder.
//! Not supported: The eight channels of a D-10 file, compressed sound, closed captions and other data tracks, and essence kept in other files.
//! Role: This file opens one MXF file and hands its pictures and its sound over.
//
#global namespace Mxf
#global internal

using Core, Core.Errors, Pixel, Audio

// Reads a Material Exchange Format file.
//
// Every packet is located when the file opens, from their keys and lengths alone. A damaged packet
// costs the edit unit it belongs to.
#[Swag.NoCopy, Swag.ReflectPublic]
struct Decoder
{
    internal
    {
        pictures:    TrackPictures
        isPlayable:  bool     // The file has pictures that decode.
        sounds:      Array!{SoundFile}
        container:   ContainerInfo
        pictureOnly: bool
    }
}

// Sets up the sound of `track`. Returns the name of a layout that has no decoder, or nothing.
private func describeSound(track: *const EssenceTrack, sound: *TimedSound)->String
{
    const ALawMapping = 0x0A_u8
    let description = track.description
    if track.isD10Sound()
    {
        return String.from("D-10 AES3")
    }

    if not description or not description.soundRate.isValid()
    {
        return String.from("undescribed")
    }

    sound.sampleRate = description.soundRate.numerator() / description.soundRate.denominator()
    sound.channels   = Math.max(description.channels, 1)
    if not sound.sampleRate
    {
        return String.from("undescribed")
    }

    // Labels of the compression, SMPTE RP 224.
    let coding       = description.coding
    let isCompressed = coding[8] == 4 and coding[9] == 2 and coding[10] == 2 and coding[11] == 2
    let isBigEndian  = coding[8] == 4 and coding[9] == 2 and coding[10] == 2 and coding[11] == 1 and coding[12] == 0x7E
    if track.containerByte(13) == ALawMapping or (isCompressed and coding[12] == 3 and coding[13] == 1 and coding[14] == 1)
    {
        sound.encoding = .ALaw
        return {}
    }

    if isCompressed
    {
        return String.from("compressed")
    }

    // Samples take whole bytes, whatever their depth.
    var sampleBytes = (description.sampleBits + 7) / 8
    if description.blockAlign and description.blockAlign % sound.channels == 0
    {
        sampleBytes = Math.max(sampleBytes, description.blockAlign / sound.channels)
    }

    switch sampleBytes
    {
    case 1:  sound.encoding = .Pcm8
    case 2:  sound.encoding = isBigEndian ? .Pcm16Be : .Pcm16
    case 3:  sound.encoding = isBigEndian ? .Pcm24Be : .Pcm24
    case 4:  sound.encoding = isBigEndian ? .Pcm32Be : .Pcm32
    default: return Format.toString("PCM of % bytes a sample", sampleBytes)
    }

    return {}
}

// Lists the sound that the elements of `track` hold.
private func placeSound(track: *const EssenceTrack, sound: *TimedSound)
{
    const ChunkFrames = 65_536_u64
    let frameSize = cast(u64, sound.channels) * Audio.pcmSampleBits(sound.encoding) / 8
    let isPlaced  = track.elements.count > 1 and track.rate.isValid()
    for element in track.elements
    {
        // Sound of a whole clip follows the one before it.
        if isPlaced and element.unit < track.origin
        {
            continue
        }

        var seconds = isPlaced ? cast(f64, element.unit - track.origin) / track.rate.framesPerSecond() : sound.expected
        var offset  = element.offset
        var left    = element.size / frameSize
        while left
        {
            let count = Math.min(left, ChunkFrames)
            sound.add({offset, cast(u32, count * frameSize), cast(u32, count)}, seconds)
            offset  += count * frameSize
            left    -= count
            seconds = sound.expected
        }
    }
}

private impl Decoder
{
    // Opens the first picture track that has a decoder. Returns the name of the codec of the first
    // one when there is none.
    mtd openPictures(source: *ByteSource, index: *Index, info: *StreamInfo)->String fail
    {
        var name: String
        for track in index.tracks where track.isPicture()
        {
            let found      = try identifyPictures(source, track)
            let isPlayable = not .isPlayable and found.unsupported.isEmpty()
            if isPlayable
            {
                .pictures.kind = found.kind
                let rate = track.rate.isValid() ? track.rate : try FrameRate.create(25, 1)
                try .pictures.open(source, track, rate, info)
                .isPlayable = true
            }
            else if name.isEmpty()
            {
                name = found.unsupported
            }

            let codec = isPlayable ? String.from(info.codecName) : found.unsupported
            .container.tracks.add(TrackInfo{id: track.trackId, kind: .Picture, codecId: codec, isDefault: isPlayable, isPlayable: isPlayable, obstacle: isPlayable ? .None : found.unsupported.isEmpty() ? .Unselected : .Codec})
        }

        return name
    }

    // Opens the sound tracks. One that cannot be read is left out. Returns the name of a layout that
    // has no decoder.
    mtd openSounds(source: *ByteSource, index: *Index)->String
    {
        var name: String
        for track in index.tracks where track.isSound()
        {
            var sound: TimedSound
            var isOpen      = false
            let unsupported = describeSound(track, ref sound)
            if unsupported.isEmpty()
            {
                placeSound(track, ref sound)
            }
            else if name.isEmpty()
            {
                name = unsupported
            }

            if source.path().count and not sound.isEmpty()
            {
                var failure: Swag.Error
                let opened = catch sound.open(source.path(), .pictures.video.originSeconds()) into failure orelse {}
                if failure.isEmpty()
                {
                    isOpen = true
                    .sounds.add(#move opened)
                    .container.soundTracks.add(cast(u32, .container.tracks.count))
                }
            }

            let codec = unsupported.isEmpty() ? String.from(sound.encoding == .ALaw ? "G.711" : "PCM") : unsupported
            .container.tracks.add(TrackInfo{id: track.trackId, kind: .Sound, codecId: codec, isDefault: isOpen and .sounds.count == 1, isPlayable: isOpen, obstacle: isOpen ? .None : unsupported.isEmpty() ? .Data : .Codec})
        }

        return name
    }
}

impl IDecoder for Decoder
{
    mtd impl format()->StreamFormat => {"Material Exchange Format", ".mxf"}

    mtd impl open(source: *ByteSource)->StreamInfo fail
    {
        var index = Index{skipsSounds: .pictureOnly}
        try index.build(source)

        var info: StreamInfo
        let pictures = try .openPictures(source, ref index, ref info)
        let sounds   = .openSounds(source, ref index)
        if .isPlayable
        {
            return info
        }

        if not .sounds.isEmpty()
        {
            info.codecName = "MXF sound"
            info.unavailablePictureCodec = pictures
            return info
        }

        if not pictures.isEmpty()
        {
            fail UnsupportedFormatError{Errors.mkString(Format.toString("video decoder does not support the '%' pictures of this MXF file", pictures))}
        }

        if not sounds.isEmpty()
        {
            fail UnsupportedFormatError{Errors.mkString(Format.toString("sound decoder does not support the '%' sound of this MXF file", sounds))}
        }

        fail InvalidFormatError{"MXF file holds no picture and no sound itself"}
    }

    mtd impl seekFrame(_: *ByteSource, index: u64) fail
    {
        if index >= .pictures.video.video.frameCount()
        {
            fail BadParameterError{"MXF frame index exceeds the frame count"}
        }

        .pictures.video.video.seekTo(index)
    }

    mtd impl decodeFrame(source: *ByteSource, target: *Image) fail => try .pictures.video.video.decodeNext(.pictures.activeSource(source), target)
    mtd impl syncFrameAt(index: u64)->u64 => .pictures.video.video.syncRankAt(index)
}

impl IVideoSignatureProbe for Decoder
{
    mtd impl matchesSignature(bytes: [..] const u8)->bool => Index.startsFile(bytes)
}

impl IPlanarDecoder for Decoder
{
    mtd impl hasPlanarFrames()->bool => .isPlayable
    mtd impl decodeFramePlanes(source: *ByteSource, target: *PlanarFrame) fail => try .pictures.video.video.decodeNextPlanes(.pictures.activeSource(source), target)
}

impl IDeepDecoder for Decoder
{
    mtd impl decodeFrameDeep(source: *ByteSource, target: *DeepFrame) fail => try .pictures.video.video.decodeNextDeep(.pictures.activeSource(source), target)
}

impl ITimedDecoder for Decoder
{
    mtd impl frameTimestamp(index: u64)->f64 => .pictures.video.timeOf(index)
    mtd impl frameAtTime(seconds: f64)->u64  => .pictures.video.rankAt(seconds)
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
