//! Format: Track list of MPEG program streams.
//! Supported: The pictures, sound and DVD subpictures that start in the first megabytes of a program, and bare MPEG video.
//! Not supported: Tracks that start later, since a program stream has no table of them.
//! Role: This file describes the streams of a program without indexing it.
//
#global #[Swag.StrictSafety]
#global namespace MpegPs
#global internal

using Core, Core.Errors, Audio

// How much of a program to look through.
private const ListedBytes = 4 * 1024 * 1024_u64

// How much of a stream of pictures to look through for its first header.
private const PictureHeadBytes = 64 * 1024_u64

impl ITrackListDecoder for Decoder
{
    mtd impl readTracks(source: *ByteSource)->Array!{TrackInfo} fail
        where ends source.window
    {
        var result: #returntype
        var index:  StreamIndex
        if not try index.beginsWithPack(source)
        {
            result.add(try describePictures(source))
            result[0].isDefault = true
            return result
        }

        try source.seek(0)
        try index.readProgram(source, null, ListedBytes)
        let video = index.videoLayout()
        for ref layout in index.layouts
        {
            var info: TrackInfo
            var stream = try source.openLayout(layout, .ReadWrite | .Delete)
            if layout.streamId >= CodeFirstVideo
            {
                info = try describePictures(ref stream)
                info.isDefault = layout == video
                if not info.isDefault and info.isPlayable
                {
                    info.setObstacle(.Unselected)
                }
            }
            else if (layout.streamId & 0xE0) == SubstreamPicture
            {
                info = {kind: .Subtitle, codecId: String.from("DVD subpictures")}
                info.setObstacle(.None)
            }
            else
            {
                info = describeSound(ref stream, layout)
            }

            info.id = layout.streamId
            result.add(#move info)
        }

        return result
    }
}

// Tells the codec of a stream of pictures by the first header it holds.
private func describePictures(source: *ByteSource)->TrackInfo fail
{
    const AvcDelimiter  = 0x09_u8
    const AvcSequence   = 0x67_u8
    const VisualObjects = 0xB0_u8
    var result = TrackInfo{kind: .Picture}
    result.setObstacle(.Codec)
    try source.seek(0)
    let count = Math.min(source.size(), PictureHeadBytes)
    let bytes = (try source.peek(count))[until count]
    var at    = Mpeg2.nextStartCode(bytes, 0)
    while at < bytes.count
    {
        switch bytes[at + 3]
        {
        case Mpeg2.CodeSequenceHeader:

            // MPEG-2 follows its sequence header with an extension.
            const CodeExtension = 0xB5_u8
            let next = Mpeg2.nextStartCode(bytes, at + 4)
            result.codecId = String.from(Mpeg2.codecName(next < bytes.count and bytes[next + 3] != CodeExtension))
            result.setObstacle(.None)
            return result

        case VisualObjects:
            result.codecId = String.from("MPEG-4 Part 2")
            return result

        case AvcDelimiter, AvcSequence:
            result.codecId = String.from("H.264 / AVC")
            return result
        }

        at = Mpeg2.nextStartCode(bytes, at + 4)
    }

    return result
}

// Tells the encoding of a stream of sound by its frames.
private func describeSound(source: *ByteSource, layout: *const StreamLayout)->TrackInfo
{
    var result  = TrackInfo{kind: .Sound}
    var sound: SoundIndex
    let isKnown = catch sound.identify(source, layout) orelse false
    if isKnown
    {
        result.codecId = String.from(MpegTs.soundName(sound.encoding))
    }
    else if (layout.streamId & 0xF8) == SubstreamDts
    {
        result.codecId = String.from("DTS")
    }

    result.setObstacle(isKnown ? .None : .Codec)
    return result
}
