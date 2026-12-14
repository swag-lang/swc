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

// Relative placement along the trim axis, encoded once for the shapes Scope can display.
struct ThumbnailFraming
{
    private offsets: [5] u8
    private valid:   bool
    specimen:        bool
    contain:         bool
}

impl ThumbnailFraming
{
    private const Tag     = "scope.thumbnail.crop"
    private const Aspects = [1.0 / ExplorerGrid.TileAspect, 1.0 / ExplorerFilmTileAspect,
                             1.0 / ExplorerGrid.PosterAspect, 1.0_f32, ViewerHome.HeroWidth / ViewerHome.HeroHeight]

    // Keep the entire picture when filling the tile would discard more than a third of it.
    private const MinCoverFraction = 2.0_f32 / 3

    private func coverFraction(width, height, aspect: f32)->f32
    {
        let relativeAspect = width / (height * aspect)
        return Math.min(relativeAspect, 1 / relativeAspect)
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
        var result: #returntype
        let width  = cast(f32, image.width)
        let height = cast(f32, image.height)
        for aspect, shape in Aspects
        {
            result.offsets[shape] = 128
            if coverFraction(width, height, aspect) >= MinCoverFraction
            {
                let rect = image.smartCropRect(aspect)
                let room = Math.max(width - rect.width, height - rect.height)
                let at   = room > 0 ? (rect.x + rect.y) / room : 0.5
                result.offsets[shape] = cast(u8, Math.round(Math.saturate(at) * 255))
            }
        }

        result.valid = true
        return result
    }

    func labelImage(image: *Image)
    {
        if not image.isValid() or
           (image.width == 1 and image.height == 1) or
           Swag.isCancelled() or
           hasLabel(image, Viewers.Typeface.SpecimenThumbnailTag) or
           hasLabel(image, Viewers.Model.FramedThumbnailTag)
        {
            return
        }

        let framing = analyze(image)
        var record: ImageMetadata
        var text:   String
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

        if hasLabel(image, Viewers.Typeface.SpecimenThumbnailTag)
        {
            return {specimen: true}
        }

        if hasLabel(image, Viewers.Model.FramedThumbnailTag)
        {
            return {contain: true}
        }

        for ref record in image.metadata where record.isTag(cast([..] const u8, Tag))
        {
            const Length = 2 * Aspects.count
            let text = cast(string, record.toSlice())
            if text.count != Length and text.count != 2 * Length
            {
                continue
            }

            // Older caches wrote the attention offsets first, followed by the entropy offsets.
            for byte in text[0 until Length] where not Latin1.isDigit(byte) and (byte < 'A' or byte > 'F')
            {
                return {}
            }

            var result: #returntype
            for shape in Aspects.count
            {
                let index = shape * 2
                result.offsets[shape] = digit(text[index]) * 16 + digit(text[index + 1])
            }

            result.valid = true
            return result
        }

        return {}
    }

    mtd const fitsWhole(width, height, aspect: f32)->bool
        => .specimen or .contain or coverFraction(width, height, aspect) < MinCoverFraction

    mtd const crop(width, height, aspect: f32, shape: ThumbnailShape)->Math.Rectangle
    {
        if .fitsWhole(width, height, aspect)
        {
            return {0, 0, width, height}
        }

        let cropWidth  = Math.min(width, height * aspect)
        let cropHeight = Math.min(height, width / aspect)
        let offset     = .valid ? cast(f32, .offsets[cast(u64, shape)]) / 255 : 0.5
        return {(width - cropWidth) * offset, (height - cropHeight) * offset, cropWidth, cropHeight}
    }

    mtd const paint(host: *Wnd, painter: *Painter, texture: Texture, tile: Math.Rectangle, shape: ThumbnailShape)
    {
        let width  = cast(f32, texture.width)
        let height = cast(f32, texture.height)
        let aspect = tile.width / tile.height
        if .fitsWhole(width, height, aspect)
        {
            let scale = Math.min(tile.width / width, tile.height / height)
            let frame = Math.Rectangle{tile.horzCenter() - width * scale / 2, tile.vertCenter() - height * scale / 2,
                                       width * scale, height * scale}
            let tint = .specimen ? host.themeColors().softText : Color.fromArgb(Argb.White)
            painter.drawTexture(frame, texture, tint)
            return
        }

        var brush = Brush.createTexture(texture)
        brush.uvMode = .FillSubRect
        brush.uvRect = .crop(width, height, aspect, shape)
        let radius = host.themeMetrics().corner_Control
        painter.fillRoundRect(tile, radius, radius, brush)
    }
}
