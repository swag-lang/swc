#global private

using Core, Pixel

struct ElementaryCase
{
    name:   string
    codec:  string
    digest: string     // MD5 of the planes FFmpeg decodes, luminance then both chrominances.
}

const ElementaryCases = [
    ElementaryCase{"ffmpeg-h264-mp3-empty-slot.avi", "H.264 / AVC", "15EAAE0435627BD7574A3FAEC2ADA5A2"},
    ElementaryCase{"ffmpeg-h264-interlaced.avi", "H.264 / AVC", "C284CCEC59324F7E993266DB17478C74"},
    ElementaryCase{"ffmpeg-hevc.avi", "H.265 / HEVC", "D36A11B314044830DC2DA4665D77DE8E"},
    ElementaryCase{"ffmpeg-mpeg2.avi", "MPEG-2 Video", "FF6F1BAECF93DB09F0DC833970EA74B0"},
    ElementaryCase{"ffmpeg-mpeg1.avi", "MPEG-1 Video", "A0CC413FB5DB7E7CBF5FC64135D65D12"},
    ElementaryCase{"ffmpeg-vp8.avi", "VP8", "7E164C293E90BE139BA4516ACBDB83CD"},
    ElementaryCase{"ffmpeg-vp9.avi", "VP9", "7015D81AE6BD8F1246604D7DBA2B416C"},
    ElementaryCase{"ffmpeg-av1.avi", "AV1", "EAFD80F37AE707BF41C0DCB867217B0D"}]

// The codecs that mark their units with start codes read from AVI as they do from a transport
// stream, whatever order their pictures are stored in. VP8, VP9 and AV1 read as they do from IVF.
#test
{
    for entry in ElementaryCases
    {
        var reader = expect Reader.open(videoFixturePath(entry.name))
        Swag.require(reader.info.codecName == entry.codec, entry.name)
        Swag.require(reader.width() == 64 and reader.height() == 48 and reader.frameCount() == 15, entry.name)
        Swag.require(videoPlanesDigest(ref reader) == entry.digest, entry.name)

        // Every picture decodes on its own after a seek, in any order.
        var ordered: Array!{Image}
        for index in reader.frameCount()
        {
            var image: Image
            expect reader.decodeFrameInto(ref image, index)
            ordered.add(#move image)
        }

        for step in reader.frameCount()
        {
            var image: Image
            let index = (step * 7 + 11) % reader.frameCount()
            expect reader.decodeFrameInto(ref image, index)
            Swag.require(image.pixels.toSlice() == ordered[index].pixels.toSlice(), entry.name)
        }
    }
}

// An empty chunk prolongs the picture before it, and the sound keeps its own length.
#test
{
    var reader = expect Reader.open(videoFixturePath("ffmpeg-h264-mp3-empty-slot.avi"))
    for index in reader.frameCount()
    {
        let slot = index ? index + 1 : 0
        let time = reader.frameTimestamp(index)
        Swag.require(Math.abs(time - cast(f64, slot) / 25) < 1e-9)
        Swag.require(reader.frameAtTime(time + 0.01) == index)
    }

    Swag.require(reader.frameAtTime(0.05) == 0)
    Swag.require(Math.abs(reader.durationInSeconds() - 16.0 / 25) < 1e-6)
    Swag.require(reader.audioTrackCount() == 1)
}

// The pictures read from memory as from a file, and a chunk without a start code is refused.
#test
{
    var bytes  = expect File.readAllBytes(videoFixturePath("ffmpeg-hevc.avi").toString())
    var reader = expect Reader.openMemory("ffmpeg-hevc.avi", bytes.toSlice())
    Swag.require(videoPlanesDigest(ref reader) == ElementaryCases[2].digest)

    for index in bytes.count - 3 where bytes[index] == 0 and bytes[index + 1] == 0 and bytes[index + 2] == 1
    {
        bytes[index + 2] = 2
    }

    var refusal: Swag.Error
    discard catch Reader.openMemory("ffmpeg-hevc.avi", bytes.toSlice()) into refusal
    Swag.require(refusal.value() is Errors.UnsupportedFormatError)
}
