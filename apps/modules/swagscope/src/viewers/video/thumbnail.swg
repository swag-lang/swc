#global internal
#global namespace Viewers.Film

using Core, Pixel, Video

// A small RGB histogram describes the picture without retaining a full-resolution frame.
struct ThumbnailCandidate
{
    image:     Image
    histogram: [48] f32
    usable:    bool
    lively:    bool     // Contrasted and mostly lit, which a viewer reads as a scene rather than a transition.
    quality:   f32      // Exposure and visible detail distinguish a dark scene from a blank sample.
}

impl ThumbnailCandidate
{
    mtd prepare(maxSide: u32, pixelAspect: f32 = 1)
    {
        trimLetterbox(ref .image)
        .analyze()
        let width        = cast(f32, .image.width) * pixelAspect
        let height       = cast(f32, .image.height)
        let scale        = Math.min(1.0_f32, cast(f32, maxSide) / Math.max(width, height))
        let targetWidth  = Math.max(1, cast(s32, Math.round(width * scale)))
        let targetHeight = Math.max(1, cast(s32, Math.round(height * scale)))
        if targetWidth != .image.width or targetHeight != .image.height
        {
            .image.resize(targetWidth, targetHeight, .Bilinear)
        }
    }

    mtd analyze()
    {
        for index in .histogram.count
        {
            .histogram[index] = 0
        }

        var black, shadows, white, samples: u32
        var lumaSum, lumaSquares: f32
        for y in 24_s32
        {
            for x in 32_s32
            {
                let color = .image.pixelColor(x * .image.width / 32, y * .image.height / 24)
                let luma  = (77 * cast(u32, color.r) + 150 * cast(u32, color.g) + 29 * cast(u32, color.b)) / 256
                if luma < 12
                {
                    black += 1
                }

                if luma < 32
                {
                    shadows += 1
                }

                if luma > 240
                {
                    white += 1
                }

                lumaSum                       += cast(f32, luma)
                lumaSquares                   += cast(f32, luma * luma)
                .histogram[color.r / 16]      += 1
                .histogram[16 + color.g / 16] += 1
                .histogram[32 + color.b / 16] += 1
                samples                       += 1
            }
        }

        .usable = black * 100 < samples * 98 and white * 100 < samples * 98

        let mean     = lumaSum / cast(f32, samples)
        let variance = lumaSquares / cast(f32, samples) - mean * mean
        .lively  = .usable and shadows * 100 < samples * 60 and variance >= 24 * 24
        .quality = .usable ? (0.2 + Math.min(variance / 576, 1)) *
                   (1 - cast(f32, black) / cast(f32, samples)) * Math.min(mean / 64, 1) : 0
    }
}

// Pick the histogram nearest the usable sample mean, excluding fades to black or white.
func representativeThumbnail(candidates: [..] const ThumbnailCandidate)->u64
{
    var quality: f32
    for ref candidate in candidates
    {
        quality = Math.max(quality, candidate.quality)
    }

    var average: [48] f32
    var count:   f32
    for ref candidate in candidates where candidate.usable and candidate.quality >= quality * 0.5
    {
        for bin in average.count
        {
            average[bin] += candidate.histogram[bin]
        }

        count += 1
    }

    if count == 0
    {
        return 0
    }

    for bin in average.count
    {
        average[bin] /= count
    }

    var best     = 0_u64
    var distance = Swag.F32.Max
    for ref candidate, index in candidates where candidate.usable and candidate.quality >= quality * 0.5
    {
        var score: f32
        for bin in average.count
        {
            let delta = candidate.histogram[bin] - average[bin]
            score += delta * delta
        }

        if score < distance
        {
            best     = index
            distance = score
        }
    }

    return best
}

// Positions tried, as fractions of the duration, in order of preference.
//
// A third of the way in is past the opening titles and rarely a transition. Every position costs
// a seek and a decoded picture, which across a network share is most of a thumbnail, so the first
// lively picture is kept and the others are only fallbacks for a dark or blank frame there. Each
// is read as a key picture: the clean point the container indexes near it, read alone.
const ThumbnailPositions: [5] f64 = [0.3, 0.5, 0.15, 0.7, 0.9]

func presentedVideoSize(reader: *const Reader)->struct {width, height: s32}
{
    let width  = reader.displayWidth()
    let height = reader.displayHeight()
    return reader.streamInfo().displayRotationQuarterTurns & 1 ? {width: height, height: width} : {width, height}
}

// The base reading is the exact width-to-height ratio before orientation. An odd turn swaps
// those two parts without recomputing the ratio from rounded display dimensions.
func presentedVideoAspectRatio(reader: *const Reader)->String
{
    let aspect = videoAspectRatio(reader)
    if not (reader.streamInfo().displayRotationQuarterTurns & 1)
    {
        return aspect
    }

    let division = Utf8.indexOf(aspect, ':')
    if division == Swag.U64.Max
    {
        return aspect
    }

    return Format.toString("%:%", aspect[division + 1 to], aspect[0 until division])
}

func rotatePresentedVideoImage(image: *Image, turns: u32)
{
    switch turns
    {
    case 1: image.rotate(.Clockwise90)
    case 2: image.rotate(.HalfTurn)
    case 3: image.rotate(.Clockwise270)
    }
}

// Returns the size to show a decoded picture of `width` by `height` samples at.
//
// Some streams change the size of their pictures. All of them are shown in the frame of the film,
// as large as it allows, and one with another shape keeps its own.
func shownPictureSize(reader: *const Reader, width, height: s32)->struct {width, height: s32}
{
    let frameWidth  = cast(f32, reader.displayWidth())
    let frameHeight = cast(f32, reader.displayHeight())
    if frameWidth <= 0 or frameHeight <= 0 or width <= 0 or height <= 0
    {
        return {width, height}
    }

    let scaleX = cast(f32, reader.width()) / cast(f32, width)
    let scaleY = cast(f32, reader.height()) / cast(f32, height)

    // A scaled picture rounds its sides to whole samples, and still fills the frame.
    let isSameShape = Math.abs(scaleX - scaleY) * cast(f32, Math.min(width, height)) <= Math.max(scaleX, scaleY)
    if isSameShape
    {
        return {reader.displayWidth(), reader.displayHeight()}
    }

    let scale = Math.max(scaleX, scaleY)
    return {
        Math.max(1, cast(s32, Math.round(frameWidth * scaleY / scale))),
        Math.max(1, cast(s32, Math.round(frameHeight * scaleX / scale)))}
}

// Decodes picture `index` with a reader of its own and corrects its sample aspect and rotation.
func decodeShownFrame(fileName: string, index: u64, program: u32 = 0)->Image fail
{
    var reader = try Reader.open(fileName, pictureOnly: true, program: program)
    var image  = try reader.decodeFrame(index)
    let shown  = shownPictureSize(ref reader, image.width, image.height)
    if shown.width != image.width or shown.height != image.height
    {
        image.resize(shown.width, shown.height, .Bilinear)
    }

    rotatePresentedVideoImage(ref image, reader.streamInfo().displayRotationQuarterTurns)
    return image
}

func loadThumbnail(fileName: string, maxSide: u32 = 256)->Image fail
{
    var reader      = try Reader.open(fileName, pictureOnly: true)
    var candidates: Array!{ThumbnailCandidate}
    var previous    = -1.0_f64
    let duration    = reader.durationInSeconds()
    let pixelAspect = cast(f32, reader.displayWidth()) * cast(f32, reader.height()) /
                      (cast(f32, reader.displayHeight()) * cast(f32, reader.width()))
    for fraction in ThumbnailPositions
    {
        if Swag.isCancelled()
        {
            break
        }

        // Without a duration every position is the start of the stream.
        let seconds = duration * fraction
        if seconds == previous
        {
            continue
        }

        previous = seconds

        var candidate: ThumbnailCandidate
        candidate.image = catch reader.decodeKeyPicture(seconds) { continue }
        candidate.prepare(maxSide, pixelAspect)

        if candidate.lively
        {
            finishVideoThumbnail(ref candidate.image, ref reader, duration)
            return #move candidate.image
        }

        candidates.add(#move candidate)
    }

    var usable = false
    var bestQuality: f32
    for ref candidate in candidates
    {
        usable      = usable or candidate.usable
        bestQuality = Math.max(bestQuality, candidate.quality)
    }

    // A long GOP can return the same black or barely lit key picture at every seek. Only then
    // pay for an exact decode inside the scene. Keep genuinely dim footage if nothing is clearer.
    if not usable or bestQuality < 0.1
    {
        const FallbackPositions = [0.3_f64, 0.7, 0.95, 1.0]
        const OpeningFrames     = [1_u64, 8, 24, 72]
        for fraction, attempt in FallbackPositions
        {
            if Swag.isCancelled()
            {
                break
            }

            let count = reader.frameCount()
            let frame = count ? Math.min(reader.frameAtTime(duration * fraction), count - 1) : OpeningFrames[attempt]
            var candidate: ThumbnailCandidate
            candidate.image = catch reader.decodeFrame(frame) { continue }
            candidate.prepare(maxSide, pixelAspect)
            if not candidate.usable or candidate.quality < 0.1
            {
                continue
            }

            finishVideoThumbnail(ref candidate.image, ref reader, duration)
            return #move candidate.image
        }

        if not usable
        {
            fail Errors.InvalidFormatError{}
        }
    }

    let selected = representativeThumbnail(candidates.toSlice())
    finishVideoThumbnail(ref candidates[selected].image, ref reader, duration)
    return #move candidates[selected].image
}

private func finishVideoThumbnail(image: *Image, reader: *Reader, duration: f64)
{
    rotatePresentedVideoImage(image, reader.streamInfo().displayRotationQuarterTurns)
    labelDuration(image, duration)
    labelVideoInformation(image, reader)
}

// Carries stream facts through the thumbnail cache to the explorer's technical reading.
func labelVideoInformation(image: *Image, reader: *Reader)
    where ends image
{
    addVideoInformation(image, VideoInfoFormatTag, reader.streamFormat().name)
    if reader.streamInfo().codecName.count
    {
        addVideoInformation(image, VideoInfoCodecTag, reader.streamInfo().codecName)
    }

    addVideoInformation(image, VideoInfoDimensionsTag, Format.toString("% × % px", reader.width(), reader.height()))
    let display = presentedVideoSize(reader)
    if display.width != reader.width() or display.height != reader.height()
    {
        addVideoInformation(image, VideoInfoDisplaySizeTag, Format.toString("% × % px", display.width, display.height))
    }

    addVideoInformation(image, VideoInfoAspectRatioTag, presentedVideoAspectRatio(reader))
    let pixelAspect = videoPixelAspectRatio(reader)
    if pixelAspect.count
    {
        addVideoInformation(image, VideoInfoPixelAspectRatioTag, pixelAspect)
    }

    let rate    = reader.frameRate()
    let average = videoRateIsAverage(reader)
    let rateTag = average ? VideoInfoAverageRateTag : VideoInfoFrameRateTag
    addVideoInformation(image, rateTag, Format.toString(average ? "%{f3} fps" : "%{f2} fps", rate.framesPerSecond()))
    if rate.denominator() > 1
    {
        addVideoInformation(image, VideoInfoRateRatioTag, Format.toString("%/%", rate.numerator(), rate.denominator()))
    }

    let cadence = distinctPresentationCadence(reader)
    if cadence > 0
    {
        addVideoInformation(image, VideoInfoCadenceTag, Format.toString("%{f3} fps", cadence))
    }

    if reader.frameCount()
    {
        addVideoInformation(image, VideoInfoFramesTag, Format.toString("%", reader.frameCount()))
    }

    let bitrate = videoBitrate(reader.sourceSizeBytes(), reader.durationInSeconds())
    if bitrate.count
    {
        addVideoInformation(image, VideoInfoBitrateTag, bitrate)
    }
}

private func addVideoInformation(image: *Image, tag, value: string)
{
    var record: ImageMetadata
    record.tag   = tag
    record.value = value
    image.metadata.add(#move record)
}

// Trims the black bands a film was encoded with, so the thumbnail shows the picture rather than the
// letterbox or pillarbox around it.
//
// Paired near-black bands can occupy almost half an axis, as portrait recordings often do.
// A small amount of compression noise is tolerated; uniformly dark scenes stay whole.
func trimLetterbox(image: *Image)
{
    let width  = image.width
    let height = image.height
    var top    = bandDepth(image, height * 45 / 100, func(image: *const Image, depth, sample: s32)->Color => image.pixelColor(sample * image.width / 32, depth))
    var bottom = bandDepth(image, height * 45 / 100, func(image: *const Image, depth, sample: s32)->Color => image.pixelColor(sample * image.width / 32, image.height - 1 - depth))
    var left   = bandDepth(image, width * 45 / 100, func(image: *const Image, depth, sample: s32)->Color => image.pixelColor(depth, sample * image.height / 32))
    var right  = bandDepth(image, width * 45 / 100, func(image: *const Image, depth, sample: s32)->Color => image.pixelColor(image.width - 1 - depth, sample * image.height / 32))
    if not top or not bottom
    {
        top    = 0
        bottom = 0
    }

    if not left or not right
    {
        left  = 0
        right = 0
    }

    if top + bottom + left + right == 0
    {
        return
    }

    image.crop(left, top, width - left - right, height - top - bottom)
}

// Returns how many lines from one edge are near black, or zero when the run reaches `limit`.
private func bandDepth(image: *const Image, limit: s32, sampleAt: func(*const Image, s32, s32)->Color)->s32
{
    var depth = 0
    while depth < limit
    {
        var dark, sum: u32
        for sample in 32
        {
            let color = sampleAt(image, depth, sample)
            let level = Math.max(color.r, Math.max(color.g, color.b))
            if level <= 48
            {
                dark += 1
            }

            sum += level
        }

        if dark < 31 or sum > 32 * 24
        {
            return depth
        }

        depth += 1
    }

    return 0
}

// Labels a thumbnail with the duration of its film, when the container states one.
private func labelDuration(image: *Image, seconds: f64)
{
    if seconds < 1
    {
        return
    }

    var record: ImageMetadata
    record.tag   = Viewer.ThumbnailDurationTag
    record.value = Format.toString("%", cast(u64, seconds))
    image.metadata.add(#move record)
}
