#global #[Swag.StrictSafety]
using Core, Pixel, Gui

// The nominal tile aspect chooses a cached placement independently of layout rounding.
enum ThumbnailShape
{
    Grid
    Wide
    Poster
    Square
    HomeHero
}

// Ordinary photos and frames cover the tile. Other previews can use a themed inset. An icon is shown
// whole, and stays small enough to be recognized instead of a few large pixels.
enum ThumbnailPresentation { Default, Fill, Page, Whole, Cover, Icon }

// Relative placement along the trim axis, encoded once for the shapes Scope can display.
struct ThumbnailFraming
{
    private offsets: [5] u8
    private valid:   bool
    private artwork: Math.Rectangle
    contain:         bool
}

impl ThumbnailFraming
{
    private const Tag     = "scope.thumbnail.crop"
    private const Version = "2:"
    private const Aspects = [1.0 / ExplorerGrid.TileAspect, 1.0 / ExplorerFilmTileAspect,
                             1.0 / ExplorerGrid.PosterAspect, 1.0_f32, ViewerHome.HeroWidth / ViewerHome.HeroHeight]

    // How much an icon can grow in its tile.
    private const MaxIconScale = 2.0

    // Keep the entire picture when filling the tile would discard more than a third of it.
    private const MinCoverFraction = 2.0_f32 / 3

    private func coverFraction(width, height, aspect: f32)->f32
    {
        let relativeAspect = width / (height * aspect)
        return Math.min(relativeAspect, 1 / relativeAspect)
    }

    // A model frame can fit around its subject, leaving the theme visible through its alpha.
    private func artworkBounds(image: *const Image)->Math.Rectangle
    {
        if not image.pixelFormat.hasAlpha()
        {
            return {}
        }

        var left = image.width
        var top  = image.height
        var right, bottom: s32
        for y in image.height
        {
            for x in image.width where image.pixelColor(x, y).a != 0
            {
                left   = Math.min(left, x)
                top    = Math.min(top, y)
                right  = Math.max(right, x + 1)
                bottom = Math.max(bottom, y + 1)
            }
        }

        if right <= left or
           bottom <= top or
           (left == 0 and top == 0 and right == image.width and bottom == image.height)
        {
            return {}
        }

        return {cast(f32, left), cast(f32, top), cast(f32, right - left), cast(f32, bottom - top)}
    }

    private func hasLabel(image: *const Image, tag: string)->bool
    {
        for ref record in image.metadata where record.isTag(cast([..] const u8, tag))
        {
            return cast(string, record.toSlice()) == "1"
        }

        return false
    }

    func analyze(image: *const Image)->ThumbnailFraming
    {
        let sourceAspect = cast(f32, image.width) / image.height
        let sample       = thumbnailCropSample(image)
        let columns      = sample.measure(across: true)
        let rows         = sample.measure(across: false)
        var result: #returntype
        for aspect, shape in Aspects
        {
            let ratio  = sourceAspect / aspect
            let offset = ratio > 1 ? columns.offset(1 / ratio) : rows.offset(ratio)
            result.offsets[shape] = cast(u8, Math.round(offset * 255))
        }

        result.valid = true
        return result
    }

    func labelImage(image: *Image)
        where ends image
    {
        if not image.isValid() or
           (image.width == 1 and image.height == 1) or
           Swag.isCancelled() or
           hasLabel(image, Viewers.Model.FramedThumbnailTag)
        {
            return
        }

        let framing = analyze(image)
        var record: ImageMetadata
        var text    = String.from(Version)
        for offset in framing.offsets
        {
            text += Format.toString("%{X02}", offset)
        }

        record.tag   = Tag
        record.value = text.toString()
        for ref previous in image.metadata where previous.isTag(cast([..] const u8, Tag))
        {
            deref previous = #move record
            return
        }

        image.metadata.add(#move record)
    }

    func fromImage(image: *const Image)->ThumbnailFraming
    {
        func digit(value: u8)->u8 => value <= '9' ? value - '0'_u8 : value - 'A'_u8 + 10

        var result: #returntype
        if not image.isValid()
        {
            return result
        }

        result.contain = hasLabel(image, Viewers.Model.FramedThumbnailTag)
        if result.contain
        {
            result.artwork = artworkBounds(image)
            return result
        }

        for ref record in image.metadata where record.isTag(cast([..] const u8, Tag))
        {
            let tag = cast(string, record.toSlice())
            if tag.count != Version.count + 2 * Aspects.count or not Utf8.startsWith(tag, Version)
            {
                // Older caches still contain the original pixels.
                return analyze(image)
            }

            let text = tag[Version.count to]
            for byte in text where not Latin1.isDigit(byte) and (byte < 'A' or byte > 'F')
            {
                return analyze(image)
            }

            for shape in Aspects.count
            {
                let index = shape * 2
                result.offsets[shape] = digit(text[index]) * 16 + digit(text[index + 1])
            }

            result.valid = true
            return result
        }

        return result
    }

    private mtd const fitsWhole(width, height, aspect: f32, shape: ThumbnailShape, presentation: ThumbnailPresentation)->bool
    {
        if .contain or presentation == .Icon
        {
            return true
        }

        if presentation == .Whole
        {
            return width != height * aspect
        }

        if presentation == .Cover
        {
            return false
        }

        if presentation == .Page
        {
            // A page excerpt keeps the full line width. A wider page fits whole.
            return width > height * aspect
        }

        if presentation == .Fill and coverFraction(width, height, Aspects[cast(u64, shape)]) >= MinCoverFraction
        {
            // The common inset changes the aspect slightly. Keep the crop chosen for the tile.
            return false
        }

        return coverFraction(width, height, aspect) < MinCoverFraction
    }

    mtd const crop(width, height, aspect: f32, shape: ThumbnailShape, presentation = ThumbnailPresentation.Default)->Math.Rectangle
    {
        if .fitsWhole(width, height, aspect, shape, presentation)
        {
            return {0, 0, width, height}
        }

        let cropWidth  = Math.min(width, height * aspect)
        let cropHeight = Math.min(height, width / aspect)
        let offset     = presentation == .Page ? 0 : (.valid ? cast(f32, .offsets[cast(u64, shape)]) / 255 : 0.5)
        return {(width - cropWidth) * offset, (height - cropHeight) * offset, cropWidth, cropHeight}
    }

    mtd const paint(host: *Wnd, painter: *Painter, texture: Texture, tile: Math.Rectangle, shape: ThumbnailShape, presentation = ThumbnailPresentation.Default, opacity = 1_f32)
        where ends painter
    {
        let explorer  = presentation != .Default
        let fullBleed = presentation == .Cover and not .contain
        let metrics   = host.themeMetrics()
        var room      = tile
        if explorer and not fullBleed
        {
            room.inflate(-Math.min(metrics.fileTile_Inset, Math.min(tile.width, tile.height) * 0.09))
        }

        let width  = cast(f32, texture.width)
        let height = cast(f32, texture.height)
        let aspect = room.width / room.height
        let tint   = Color.fromArgb(Argb.White).withAlphaF32(opacity)
        var frame  = room
        var source: Math.Rectangle
        if .fitsWhole(width, height, aspect, shape, presentation)
        {
            let trimmed = explorer and not .artwork.isEmpty()
            source = trimmed ? .artwork : Math.Rectangle{0, 0, width, height}
            let fit   = Math.min(room.width / source.width, room.height / source.height)
            let scale = presentation == .Icon ? Math.min(fit, MaxIconScale) : fit
            frame = {room.horzCenter() - source.width * scale * 0.5,
                     room.vertCenter() - source.height * scale * 0.5,
                     source.width * scale, source.height * scale}

            if not explorer
            {
                painter.drawTexture(frame, source, texture, tint)
                return
            }
        }
        else
        {
            source = .crop(width, height, aspect, shape, presentation)
        }

        let brush  = Brush{type: .Texture, texture: texture, color: tint, uvMode: .FillSubRect, uvRect: source}
        let radius = explorer and not fullBleed ? metrics.corner_Chip : metrics.corner_Control
        painter.fillRoundRect(frame, radius, radius, brush)
    }
}
