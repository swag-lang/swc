#global #[Swag.StrictSafety]
#global public

using Core, Core.Errors, Pixel

// Rows read at once from a picture decoded by regions, so one read stays small whatever its size.
private const HistogramStripRows = 256_s32

impl ImageView
{
    // Returns the part of the bitmap inside the padded viewport, in its own pixels.
    //
    // The rectangle counts whole pixels from the top-left corner of the bitmap, before rotation
    // and mirroring. It is empty when the view holds no bitmap or shows none of it.
    mtd const visibleRegion()->Math.Rectangle
    {
        let shown = Math.Rectangle.intersect(.paddedClientRect(), .contentRect())
        if not .hasPicture() or shown.isEmpty()
        {
            return {}
        }

        // Opposite corners stay opposite through quarter turns and the mirror. A hair inside the
        // edges, each corner still falls on the pixel that touches it.
        let inset = 0.01_f32
        let first = .pixelAt({shown.x + inset, shown.y + inset})
        let last  = .pixelAt({shown.right() - inset, shown.bottom() - inset})
        if not first.inside or not last.inside
        {
            return {}
        }

        let left = Math.min(first.x, last.x)
        let top  = Math.min(first.y, last.y)
        return {cast(f32, left), cast(f32, top), cast(f32, Math.abs(last.x - first.x) + 1), cast(f32, Math.abs(last.y - first.y) + 1)}
    }

    // Counts the decoded samples of the bitmap, whatever the pixel filter presents.
    //
    // A region-backed bitmap is decoded strip by strip and never held whole. The scan can run on
    // a worker while the view keeps the same still picture; a movie changes its frame on the GUI
    // thread, so copy [[Gui.ImageView.picture]] first. It stops early when the current task is
    // cancelled. Fails when there is no bitmap or its data cannot be decoded.
    mtd const histogram(options: ImageHistogramOptions = {})->ImageHistogram fail
        where waits
    {
        if let bitmap = .picture()
        {
            return bitmap.histogram(options)
        }

        let frame = .regionFrame()
        if not frame
        {
            fail BadParameterError{"the view shows no bitmap"}
        }

        let whole  = Math.Rectangle{0, 0, cast(f32, frame.width), cast(f32, frame.height)}
        let area   = options.region.isEmpty() ? whole : Math.Rectangle.intersect(options.region, whole)
        let left   = cast(s32, Math.floor(area.x))
        let top    = cast(s32, Math.floor(area.y))
        let width  = cast(s32, Math.ceil(area.right())) - left
        let bottom = cast(s32, Math.ceil(area.bottom()))

        // The range of floating-point samples bounds the bins, so it takes a first pass.
        var minimum = 0.0_f32
        var maximum = 1.0_f32
        if frame.pixelFormat.isFloat()
        {
            var y = top
            while y < bottom and not Swag.isCancelled()
            {
                let strip = try .regionReader.readRegion(.regionIndex, left, y, width, Math.min(HistogramStripRows, bottom - y))
                let range = strip.sampleRange()
                minimum = Math.min(minimum, range.minimum)
                maximum = Math.max(maximum, range.maximum)
                y       += HistogramStripRows
            }
        }

        var result: #returntype = ImageHistogram.create(frame.pixelFormat, options.thresholds, minimum, maximum)
        var y = top
        while y < bottom and not Swag.isCancelled()
        {
            let strip = try .regionReader.readRegion(.regionIndex, left, y, width, Math.min(HistogramStripRows, bottom - y))
            if not result.add(ref strip)
            {
                break
            }

            y += HistogramStripRows
        }

        return result
    }
}
