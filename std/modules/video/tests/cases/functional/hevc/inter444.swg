#global #[Swag.StrictSafety]
#global private

using Core

#test
{
    checkReaderFixture("ffmpeg-hevc-main444-8", 107, 73, 0, 1, ["mp4", "hevc"])
}

// The ten-bit fixture uses the default quantization matrices.
#test
{
    checkReaderFixture("ffmpeg-hevc-main444-10", 96, 64, 0, 2, ["mp4", "hevc", "mkv"])
}

#test
{
    checkReaderFixture("ffmpeg-hevc-main444-12", 107, 73, 0, 2, ["mp4", "hevc", "mkv"], 4)
}

#test
{
    checkNativeFixture("ffmpeg-hevc-main444-8", 0, 1)
    checkNativeFixture("ffmpeg-hevc-main444-10", 0, 2)
    checkNativeFixture("ffmpeg-hevc-main444-12", 0, 2)
}

// Checks the native transform output and the public planes of a short 4:4:4 fixture.
func checkNativeAndPlanarFixture(stem: string, width, height: u32, frameCount, bytesPerSample: u64, sampleShift: u32)
{
    let reference = expect File.readAllBytes(videoFixturePath(Format.toString("%.yuv", stem).toString()))
    Swag.require(reference.count == frameCount * cast(u64, width) * height * 3 * bytesPerSample)
    checkNativeFixture(stem, 0, bytesPerSample, frameCount)
    for extension in ["hevc", "mp4"]
    {
        let path   = videoFixturePath(Format.toString("%.%", stem, extension).toString())
        var reader = expect Reader.open(path)
        Swag.require(reader.hasPlanarFrames() and reader.frameCount() == frameCount)
        var frame: PlanarFrame
        for rank in [0_u64, frameCount - 1, 0, 1]
        {
            expect reader.decodeFramePlanesInto(ref frame, rank)
            verifyPlanar(ref frame, reference.toSlice(), width, height, 0, bytesPerSample, rank, sampleShift)
        }
    }
}

#test
{
    checkNativeAndPlanarFixture("hm-hevc-main444-12-transform-skip8", 64, 64, 2, 2, 4)
}

#test
{
    checkNativeAndPlanarFixture("hm-hevc-main444-12-rdpcm-skip", 128, 128, 5, 2, 4)
    checkNativeAndPlanarFixture("hm-hevc-main444-8-rdpcm-bypass", 128, 128, 5, 1, 0)
}

// A dependent substream restores all four adapted explicit RDPCM contexts.
#test
{
    var first, resumed: Hevc.CabacReader
    var saved: Hevc.CabacState
    for initType in [1_u32, 2]
    {
        first.initContexts(initType, 22, extended: true)
        for index in 4_u32
        {
            let context = Hevc.CtxExplicitRdpcmFlag + index
            Swag.require(first.contexts[context] == 3)
            first.contexts[context] = cast(u8, 4 + index * 2)
        }

        first.save(ref saved)
        Swag.require(saved.valid)
        resumed.initContexts(initType, 38, extended: true)
        for index in 4_u32
        {
            Swag.require(resumed.contexts[Hevc.CtxExplicitRdpcmFlag + index] == 6)
        }

        resumed.restore(ref saved)
        for index in 4_u32
        {
            Swag.require(resumed.contexts[Hevc.CtxExplicitRdpcmFlag + index] == 4 + index * 2)
        }
    }
}

// The fractional vector requires a full-size chroma window outside the padding.
#test
{
    checkTallChromaPrediction(0)
}
