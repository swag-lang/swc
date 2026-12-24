#global private

using Core

struct RgbCase
{
    name:   string
    width:  s32
    height: s32
    count:  u64
    digest: string     // MD5 of the RGB pictures, first row first, rounded to eight bits.
}

const Cases = [
    RgbCase{"x264-rgb.mp4", 98, 66, 6, "E7459F41DA4AB8B4B71E3B6BACF3C407"},
    RgbCase{"x265-gbr.mp4", 98, 66, 6, "A78ED1404F2C3931858EC2E1817A5754"},
    RgbCase{"x265-gbr-10.mp4", 98, 66, 4, "D4E5B8ECCE6880046FDFD31409C964C9"},
    RgbCase{"vp9-profile1-rgb.ivf", 96, 64, 1, "70E5BAA9E218193830C0428D50DB76D2"},
    RgbCase{"vp9-profile3-rgb-10.ivf", 96, 64, 1, "CE967BEEFC94C833137E78FC3FA7F6F4"},
    RgbCase{"vp9-profile3-rgb-12.ivf", 96, 64, 1, "09128E9B2504C1DE6B9D2FEED00AB033"},
    RgbCase{"av1-rgb.ivf", 98, 66, 6, "3DB96B4B0BFE81AEC0616FF8EEED47E0"},
    RgbCase{"av1-rgb-10bit.ivf", 98, 66, 6, "87E335491E8D9E35A1EAF0036838D2B0"}]

// A stream coded in RGB gives its samples as they are, whether they are asked as an image or as
// planes that a renderer converts.
#test
{
    for entry in Cases
    {
        var reader = expect Reader.open(videoFixturePath(entry.name))
        Swag.require(reader.width() == entry.width and reader.height() == entry.height)
        Swag.require(reader.frameCount() == entry.count)

        var digest: Hash.Md5
        digest.reset()
        for index in entry.count
        {
            let image = expect reader.decodeFrame(index)
            Swag.require(image.pixelFormat == .RGB8)
            let rowBytes = cast(u64, entry.width) * 3
            for row in cast(u64, entry.height)
            {
                let at = (cast(u64, entry.height) - 1 - row) * rowBytes
                digest.update(image.pixels.toSlice()[at until at + rowBytes])
            }

            var planes: PlanarFrame
            expect reader.decodeFramePlanesInto(ref planes, index)
            Swag.require(planes.matrix == .Identity and not planes.chromaShift and not planes.studioRange)
            var converted: Pixel.Image
            planes.view().convertToRgb(ref converted)
            Swag.require(converted.pixels.toSlice() == image.pixels.toSlice())
        }

        Swag.require(Hash.Md5.toString(digest.finalize()) == entry.digest, entry.name)
    }
}
