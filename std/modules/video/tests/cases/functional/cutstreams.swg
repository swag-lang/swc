#global private

using Core, Pixel

struct CutCase
{
    name:      string
    hasSound:  bool
    canBeLate: bool     // The reader finds the pictures and the sound while it plays.
}

const CutCases = [
    CutCase{"ffmpeg-h264-ac3.mp4", true, false},
    CutCase{"vp9-inter.mp4", false, false},
    CutCase{"ffmpeg-mjpeg-mp3.avi", true, false},
    CutCase{"ffmpeg-mpeg4-b-packets.avi", false, false},
    CutCase{"ffmpeg-h264-two-aac.mkv", true, true},
    CutCase{"ffmpeg-hevc-main.mkv", false, true}]

// Decodes every picture the reader finds.
func decodeAll(reader: *Reader)->Array!{Image}
{
    var result: #returntype
    for
    {
        var image:   Image
        var outcome: Swag.Error
        catch reader.decodeFrameInto(ref image, result.count) into outcome
        if outcome.value() != null
        {
            return result
        }

        result.add(#move image)
    }
}

// A download or a copy that stopped plays as far as it goes: every picture it holds is the one of
// the whole file, whatever byte the cut falls on.
#test
{
    for entry in CutCases
    {
        let bytes  = expect File.readAllBytes(videoFixturePath(entry.name).toString())
        var whole  = expect Reader.openMemory(entry.name, bytes.toSlice())
        let images = decodeAll(ref whole)
        Swag.require(images.count > 4, entry.name)

        var most = 0_u64
        for percent in [76_u64, 82, 90, 97]
        {
            for shift in 3_u64
            {
                let count  = bytes.count * percent / 100 + shift
                var reader = expect Reader.openMemory(entry.name, bytes.toSlice()[until count])
                Swag.require(entry.canBeLate or reader.frameCount() < images.count or percent > 80, entry.name)

                let kept = decodeAll(ref reader)
                Swag.require(kept.count > 0 and kept.count <= images.count, entry.name)
                Swag.require(entry.canBeLate or kept.count == reader.frameCount(), entry.name)
                Swag.require(kept.count >= most, entry.name)
                most = kept.count
                for image, index in kept
                {
                    // Pictures shown out of the order they are stored in can leave gaps at the end.
                    if index + 3 < kept.count
                    {
                        Swag.require(image.pixels.toSlice() == images[index].pixels.toSlice(), entry.name)
                    }
                }
            }
        }

        Swag.require(most > images.count / 2, entry.name)
    }
}

// The sound of a cut file plays as far as it goes too.
#test
{
    for entry in CutCases where entry.hasSound
    {
        let bytes     = expect File.readAllBytes(videoFixturePath(entry.name).toString())
        let extension = entry.name[entry.name.count - 3 until]
        var frames: [2] u64
        for percent, step in [80_u64, 100]
        {
            let fileName = videoTempPath("cut", extension)
            defer discard catch File.delete(fileName)
            expect File.writeAllBytes(fileName, bytes.toSlice()[until bytes.count * percent / 100])
            var reader = expect Reader.open(fileName)
            if entry.canBeLate
            {
                waitForMatroskaAudio(ref reader, 2)
            }

            Swag.require(reader.audioTrackCount() != 0, entry.name)
            let sound = unwrap reader.audioTrack(0)
            var samples: Array!{s16}
            expect sound.decodePcm16(func|ref samples|(part)
            {
                samples.add(part)
                return true
            })

            frames[step] = samples.count
            reader.close()
        }

        Swag.require(frames[0] > frames[1] / 3 and frames[0] < frames[1], entry.name)
    }
}
