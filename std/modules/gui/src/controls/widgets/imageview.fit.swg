#global internal

using Core, Pixel

struct ImageViewFitPreview
{
    enabled:       bool
    width, height: s32
    texture:       Texture
    task:          Swag.Task!{Image}
}

impl ImageView
{
    // The worker borrows `.image`. All paths that replace its pixels drain this preview first.
    mtd resetFittedPreview()
    {
        .resetFilteredPicture()
        let fit = ref .fitPreview
        if fit.task.isPending()
        {
            fit.task.cancel()
            fit.task.wait()
        }

        if fit.task.isDone()
        {
            discard catch fit.task.take()
        }

        if fit.texture.isValid()
        {
            var texture = fit.texture
            fit.texture = {}
            .app().renderer.removeTexture(ref texture)
        }

        fit.width, fit.height = 0
    }

    mtd areaFittedTexture(painter: *Painter)->Texture
    {
        let fit = ref .fitPreview
        if not fit.enabled or
           .pixelFilter.isActive() or
           not .isFitted or
           not .image.isValid() or
           not .surface
        {
            return {}
        }

        let rect    = .sourceRect()
        let density = painter.contentScale()
        let width   = Math.max(1, cast(s32, Math.round(rect.width * density)))
        let height  = Math.max(1, cast(s32, Math.round(rect.height * density)))
        if rect.isEmpty() or
           width > .image.width or
           height > .image.height or
           (width == .image.width and height == .image.height)
        {
            return {}
        }

        if fit.texture.isValid() and fit.texture.width == width and fit.texture.height == height
        {
            return fit.texture
        }

        let matches = fit.width == width and fit.height == height
        if fit.task.isPending()
        {
            if not matches
            {
                fit.task.cancel()
                fit.width, fit.height = 0
            }

            return {}
        }

        if fit.task.isDone()
        {
            let image = catch fit.task.take() orelse Image{}
            if matches and image.isValid()
            {
                let renderer = painter.renderer()
                let texture  = renderer.addImage(image)
                if texture.isValid()
                {
                    if fit.texture.isValid()
                    {
                        var texture = fit.texture
                        fit.texture = {}
                        renderer.removeTexture(ref texture)
                    }

                    fit.texture = texture
                    return texture
                }
            }
        }

        if not matches
        {
            let image = ref .image
            fit.width  = width
            fit.height = height
            fit.task.submit(func|image, width, height|()->Image
            {
                if Swag.isCancelled()
                {
                    return {}
                }

                return image.resized(width, height, .Area)
            },
                            .taskNotifier(ref fit.task))
        }

        return {}
    }
}

public impl ImageView
{
    // Prefilters a still image to its fitted device-pixel dimensions when that reduces its size.
    //
    // The ordinary source texture or tiles supply the picture while the preview is prepared.
    // Actual size and explicit zoom still use the same source. The option survives image changes.
    mtd enableAreaFilteredFit()
    {
        .fitPreview.enabled = true
        .invalidate()
    }

    // Disables fitted previews and retires their resources without waiting on the worker.
    //
    // A caller retiring the view can retry after the next task notification if this returns false.
    mtd retireFilteredFit()->bool
    {
        .fitPreview.enabled = false
        if .fitPreview.task.isPending()
        {
            .fitPreview.task.cancel()
            return false
        }

        .resetFittedPreview()
        return true
    }
}
