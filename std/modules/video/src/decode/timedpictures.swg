//! Format: Format-neutral picture track of a container that states a time with every picture.
//! Supported: The time of each picture, the picture shown at a time, the average or usual rate, and the display size.
//! Not supported: This file does not parse a container nor decode a picture format.
//! Role: This file owns the timeline of an indexed picture track that is known whole when a stream opens.
//
#global #[Swag.StrictSafety]
#global internal

using Core, Core.Errors, Pixel

// Returns the rate of `count` pictures whose first and last times are `span` ticks apart, in a
// clock of `clockRate` ticks a second. `declared` is what the stream states, when it does.
func measuredFrameRate(count: u64, span: s64, clockRate: u64, declared: FrameRate)->FrameRate fail
{
    let intervals = count - 1
    if not intervals or span <= 0
    {
        return declared.isValid() ? declared : try FrameRate.create(25, 1)
    }

    // Times are rounded to a tick. The usual rate that explains them best within that rounding is
    // the rate the stream was made at.
    let usual: [9] FrameRate = [
        declared,
        try FrameRate.create(24_000, 1001), try FrameRate.create(24, 1), try FrameRate.create(25, 1),
        try FrameRate.create(30_000, 1001), try FrameRate.create(30, 1), try FrameRate.create(50, 1),
        try FrameRate.create(60_000, 1001), try FrameRate.create(60, 1)]
    var nearest: FrameRate
    var distance = 1.5_f64
    for rate, index in usual where rate.isValid()
    {
        let expected = cast(f64, intervals) * cast(f64, clockRate) / rate.framesPerSecond()
        let error    = Math.abs(expected - cast(f64, span))
        if error <= distance
        {
            nearest  = rate
            distance = error
            if not index
            {
                break
            }
        }
    }

    if nearest.isValid()
    {
        return nearest
    }

    // Halve both terms until they fit, which keeps far more precision than the times have.
    var numerator   = intervals * clockRate
    var denominator = cast(u64, span)
    let divisor     = cast(u64, try Math.gcd(cast(s64, numerator), cast(s64, denominator)))
    numerator   /= divisor
    denominator /= divisor
    while numerator > Swag.U32.Max or denominator > Swag.U32.Max
    {
        numerator   >>= 1
        denominator >>= 1
    }

    return try FrameRate.create(cast(u32, numerator), Math.max(cast(u32, denominator), 1))
}

#[Swag.NoCopy]
struct TimedPictures
{
    video:     PictureStream
    clockRate: u64     // Ticks of a presentation time in one second.
    origin:    s64     // Time of the first picture, where the timeline of the reader starts.
    end:       s64     // Time at which the last picture ends.
}

impl TimedPictures
{
    // Places the pictures of `video`, which is open, and describes them in `info`. A picture lasts
    // as long as the others do on average.
    mtd describe(clockRate: u64, declared: FrameRate, info: *StreamInfo) fail
        where info.codecName keeps .video.dnxhd
        where info.codecName keeps .video.vc1.decoder
    {
        let count = .video.frameCount()
        if not count
        {
            fail InvalidFormatError{"video track has no picture"}
        }

        .clockRate = clockRate
        .origin    = .video.presentationTimeAtRank(0)
        let last = .video.presentationTimeAtRank(count - 1)
        let span = last - .origin
        info.frameRate  = try measuredFrameRate(count, span, clockRate, declared)
        info.frameCount = count
        .end = last + Math.max(cast(s64, Math.round(cast(f64, clockRate) / info.frameRate.framesPerSecond())), 1)

        let geometry = .video.geometry()
        info.width              = geometry.width
        info.height             = geometry.height
        info.sampleAspectWidth  = geometry.sampleAspectWidth
        info.sampleAspectHeight = geometry.sampleAspectHeight
        let display = .video.displaySize(info.width, info.height)
        info.displayWidth  = display.width
        info.displayHeight = display.height
        switch .video.kind
        {
        case .Avc:       info.codecName = "H.264 / AVC"
        case .Hevc:      info.codecName = "H.265 / HEVC"
        case .Mpeg4:     info.codecName = "MPEG-4 Part 2"
        case .RealVideo: info.codecName = "RealVideo 4"
        case .Vp8:       info.codecName = "VP8"
        case .Vp9:       info.codecName = "VP9"
        case .Av1:       info.codecName = "AV1"
        case .Mpeg2:     info.codecName = Mpeg2.codecName(.video.mpeg2.decoder.sequence.isMpeg1)
        case .ProRes:    info.codecName = "Apple ProRes"
        case .Vc1:       info.codecName = .video.vc1.decoder.codecName()
        case .Dnxhd:     info.codecName = .video.dnxhd.codecName()
        }
    }

    mtd const originSeconds()->f64 => .clockRate ? cast(f64, .origin) / cast(f64, .clockRate) : 0

    mtd const timeOf(rank: u64)->f64
    {
        if not .clockRate
        {
            return 0
        }

        let ticks = rank < .video.frameCount() ? .video.presentationTimeAtRank(rank) : .end
        return cast(f64, ticks - .origin) / cast(f64, .clockRate)
    }

    mtd const rankAt(seconds: f64)->u64
    {
        if not .clockRate or seconds < 0 or seconds != seconds
        {
            return 0
        }

        var low  = 0_u64
        var high = .video.frameCount()
        if seconds >= .timeOf(high)
        {
            return high
        }

        while low < high
        {
            let middle = low + (high - low) / 2
            if .timeOf(middle) <= seconds
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low ? low - 1 : 0
    }
}
