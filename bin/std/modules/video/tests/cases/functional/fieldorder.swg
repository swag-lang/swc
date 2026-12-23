#global private

using Core

struct Expected
{
    name:  string
    order: FieldOrder
}

// The order of the fields that FFmpeg reports for the same pictures. The files of H.264 whose fields share
// one frame with those of whole pictures keep the order of the sequence.
const Files: [16] Expected = [
    {"ffmpeg-h264-baseline.mp4",          .Progressive},
    {"ffmpeg-h264-interlaced.avi",        .BottomFirst},
    {"ffmpeg-h264-mbaff-cavlc.h264",      .TopFirst},
    {"ffmpeg-h264-10bit-mbaff-cabac.mkv", .BottomFirst},
    {"jvt-fields-hcaff1-hhi.mp4",         .TopFirst},
    {"ffmpeg-hevc-fields.hevc",           .TopFirst},
    {"generated-hevc-fields-bottom.hevc", .BottomFirst},
    {"ffmpeg-mpeg4-interlaced.avi",       .TopFirst},
    {"ffmpeg-mpeg1-mp3.mpg",              .Progressive},
    {"generated-mpeg2-fields.m2v",        .TopFirst},
    {"generated-mpeg2-film.m2v",          .Progressive},
    {"generated-mpeg2-frames.m2v",        .BottomFirst},
    {"generated-vc1-fields-1.mkv",        .TopFirst},
    {"generated-vc1-fields-3.mkv",        .TopFirst},
    {"ffmpeg-prores-interlaced.mov",      .BottomFirst},
    {"vp9-inter.webm",                    .Unspecified}]

// Every picture says how its rows were captured, in both forms, whatever the last picture of the target said.
#test
{
    var planes: PlanarFrame
    var frame:  DeepFrame
    for file in Files
    {
        var reader = expect Reader.open(videoFixturePath(file.name))
        for index in Math.min(reader.frameCount(), 4)
        {
            expect reader.decodeFramePlanesInto(ref planes, index)
            Swag.require(planes.fieldOrder == file.order, file.name)
            if index < 2
            {
                expect reader.decodeFrameDeepInto(ref frame, index)
                Swag.require(frame.fieldOrder == file.order, file.name)
            }
        }
    }
}
