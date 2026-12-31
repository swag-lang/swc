#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Film

using Core, Video

// ISO-BMFF's rate comes from its time-to-sample table, which includes the last sample's duration.
func videoRateIsAverage(reader: *const Reader)->bool => reader.streamFormat().matches("video.mp4")

// Reports a distinct uniform presentation cadence for a bounded, fully checked MP4 index.
// The final sample's duration contributes to the average but does not define a PTS interval.
func distinctPresentationCadence(reader: *const Reader)->f64
{
    const MaximumCheckedFrames = 65_536_u64
    let frames = reader.frameCount()
    if not videoRateIsAverage(reader) or frames < 3 or frames > MaximumCheckedFrames
    {
        return 0
    }

    let first    = reader.frameTimestamp(0)
    let interval = (reader.frameTimestamp(frames - 1) - first) / cast(f64, frames - 1)
    if interval <= 0 or not Math.isFinite(interval)
    {
        return 0
    }

    let rate = 1 / interval
    if Math.isEqualEpsilon(rate, reader.frameRate().framesPerSecond(), 0.0005)
    {
        return 0
    }

    var previous = first
    for index in 1 until frames
    {
        let current = reader.frameTimestamp(index)
        if current <= previous or not Math.isEqualEpsilon(current - previous, interval, 0.000_000_001)
        {
            return 0
        }

        previous = current
    }

    return rate
}
