#global internal

using Core, Pixel

// Renders decoded pixels another way for presentation, at the size it receives them.
//
// It runs on a worker for a still picture and on the GUI thread for a movie frame, so it reads
// nothing that either can change.
public alias ImageViewPixelFilter = func||(*const Image)->Image

struct ImageViewFilterState
{
    apply:    maybe ImageViewPixelFilter
    prepared: bool        // Whether the picture shown was filtered, even without success.
    texture:  Texture     // Filtered counterpart of the uploaded picture or overview.
    task:     Swag.Task!{Image}
}

impl ImageViewFilterState
{
    mtd const isActive()->bool => .apply != null

    // Returns `image` as the active filter presents it.
    mtd const filtered(image: *const Image)->Image => image.isValid() ? .apply!(image) : Image{}
}

impl ImageView
{
    // The worker borrows the picture. All paths that replace its pixels drain this job first.
    mtd resetFilteredPicture()
    {
        let filter = ref .pixelFilter
        if filter.task.isPending()
        {
            filter.task.cancel()
            filter.task.wait()
        }

        if filter.task.isDone()
        {
            discard catch filter.task.take()
        }

        if filter.texture.isValid()
        {
            var texture = filter.texture
            filter.texture = {}
            .app().renderer.removeTexture(ref texture)
        }

        filter.prepared = false
    }

    // Returns the filtered counterpart of the uploaded picture, and prepares it when it is missing.
    //
    // It is invalid without a filter, and until the worker delivers the picture: the source then
    // stays on screen. A movie uploads filtered frames and needs no counterpart.
    mtd filteredTexture(painter: *Painter)->Texture
    {
        let filter = ref .pixelFilter
        if not filter.isActive() or
           not .surface or
           not .uploadedTexture.isValid() or
           .movie.isValid() or
           not .hasPicture()
        {
            return {}
        }

        if filter.texture.isValid()
        {
            return filter.texture
        }

        if filter.task.isDone()
        {
            filter.prepared = true
            let image = catch filter.task.take() orelse Image{}
            if image.isValid()
            {
                filter.texture = painter.renderer().addImage(image)
            }

            return filter.texture
        }

        if filter.task.isPending() or filter.prepared
        {
            return {}
        }

        let view   = me
        let width  = .uploadedTexture.width
        let height = .uploadedTexture.height
        filter.task.submit(func|view, width, height|()->Image => view.renderFilteredPicture(width, height),
                           .taskNotifier(ref filter.task))
        return {}
    }

    // Filters the picture at the size of its uploaded texture, on a worker.
    private mtd const renderFilteredPicture(width, height: s32)->Image
    {
        if Swag.isCancelled()
        {
            return {}
        }

        if let frame = .regionFrame()
        {
            let step   = Math.max(frame.width / Math.max(width, 1), 1)
            let sample = catch .regionReader.readRegion(.regionIndex, 0, 0, frame.width, frame.height, step) orelse Image{}
            return Swag.isCancelled() ? Image{} : .pixelFilter.filtered(ref sample)
        }

        if width == .image.width and height == .image.height
        {
            return .pixelFilter.filtered(ref .image)
        }

        let reduced = .image.resized(width, height, .Area)
        return Swag.isCancelled() ? Image{} : .pixelFilter.filtered(ref reduced)
    }
}

public impl ImageView
{
    // Presents pictures and movie frames through `filter`, or as decoded when it is null.
    //
    // Only what reaches the renderer changes: [[Gui.ImageView.picture]],
    // [[Gui.ImageView.pictureColor]] and copies keep the decoded pixels, and zoom, pan and
    // orientation stay as they are. A still picture is filtered on a worker, tile by tile where
    // the view decodes or uploads tiles, and its previous presentation stays visible meanwhile.
    // The filter survives image changes. Vector drawings and planar video ignore it.
    //
    // ```swag
    // view.setPixelFilter(func(image) => image.inspected({rendition: .Alpha}))
    // ```
    mtd setPixelFilter(filter: maybe ImageViewPixelFilter)
        where .pixelFilter.apply keeps filter
    {
        .tileRender.clear()
        .resetFilteredPicture()
        .pixelFilter.apply = filter
        if .movie.isValid()
        {
            .updateUploadedFrame()
        }

        .invalidate()
    }
}
