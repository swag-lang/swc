using Core, Pixel, Video

// Presents GIF frame files and MP4 pictures through the same indexed timeline contract.
#[Swag.NoCopy]
struct TimedReader
{
    frames:          Frames.Reader
    animation:       ImageReader
    animationFrames: Array!{u32}
    animationTimes:  Array!{u64}
    video:           Reader
    picture:         Image
    media:           CaptureMedia
    width:           s32
    height:          s32
    endTime:         u64
}

impl TimedReader
{
    func open(path: string, media: CaptureMedia)->TimedReader fail
    {
        var result: #returntype
        result.media = media
        if media == .Video
        {
            result.video   = try Video.Mp4.openReader(path, pictureOnly: true)
            result.width   = result.video.width()
            result.height  = result.video.height()
            result.endTime = cast(u64, Math.round(result.video.durationInSeconds() * 1_000_000))
        }
        else
        {
            result.frames  = try Frames.Reader.open(path)
            result.width   = result.frames.width
            result.height  = result.frames.height
            result.endTime = result.frames.endTime
        }

        return result
    }

    func fromAnimation(reader: #move ImageReader)->TimedReader
    {
        var result: #returntype
        result.media  = .Animation
        result.width  = reader.info.canvasWidth
        result.height = reader.info.canvasHeight
        for ref frame, index in reader.info.frames where frame.kind == .Animation
        {
            result.animationFrames.add(cast(u32, index))
            result.animationTimes.add(result.endTime)
            result.endTime += frame.durationSeconds > 0 ? cast(u64, frame.durationSeconds * 1_000_000) : 100_000
        }

        result.animation = #move reader
        return result
    }

    mtd const frameCount()->u64
    {
        if not .animationFrames.isEmpty()
        {
            return .animationFrames.count
        }

        return .media == .Video ? .video.frameCount() : .frames.frameCount()
    }

    mtd const timeOf(frame: u64)->u64
    {
        if not .animationFrames.isEmpty()
        {
            return .animationTimes[frame]
        }

        return .media == .Video ? cast(u64, Math.round(.video.frameTimestamp(frame) * 1_000_000)) : .frames.timeOf(frame)
    }

    mtd const frameAt(time: u64)->u64
    {
        if not .animationFrames.isEmpty()
        {
            var low  = 0_u64
            var high = .animationTimes.count
            while low + 1 < high
            {
                let middle = low + (high - low) / 2
                if .animationTimes[middle] <= time
                {
                    low = middle
                }
                else
                {
                    high = middle
                }
            }

            return low
        }

        if .media != .Video
        {
            return .frames.frameAt(time)
        }

        // The editor stores microseconds; include the rounded microsecond when converting back
        // to the source timescale so a frame's displayed time selects that frame again.
        return Math.min(.video.frameAtTime((cast(f64, time) + 0.5) / 1_000_000),
                        .video.frameCount() - 1)
    }

    mtd read(frame: u64)->*const Image fail
        where ends .video
    {
        if not .animationFrames.isEmpty()
        {
            .picture = try .animation.read(.animationFrames[frame])
            return ref .picture
        }

        if .media != .Video
        {
            return try .frames.read(frame)
        }

        try .video.decodeFrameInto(ref .picture, frame)
        return ref .picture
    }

    // Decodes video directly into a caller's reusable picture buffer.
    mtd readVideoInto(target: *Image, frame: u64) fail
        where ends .video
            => try .video.decodeFrameInto(target, frame)

    // Keeps the decoder's YUV planes for direct presentation by the renderer.
    mtd readVideoPlanesInto(target: *PlanarFrame, frame: u64) fail
        where ends .video
            => try .video.decodeFramePlanesInto(target, frame)
}
