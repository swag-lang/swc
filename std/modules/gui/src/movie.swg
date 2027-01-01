#global public

using Core, Core.Errors, Pixel

// Identifies the backing source of a [[Gui.Movie]].
enum MovieSource
{
    None            // No source is loaded.
    SpriteSheet     // Frames are cells of an [[Gui.ImageList]] atlas.
    Gif             // Frames are decoded from an animated GIF.
    ImageSet        // Frames are decoded through a [[Pixel.ImageReader]].
}

// Plays a sprite sheet or an encoded image set as a sequence of frames.
struct Movie
{
    public
    {
        cachesFrames:         bool = true                   // Whether decoded image-set frames are kept, within `maxCacheBytes`, for later playback and seeking.
        loops:                bool = true                   // Whether playback restarts at the first frame after the last one.
        isPaused:             bool                          // Whether time-based frame advancement is suspended.
        frameDurationSeconds: f32  = 0.05                   // Display duration of a sprite-sheet frame or of a frame with no encoded duration, in seconds; must be positive.
        usesFrameDurations         = true                   // Whether encoded frame durations are honored; when `false`, every frame lasts `frameDurationSeconds`.
        usesEncodedLoops           = true                   // Whether a looping animation stops after its encoded play count.
        maxCacheBytes:        u64  = 64 * 1024 * 1024_u64 // Minimum budget of cached pixel bytes; zero disables frame caching.
        sigFrameChanged:      SigArray!{func||(*Movie)}     // Emitted after the current frame changes, through playback or a seek.
        sigDecodeFailed:      SigArray!{func||(*Movie)}     // Emitted when a frame fails to decode after loading; playback pauses and `failureReason` says why.

        // Where the movie is. Playback advances `frameIndex` and `frame`; seek with `setFrameIndex`.

        readonly
        {
            frameCount:    s32        // Number of frames in the source.
            frameIndex:    s32        // Index of the current frame.
            frame:         Image      // Decoded pixels of the current image-set frame; invalid for a sprite sheet.
            failureReason: String     // Last frame decoding failure, empty once a frame decodes or a source loads.
        }
    }

    // The source the frames come from, and the decoding state that walks it.
    source:              MovieSource = None     // Kind of source the movie plays.
    imgList:             ImageList              // Frames of an image-list source.
    reader:              ImageReader            // Decoder of an image-set source, open while one is loaded.
    cachedFrames:        Array!{Image}          // Decoded image-set frames retained when caching is enabled.
    elapsedFrameSeconds: f32                    // Time accumulated toward the next frame.
    dirtyFrame:          bool                   // Whether a seek changed the current frame.
    cachedBytes:         u64                    // Pixel bytes held by `cachedFrames`.
    completedLoops:      u32                    // Playback cycles completed since the last load, seek, or resume.
}

private impl Movie
{
    mtd cacheBudget()->u64 => .maxCacheBytes ? Hardware.memoryShare(.maxCacheBytes) : 0

    mtd cacheFrame(index: s32, frame: Image)
    {
        let budget = .cacheBudget()
        if .cachesFrames and
           cast(u64, index) == .cachedFrames.count and
           .cachedBytes <= budget and
           frame.byteCount <= budget - .cachedBytes
        {
            .cachedFrames.add(frame)
            .cachedBytes += frame.byteCount
        }
    }

    mtd decodeFrame(index: s32)->bool
    {
        if cast(u64, index) < .cachedFrames.count
        {
            .frame = .cachedFrames[index]
        }
        else
        {
            var frame = catch .reader.read(cast(u32, index)) as e
            {
                .failureReason = Errors.message(e)
                .isPaused      = true
                .sigDecodeFailed.call(me)
                return false
            }

            .frame = #move frame
            .cacheFrame(index, .frame)
        }

        .failureReason.clear()
        return true
    }

    mtd nextFrame()->bool
    {
        if .frameCount <= 1
        {
            return false
        }

        var nextIndex = .frameIndex + 1
        if nextIndex == .frameCount
        {
            .completedLoops += 1
            if not .loops or
               (.usesEncodedLoops and
                .reader.isOpen() and
                .reader.info.loopCount and
                .completedLoops >= .reader.info.loopCount)
            {
                .isPaused = true
                return false
            }

            nextIndex = 0
        }

        switch #complete .source
        {
        case .None:
            break

        case .SpriteSheet:
            break

        case .Gif, .ImageSet:
            if not .decodeFrame(nextIndex)
            {
                return false
            }
        }

        .frameIndex = nextIndex
        .sigFrameChanged.call(me)
        return true
    }
}

impl Movie
{
    // Unloads the source and its cached frames, and resets the playback position.
    //
    // The playback settings, `isPaused` included, keep their values.
    mtd clear()
        where ends .cachedFrames
        where ends .frame
        where ends .reader
    {
        Swag.drop(ref .imgList, 1)
        Swag.init(ref .imgList, 1)
        .reader.close()
        Swag.drop(ref .cachedFrames, 1)
        Swag.init(ref .cachedFrames, 1)
        Swag.drop(ref .frame, 1)
        Swag.init(ref .frame, 1)

        .source              = .None
        .frameCount          = 0
        .frameIndex          = 0
        .elapsedFrameSeconds = 0
        .dirtyFrame          = false
        .cachedBytes         = 0
        .completedLoops      = 0
        .failureReason.clear()
    }

    // Plays the frames of the atlas `imageList` describes, from the first one.
    //
    // `imageList` must be valid. The movie keeps a copy of the description, but the texture stays
    // owned by the caller and must outlive the movie. `isPaused` keeps its value.
    mtd setSpriteSheet(imageList: ImageList)
        where ends .cachedFrames
        where ends .frame
        where ends .reader
    {
        Swag.assert(imageList.isValid(), "image list is invalid")
        .clear()
        .source     = .SpriteSheet
        .imgList    = imageList
        .frameCount = .imgList.frameCount
    }

    // Loads the image file `fileName` as the frame source, leaving the movie unchanged on failure.
    //
    // Any image format registered with Pixel is accepted. An animation starts playing with its
    // encoded timing. An independent image set starts paused at its representative image and can
    // be browsed with [[Gui.Movie.setFrameIndex]]. The decode options apply to all frames. Fails when
    // the file cannot be read or indexed, or when its representative image cannot be decoded.
    mtd load(fileName: string, options: DecodeOptions = {}) fail
        where ends .cachedFrames
        where ends .frame
        where ends .reader
    {
        var reader = try ImageReader.load(fileName, options)
        try .loadReader(#move reader)
    }

    // Loads the frames of an encoded image from memory. The movie owns the retained source.
    //
    // The logical filename hints at the format. The same decode and frame-selection options
    // apply as for [[Gui.Movie.load]]. A failure leaves the movie unchanged.
    mtd decode(fileName: string, bytes: [..] const u8, options: DecodeOptions = {}) fail
        where ends .cachedFrames
        where ends .frame
        where ends .reader
    {
        var reader = try ImageReader.decode(fileName, bytes, options)
        try .loadReader(#move reader)
    }

    private mtd loadReader(reader: #move ImageReader) fail
    {
        let firstIndex = reader.info.representativeIndex
        var firstFrame = try reader.read(firstIndex)
        .clear()
        .source     = .ImageSet
        .reader     = #move reader
        .frameCount = cast(s32, .reader.info.frames.count)
        .frameIndex = cast(s32, firstIndex)
        .frame      = #move firstFrame
        .isPaused   = not .isAnimated()
        .cacheFrame(.frameIndex, .frame)
    }

    // Reports whether the encoded source contains timed animation frames.
    //
    // A sprite sheet answers `false`.
    mtd const isAnimated()->bool => .reader.isOpen() and .reader.info.frames[0].kind == .Animation

    // Returns the number of complete playback cycles since loading, seeking to another frame, or resuming.
    //
    // A cycle completes after the final frame's display duration, including when playback stops
    // there. Seeking alone never completes a cycle, and a single-frame source never completes one.
    // Use this with `loops = false` to handle the end once and decide whether to replay, retain
    // the final frame, or replace the content.
    mtd const completedLoopCount()->u32 => .completedLoops

    // Returns the description of the current frame, or `null` when no image set is loaded.
    //
    // The description belongs to the movie and stays valid until it loads another source or is
    // cleared.
    mtd const frameInfo()->maybe *const ImageFrameInfo
    {
        if not .reader.isOpen()
        {
            return null
        }

        return ref .reader.info.frames[cast(u32, .frameIndex)]
    }

    // Returns indexed image metadata without decoding that image's pixels.
    //
    // Readers use this for item selectors that must describe independent pages, variants, layers,
    // and texture subresources without eagerly decoding a collection.
    mtd const frameInfo(index: s32)->maybe *const ImageFrameInfo
    {
        if not .reader.isOpen() or index < 0 or index >= .frameCount
        {
            return null
        }

        return ref .reader.info.frames[cast(u32, index)]
    }

    // Returns how long the current frame is displayed, in seconds.
    //
    // The encoded duration applies when `usesFrameDurations` is set and that duration is positive;
    // otherwise the frame lasts `frameDurationSeconds`.
    mtd const currentFrameDuration()->f32
    {
        if .usesFrameDurations and .reader.isOpen()
        {
            let duration = .reader.info.frames[cast(u32, .frameIndex)].durationSeconds
            if duration > 0
            {
                return cast(f32, duration)
            }
        }

        return .frameDurationSeconds
    }

    // Predecodes the leading animation frames that fit the cache budget, preserving the displayed frame.
    //
    // Call this on a loading worker before publishing a movie to a GUI control. It does nothing
    // unless the source is an animation and `cachesFrames` is set. Fails when a frame cannot be
    // decoded; the frames cached before it stay cached.
    mtd prepareCache() fail
        where ends .cachedFrames
    {
        if not .isAnimated() or not .cachesFrames
        {
            return
        }

        while .cachedFrames.count < cast(u64, .frameCount)
        {
            let budget = .cacheBudget()
            if .cachedBytes > budget or .frame.byteCount > budget - .cachedBytes
            {
                break
            }

            let index = cast(s32, .cachedFrames.count)
            let frame = try .reader.read(cast(u32, index))
            .cacheFrame(index, frame)
        }
    }

    // Reports whether a playable source is loaded.
    mtd const isValid()->bool
    {
        switch #complete .source
        {
        case .None:           return false
        case .SpriteSheet:    return .imgList.isValid()
        case .Gif, .ImageSet: return .frame.isValid()
        }
    }

    // Shows the frame at `index`, clamped to the loaded frame range.
    //
    // Does nothing without a valid source or when that frame is already current. A seek restarts
    // the display time of the frame and the completed cycle count, then emits `sigFrameChanged`.
    // When the frame fails to decode, the current one stays, playback pauses, and
    // `sigDecodeFailed` is emitted.
    mtd setFrameIndex(index: s32)
        where ends .cachedFrames
        where ends .failureReason
        where ends .frame
    {
        if not .isValid()
        {
            return
        }

        let targetIndex = Math.clamp(index, 0, .frameCount - 1)
        if targetIndex == .frameIndex
        {
            return
        }

        switch #complete .source
        {
        case .None:
            break

        case .Gif, .ImageSet:
            if not .decodeFrame(targetIndex)
            {
                return
            }

        case .SpriteSheet:
            break
        }

        .frameIndex          = targetIndex
        .dirtyFrame          = true
        .elapsedFrameSeconds = 0
        .completedLoops      = 0
        .sigFrameChanged.call(me)
    }

    // Pauses or resumes time-based playback.
    //
    // Resuming resets [[Gui.Movie.completedLoopCount]].
    mtd setPaused(paused: bool)
    {
        .isPaused = paused
        if not paused
        {
            .completedLoops = 0
        }
    }

    // Advances playback by `deltaSeconds` and reports whether the visible state changed.
    //
    // Answers `true` when the frame changed since the previous update, through playback or a seek,
    // and when playback stopped during this update, at the end of its last cycle or on a decode
    // failure. `deltaSeconds` must not be negative.
    mtd update(deltaSeconds: f32)->bool
        where ends .cachedFrames
        where ends .failureReason
        where ends .frame
    {
        Swag.assert(deltaSeconds >= 0, "frame delta cannot be negative")
        Swag.assert(.frameDurationSeconds > 0, "frame duration must be positive")

        let wasDirty = .dirtyFrame
        .dirtyFrame = false

        if .isPaused
        {
            return wasDirty
        }

        var hasChanged = false
        .elapsedFrameSeconds += deltaSeconds
        while not .isPaused and .elapsedFrameSeconds >= .currentFrameDuration()
        {
            .elapsedFrameSeconds -= .currentFrameDuration()
            if not .nextFrame()
            {
                .elapsedFrameSeconds = 0
                break
            }

            hasChanged = true
        }

        return hasChanged or wasDirty or .isPaused
    }
}
