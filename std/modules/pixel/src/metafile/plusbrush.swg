#global #[Swag.StrictSafety]
#global internal
#global namespace Metafile

using Core

private const TextureSideLimit = 4096.0_f64

// Fills with the brushes of GDI+.
impl PlusPlayer
{
    // The paint of a brush that an element of the drawing can hold, or a plain color in its place.
    mtd plainPaint(device: *Device, brush: *PlusBrush)->struct {paint: Paint, isExact: bool}
        where ends device.canvas
    {
        var paint = Paint{color: brush.color & 0xFFFFFF, alpha: brush.color >> 24}
        switch brush.kind
        {
        case .Solid:
            return {paint, true}

        case .Hatch:
            paint.bits        = HatchBits[Math.min(cast(u64, brush.hatch), HatchBits.count - 1)]
            paint.hatchOpaque = brush.paper >> 24 != 0
            paint.hatchPaper  = brush.paper & 0xFFFFFF
            paint.paperAlpha  = brush.paper >> 24
            return {paint, true}

        case .LinearGradient:
            paint.server = .gradientServer(device, brush)
            return {paint, paint.server != 0}

        case .Texture:
            let grid = ref brush.image.grid
            if grid.pixels.count
            {
                paint.color = grid.pixels[grid.pixels.count / 2] & 0xFFFFFF
                paint.alpha = grid.pixels[grid.pixels.count / 2] >> 24
            }

            return {paint, false}

        case .PathGradient:
            return {paint, false}
        }
    }

    private mtd gradientServer(device: *Device, brush: *PlusBrush)->u32
    {
        let place = brush.transform.followedBy(.transform())
        if brush.server and brush.serverPlace.isNear(place)
        {
            return brush.server
        }

        if brush.simplified
        {
            device.leaveOut(.Brush)
        }

        var stops: Array!{ColorStop}
        for stop in brush.stops
        {
            stops.add(ColorStop{stop.offset, stop.color & 0xFFFFFF, stop.color >> 24})
        }

        if stops.isEmpty()
        {
            return 0
        }

        let spread = brush.wrap.clamp ? Spread.Pad : brush.wrap.flipX ? .Reflect : .Repeat
        let line   = Spot{brush.box.left, brush.box.top}
        brush.server      = device.canvas.linearGradient(line, {brush.box.right, line.y}, stops.toSlice(), place, spread)
        brush.serverPlace = place
        return brush.server
    }

    // Fills an outline of the canvas.
    mtd fill(device: *Device, outline: *const Outline, evenOdd: bool, brush: *PlusBrush)
        where ends device.canvas
    {
        let canvas = ref device.canvas
        let clip   = ref .state.clip
        if .copiesSource and brush.color >> 24 < 255 and brush.kind == .Solid
        {
            // A translucent color replaces the picture below it in this mode. White paper stands in for that.
            device.leaveOut(.Operation)
        }

        switch brush.kind
        {
        case .PathGradient where brush.boundary.points.count > 2: .fillPathGradient(device, outline, evenOdd, brush)
        case .Texture where brush.image.isMetafile or not brush.image.grid.pixels.isEmpty(): .fillTexture(device, outline, evenOdd, brush)

        default: let {paint, isExact} = .plainPaint(device, brush)
            if not isExact
            {
                device.leaveOut(.Brush)
            }

            canvas.fill(outline, evenOdd, paint, clip)
        }
    }

    private mtd fillTexture(device: *Device, outline: *const Outline, evenOdd: bool, brush: *PlusBrush)
    {
        let canvas = ref device.canvas
        let place  = brush.transform.followedBy(.transform())
        let back   = place.inverse()
        let source = ref brush.image.grid
        if brush.image.isMetafile or place.determinant() == 0
        {
            device.leaveOut(.Brush)
            return
        }

        // The part of the repeated picture that the outline can show, in pixels of the picture.
        let shown = outline.bounds().intersected(.state.clip.box)
        if shown.isEmpty()
        {
            return
        }

        var corners: Outline
        corners.addClosed(shown.corners())
        var area: Outline
        area.append(ref corners, back)
        var box = area.bounds()
        if brush.wrap.clamp
        {
            box = box.intersected({0, 0, source.width, source.height})
        }

        let left   = Math.floor(box.left)
        let top    = Math.floor(box.top)
        let width  = Math.ceil(box.right) - left
        let height = Math.ceil(box.bottom) - top
        if width < 1 or height < 1
        {
            return
        }

        if width > TextureSideLimit or
           height > TextureSideLimit or
           Math.abs(left) > 1e9 or
           Math.abs(top) > 1e9 or
           not canvas.takePixels(cast(s32, width), cast(s32, height))
        {
            device.leaveOut(.Brush)
            canvas.fill(outline, evenOdd, .plainPaint(device, brush).paint, ref .state.clip)
            return
        }

        var image   = PixelGrid.create(cast(s32, width), cast(s32, height))
        let columns = cast(s64, source.width)
        let rows    = cast(s64, source.height)
        for y in image.height
        {
            let line = tiled(cast(s64, top) + y, rows, brush.wrap.flipY)
            for x in image.width
            {
                image.set(x, y, source.pixels[line * cast(u64, columns) + tiled(cast(s64, left) + x, columns, brush.wrap.flipX)])
            }
        }

        canvas.drawThrough(outline, evenOdd, ref image, Matrix{dx: left, dy: top}.followedBy(place), ref .state.clip)
    }

    // Paints the colors between the center and the boundary as one triangle for each side of the boundary.
    private mtd fillPathGradient(device: *Device, outline: *const Outline, evenOdd: bool, brush: *PlusBrush)
    {
        const Side = 256_s32

        let canvas = ref device.canvas
        let place  = brush.transform.followedBy(.transform())
        let points = flattened(ref brush.boundary)
        let box    = brush.boundary.bounds()
        if points.count < 3 or box.isEmpty() or not canvas.takePixels(Side, Side)
        {
            return
        }

        if brush.simplified
        {
            device.leaveOut(.Brush)
        }

        let stepX  = box.width() / Side
        let stepY  = box.height() / Side
        var image  = PixelGrid.create(Side, Side)
        let center = Spot{(brush.center.x - box.left) / stepX, (brush.center.y - box.top) / stepY}
        for index in points.count
        {
            let next  = (index + 1) % points.count
            let first = Spot{(points[index].x - box.left) / stepX, (points[index].y - box.top) / stepY}
            let last  = Spot{(points[next].x - box.left) / stepX, (points[next].y - box.top) / stepY}
            canvas.spend(paintWedge(ref image, brush, center, first, last, brush.colorAround(index, points.count), brush.colorAround(next, points.count)))
            if canvas.isExhausted()
            {
                return
            }
        }

        // The colors reach a little beyond the boundary, so that its smooth edge has something to show.
        spreadEdge(ref image)
        spreadEdge(ref image)
        var boundary: Outline
        boundary.append(ref brush.boundary, place)
        var clip = .state.clip
        if not isSameBox(boundary.bounds(), outline.bounds())
        {
            if not brush.wrap.clamp
            {
                device.leaveOut(.Brush)
            }

            clip = canvas.combine(clip, canvas.regionOf(ref boundary, true), .And)
        }

        canvas.drawThrough(outline, evenOdd, ref image, Matrix{stepX, 0, 0, stepY, box.left, box.top}.followedBy(place), ref clip)
    }
}

private func isSameBox(first, second: Box)->bool
{
    let slack = (first.width() + first.height()) * 0.002 + 0.01
    return Math.abs(first.left - second.left) < slack and
           Math.abs(first.top - second.top) < slack and
           Math.abs(first.right - second.right) < slack and
           Math.abs(first.bottom - second.bottom) < slack
}

private func tiled(position, size: s64, flips: bool)->u64
{
    let period = flips ? size * 2 : size
    let inside = ((position % period) + period) % period
    return cast(u64, inside < size ? inside : period - 1 - inside)
}

// The first contour of a boundary, with its curves cut into lines.
private func flattened(outline: *const Outline)->Array!{Spot}
{
    const Steps      = 16
    const PointCount = 4096_u64

    var result: #returntype
    var at = 0_u64
    for verb, index in outline.verbs
    {
        if (verb == .Move and index) or verb == .Close or result.count > PointCount
        {
            break
        }

        if verb != .Curve
        {
            result.add(outline.points[at])
            at += 1
            continue
        }

        let begin = result.back()
        for step in 1 to Steps
        {
            result.add(curvePoint(begin, outline.points[at], outline.points[at + 1], outline.points[at + 2], cast(f64, step) / Steps))
        }

        at += 3
    }

    return result
}

private impl PlusBrush
{
    // The color of a point of the boundary. A brush with fewer colors than points repeats the last one.
    mtd const colorAround(index, count: u64)->u32
    {
        if .around.isEmpty()
        {
            return .color
        }

        // The points of a curved boundary were cut into more than the brush counts.
        let known = .boundary.points.count
        let place = .around.count > 1 and count > known ? index * known / count : index
        return .around[Math.min(place, .around.count - 1)]
    }

    // The color on the way from the boundary, at 0, to the center, at 1.
    mtd const colorTowards(edge: u32, part: f64)->u32
    {
        let way = Math.min(part / (1 - .focus), 1.0)
        if .stops.count == 2 or .around.count > 1
        {
            return mixColors(edge, .color, way)
        }

        for index in 1 until .stops.count
        {
            let last = .stops[index]
            if way <= last.offset
            {
                let first = .stops[index - 1]
                let size  = last.offset - first.offset
                return mixColors(first.color, last.color, size > 0 ? (way - first.offset) / size : 1.0)
            }
        }

        return .stops.isEmpty() ? .color : .stops.back().color
    }
}

// Colors the triangle between the center and one side of the boundary, and returns the number of visited pixels.
private func paintWedge(image: *PixelGrid, brush: *const PlusBrush, center, first, last: Spot, firstColor, lastColor: u32)->u64
{
    let across = Spot{first.x - center.x, first.y - center.y}
    let down   = Spot{last.x - center.x, last.y - center.y}
    let area   = across.x * down.y - across.y * down.x
    if Math.abs(area) < 1e-9
    {
        return 1
    }

    func bound(value: f64, size: s32)->s32 => cast(s32, Math.clamp(value, 0.0, cast(f64, size)))

    let left   = bound(Math.floor(Math.min(center.x, first.x, last.x)), image.width)
    let right  = bound(Math.ceil(Math.max(center.x, first.x, last.x)), image.width)
    let top    = bound(Math.floor(Math.min(center.y, first.y, last.y)), image.height)
    let bottom = bound(Math.ceil(Math.max(center.y, first.y, last.y)), image.height)
    for y in top until bottom
    {
        for x in left until right
        {
            let offX  = x + 0.5 - center.x
            let offY  = y + 0.5 - center.y
            let begin = (offX * down.y - offY * down.x) / area
            let end   = (across.x * offY - across.y * offX) / area
            let sum   = begin + end
            if begin < -0.0001 or end < -0.0001 or sum > 1.0001
            {
                continue
            }

            let edge = firstColor == lastColor or sum <= 0 ? firstColor : mixColors(firstColor, lastColor, end / sum)
            image.set(x, y, brush.colorTowards(edge, 1 - sum))
        }
    }

    return cast(u64, (right - left) * (bottom - top)) + 16
}

// Gives each clear pixel beside a colored one its color.
private func spreadEdge(image: *PixelGrid)
{
    let source = image.pixels
    let width  = cast(s64, image.width)
    for y in image.height
    {
        for x in image.width
        {
            let at = cast(s64, y) * width + x
            if source[cast(u64, at)]
            {
                continue
            }

            let right = x + 1 < image.width ? source[cast(u64, at + 1)] : 0_u32
            let left  = x > 0 ? source[cast(u64, at - 1)] : 0_u32
            let below = y + 1 < image.height ? source[cast(u64, at + width)] : 0_u32
            let above = y > 0 ? source[cast(u64, at - width)] : 0_u32
            image.set(x, y, right ? right : left ? left : below ? below : above)
        }
    }
}
