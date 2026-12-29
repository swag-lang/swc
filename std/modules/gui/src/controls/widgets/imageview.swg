#global public

using Core, Pixel

// Chooses which extent of the picture [[Gui.ImageView]] matches to its viewport in fitted mode.
enum ImageViewFit
{
    Whole      // The complete picture stays visible.
    Width      // The picture spans the viewport's width; a tall one is panned vertically.
    Height     // The picture spans the viewport's height; a wide one is panned horizontally.
}

// Displays a still image or image set with viewer-oriented zooming and panning.
//
// The view owns its image data and renderer texture. Mouse-wheel zoom is centred on the pointer,
// dragging pans the content, and a double click toggles between fitted and actual size.
struct ImageView
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        sigZoomChanged:      SigArray!{func||(*Wnd)}     // Emitted after the effective zoom changes.
        sigPanChanged:       SigArray!{func||(*Wnd)}     // Emitted after a pan gesture or explicit pan offset changes the centre.
        sigFrameChanged:     SigArray!{func||(*Wnd)}     // Emitted after an animation frame changes.
        sigTransformChanged: SigArray!{func||(*Wnd)}     // Emitted after the temporary view transform changes.
        sigDecodeFailed:     SigArray!{func||(*Wnd)}     // Emitted once when frame decoding fails; movie.failureReason contains the error.

        readonly
        {
            zoom:       f32  = 1              // Requested scale outside fitted mode.
            isFitted:   bool = true           // Whether the image is scaled to the available viewport.
            fit:        ImageViewFit          // Extent matched to the viewport in fitted mode.
            gridZoom:   f32                   // Smallest scale showing the pixel grid, or zero without one.
            panOffset:  Math.Point            // Image-centre offset from the viewport centre, in logical units.
            movie:      Movie                 // Image-set playback state, or an empty movie for a still image.
            rotationQuarterTurns: u32         // Clockwise quarter turns applied to the displayed content.
            isMirrored: bool                  // Whether the displayed content is reflected before rotation.
            sampling:   InterpolationMode     // How texels are read when the picture is scaled.
        }
    }

    image:                Image          // Still image owned by the view, empty for a planar picture.
    uploadedTexture:      Texture        // Renderer texture for the current still, movie or planar frame.
    isPanning:            bool           // Whether the left mouse button currently pans the image.
    previousTexture:      Texture
    previousBounds:       Math.Rectangle
    previousOpacity:      f32
    pictureFade:          AnimationHandle
    transformMotion:      AnimationHandle
    fromRect:             Math.Rectangle
    turnOffset:           f32
    remaining:            f32
    lastPointer:          Math.Point     // Previous surface position of a pan gesture.
    reportedMovieFailure: bool

    drawing:      Svg.Drawing
    regionReader: ImageReader
    regionIndex:  u32
    tileRender:   ImageViewTileRender
    fitPreview:   ImageViewFitPreview
    pixelFilter:  ImageViewFilterState
    tiledImage:   bool

    // Size of the planar picture the view shows, in its own pixels.
    //
    // Such a picture never becomes an image: the renderer keeps it in the layout the decoder
    // produced and converts it where it samples, so the view knows its geometry and nothing else.
    planarWidth:  s32
    planarHeight: s32

    // Chroma subsampling of the planar texture that is up: its plane textures are sized from it,
    // so a picture that changes it needs a new texture rather than an upload into this one.
    planarChromaShift:      s32
    planarFullHeightChroma: bool
    planarHasAlpha:         bool     // Whether the planar picture on screen has an opacity.

    // Size the content is laid out and drawn at, when that is not its own pixel size.
    //
    // A picture whose samples are not square is stored with fewer or more columns than it is
    // shown with. Zero on either axis means the content states its own shape.
    displayWidth:  s32
    displayHeight: s32
}

private impl ImageView
{
    mtd const currentImage()->*const Image
    {
        if .movie.isValid()
        {
            return ref .movie.frame
        }

        return ref .image
    }

    // Reports whether the view holds a vector document rather than a bitmap.
    internal mtd const hasDrawing()->bool => .drawing.width > 0 and .drawing.height > 0

    // Reports whether the view has something to paint, whatever kind of content it holds.
    internal mtd const hasContent()->bool => .hasPicture() or .planarWidth > 0 or .hasDrawing()

    internal mtd const regionFrame()->maybe *const ImageFrameInfo
    {
        return .regionReader.isOpen() ? ref .regionReader.info.frames[.regionIndex] : null
    }

    // Returns the size the content is laid out and drawn at.
    //
    // That is its own pixel size unless a caller stated another one, which is what a picture
    // whose samples are not square needs: the texture keeps every sample it was given and the
    // rectangle it is drawn into carries the shape.
    mtd const sourceSize()->struct { width, height: s32 }
    {
        if .displayWidth > 0 and .displayHeight > 0
        {
            return {width: .displayWidth, height: .displayHeight}
        }

        if .hasDrawing()
        {
            return {width: cast(s32, Math.max(Math.round(.drawing.width), 1.0_f32)), height: cast(s32, Math.max(Math.round(.drawing.height), 1.0_f32))}
        }

        if let frame = .regionFrame()
        {
            return {width: frame.width, height: frame.height}
        }

        let source = .currentImage()
        if source.isValid()
        {
            return {width: source.width, height: source.height}
        }

        return {width: .planarWidth, height: .planarHeight}
    }

    // Returns the axis-aligned size after the temporary view transform.
    internal mtd const contentSize()->struct { width, height: s32 }
    {
        let source = .sourceSize()
        if .rotationQuarterTurns & 1
        {
            return {width: source.height, height: source.width}
        }

        return source
    }

    // Reports whether the content can move at all: on an axis where it is smaller than the
    // padded viewport it moves inside it, on one where it is larger it moves under it.
    mtd const canPan()->bool
    {
        let range = .panRange()
        return range.x >= 0.5 or range.y >= 0.5
    }

    // Returns how far the content centre may stand from the viewport centre on each axis.
    //
    // The picture never leaves the view: smaller than the viewport, it stays wholly inside it;
    // larger, it keeps covering it. Either way the margin is the difference of the two extents.
    internal mtd const panRange()->Math.Point
    {
        if not .hasContent()
        {
            return {}
        }

        let size   = .contentSize()
        let client = .paddedClientRect()
        let scale  = .effectiveZoom()
        return {Math.abs(client.width - size.width * scale) * 0.5, Math.abs(client.height - size.height * scale) * 0.5}
    }

    // Returns `offset` held inside [[Gui.ImageView.panRange]].
    mtd const clampPan(offset: Math.Point)->Math.Point
    {
        let range = .panRange()
        return {Math.clamp(offset.x, -range.x, range.x), Math.clamp(offset.y, -range.y, range.y)}
    }

    // Brings the stored offset back inside the range after the zoom or the viewport changed.
    mtd keepPanInRange()
    {
        let offset = .clampPan(.panOffset)
        if offset != .panOffset
        {
            .panOffset = offset
            .sigPanChanged.call(me)
        }
    }

    // Returns the untransformed draw rectangle centred inside the transformed content bounds.
    internal mtd const sourceRect()->Math.Rectangle
    {
        let content = .contentRect()
        let source  = .sourceSize()
        let scale   = .effectiveZoom()
        let width   = source.width * scale
        let height  = source.height * scale
        return Math.Rectangle{content.horzCenter() - width * 0.5, content.vertCenter() - height * 0.5, width, height}
    }

    // Composes the source-space reflection and rotation beneath the window's paint transform.
    internal mtd const transformedPaint(base: Math.Transform2, center: Math.Point)->Math.Transform2
    {
        var result = Math.Transform2.Identity
        if .isMirrored
        {
            result.multiply(Math.Transform2.createScale(-1, 1, center.x, center.y))
        }

        if .rotationQuarterTurns
        {
            var rotation: Math.Transform2
            switch .rotationQuarterTurns
            {
            case 1: rotation = {0, 1, -1, 0, center.x + center.y, center.y - center.x}
            case 2: rotation = {-1, 0, 0, -1, 2 * center.x, 2 * center.y}
            case 3: rotation = {0, -1, 1, 0, center.x - center.y, center.y + center.x}
            }

            result.multiply(rotation)
        }

        result.multiply(base)
        return result
    }

    // Draws the visible edges of the source pixels, in a tone that reads over light and dark ones.
    mtd paintPixelGrid(painter: *Painter, client: Math.Rectangle)
    {
        if not .showsPixelGrid()
        {
            return
        }

        let content = .contentRect()
        let visible = Math.Rectangle.intersect(client, content)
        let frame   = .regionFrame()
        let image   = .currentImage()
        let turned  = (.rotationQuarterTurns & 1) != 0
        let across  = frame ? frame.width : image.width
        let down    = frame ? frame.height : image.height
        let pitchX  = content.width / cast(f32, turned ? down : across)
        let pitchY  = content.height / cast(f32, turned ? across : down)
        let hair    = 1 / painter.contentScale()
        let tone    = Color{r: 128, g: 128, b: 128, a: 150}

        let firstX = cast(s32, Math.ceil((visible.x - content.x) / pitchX))
        let lastX  = cast(s32, Math.floor((visible.right() - content.x) / pitchX))
        for index in firstX until Math.max(lastX + 1, firstX)
        {
            let x = painter.snapToDeviceX(content.x + cast(f32, index) * pitchX)
            painter.fillRect(Math.Rectangle{x, visible.y, hair, visible.height}, tone)
        }

        let firstY = cast(s32, Math.ceil((visible.y - content.y) / pitchY))
        let lastY  = cast(s32, Math.floor((visible.bottom() - content.y) / pitchY))
        for index in firstY until Math.max(lastY + 1, firstY)
        {
            let y = painter.snapToDeviceY(content.y + cast(f32, index) * pitchY)
            painter.fillRect(Math.Rectangle{visible.x, y, visible.width, hair}, tone)
        }
    }

    // Uploads the pixels of the still image again.
    mtd refreshUploadedImage()
    {
        let renderer = .app().renderer
        if .uploadedTexture.pixelFormat == .image.pixelFormat
        {
            if not renderer.updateTexture(.uploadedTexture, nnPixels(.image.pixels.buffer))
            {
                var texture = .uploadedTexture
                .uploadedTexture = {}
                renderer.removeTexture(ref texture)
            }

            return
        }

        // The texture of a linear image holds encoded colors in another format, so it is made anew.
        let uploaded = renderer.addImage(.image)
        var texture = .uploadedTexture
        .uploadedTexture = uploaded
        renderer.removeTexture(ref texture)
    }

    mtd updateUploadedFrame()
    {
        var filtered: Image
        if .pixelFilter.isActive()
        {
            filtered = .pixelFilter.filtered(ref .movie.frame)
        }

        let frame = filtered.isValid() ? ref filtered : ref .movie.frame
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
            if not .app().renderer.updateTexture(.uploadedTexture, nnPixels(frame.pixels.buffer))
            {
                var texture = .uploadedTexture
                .uploadedTexture = {}
                .app().renderer.removeTexture(ref texture)
            }
        }
    }

    // Publish geometry and signals once. Only the texture moves between the two
    // rectangles, so intermediate scales never cause another decode or layout.
    mtd const paintedSource()->Math.Rectangle
    {
        var rect = .sourceRect()
        if .remaining > 0
        {
            rect.x      += (.fromRect.x - rect.x) * .remaining
            rect.y      += (.fromRect.y - rect.y) * .remaining
            rect.width  += (.fromRect.width - rect.width) * .remaining
            rect.height += (.fromRect.height - rect.height) * .remaining
        }

        return rect
    }

    mtd stopTransform()
    {
        if .previousTexture.isValid()
        {
            .app().animator.cancel(.pictureFade)
        }

        if .remaining > 0
        {
            .app().animator.cancel(.transformMotion)
            .remaining = 0
        }
    }

    mtd settleTransform(origin: Math.Rectangle, turns: f32 = 0)
    {
        if not .image.isValid() or .tiledImage or .hasDrawing() or .movie.isValid() or
           .gridZoom > 0 or .isPanning or .app().isReducedMotion() or origin.isEmpty()
        {
            return
        }

        if turns == 0 and origin == .sourceRect()
        {
            return
        }

        .fromRect   = origin
        .turnOffset = turns
        let metrics = .themeMetrics()
        var options: AnimationOptions
        options.duration = Time.Duration.fromSeconds(turns == 0 ? metrics.motion_QuickSeconds : metrics.motion_PageSeconds)
        options.easing   = .EaseOut
        .transformMotion = .app().animator.animateF32(me, AnimationChannel.from("Gui.Image.Transform"), 1, 0,
            func(view, value) { view.remaining = value }, options,
            func|view = me|(_) { view.remaining = 0 })
    }

    mtd applyZoom(value: f32, anchor: maybe *const Math.Point = null)
    {
        .stopTransform()
        let oldZoom = .effectiveZoom()
        let oldRect = .contentRect()

        .isFitted = false
        .fit      = .Whole
        .zoom     = Math.clamp(value, MinZoom, MaxZoom)

        if anchor and oldRect.width > 0 and oldRect.height > 0 and oldZoom > 0
        {
            let point  = anchor
            let ratioX = (point.x - oldRect.x) / oldRect.width
            let ratioY = (point.y - oldRect.y) / oldRect.height
            let next   = .contentRect()
            .panOffset.x += point.x - (next.x + next.width * ratioX)
            .panOffset.y += point.y - (next.y + next.height * ratioY)
        }

        // The pixel under the pointer stays put only as far as the picture can stay in view.
        .keepPanInRange()

        if oldZoom != .effectiveZoom()
        {
            .sigZoomChanged.call(me)
        }

        .invalidate()
    }

    // Zooms to `target`, one step from the scale shown, unless the step heads past a limit the
    // image already stands at. Any explicit zoom is clamped inside the limits, so a picture fitted
    // beyond one would otherwise move the other way: a zoom in that shrinks it.
    mtd stepZoom(target: f32, anchor: maybe *const Math.Point = null)
    {
        if target > .effectiveZoom() ? .canZoomIn() : .canZoomOut()
        {
            .applyZoom(target, anchor)
        }
    }

    mtd applyTransform(quarterTurns: u32, mirrored: bool)
    {
        .stopTransform()
        .rotationQuarterTurns = quarterTurns & 3
        .isMirrored = mirrored
        .panOffset  = {}
        .sigTransformChanged.call(me)
        .sigZoomChanged.call(me)
        .invalidate()
    }
}

impl IWnd for ImageView
{
    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .clear()
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .stopTransform()
        .keepPanInRange()
        if .isFitted
        {
            .sigZoomChanged.call(me)
        }
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if evt.task == ref .tileRender.task or
           evt.task == ref .fitPreview.task or
           evt.task == ref .pixelFilter.task
        {
            .invalidate()
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let client  = .clientRect()

        if .movie.isValid() and .movie.update(.paintDeltaSeconds())
        {
            .updateUploadedFrame()
            .sigFrameChanged.call(me)
        }

        if not .reportedMovieFailure and not .movie.failureReason.isEmpty()
        {
            .reportedMovieFailure = true
            .sigDecodeFailed.call(me)
        }

        let fit = .areaFittedTexture(painter)
        if .hasDrawing() or (.tiledImage and not fit.isValid())
        {
            .paintTiledContent(painter, client)
            .paintPixelGrid(painter, client)
            return
        }

        if .tiledImage
        {
            .tileRender.cancel()
        }

        var texture  = fit.isValid() ? fit : .uploadedTexture
        let filtered = .filteredTexture(painter)
        if filtered.isValid()
        {
            texture = filtered
        }

        if not .hasContent() or not texture.isValid()
        {
            painter.fillRect(client, .themeColors().view_Bk)
            return
        }

        let source      = .currentImage()
        let destination = .contentRect()
        let sourceRect  = .paintedSource()
        let moving      = .remaining > 0
        let tint        = .themeColors().imageRect_Fg
        let transparent = source.isValid() ? source.pixelFormat.hasAlpha() and texture.pixelFormat.hasAlpha() :
                          .planarWidth and .planarHasAlpha

        // A picture that covers the view with opaque samples hides the ground completely, and a
        // video repaints this view as many times a second as it has frames. Filling first would
        // be one whole-view fill per frame that nothing can ever see.
        if moving or transparent or not tint.isOpaque() or not destination.contains(client)
        {
            painter.fillRect(client, .themeColors().view_Bk)
        }

        let sampling = painter.interpolationMode()
        painter.setInterpolationMode(.sampling)
        defer painter.setInterpolationMode(sampling)
        if moving
        {
            let base   = painter.transform()
            let center = sourceRect.center()
            var transform = .transformedPaint(Math.Transform2.Identity, center)
            transform.multiply(Math.Transform2.createRotation(Math.toRadians(.turnOffset * 90 * .remaining), center.x, center.y))
            transform.multiply(base)
            painter.setTransform(transform)
            if transparent
            {
                painter.fillRect(sourceRect, Brush.createHatch(.CheckBoardLarge, .themeColors().colorPicker_BackAlpha))
            }

            painter.drawTexture(sourceRect, texture, tint)
            painter.setTransform(base)
            return
        }

        if transparent
        {
            painter.fillRect(destination, Brush.createHatch(.CheckBoardLarge, .themeColors().colorPicker_BackAlpha))
        }

        if .rotationQuarterTurns or .isMirrored
        {
            let base = painter.transform()
            painter.setTransform(.transformedPaint(base, Math.Point{sourceRect.horzCenter(), sourceRect.vertCenter()}))
            painter.drawTexture(sourceRect, texture, tint)
            painter.setTransform(base)
        }
        else
        {
            painter.drawTexture(sourceRect, texture, tint)
        }

        .paintPixelGrid(painter, client)
        if .previousTexture.isValid() and .previousOpacity > 0
        {
            // Fade each pixel once. Painting the ground across both images first
            // would darken their overlap halfway through the transition.
            let old = Math.Rectangle.intersect(client, .previousBounds)
            let ground = .themeColors().view_Bk.withAlphaF32(.previousOpacity)
            if old.y > client.y
            {
                painter.fillRect({client.x, client.y, client.width, old.y - client.y}, ground)
            }

            if old.bottom() < client.bottom()
            {
                painter.fillRect({client.x, old.bottom(), client.width, client.bottom() - old.bottom()}, ground)
            }

            if old.x > client.x
            {
                painter.fillRect({client.x, old.y, old.x - client.x, old.height}, ground)
            }

            if old.right() < client.right()
            {
                painter.fillRect({old.right(), old.y, client.right() - old.right(), old.height}, ground)
            }

            painter.drawTexture(.previousBounds, .previousTexture, tint.withAlphaF32(.previousOpacity))
        }

        if .movie.isValid() and .movie.frameCount > 1 and not .movie.isPaused
        {
            .invalidate()
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        switch evt.kind
        {
        case .Wheel:
            if not .hasContent()
            {
                evt.accepted = false
                return
            }

            let factor = evt.delta.y > 0 ? 1.12_f32 : 1.0_f32 / 1.12
            let anchor = .surfaceToLocal(evt.surfacePos)
            let origin = .paintedSource()
            .stepZoom(.effectiveZoom() * factor, ref anchor)
            if Math.trunc(evt.delta.y) == evt.delta.y
            {
                .settleTransform(origin)
            }

        case .DoubleClick where evt.button == .Left:
            let origin = .paintedSource()
            if .isFitted
            {
                .actualSize()
            }
            else
            {
                .zoomToFit()
            }

            .settleTransform(origin)

        case .Pressed where evt.button == .Left:
            .stopTransform()
            if not .canPan()
            {
                return
            }

            .isPanning   = true
            .lastPointer = evt.surfacePos
            .captureMouse()

        case .Move:
            if not .isPanning
            {
                if .canPan()
                {
                    .app().setFrameCursor(Cursor.from(.Hand))
                }

                return
            }

            .setPanOffset(.panOffset + evt.surfacePos - .lastPointer)
            .lastPointer = evt.surfacePos

        case .Released where evt.button == .Left:
            if .isPanning
            {
                .isPanning = false
                .releaseMouse()
            }

        default:
            evt.accepted = false
        }
    }
}

impl ImageView
{
    const MinZoom = 0.02_f32     // Smallest supported scale.
    const MaxZoom = 64.0_f32     // Largest supported scale.

    // Smallest distance between two lines of the pixel grid, in logical units.
    const MinGridSpacing = 4.0_f32

    // Creates an empty image viewer.
    #[Swag.Discardable]
    func create(parent: *Wnd, position: Math.Rectangle = {}, id: maybe WndId = null)->*ImageView
        where result keeps parent
        where ends parent.children
    {
        Swag.assert(parent != null)
        let result = Wnd.create!{ImageView}(parent, null, position, id)
        result.focusPolicy = .Click
        return result
    }

    // Returns where the picture is shown, in local coordinates, zoom and pan included.
    //
    // A host can tell the picture from the margin around it. Returns an empty rectangle while
    // nothing is shown.
    mtd const contentRect()->Math.Rectangle
    {
        if not .hasContent()
        {
            return {}
        }

        let size   = .contentSize()
        let client = .paddedClientRect()
        let scale  = .effectiveZoom()

        var result: #returntype
        result.width  = size.width * scale
        result.height = size.height * scale
        result.x      = client.horzCenter() - result.width * 0.5 + .panOffset.x
        result.y      = client.vertCenter() - result.height * 0.5 + .panOffset.y
        return result
    }

    // Takes the texture of a retiring still view to cover a short change of pictures.
    //
    // Both views must belong to the same application. Call immediately before destroying
    // `previous`. Unsupported transforms, rapid changes and reduced motion skip the fade.
    // The texture is released on completion, interruption or destruction.
    mtd fadeFromRetiringPicture(previous: *ImageView)
    {
        if previous == me or previous.app() != .app() or .app().isReducedMotion() or
           not .canFadePicture() or not previous.canFadePicture()
        {
            return
        }

        .previousBounds           = previous.contentRect()
        .previousTexture          = previous.uploadedTexture
        previous.uploadedTexture  = {}
        var options: AnimationOptions
        options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds)
        options.easing   = .EaseOut
        .pictureFade = .app().animator.animateF32(me, AnimationChannel.from("Gui.Image.Previous"), 1, 0,
            func(view, value) { view.previousOpacity = value }, options,
            func|view = me|(_)
            {
                if view.previousTexture.isValid()
                {
                    var texture = view.previousTexture
                    view.previousTexture = {}
                    view.app().renderer.removeTexture(ref texture)
                }
            })
    }

    private mtd canFadePicture()->bool =>
        .image.isValid() and .uploadedTexture.isValid() and not .movie.isValid() and
        not .tiledImage and not .hasDrawing() and not .isMirrored and not .rotationQuarterTurns and
        not .pixelFilter.isActive() and not .previousTexture.isValid() and .gridZoom == 0 and
        not .app().animator.isActive(.transformMotion) and not .pictureHasAlpha()

    // Releases renderer-owned content and restores an empty fitted view.
    mtd clear()
        where ends .movie.cachedFrames
        where ends .image
        where ends .movie.frame
        where ends .movie.reader
    {
        .stopTransform()
        .resetFittedPreview()
        if .uploadedTexture.isValid()
        {
            var texture = .uploadedTexture
            .uploadedTexture = {}
            .app().renderer.removeTexture(ref texture)
        }

        .movie.clear()
        .clearDrawing()
        Swag.drop(ref .image, 1)
        Swag.init(ref .image, 1)
        .planarWidth          = 0
        .planarHeight         = 0
        .zoom                 = 1
        .isFitted             = true
        .fit                  = .Whole
        .panOffset            = {}
        .rotationQuarterTurns = 0
        .isMirrored           = false
        .invalidate()
    }

    // Displays a vector document and fits it to the viewport.
    //
    // The view owns `drawing` and uses its view box for zoom, pan, fit, and orientation.
    // Pass a full-view-box raster in `displayCache` to show immediately while visible
    // regions are rendered at the display resolution.
    //
    // ```swag
    // view.setDrawing(try Svg.Drawing.parse(source))
    // ```
    mtd setDrawing(drawing: Svg.Drawing, displayCache: Image = {})
        where .drawing keeps drawing.instances
        where .drawing keeps drawing.primitives
        where .drawing keeps drawing.texts
        where ends .movie.cachedFrames
        where ends .image
        where ends .movie.frame
        where ends .movie.reader
    {
        let uploaded = displayCache.isValid() ? .app().renderer.addImage(displayCache) : Texture{}
        .clear()
        .drawing         = drawing
        .uploadedTexture = uploaded
        .zoomToFit()
    }

    // Displays an owned copy of `image` and fits it to the viewport.
    //
    // Keeps the current image when the renderer cannot allocate a texture.
    mtd setImage(image: Image)
        where ends .movie.cachedFrames
        where ends .image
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
        .image = image
        .uploadedTexture = uploaded
        .zoomToFit()
    }

    // Borrows the renderer texture of the picture currently presented.
    //
    // The view may replace the resource on its next update. Use the returned texture immediately
    // with the same renderer. For tiled content, this returns the overview texture if supplied.
    // Returns an invalid texture when the view has no such texture.
    mtd const presentationTexture()->Texture => .uploadedTexture

    // Returns a bitmap of the displayed vector drawing with its longer side at most `maxSide`.
    //
    // The caller owns the pixels. Returns an empty image when no drawing is displayed.
    mtd rasterizeDrawing(maxSide: s32)->Image
    {
        if not .hasDrawing() or maxSide <= 0
        {
            return {}
        }

        // A visible-region job may be updating the drawing's geometry caches.
        .tileRender.task.wait()
        let scale  = Math.min(1, cast(f32, maxSide) / Math.max(.drawing.width, .drawing.height))
        let width  = Math.max(1, cast(s32, Math.round(.drawing.width * scale)))
        let height = Math.max(1, cast(s32, Math.round(.drawing.height * scale)))
        return .drawing.rasterize(width, height, 1)
    }

    // Takes a reader and displays one image by decoding visible regions on demand.
    //
    // `overview`, when supplied, must depict the entire image before view transforms. The view
    // borrows it for the upload and owns `reader` after success. Returns false if `index` cannot
    // be decoded regionally or the overview cannot be uploaded. On failure both values stay
    // unchanged. On success the view fits the new picture to the viewport.
    mtd takeImageReader(reader: *ImageReader, index: u32, overview: maybe *const Image = null)->bool
        where .regionReader keeps reader
        where ends .movie.cachedFrames
        where ends .image
        where ends .movie.frame
        where ends .movie.reader
        where ends reader
    {
        if not reader.canReadRegion(index)
        {
            return false
        }

        var uploaded: Texture
        if overview and overview.isValid()
        {
            uploaded = .app().renderer.addImage(deref overview)
            if not uploaded.isValid()
            {
                return false
            }
        }

        .clear()
        .regionReader    = #move deref reader
        .regionIndex     = index
        .tiledImage      = true
        .uploadedTexture = uploaded
        .zoomToFit()
        return true
    }

    // Reports whether the view shows a bitmap with readable source pixels.
    mtd const hasPicture()->bool => .regionReader.isOpen() or .picture() != null

    // Reports whether the source bitmap has an alpha channel.
    mtd const pictureHasAlpha()->bool
    {
        if let frame = .regionFrame()
        {
            return frame.pixelFormat.hasAlpha()
        }

        let bitmap = .picture()
        return bitmap != null and bitmap.pixelFormat.hasAlpha()
    }

    // Returns the decoded bitmap shown by the view, before rotation, mirroring, and zoom.
    //
    // This is the decoded still image or current movie frame. Returns null for a drawing,
    // a region-backed bitmap, or an empty view. Use [[Gui.ImageView.readPicture]] to obtain
    // owned pixels for any bitmap.
    mtd const picture()->maybe *const Image
    {
        if .hasDrawing()
        {
            return null
        }

        let image = .currentImage()
        return image.isValid() ? image : null
    }

    // Returns owned pixels for the source bitmap before rotation, mirroring, and zoom.
    //
    // Copies the current decoded picture or decodes the complete indexed image. Returns an
    // empty image when there is no bitmap. May fail when the source cannot be decoded.
    mtd const readPicture()->Image fail
    {
        if let bitmap = .picture()
        {
            return deref bitmap
        }

        if let frame = .regionFrame()
        {
            return try .regionReader.readRegion(.regionIndex, 0, 0, frame.width, frame.height)
        }

        return {}
    }

    // Reads a color at zero-based source coordinates before rotation, mirroring, and zoom.
    //
    // Returns `found: false` outside the bitmap, when decoding fails, or when there is no bitmap.
    mtd const pictureColor(x, y: s32)->struct {color: Color, found: bool}
    {
        var result: #returntype
        if x < 0 or y < 0
        {
            return result
        }

        if let bitmap = .picture()
        {
            if x < bitmap.width and y < bitmap.height
            {
                return {bitmap.pixelColor(x, y), true}
            }
        }
        else if let frame = .regionFrame()
        {
            if x < frame.width and y < frame.height
            {
                let sample = catch .regionReader.readRegion(.regionIndex, x, y, 1, 1) orelse Image{}
                if sample.isValid()
                {
                    return {sample.pixelColor(0, 0), true}
                }
            }
        }

        return result
    }

    // Returns the pixel of the content drawn under `local`, a point in the view's own
    // coordinates, through the zoom, the pan, the rotation and the mirror the view shows.
    //
    // The coordinates count the content's own pixels from its top-left corner, before any view
    // transform: the samples of a bitmap, or the units of a drawing. `inside` is false where the
    // point falls beside the content or the view holds none.
    mtd const pixelAt(local: Math.Point)->struct { x: s32, y: s32, inside: bool }
    {
        var result: #returntype
        if not .hasContent()
        {
            return result
        }

        let content = .remaining > 0 ? .paintedSource() : .contentRect()
        let scale   = .remaining > 0 ? content.width / Math.max(1, .sourceSize().width) : .effectiveZoom()
        if scale <= 0
        {
            return result
        }

        // Undo the rotation, then the mirror, about the centre of the content, in source units.
        var dx = (local.x - content.horzCenter()) / scale
        var dy = (local.y - content.vertCenter()) / scale
        if .remaining > 0 and .turnOffset != 0
        {
            let angle = Math.toRadians(.turnOffset * 90 * .remaining)
            let x = dx
            dx = x * Math.cos(angle) + dy * Math.sin(angle)
            dy = dy * Math.cos(angle) - x * Math.sin(angle)
        }

        for _ in .rotationQuarterTurns % 4
        {
            let x = dx
            dx = dy
            dy = -x
        }

        if .isMirrored
        {
            dx = -dx
        }

        let source = .sourceSize()
        var x      = dx + cast(f32, source.width) * 0.5
        var y      = dy + cast(f32, source.height) * 0.5
        if x < 0 or y < 0 or x >= cast(f32, source.width) or y >= cast(f32, source.height)
        {
            return result
        }

        // A picture shown at another shape than its samples maps back onto them.
        let image = .currentImage()
        if image.isValid() and (image.width != source.width or image.height != source.height)
        {
            x = x * cast(f32, image.width) / cast(f32, source.width)
            y = y * cast(f32, image.height) / cast(f32, source.height)
        }
        else if let frame = .regionFrame()
        {
            x = x * cast(f32, frame.width) / cast(f32, source.width)
            y = y * cast(f32, frame.height) / cast(f32, source.height)
        }

        result.x      = cast(s32, Math.floor(x))
        result.y      = cast(s32, Math.floor(y))
        result.inside = true
        return result
    }

    // Takes an image's pixel storage and fits it to the viewport.
    //
    // `image` is left empty after a successful upload; on GPU allocation failure both values
    // stay unchanged. Use this after a one-shot decode when the caller has no reason to
    // retain a second pixel buffer; use [[Gui.ImageView.setImage]] when the caller keeps its own
    // independent image. A valid `overview` covering the whole image enables on-demand upload
    // of visible tiles. The view borrows the overview only during this call.
    mtd takeImage(image: *Image, overview: maybe *const Image = null)
        where .image keeps image
        where ends .movie.cachedFrames
        where ends .image
        where ends .movie.frame
        where ends .movie.reader
        where ends image
    {
        if not image.isValid()
        {
            .clear()
            return
        }

        let tiled    = overview and overview.isValid()
        let renderer = .app().renderer
        let uploaded = tiled ? renderer.addImage(deref unwrap overview) : renderer.addImage(deref image)
        if not uploaded.isValid()
        {
            return
        }

        .clear()
        swap(ref .image, ref deref image)
        .uploadedTexture = uploaded
        .tiledImage      = tiled
        .zoomToFit()
    }

    // Updates a still image while reusing its renderer texture and viewing position.
    //
    // `image` is borrowed for the call and its pixels are copied. When its dimensions or pixel
    // format differ from the current still image, this behaves like [[Gui.ImageView.setImage]]
    // and fits the replacement to the viewport. An animated image is replaced by a still one.
    mtd updateImage(image: *const Image)
        where .image keeps image
        where ends .movie.cachedFrames
        where ends .image
        where ends .movie.frame
        where ends .movie.reader
    {
        if not image.isValid()
        {
            .clear()
            return
        }

        if .movie.isValid() or
           not .image.isValid() or
           not .uploadedTexture.isValid() or
           image.width != .image.width or
           image.height != .image.height or
           image.pixelFormat != .image.pixelFormat
        {
            .setImage(deref image)
            return
        }

        if .tiledImage
        {
            .replaceImage(deref image, 1)
            return
        }

        .resetFittedPreview()
        Memory.copy(.image.pixels.storage(), image.pixels.storage(), .image.byteCount)
        .image.setColorEncoding(image.colorEncoding)
        .refreshUploadedImage()
        .invalidate()
    }

    // States the size the content is shown at, whatever size it is stored in.
    //
    // A picture mastered for a television standard stores samples that are not square: 720 by 576
    // samples shown across sixteen units by nine. Pass that shown size here and the view lays out
    // and draws the picture with it; pass zero to go back to the content's own size. The texture
    // is untouched, so nothing is resampled twice.
    //
    // ```swag
    // view.setDisplaySize(reader.displayWidth(), reader.displayHeight())
    // ```
    mtd setDisplaySize(width, height: s32)
    {
        if width == .displayWidth and height == .displayHeight
        {
            return
        }

        .displayWidth  = Math.max(width, 0)
        .displayHeight = Math.max(height, 0)
        if .isFitted
        {
            .zoomToFit()
        }

        .invalidate()
    }

    // Displays a planar picture, which the renderer converts while it draws.
    //
    // This is what a video stream should reach the screen through. Converting a picture to packed
    // RGB costs more processor time at high resolutions than decoding it did, and none of it is
    // needed: the renderer holds the planes the decoder produced and converts them where it
    // samples. The view never owns the picture, so `view` is borrowed for the call alone.
    //
    // ```swag
    // try reader.decodeFramePlanesInto(ref picture, index)
    // let planes = picture.view()
    // view.updateVideoFrame(ref planes)
    // ```
    mtd updateVideoFrame(view: *const YuvPlanarView)
        where ends .movie.cachedFrames
        where ends .image
        where ends .movie.frame
        where ends .movie.reader
    {
        if view.width <= 0 or view.height <= 0
        {
            .clear()
            return
        }

        if .movie.isValid() or
           .image.isValid() or
           not .uploadedTexture.isValid() or
           .uploadedTexture.pixelFormat.isPacked() or
           view.width != .planarWidth or
           view.height != .planarHeight or
           view.chromaShift != .planarChromaShift or
           view.fullHeightChroma != .planarFullHeightChroma
        {
            let uploaded = .app().renderer.addImage(view)
            if not uploaded.isValid()
            {
                return
            }

            .clear()
            .planarWidth            = view.width
            .planarHeight           = view.height
            .planarChromaShift      = view.chromaShift
            .planarFullHeightChroma = view.fullHeightChroma
            .planarHasAlpha         = view.alpha != null
            .uploadedTexture        = uploaded
            .zoomToFit()
            return
        }

        .planarHasAlpha = view.alpha != null
        if not .app().renderer.updateTexture(.uploadedTexture, view)
        {
            var texture = .uploadedTexture
            .uploadedTexture = {}
            .app().renderer.removeTexture(ref texture)
        }

        .invalidate()
    }

    // Displays a PQ or HLG picture, which the renderer converts to sRGB.
    //
    // It behaves as the overload for a [[Pixel.YuvPlanarView]], for the high dynamic range films of a player.
    mtd updateVideoFrame(view: *const HdrPlanarView)
        where ends .movie.cachedFrames
        where ends .image
        where ends .movie.frame
        where ends .movie.reader
    {
        if view.width <= 0 or view.height <= 0
        {
            .clear()
            return
        }

        let hasAlpha = view.alpha != null
        if .movie.isValid() or
           .image.isValid() or
           not .uploadedTexture.isValid() or
           not .uploadedTexture.pixelFormat.isPacked() or
           view.width != .planarWidth or
           view.height != .planarHeight or
           view.chromaShift != .planarChromaShift or
           view.fullHeightChroma != .planarFullHeightChroma or
           hasAlpha != .planarHasAlpha
        {
            let uploaded = .app().renderer.addImage(view)
            if not uploaded.isValid()
            {
                return
            }

            .clear()
            .planarWidth            = view.width
            .planarHeight           = view.height
            .planarChromaShift      = view.chromaShift
            .planarFullHeightChroma = view.fullHeightChroma
            .planarHasAlpha         = hasAlpha
            .uploadedTexture        = uploaded
            .zoomToFit()
            return
        }

        if not .app().renderer.updateTexture(.uploadedTexture, view)
        {
            var texture = .uploadedTexture
            .uploadedTexture = {}
            .app().renderer.removeTexture(ref texture)
        }

        .invalidate()
    }

    // Displays `image` by exchanging pixel storage with the view instead of copying it.
    //
    // A source that produces a new picture many times a second — a decoded video stream, a
    // camera, a live render — otherwise pays a full copy of every picture on the very thread
    // that has to present it, and at high resolutions that copy is the same order of magnitude
    // as the upload it feeds. Here the view takes the pixels of `image` and leaves its own in
    // their place, so the caller keeps a buffer of exactly the right shape to produce the next
    // picture into and nothing is copied.
    //
    // `image` must carry the geometry and pixel format the view is already showing. Anything
    // else behaves like [[Gui.ImageView.setImage]], which copies and refits.
    //
    // ```swag
    // try decoder.decodeFrameInto(ref frame, index)
    // view.exchangeImage(ref frame)     // `frame` now owns the picture that just left the screen
    // ```
    mtd exchangeImage(image: *Image)
        where .image keeps image
        where image keeps me
        where ends .movie.cachedFrames
        where ends .image
        where ends .movie.frame
        where ends .movie.reader
        where ends image.metadata
        where ends image.pixels
        where drops Image
    {
        if not image.isValid()
        {
            .clear()
            return
        }

        if .movie.isValid() or
           not .image.isValid() or
           not .uploadedTexture.isValid() or
           image.width != .image.width or
           image.height != .image.height or
           image.pixelFormat != .image.pixelFormat
        {
            .setImage(deref image)
            return
        }

        if .tiledImage
        {
            let uploaded = .app().renderer.addImage(deref image)
            if not uploaded.isValid()
            {
                return
            }

            .clearDrawing()
            .resetFittedPreview()
            var texture = .uploadedTexture
            .uploadedTexture = {}
            .app().renderer.removeTexture(ref texture)
            .uploadedTexture = uploaded
            swap(ref .image, image)
            .invalidate()
            return
        }

        .resetFittedPreview()
        swap(ref .image, image)
        .refreshUploadedImage()
        .invalidate()
    }

    // Replaces the image with another rendering of the same content, keeping the view.
    //
    // A viewer whose content is scalable — a document page, a drawing — does not zoom by
    // magnifying pixels: it rasterizes again at the resolution it is now being shown at, so
    // the result stays as sharp as the display allows. What it must not do is lose the
    // reader's place while doing so. `scaleRatio` is how much larger the new image is than
    // the one it replaces, which is what lets the zoom follow the content instead of the
    // pixel count and leaves the visible region exactly where it was.
    //
    // ```swag
    // let sharper = renderPage(pageIndex, newScale)
    // view.replaceImage(sharper, newScale / oldScale)
    // ```
    mtd replaceImage(image: Image, scaleRatio: f32)
        where ends .movie.cachedFrames
        where ends .image
        where ends .movie.frame
        where ends .movie.reader
    {
        if scaleRatio <= 0 or not image.isValid()
        {
            .setImage(image)
            return
        }

        let uploaded = .app().renderer.addImage(image)
        if not uploaded.isValid()
        {
            return
        }

        .clearForReplacement(scaleRatio)
        .image = image
        .uploadedTexture = uploaded
        .sigZoomChanged.call(me)
        .invalidate()
    }

    // Takes `image` as a new rendering of the current content while preserving the view.
    //
    // Preserves the view as in [[Gui.ImageView.replaceImage]]. A whole-image `overview` enables
    // tiled upload as in [[Gui.ImageView.takeImage]]. The caller keeps its image if texture
    // allocation fails.
    mtd takeReplacementImage(image: *Image, scaleRatio: f32, overview: maybe *const Image = null)
        where .image keeps image
        where ends .movie.cachedFrames
        where ends .image
        where ends .movie.frame
        where ends .movie.reader
        where ends image
    {
        if scaleRatio <= 0 or not image.isValid()
        {
            .takeImage(image, overview)
            return
        }

        let tiled    = overview and overview.isValid()
        let renderer = .app().renderer
        let uploaded = tiled ? renderer.addImage(deref unwrap overview) : renderer.addImage(deref image)
        if not uploaded.isValid()
        {
            return
        }

        .clearForReplacement(scaleRatio)
        swap(ref .image, ref deref image)
        .uploadedTexture = uploaded
        .tiledImage      = tiled
        .sigZoomChanged.call(me)
        .invalidate()
    }

    private mtd clearForReplacement(scaleRatio: f32)
    {
        let fitted = .isFitted
        let fit    = .fit
        let scaled = .zoom / scaleRatio
        let offset = .panOffset
        let turns  = .rotationQuarterTurns
        let mirror = .isMirrored
        .clear()
        .isFitted   = fitted
        .fit        = fit
        .zoom       = Math.clamp(scaled, MinZoom, MaxZoom)
        .panOffset  = offset
        .rotationQuarterTurns = turns
        .isMirrored = mirror
    }

    // Loads an animated GIF and fits its first frame to the viewport.
    //
    // Existing content remains unchanged when decoding fails.
    mtd loadGif(fileName: string) fail
        where ends .image
        where ends .movie.failureReason
        where ends .movie.frame
        where ends .movie.reader
    {
        try .loadMovie(fileName)
    }

    // Loads a registered image set and fits its representative image to the viewport, preserving content on failure.
    mtd loadMovie(fileName: string) fail
        where ends .image
        where ends .movie.failureReason
        where ends .movie.frame
        where ends .movie.reader
    {
        var movie: Movie
        try movie.load(fileName)

        if not .exchangeMovie(ref movie)
        {
            fail Pixel.RenderResourceError{"renderer cannot allocate the movie texture"}
        }
    }

    // Displays a prepared movie by exchanging its owned decoding state with the view.
    //
    // This is the publication counterpart to loading or decoding a [[Gui.Movie]] outside the GUI
    // thread. On return, `movie` owns the content that previously belonged to the view, or an
    // empty movie when the view had none. An invalid movie clears the view. Returns false and
    // preserves both values when the renderer cannot allocate the first frame.
    mtd exchangeMovie(movie: *Movie)->bool
        where .movie keeps movie
        where movie keeps .movie
        where movie keeps .movie.reader
        where ends .image
        where ends .movie.failureReason
        where ends .movie.frame
        where ends .movie.reader
        where ends movie.failureReason
        where ends movie.frame
        where ends movie.reader
        where drops Movie
    {
        var uploaded: Texture
        if movie.isValid()
        {
            uploaded = .app().renderer.addImage(.pixelFilter.isActive() ? .pixelFilter.filtered(ref movie.frame) : movie.frame)
            if not uploaded.isValid()
            {
                return false
            }
        }

        if .uploadedTexture.isValid()
        {
            var texture = .uploadedTexture
            .uploadedTexture = {}
            .app().renderer.removeTexture(ref texture)
        }

        .clearDrawing()
        .resetFittedPreview()
        Swag.drop(ref .image, 1)
        Swag.init(ref .image, 1)
        .planarWidth, .planarHeight = 0
        swap(ref .movie, movie)
        .reportedMovieFailure = false
        .uploadedTexture      = uploaded
        .isFitted             = true
        .fit                  = .Whole
        .zoom                 = 1
        .panOffset            = {}
        .sigZoomChanged.call(me)
        .invalidate()
        return true
    }

    // Returns the scale currently used to paint the image.
    mtd const effectiveZoom()->f32
    {
        if not .hasContent()
        {
            return 1
        }

        return .isFitted ? .fittedZoom() : .zoom
    }

    // Returns the scale that fits the current content into the padded viewport.
    //
    // [[Gui.ImageView.fit]] names the extent matched to the viewport. The scale uses the content's display dimensions and orientation. Returns one before
    // content or a viewport is available.
    mtd const fittedZoom()->f32
    {
        let client = .paddedClientRect()
        if not .hasContent() or client.width <= 0 or client.height <= 0
        {
            return 1
        }

        let size   = .contentSize()
        let across = client.width / size.width
        let down   = client.height / size.height
        switch #complete .fit
        {
        case .Whole:  return Math.min(across, down)
        case .Width:  return across
        case .Height: return down
        }
    }

    // Sets an explicit image scale and leaves fitted mode.
    mtd setZoom(value: f32)
    {
        .applyZoom(value)
    }

    // Increases the current image scale by one viewer step, up to [[Gui.ImageView.MaxZoom]].
    //
    // Nothing changes while [[Gui.ImageView.canZoomIn]] is false.
    mtd zoomIn()
    {
        let origin = .paintedSource()
        .stepZoom(.effectiveZoom() * 1.25)
        .settleTransform(origin)
    }

    // Decreases the current image scale by one viewer step, down to [[Gui.ImageView.MinZoom]].
    //
    // Nothing changes while [[Gui.ImageView.canZoomOut]] is false.
    mtd zoomOut()
    {
        let origin = .paintedSource()
        .stepZoom(.effectiveZoom() / 1.25)
        .settleTransform(origin)
    }

    // Reports whether [[Gui.ImageView.zoomIn]] would enlarge the image: it is shown below
    // [[Gui.ImageView.MaxZoom]].
    //
    // A host disables its zoom-in command when this is false. A small image fitted to a large
    // viewport can already show past the limit.
    mtd const canZoomIn()->bool => .effectiveZoom() < MaxZoom

    // Reports whether [[Gui.ImageView.zoomOut]] would shrink the image: it is shown above
    // [[Gui.ImageView.MinZoom]].
    //
    // A host disables its zoom-out command when this is false. A large image fitted to a small
    // viewport can already show below the limit.
    mtd const canZoomOut()->bool => .effectiveZoom() > MinZoom

    // Fits the image to the viewport, whole or along one extent, and recentres it.
    //
    // The scale follows the viewport until an explicit zoom replaces it.
    mtd zoomToFit(fit = ImageViewFit.Whole)
    {
        .stopTransform()
        .isFitted  = true
        .fit       = fit
        .panOffset = {}
        .sigZoomChanged.call(me)
        .invalidate()
    }

    // Sets the image-centre offset from the viewport centre in logical units, without changing zoom.
    //
    // Like pointer panning, the offset is held so the picture never leaves the view: inside it
    // while smaller, covering it while larger.
    mtd setPanOffset(offset: Math.Point)
    {
        .stopTransform()
        let clamped = .clampPan(offset)
        if .panOffset == clamped
        {
            return
        }

        .panOffset = clamped
        .sigPanChanged.call(me)
        .invalidate()
    }

    // Chooses how texels are read when the picture is scaled.
    //
    // `.Pixel`, the default, keeps every source pixel a flat square. `.Linear` blends neighbours.
    // The choice survives image changes.
    mtd setSampling(mode: InterpolationMode)
    {
        if .sampling == mode
        {
            return
        }

        .sampling = mode
        .tileRender.clear()
        .invalidate()
    }

    // Draws the edges of the source pixels over a picture shown at `minimumZoom` or larger.
    //
    // Zero removes the grid. No line is drawn while the edges would stand closer than
    // [[Gui.ImageView.MinGridSpacing]], and a vector drawing, which has no pixels, shows none.
    // The choice survives image changes.
    mtd setPixelGrid(minimumZoom: f32)
    {
        .gridZoom = Math.max(minimumZoom, 0)
        .invalidate()
    }

    // Reports whether the pixel grid is drawn over the picture at its current scale.
    mtd const showsPixelGrid()->bool
    {
        let scale = .effectiveZoom()
        return .gridZoom > 0 and .hasPicture() and scale >= Math.max(.gridZoom, MinGridSpacing)
    }

    // Displays one image pixel per logical unit and recentres it.
    mtd actualSize()
    {
        .panOffset = {}
        .applyZoom(1)
    }

    // Rotates the displayed content clockwise without changing its source pixels.
    mtd rotateClockwise()
    {
        if not .hasContent()
        {
            return
        }

        let origin = .paintedSource()
        .applyTransform(.rotationQuarterTurns + 1, .isMirrored)
        .settleTransform(origin, -1)
    }

    // Rotates the displayed content counter-clockwise without changing its source pixels.
    mtd rotateCounterClockwise()
    {
        if not .hasContent()
        {
            return
        }

        let origin = .paintedSource()
        .applyTransform(.rotationQuarterTurns + 3, .isMirrored)
        .settleTransform(origin, 1)
    }

    // Reflects the displayed content across the viewport's vertical axis.
    mtd mirrorHorizontally()
    {
        if not .hasContent()
        {
            return
        }

        .applyTransform((4 - .rotationQuarterTurns) & 3, not .isMirrored)
    }

    // Reflects the displayed content across the viewport's horizontal axis.
    mtd mirrorVertically()
    {
        if not .hasContent()
        {
            return
        }

        .applyTransform((6 - .rotationQuarterTurns) & 3, not .isMirrored)
    }

    // Removes every temporary rotation and reflection without changing zoom.
    mtd resetTransform()
    {
        if not .rotationQuarterTurns and not .isMirrored
        {
            return
        }

        .applyTransform(0, false)
    }

    // Pauses or resumes image-set playback.
    mtd setPaused(paused: bool)
    {
        .movie.setPaused(paused)
        .invalidate()
    }

    // Selects one image, clamped to the available frame range.
    mtd setFrameIndex(index: s32)
    {
        let previousIndex = .movie.frameIndex
        .movie.setFrameIndex(index)
        if .movie.isValid()
        {
            .updateUploadedFrame()
        }

        if .movie.frameIndex != previousIndex
        {
            .sigFrameChanged.call(me)
        }

        .invalidate()
    }
}
