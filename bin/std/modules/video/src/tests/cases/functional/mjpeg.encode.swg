#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors, Pixel

// AVI and MP4 forward chroma sampling to every JPEG and keep the original frame geometry.
#test
{
    const Width  = 19_s32
    const Height = 17_s32
    let rate  = expect FrameRate.create(30_000, 1_001)
    var clip  = expect Clip.create(Width, Height, rate)
    var frame = Image.create(Width, Height, .RGB8)
    for i in Width * Height
    {
        let pixel = frame.pixels.storage() + i * 3
        pixel[0] = cast(u8, ((i * 43) & 255))
        pixel[1] = cast(u8, ((i * 27) & 255))
        pixel[2] = cast(u8, ((i * 11) & 255))
    }

    expect clip.addFrame(frame)
    let second = videoGrayImage(Width, Height, 190)
    expect clip.addFrame(second)

    for mode in [Jpg.EncodeChromaMode.Yuv422, .Yuv420]
    {
        let jpeg = expect frame.encodeToBytes("frame.jpg", Jpg.EncodeOptions{quality: 100, chroma: mode})
        var reference: Image
        expect Jpg.decodeRgbInto(ref reference, jpeg.toSlice())
        let avi = expect clip.encodeToBytes("frames.avi", Avi.EncodeOptions{quality: 100, chroma: mode})
        let mp4 = expect clip.encodeToBytes("frames.mp4", Mp4.EncodeOptions{quality: 100, chroma: mode})

        for name in ["frames.avi", "frames.mp4"]
        {
            let bytes  = name == "frames.avi" ? avi.toSlice() : mp4.toSlice()
            var reader = expect Reader.openMemory(name, bytes)
            Swag.require(reader.width() == Width and reader.height() == Height)
            Swag.require(reader.frameRate() == rate and reader.frameCount() == 2)

            let last = expect reader.decodeFrame(1)
            videoAssertGray(last.pixelColor(Width - 1, Height - 1), 190, tolerance: 2)
            let first = (expect reader.decodeFrame(0)).convertedTo(.RGB8)
            Swag.require(Slice.equals(first.pixels.toSlice(), reference.pixels.toSlice()))
        }
    }
}

// Earlier positional options keep their existing meaning and full chroma sampling.
#test
{
    let rate = expect FrameRate.create(25, 1)
    var clip = expect Clip.create(9, 17, rate)
    expect clip.addFrame(videoGrayImage(9, 17, 107))

    let avi       = expect clip.encodeToBytes("frames.avi")
    let aviLegacy = expect clip.encodeToBytes("frames.avi", Avi.EncodeOptions{90_u8})
    let aviFull   = expect clip.encodeToBytes("frames.avi", Avi.EncodeOptions{90_u8, .Yuv444})
    Swag.require(Slice.equals(avi.toSlice(), aviLegacy.toSlice()))
    Swag.require(Slice.equals(aviLegacy.toSlice(), aviFull.toSlice()))

    let mp4       = expect clip.encodeToBytes("frames.mp4")
    let mp4Legacy = expect clip.encodeToBytes("frames.mp4", Mp4.EncodeOptions{90_u8, 0_u32, 0_u32})
    let mp4Full   = expect clip.encodeToBytes("frames.mp4", Mp4.EncodeOptions{90_u8, 0_u32, 0_u32, .Yuv444})
    Swag.require(Slice.equals(mp4.toSlice(), mp4Legacy.toSlice()))
    Swag.require(Slice.equals(mp4Legacy.toSlice(), mp4Full.toSlice()))
}
