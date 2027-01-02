#global internal
#global namespace Viewers.Film

using Core, Pixel, Gui, Video

// Longest side of a kept picture, in pixels: enough for the tip on a dense display.
const PreviewSide = 256_u32

// Pictures of one film kept in memory, all sizes together.
func previewBytesMax()->u64 => Hardware.memoryShare(6_u64 * 1024 * 1024)

// Larger pictures are not previewed: decoding one takes more memory than all the kept ones.
const PreviewSourcePixelsMax = 4096_u64 * 2304

// The timeline is cut into this many places, each previewed by one picture.
const PreviewPlaces = 160_u64

private
{
    const NoPlace             = Swag.U64.Max
    const PreviewReaderIdleMs = 5_000_u64     // An unused reader is closed after this long.
    const PreviewPicture      = Math.Point{160, 90}
    const PreviewPadding      = 6.0
    const PreviewTextMax      = 240.0

    const VeilTipBk: Color = 0xE0101114     // The tip is dark in both palettes: it lies over the film.
}

// One place of the timeline and the picture that stands for it.
struct PreviewTile
{
    place:   u64
    image:   Image     // Empty when the place could not be decoded.
    cost:    u64       // Milliseconds spent on it.
    lastUse: u64
}

// The previews of a film, bounded in bytes: the least recently shown one leaves first.
struct PreviewTiles
{
    tiles: Array!{PreviewTile}
    bytes: u64
    uses:  u64
}

impl PreviewTiles
{
    // Returns the picture of `place` and marks it as used, or `null`.
    mtd find(place: u64)->maybe *PreviewTile
    {
        for ref tile in .tiles where tile.place == place
        {
            .uses        += 1
            tile.lastUse = .uses
            return tile
        }

        return null
    }

    mtd add(tile: PreviewTile)
        where ends .tiles
    {
        .uses += 1
        .tiles.add(tile)
        .tiles[.tiles.count - 1].lastUse = .uses
        .bytes += tile.image.pixels.count
        while .bytes > previewBytesMax() and .tiles.count > 1
        {
            var oldest = 0_u64
            for index in 1 until .tiles.count where .tiles[index].lastUse < .tiles[oldest].lastUse
            {
                oldest = index
            }

            .bytes -= .tiles[oldest].image.pixels.count
            .tiles.removeAt(oldest)
        }
    }

    mtd clear()
        where ends .tiles
    {
        .tiles.clear()
        .bytes = 0
    }
}

// The tip above the transport: the picture near a time of the timeline, that time and its chapter.
struct TimelinePreview
{
    using wnd: Wnd

    time:    String
    chapter: String
    texture: Texture
    under:   Texture           // The picture `texture` dissolves over.
    blend:   f32 = 1           // How far `texture` has covered `under`.
    picture: Math.Point        // Room held for the picture, zero when the film is not previewed.
    place:   u64 = NoPlace
}

impl TimelinePreview
{
    func create(parent: *Wnd)->*TimelinePreview
        where ends parent.children
    {
        with let result = Wnd.create!{TimelinePreview}(parent, "scope.video.preview")
        {
            .wndFlags        |= .TopMost | .Disabled
            .backgroundStyle = .Transparent
            .hide()
        }

        return result
    }

    // Uploads the picture of a place once, and dissolves it over the one shown before. A place
    // without a picture keeps the previous one, so a sweep never blinks through an empty frame.
    mtd setPicture(tile: maybe *const PreviewTile)
    {
        if not tile or not tile.image.isValid() or tile.place == .place
        {
            return
        }

        .dropTexture(ref .under)
        .under   = .texture
        .texture = .app().renderer.addImage(tile.image)
        .place   = tile.place
        .blend   = 0

        var options: AnimationOptions
        options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds)
        discard .app().animator.animateF32(me, AnimationChannel.from("Scope.Video.Preview"), 0, 1, func(tip, value)
        {
            tip.blend = value
            tip.invalidate()
        }, options)
    }

    // Forgets the pictures of the last visit, which say nothing of the place now pointed at.
    mtd dropPictures()
    {
        .dropTexture(ref .under)
        .dropTexture(ref .texture)
        .place = NoPlace
    }

    private mtd dropTexture(texture: *Texture)
    {
        if texture.isValid()
        {
            .app().renderer.removeTexture(texture)
        }

        deref texture = {}
    }

    private mtd timeFont()->*Font => .theme().createDefaultFontFs(.themeMetrics().defaultFixedFontSize)
    private mtd wordFont()->*Font => .theme().createDefaultFont(.themeMetrics().defaultFontSize)

    // Fits the tip to its content, centred on `center` and standing on `bottom`, inside the parent.
    mtd standAt(center, bottom: f32)
    {
        let room = (unwrap .parent).clientRect()
        let mono = .timeFont()
        var line = Painter.measureString(.time, mono).width
        if not .chapter.isEmpty()
        {
            line += 8 + Math.min(Painter.measureString(.chapter, .wordFont()).width, PreviewTextMax)
        }

        let width  = Math.min(Math.max(line + 4, .picture.x) + 2 * PreviewPadding, room.width)
        let height = mono.height + 8 + (.picture.y > 0 ? .picture.y + PreviewPadding : 0)
        .setPosition({Math.round(Math.clamp(center - width * 0.5, room.x, room.right() - width)),
                      Math.round(Math.max(bottom - height, room.y)), Math.ceil(width), Math.ceil(height)})
        if not .isLocallyVisible()
        {
            discard .app().animator.fadeIn(me, Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds))
        }

        .invalidate()
    }
}

private impl IWnd for TimelinePreview
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let room    = .clientRect()
        let metrics = .themeMetrics()
        let mono    = .timeFont()
        let words   = .wordFont()
        painter.setParams(.Antialiased)
        painter.fillRoundRect(room, metrics.corner_Chip, metrics.corner_Chip, VeilTipBk)
        if .picture.y > 0
        {
            let frame = Math.Rectangle{Math.round(room.horzCenter() - .picture.x * 0.5), room.y + PreviewPadding, .picture.x, .picture.y}
            if .under.isValid() and .blend < 1
            {
                painter.drawTexture(frame, .under)
            }

            if .texture.isValid()
            {
                let opacity = cast(u8, Math.round(Math.clamp(.blend, 0, 1) * 255))
                painter.drawTexture(frame, .texture, Color.fromArgb(opacity, 255, 255, 255))
            }
        }

        // The line stands centred under the picture; a long chapter gives way before the time.
        let clock = Painter.measureString(.time, mono).width
        let left  = room.width - 2 * PreviewPadding - clock - 8
        let name  = .chapter.isEmpty() or left <= 0 ? String{} : Painter.elideString(.chapter, words, left, .deviceScale())
        let line  = clock + (name.isEmpty() ? 0 : 8 + Painter.measureString(name, words).width)
        let x     = Math.round(room.horzCenter() - line * 0.5)
        let y     = room.bottom() - (mono.height + 8) * 0.5
        painter.drawString(x, mono.opticalLineTop(y), .time, mono, VeilInk)
        if not name.isEmpty()
        {
            painter.drawString(x + clock + 8, words.opticalLineTop(y), name, words, VeilInk)
        }
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .dropPictures()
    }
}

// Decodes the picture of a place at the least cost and reduces it to its kept size.
func decodePreview(reader: *Reader, place: u64, seconds: f64)->PreviewTile fail
    where ends reader
{
    var clock: Time.Stopwatch
    clock.restart()
    var tile = PreviewTile{place: place, image: try reader.decodeKeyPicture(seconds)}

    let image = ref tile.image
    let shown = shownPictureSize(reader, image.width, image.height)
    let size  = previewSize(cast(f32, shown.width), cast(f32, shown.height), {PreviewSide, PreviewSide})
    image.resize(Math.max(1, cast(s32, size.x)), Math.max(1, cast(s32, size.y)), .Bilinear)
    rotatePresentedVideoImage(image, reader.streamInfo().displayRotationQuarterTurns)
    tile.cost = clock.elapsedMilliseconds()
    return tile
}

// Fits a picture in a box, whole and in proportion.
private func previewSize(width, height: f32, box: Math.Point)->Math.Point
{
    if width <= 0 or height <= 0
    {
        return {}
    }

    let scale = Math.min(box.x / width, box.y / height)
    return {Math.round(width * scale), Math.round(height * scale)}
}

impl Panel
{
    // Returns the time to preview: under the pointer, under a dragged knob, or at a paused seek
    // whose picture is late. Returns a negative value when nothing is asked.
    private mtd previewSeconds()->f64
    {
        let timeline = .timeline
        if not .hasFrame or
           .thumbnail or
           .retireRequested or
           .optionsOpen or
           timeline.maximum <= timeline.minimum or
           not .commands.isVisible()
        {
            return -1
        }

        if timeline.dragging
        {
            return timeline.current
        }

        if timeline.pointerX >= 0
        {
            return timeline.valueAt(timeline.pointerX)
        }

        if not .awaitingFrame or .playing
        {
            .previewSeekWait.reset()
            return -1
        }

        if not .previewSeekWait.isRunning()
        {
            .previewSeekWait.restart()
        }

        return .previewSeekWait.elapsedMilliseconds() >= .previewSeekDelay ? .currentSeconds() : -1
    }

    private mtd previewPlace(seconds: f64)->u64
    {
        let duration = .video.durationInSeconds()
        return duration > 0 ? Math.min(cast(u64, Math.max(seconds, 0) * PreviewPlaces / duration), PreviewPlaces - 1) : NoPlace
    }

    private mtd canPreviewPictures()->bool
    {
        let pixels = cast(u64, Math.max(.video.width(), 0)) * cast(u64, Math.max(.video.height(), 0))
        return pixels <= PreviewSourcePixelsMax
    }

    // Reports whether the film can spare the processor for a preview.
    //
    // While it plays, its run-ahead has to be full enough to start again after a jump; a paused
    // film owes nothing. Two previews are also spaced by what the last one cost.
    private mtd canDecodePreview()->bool
    {
        if .previewRest.isRunning() and .previewRest.elapsedMilliseconds() < .previewCost
        {
            return false
        }

        if not .playing
        {
            return true
        }

        if .awaitingFrame or .startupPaintClock.isRunning()
        {
            return false
        }

        let count = .video.frameCount()
        Sync.scopedLock(ref .queueLock)
        return .ready.count >= rebufferPictureCount(.slotCount, Hardware.processorShare(MinRebufferPictures)) or count != 0 and .nextDecode >= count
    }

    // Moves the tip with the pointer. The picture follows on the timer, so a sweep across the
    // timeline costs nothing.
    mtd showPreview()
    {
        let seconds = .previewSeconds()
        let place   = seconds < 0 ? NoPlace : .previewPlace(seconds)
        .previewWanted.store(place)
        if seconds < 0
        {
            if .preview and .preview.isLocallyVisible()
            {
                discard .app().animator.leave(.preview)
            }

            return
        }

        if not .preview
        {
            .preview = TimelinePreview.create(me)
        }

        let tip  = .preview
        let tile = .previewTiles.find(place)
        tip.time    = Viewer.timeText(seconds)
        tip.chapter = .chapters.titleAt(seconds)
        tip.picture = {}
        if not tip.isLocallyVisible()
        {
            tip.dropPictures()
        }

        // The room of the picture is the film's, held before any picture: the tip keeps one size.
        if .canPreviewPictures()
        {
            let shown = presentedVideoSize(ref .video)
            tip.picture = previewSize(cast(f32, shown.width), cast(f32, shown.height), PreviewPicture)
        }

        tip.setPicture(tile)
        let x = .surfaceToLocal(.timeline.localToSurface(Math.Point{.timeline.positionOf(cast(f32, seconds)), 0})).x
        tip.standAt(x, .clientRect().bottom() - .transportInset)
    }

    // Takes a finished preview, then asks for the one wanted now. One is decoded at a time.
    mtd updatePreview()
    {
        if .previewDecoding and .previewLoad.isDone()
        {
            .previewDecoding = false
            let place = .previewLoading
            var tile  = catch .previewLoad.take() orelse {}
            .previewCost = tile.cost
            .previewRest.restart()

            // A place that fails is remembered as empty; a request nobody wanted any more is not.
            if tile.image.isValid() or .previewWanted.load() == place
            {
                tile.place = tile.image.isValid() ? tile.place : place
                if not .previewTiles.find(tile.place)
                {
                    .previewTiles.add(#move tile)
                }
            }
        }

        .showPreview()
        let place = .previewWanted.load()
        if place != NoPlace
        {
            .previewIdle.restart()
        }
        else if not .previewDecoding and
                .previewReader.isOpen() and
                .previewIdle.elapsedMilliseconds() >= PreviewReaderIdleMs
        {
            .previewReader.close()
        }

        if place == NoPlace or
           .previewDecoding or
           not .canPreviewPictures() or
           .previewTiles.find(place) or
           not .canDecodePreview()
        {
            return
        }

        .previewDecoding = true
        .previewLoading  = place
        let step = .video.durationInSeconds() / PreviewPlaces
        .previewLoad.submit(func|view = me, step|()->PreviewTile fail
        {
            if not view.previewReader.isOpen()
            {
                view.previewReader = try Reader.open(view.openFileName, pictureOnly: true, program: view.video.programNumber())
            }

            // The pointer may have moved on while this waited its turn: serve the place it is at,
            // or nobody.
            let wanted = view.previewWanted.load()
            if wanted == NoPlace or Swag.isCancelled()
            {
                return {}
            }

            return try decodePreview(ref view.previewReader, wanted, (cast(f64, wanted) + 0.5) * step)
        }, priority: .Background)
    }
}
