#global #[Swag.StrictSafety]
#global private

using Core, Core.Errors, Pixel

struct Reference
{
    name:   string
    depth:  u32
    crc:    [2] u32     // CRC-32 of the first two pictures FFmpeg 6.1.1 decodes, as little-endian planes.
    isGray: bool
}

const References: [29] Reference = [
    {"ffmpeg-h264-10bit-mbaff-cabac.h264", 10, [0xE7BE40D3_u32, 0x1D36A8D0]},
    {"ffmpeg-h264-10bit-mbaff-cabac.mkv", 10, [0xE7BE40D3_u32, 0x1D36A8D0]},
    {"ffmpeg-h264-10bit-444-cavlc.h264", 10, [0x1241FD13_u32, 0xBA30BE3A]},
    {"jvt-hi422fr13-sony-b.h264", 10, [0xE69400F1_u32, 0x4CF53BCD]},
    {"ffmpeg-hevc-main12.hevc", 12, [0xB7BB5783_u32, 0x9F3C2581]},
    {"ffmpeg-hevc-main422-10.mp4", 10, [0xA9F99E7C_u32, 0xA4C34851]},
    {"ffmpeg-hevc-main444-12.mkv", 12, [0xD2D0FD4F_u32, 0xEB853DFA]},
    {"ffmpeg-hevc-main400-12.hevc", 12, [0x5415EB2B_u32, 0x8B389934], isGray: true},
    {"x265-gbr-10.mp4", 10, [0xC3FCB6C5_u32, 0x35BEBFB6]},
    {"av1-422-12bit.ivf", 12, [0x25010558_u32, 0xD7BDBF7A]},
    {"av1-aom-film-grain-10bit.ivf", 10, [0x7725B181_u32, 0xC605E30C]},
    {"av1-rgb-10bit.ivf", 10, [0x991C7919_u32, 0x2671E5AB]},
    {"av1-aom-monochrome-10bit.ivf", 10, [0x4042F2A8_u32, 0xB9C16975], isGray: true},
    {"av1-svt-main10.mp4", 10, [0xB59EF3DE_u32, 0xD7C5492B]},
    {"vp9-profile2-inter-12.ivf", 12, [0x5D801714_u32, 0x8199FC62]},
    {"vp9-profile3-inter-422-10.ivf", 10, [0x087A2507_u32, 0x49045CAB]},
    {"vp9-deep.webm", 10, [0x45A6ACA2_u32, 0xAEA07ED6]},
    {"ffmpeg-prores-422.mov", 10, [0xD119BA47_u32, 0xD119BA47]},
    {"ffmpeg-prores-interlaced.mov", 10, [0xF76ACE0D_u32, 0xF76ACE0D]},
    {"ffmpeg-prores-4444.mov", 12, [0xDC462F8D_u32, 0x2DD3B378]},
    {"ffmpeg-mxf-prores.mxf", 10, [0x8A89F5B1_u32, 0x6C754C69]},
    {"ffmpeg-hevc-pq.hevc", 10, [0xEB173A6D_u32, 0x1205C5F4]},
    {"ffmpeg-hevc-pq.mkv", 10, [0xEB173A6D_u32, 0x1205C5F4]},
    {"ffmpeg-hevc-pq.mp4", 10, [0xEB173A6D_u32, 0x1205C5F4]},
    {"ffmpeg-hevc-pq.ts", 10, [0xEB173A6D_u32, 0x1205C5F4]},
    {"ffmpeg-h264-pq.mp4", 10, [0x05999E96_u32, 0xBDD2901F]},
    {"ffmpeg-av1-pq.mp4", 10, [0x817B15B5_u32, 0xECF04B56]},
    {"edited-vp9-hlg.webm", 10, [0xCF988DC1_u32, 0x89971928]},
    {"ffmpeg-vp9-hlg.mp4", 10, [0xCF988DC1_u32, 0x89971928]}]

func openFixture(name: string)->Reader => expect Reader.open(videoFixturePath(name), pictureOnly: true)

func planeBytes(target: *Array!{u8}, plane: [..] const u16, shift = 0_u32)
{
    for sample in plane
    {
        target.add(Math.byteAt(cast(u32, sample) >> shift, 0))
        target.add(Math.byteAt(cast(u32, sample) >> shift, 1))
    }
}

func pictureCrc(frame: *const DeepFrame, isGray: bool)->u32
{
    var bytes: Array!{u8}
    planeBytes(ref bytes, frame.luma.toSlice())
    if not isGray
    {
        planeBytes(ref bytes, frame.chromaB.toSlice())
        planeBytes(ref bytes, frame.chromaR.toSlice())
    }

    // FFmpeg reduces the opacity to the depth of the colors.
    planeBytes(ref bytes, frame.alpha.toSlice(), frame.alphaBitDepth > frame.bitDepth ? frame.alphaBitDepth - frame.bitDepth : 0)
    return Hash.Crc32.compute(bytes.toSlice())
}

#test
{
    // Every codec and container hands its samples over at their own depth.
    var frame: DeepFrame
    for ref reference in References
    {
        var reader = openFixture(reference.name)
        for index in 2_u64
        {
            expect reader.decodeFrameDeepInto(ref frame, index)
            Swag.require(frame.bitDepth == reference.depth and frame.chromaBitDepth == reference.depth)
            Swag.require(pictureCrc(ref frame, reference.isGray) == reference.crc[index], reference.name)
        }
    }
}

// Returns the bytes of a pixel counted from the top. Images store their rows from the bottom.
func imagePixel(image: *const Image, x, y: s32)->[..] const u8
{
    let start = (image.height - 1 - y) * image.rowStride + x * image.bytesPerPixel
    return image.pixels.toSlice()[cast(u64, start) to]
}

#test
{
    // ProRes keeps the sixteen bits of its opacity, which has values between those of eight.
    var reader = openFixture("ffmpeg-prores-4444.mov")
    var frame: DeepFrame
    expect reader.decodeFrameDeepInto(ref frame, 0)
    let image = expect reader.decodeFrame(0)
    Swag.require(frame.alphaBitDepth == 16 and frame.alpha.count == frame.luma.count)
    Swag.require(image.pixelFormat == .RGBA8)
    var hasFineLevels: bool
    for sample, index in frame.alpha
    {
        hasFineLevels = hasFineLevels or sample % 257 != 0
        let row   = index / frame.strideLuma
        let pixel = imagePixel(ref image, cast(s32, index % frame.strideLuma), cast(s32, row))
        Swag.require(pixel[3] == (cast(u32, sample) * 255 + 32_895) >> 16)
    }

    Swag.require(hasFineLevels)
}

func requireSame(bytes: [..] const u8, samples: [..] const u16)
{
    Swag.require(bytes.count == samples.count)
    for sample, index in bytes
    {
        Swag.require(samples[index] == sample)
    }
}

#test
{
    // An eight-bit stream gives the same samples in both forms, 4:4:0 chroma included.
    var planes: PlanarFrame
    var frame:  DeepFrame
    for name in ["ffmpeg-h264-baseline.mp4", "vp9-profile0-inter-odd.ivf", "vp80-00-comprehensive-008.ivf", "vp9-profile1-inter-440.ivf"]
    {
        var reader = openFixture(name)
        expect reader.decodeFramePlanesInto(ref planes, 1)
        expect reader.decodeFrameDeepInto(ref frame, 1)
        Swag.require(frame.bitDepth == 8 and not frame.alphaBitDepth and frame.alpha.isEmpty())
        Swag.require(frame.width == planes.width and
                     frame.height == planes.height and
                     frame.matrix == planes.matrix)
        Swag.require(frame.chromaShift == planes.chromaShift and frame.fullHeightChroma == planes.fullHeightChroma)
        requireSame(planes.luma.toSlice(), frame.luma.toSlice())
        requireSame(planes.chromaB.toSlice(), frame.chromaB.toSlice())
        requireSame(planes.chromaR.toSlice(), frame.chromaR.toSlice())
    }
}

func isNear(value, expected: f32)->bool => Math.abs(value - expected) <= 0.0001_f32 * Math.max(1_f32, expected)

func requireGrading(color: *const FrameColor)
{
    let display = ref color.mastering
    Swag.require(display.isPresent and
                 isNear(display.maximumLuminance, 1000) and
                 isNear(display.minimumLuminance, 0.005))
    const X = [0.68_f32, 0.265, 0.15, 0.3127]
    const Y = [0.32_f32, 0.69, 0.06, 0.329]
    for index in 4_u64
    {
        Swag.require(isNear(display.primaries.x[index], X[index]) and isNear(display.primaries.y[index], Y[index]))
    }

    Swag.require(color.contentLight.isPresent and
                 color.contentLight.maximumLevel == 1000 and
                 color.contentLight.maximumFrameAverage == 400)
}

#test
{
    // Messages of the pictures, metadata units of AV1 and declarations of the containers all reach the frame,
    // in both forms and after a seek.
    var planes: PlanarFrame
    var frame:  DeepFrame
    for name in ["ffmpeg-hevc-pq.hevc", "ffmpeg-hevc-pq.mkv", "ffmpeg-hevc-pq.mp4", "ffmpeg-hevc-pq.ts", "ffmpeg-h264-pq.mp4", "ffmpeg-av1-pq.mp4", "edited-vp9-hlg.webm", "ffmpeg-vp9-hlg.mp4"]
    {
        var reader = openFixture(name)
        let isVp9  = Utf8.contains(name, "vp9")
        for index in [0_u64, 1, 2, 3, 4, 1]
        {
            expect reader.decodeFrameDeepInto(ref frame, index)
            expect reader.decodeFramePlanesInto(ref planes, index)
            for color in [ref frame.color, ref planes.color]
            {
                Swag.require(color.range == .Limited and color.primaries == 9 and color.matrix == 9, name)
                Swag.require(color.transfer == (isVp9 ? 18 : 16) and color.isHighDynamicRange())
                Swag.require(isVp9 or color.chromaLocation == .TopLeft)
                requireGrading(color)
            }

            Swag.require(frame.studioRange and frame.matrix == .Bt2020)
            Swag.require(not planes.studioRange and planes.matrix == .Identity and not planes.chromaShift)
        }
    }
}

// Returns the eight-bit samples of one pixel, computed from the definition of the curves.
func expectedPixel(frame: *const DeepFrame, color: *const HdrColor, x, y: s32)->[3] u8
{
    func chroma(frame: *const DeepFrame, plane: *const Array!{u16}, x, y: s32)->f32
    {
        // The middle of four luma samples is a quarter of a chroma sample away.
        let across = Math.clamp(x & 1 ? x / 2 + 1 : x / 2 - 1, 0_s32, cast(s32, frame.strideChroma) - 1)
        let down   = Math.clamp(y & 1 ? y / 2 + 1 : y / 2 - 1, 0_s32, frame.chromaHeight() - 1)
        let stride = cast(s32, frame.strideChroma)
        let near   = 0.75_f32 * plane.toSlice()[y / 2 * stride + x / 2] + 0.25_f32 * plane.toSlice()[y / 2 * stride + across]
        let far    = 0.75_f32 * plane.toSlice()[down * stride + x / 2] + 0.25_f32 * plane.toSlice()[down * stride + across]
        return 0.75_f32 * near + 0.25_f32 * far
    }

    let unit  = cast(f32, 1_u32 << (frame.bitDepth - 8))
    let luma  = (cast(f32, frame.luma[y * frame.width + x]) - 16 * unit) / (219 * unit)
    let blue  = (chroma(frame, ref frame.chromaB, x, y) - 128 * unit) / (224 * unit)
    let red   = (chroma(frame, ref frame.chromaR, x, y) - 128 * unit) / (224 * unit)
    let r     = luma + 1.4746_f32 * red
    let b     = luma + 1.8814_f32 * blue
    let g     = (luma - 0.2627_f32 * r - 0.0593_f32 * b) / 0.678_f32
    let light = color.toLinear({Math.saturate(r), Math.saturate(g), Math.saturate(b)})
    return [Pixel.linearToSrgbByte(light.x), Pixel.linearToSrgbByte(light.y), Pixel.linearToSrgbByte(light.z)]
}

func requireClose(value, expected: u8) { Swag.require(Math.abs(cast(s32, value) - cast(s32, expected)) <= 1, Format.toString("% %", value, expected)) }

#test
{
    // The eight-bit forms of a PQ or HLG picture show its light with a diffuse white of 203 candelas per
    // square meter, clipped there and encoded for sRGB.
    var planes: PlanarFrame
    var frame:  DeepFrame
    for name in ["ffmpeg-hevc-pq.mp4", "ffmpeg-h264-pq.mp4", "ffmpeg-av1-pq.mp4", "ffmpeg-vp9-hlg.mp4"]
    {
        var reader = openFixture(name)
        expect reader.decodeFrameDeepInto(ref frame, 1)
        expect reader.decodeFramePlanesInto(ref planes, 1)
        let image = expect reader.decodeFrame(1)
        let color = expect HdrColor.create(frame.color.transfer == 16 ? .Pq : .Hlg, expect ColorPrimaries.fromCicp(9))
        for y in frame.height
        {
            for x in frame.width
            {
                let at       = cast(u64, y * frame.width + x)
                let expected = expectedPixel(ref frame, ref color, x, y)
                requireClose(planes.chromaR[at], expected[0])
                requireClose(planes.luma[at], expected[1])
                requireClose(planes.chromaB[at], expected[2])
                let pixel = imagePixel(ref image, x, y)
                Swag.require(pixel[0] == planes.chromaR[at] and
                             pixel[1] == planes.luma[at] and
                             pixel[2] == planes.chromaB[at])
            }
        }
    }
}

#test
{
    // The view of a deep frame gives a renderer the colors of the planes, and its picture by time is the one by rank.
    var planes:   PlanarFrame
    var frame:    DeepFrame
    var nearby:   DeepFrame
    var display:  HdrDisplay
    var image:    Image
    var expected: Image
    for name in ["ffmpeg-hevc-pq.mp4", "ffmpeg-h264-pq.mp4", "ffmpeg-av1-pq.mp4", "ffmpeg-vp9-hlg.mp4"]
    {
        var reader = openFixture(name)
        expect reader.decodeFrameDeepInto(ref frame, 2)
        expect reader.decodeFramePlanesInto(ref planes, 2)
        let view = expect frame.hdrView()
        expect display.convertToImage(ref view, ref image)
        planes.view().convertToRgb(ref expected)
        Swag.require(image.pixels == expected.pixels)

        let position = expect reader.decodeFrameDeepNear(ref nearby, reader.frameTimestamp(2))
        Swag.require(position.index == 2 and not position.isProvisional)
        Swag.require(nearby.luma == frame.luma and
                     nearby.chromaB == frame.chromaB and
                     nearby.color.transfer == frame.color.transfer)
    }

    var standard = openFixture("ffmpeg-prores-4444.mov")
    expect standard.decodeFrameDeepInto(ref frame, 0)
    requireError(try frame.hdrView())

    // Those samples described as PQ keep their opacity.
    frame.color.transfer  = 16
    frame.color.primaries = 9
    let view = expect frame.hdrView()
    Swag.require(view.isValidLayout() and view.alpha != null and view.alphaBitDepth == 16)
    frame.color.primaries = 3
    requireError(try frame.hdrView())
}

#test
{
    // The same coded picture looks alike as a still and as a frame of a video, and has the same light.
    Heif.registerImageDecoder()
    Avif.registerImageDecoder()
    var frame: DeepFrame
    for pair in [["ffmpeg-av1-pq.avif", "ffmpeg-av1-pq.mp4"], ["edited-hevc-main12-hlg.heic", "edited-hevc-main12-hlg.hevc"]]
    {
        var still  = expect Image.load(videoFixturePath(pair[0]))
        var reader = openFixture(pair[1])
        var light: Image
        expect reader.decodeFrameDeepInto(ref frame, 0)
        expect frame.convertToLinear(ref light)
        Swag.require(still.pixelFormat == .RGBF16 and light.pixelFormat == .RGBF16)
        Swag.require(still.width == light.width and still.height == light.height)

        var picture = expect reader.decodeFrame(0)
        picture.convertTo(.RGBA8)
        still.convertTo(.RGBA8)
        light.convertTo(.RGBA8)
        for value, index in still.pixels
        {
            requireClose(light.pixels[index], value)
            requireClose(picture.pixels[index], value)
        }
    }
}

#test
{
    // Pictures of the standard range keep their samples, which the planes of eight bits round, and have no light to give.
    for name in ["ffmpeg-hevc-main12.hevc", "ffmpeg-dnxhr-444-gbrp10le.mov", "ffmpeg-dnxhr-hqx-yuv422p10le.mov"]
    {
        var reader = openFixture(name)
        var planes: PlanarFrame
        var frame:  DeepFrame
        var light:  Image
        expect reader.decodeFramePlanesInto(ref planes, 0)
        expect reader.decodeFrameDeepInto(ref frame, 0)
        Swag.require(not planes.color.isHighDynamicRange() and
                     planes.matrix == frame.matrix and
                     planes.studioRange == frame.studioRange)
        requireRounded(planes.luma.toSlice(), frame.luma.toSlice(), frame.bitDepth)
        requireRounded(planes.chromaB.toSlice(), frame.chromaB.toSlice(), frame.chromaBitDepth)
        requireRounded(planes.chromaR.toSlice(), frame.chromaR.toSlice(), frame.chromaBitDepth)
        requireError(try frame.convertToLinear(ref light))
    }
}

func requireRounded(bytes: [..] const u8, samples: [..] const u16, bitDepth: u32)
{
    Swag.require(bytes.count == samples.count)
    let shift = bitDepth - 8
    for sample, index in samples
    {
        let rounded = (cast(u32, sample) + (1_u32 << (shift - 1))) >> shift
        Swag.require(bytes[index] == Math.min(rounded, 255_u32))
    }
}
