#global public

using Core, Pixel

// Displays a texture, sprite-sheet animation, or encoded image set inside a window.
struct ImageRect
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        sigFrameChanged: SigArray!{func||(*Wnd)}     // Emitted after the visible animation frame changes.

        readonly
        {
            movie: Movie     // Playback state for the current content.
        }
    }

    uploadedTexture: Texture     // Renderer texture owned by this window, if any.
}

impl IWnd for ImageRect
{
    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .clear()
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        if not .movie.isValid()
        {
            return
        }

        // Advance playback and upload a newly decoded GIF frame when necessary.
        if .movie.update(.paintDeltaSeconds())
        {
            if .movie.source != .SpriteSheet
            {
                .updateUploadedFrame()
            }
        }

        let painter = evt.paintContext.painter
        let rect    = .paddedClientRect()

        let color = .themeColors().imageRect_Fg

        switch #complete .movie.source
        {
        case .None:
            break

        case .SpriteSheet:
            let icon = Icon.from(ref .movie.imgList, .movie.frameIndex, rect.width, rect.height)
            icon.paint(painter, rect.x, rect.y, color)

        case .Gif, .ImageSet:
            painter.drawTexture(rect, .uploadedTexture, color)
        }

        if .movie.frameCount > 1 and not .movie.isPaused
        {
            .invalidate()
        }
    }
}

impl ImageRect
{
    internal mtd updateUploadedFrame()
    {
        let frame = ref .movie.frame
        if not .uploadedTexture.isValid() or
           .uploadedTexture.width != frame.width or
           .uploadedTexture.height != frame.height or
           .uploadedTexture.pixelFormat != frame.pixelFormat
        {
            let uploaded = .app().renderer.addImage(deref frame)
            if not uploaded.isValid()
            {
                return
            }

            if .uploadedTexture.isValid()
            {
                var texture = .uploadedTexture
                .uploadedTexture = {}
                .app().renderer.removeTexture(ref texture)
            }

            .uploadedTexture = uploaded
        }
        else
        {
            if not .app().renderer.updateTexture(.uploadedTexture, frame.pixels.toSlice())
            {
                var texture = .uploadedTexture
                .uploadedTexture = {}
                .app().renderer.removeTexture(ref texture)
            }
        }
    }

    // Creates an empty image window.
    #[Swag.Discardable]
    func create(parent: *Wnd, position: Math.Rectangle = {}, id: maybe WndId = null)->*ImageRect
        where result keeps parent
        where ends parent.children
    {
        Swag.assert(parent != null)
        let result = Wnd.create!{ImageRect}(parent, null, position, id)
        result.movie.sigFrameChanged += func|result|(_)
        {
            result.sigFrameChanged.call(result)
            result.invalidate()
        }

        return result
    }

    // Releases renderer-owned content and restores an empty image window.
    mtd clear()
        where ends .movie.cachedFrames
        where ends .movie.frame
        where ends .movie.reader
    {
        if .uploadedTexture.isValid()
        {
            var texture = .uploadedTexture
            .uploadedTexture = {}
            .app().renderer.removeTexture(ref texture)
        }

        .movie.clear()
        .invalidate()
    }

    // Uses a borrowed image-list atlas as an animated sprite sheet.
    mtd setSpriteSheet(imageList: ImageList)
        where ends .movie.cachedFrames
        where ends .movie.frame
        where ends .movie.reader
    {
        .clear()
        .movie.setSpriteSheet(imageList)
        .movie.setPaused(false)
        .invalidate()
    }

    // Displays the first frame of a borrowed image-list atlas without animation.
    mtd setImageList(imageList: ImageList)
        where ends .movie.cachedFrames
        where ends .movie.frame
        where ends .movie.reader
    {
        .clear()
        .movie.setSpriteSheet(imageList)
        .movie.setPaused(true)
        .invalidate()
    }

    // Displays a borrowed renderer texture as one frame.
    //
    // The whole texture becomes one frame: an image rectangle shows a picture, not an animation.
    mtd setTexture(texture: Texture)
        where ends .movie.cachedFrames
        where ends .movie.frame
        where ends .movie.reader
    {
        .clear()
        .movie.setSpriteSheet(ImageList.create(texture))
        .movie.setPaused(true)
        .invalidate()
    }

    // Uploads and displays an owned copy of an image.
    //
    // Keeps the current image when the renderer cannot allocate a texture.
    mtd setImage(image: Image)
        where ends .movie.cachedFrames
        where ends .movie.frame
        where ends .movie.reader
    {
        if not image.isValid()
        {
            .clear()
            return
        }

        let uploaded = .app().renderer.addImage(image)
        if not uploaded.isValid()
        {
            return
        }

        .clear()
        .uploadedTexture = uploaded
        .movie.setSpriteSheet(ImageList.create(.uploadedTexture))
        .movie.setPaused(true)
        .invalidate()
    }

    // Selects a frame, clamping the index to the available range.
    mtd setFrameIndex(index: s32)
        where ends .movie.cachedFrames
        where ends .movie.failureReason
        where ends .movie.frame
    {
        .movie.setFrameIndex(index)
        .invalidate()
    }

    // Pauses or resumes time-based playback.
    mtd setPaused(paused: bool)
    {
        if .movie.isPaused == paused
        {
            return
        }

        .movie.setPaused(paused)
        .invalidate()
    }

    // Changes the duration of every frame, in seconds.
    mtd setFrameDuration(seconds: f32)
    {
        Swag.assert(seconds > 0, "frame duration must be positive")
        .movie.frameDurationSeconds = seconds
        .movie.usesFrameDurations   = false
    }

    // Enables or disables restart after the final frame.
    mtd setLooping(looping: bool)
    {
        .movie.loops = looping
    }

    // Loads and displays an animated GIF without changing the current content on failure.
    mtd loadGif(fileName: string) fail
        where ends .movie.failureReason
        where ends .movie.frame
        where ends .movie.reader
    {
        try .loadMovie(fileName)
    }

    // Loads a registered image set; animations play and independent images start paused.
    mtd loadMovie(fileName: string) fail
        where ends .movie.failureReason
        where ends .movie.frame
        where ends .movie.reader
        where drops Movie
    {
        var movie: Movie
        try movie.load(fileName)
        let uploaded = .app().renderer.addImage(movie.frame)
        if not uploaded.isValid()
        {
            fail Pixel.RenderResourceError{"renderer cannot allocate the movie texture"}
        }

        if .uploadedTexture.isValid()
        {
            var texture = .uploadedTexture
            .uploadedTexture = {}
            .app().renderer.removeTexture(ref texture)
        }

        // The new movie plays the way this window was told to, for the listeners it already has.
        swap(ref .movie, ref movie)
        swap(ref .movie.sigFrameChanged, ref movie.sigFrameChanged)
        swap(ref .movie.sigDecodeFailed, ref movie.sigDecodeFailed)
        .movie.loops                = movie.loops
        .movie.usesEncodedLoops     = movie.usesEncodedLoops
        .movie.usesFrameDurations   = movie.usesFrameDurations
        .movie.frameDurationSeconds = movie.frameDurationSeconds
        .movie.cachesFrames         = movie.cachesFrames
        .movie.maxCacheBytes        = movie.maxCacheBytes
        .uploadedTexture = uploaded
        .invalidate()
    }
}
