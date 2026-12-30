#global #[Swag.StrictSafety]

#global private

using Core

#test
{
    checkReaderFixture("ffmpeg-hevc-main422-8", 96, 64, 1, 1, ["mp4", "hevc"])
}

// The ten-bit fixture is cropped to an odd visible height.
#test
{
    checkReaderFixture("ffmpeg-hevc-main422-10", 110, 71, 1, 2, ["mp4", "hevc", "mkv"])
}

#test
{
    checkReaderFixture("ffmpeg-hevc-main422-12", 110, 71, 1, 2, ["mp4", "hevc", "mkv"], 4)
}

#test
{
    checkNativeFixture("ffmpeg-hevc-main422-8", 1, 1)
    checkNativeFixture("ffmpeg-hevc-main422-10", 1, 2)
    checkNativeFixture("ffmpeg-hevc-main422-12", 1, 2)
}

// A 64x64 prediction has full-height chroma. The fractional vector reaches
// beyond the horizontal padding and exercises the largest gathered window.
#test
{
    checkTallChromaPrediction(1)
}
