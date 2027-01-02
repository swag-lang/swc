#global public
#global namespace FileTile

using Core, Pixel

private const NameScrollPauseTicks  = 20_u64
private const FolderContentsOpacity = 0.62_f32

// How a file preview fits its image area without changing the source texture.
enum Fit
{
    Cover       // Crop around the centre to fill the area.
    Contain     // Keep the whole image inside the area's inset.
    Poster      // Fill with portrait artwork; keep a landscape frame whole over a quiet crop.
}

// One item a folder cell shows of what the folder holds.
struct FolderItem
{
    public
    {
        texture: Texture = {}       // Preview of the item, cropped to its slot.
        source:  Math.Rectangle     // Part of `texture` holding the preview, in texels; empty takes it whole.
        icon:    Icon    = {}       // Kind of the item when it has no preview.
        folder:  bool               // A folder inside the folder, drawn as a small silhouette.
    }
}

// Borrowed text and graphics displayed by the file-tile renderer.
//
// The caller keeps all strings, `texture`, and the atlas behind `icon` alive for the paint call.
// Rendering performs no file I/O, decoding, texture upload, texture release or window creation.
struct Content
{
    public
    {
        texture:     Texture = {}     // Preview supplied by the host's renderer.
        icon:        Icon    = {}     // Fallback when no preview is available.
        name:        string  = ""     // Display name below the image.
        facts:       string  = ""     // Secondary information at the start of the metadata line.
        detail:      string  = ""     // Secondary information aligned to the end of that line.
        badge:       string  = ""     // Optional short label over the image's lower trailing corner.
        placeholder: string  = ""     // Optional extension or status below the fallback icon.
        captionIcon: Icon    = {}     // Optional type glyph opening the metadata line, outside the preview.

        // What the image area draws while it has no `texture`: the shape of the file's kind,
        // filled with what is known of it. See [[Gui.FileTile.paintSpecimen]]. A kind of `.None`
        // keeps `icon` and `placeholder`.
        specimen: Specimen

        // A folder replaces the picture ground with a hairline silhouette whose tab is cut at 45
        // degrees. It shows up to four of `inside`, or three and the count of the rest when it
        // holds more than four, and `emptyLabel` when it holds nothing. `held` is
        // `Swag.U64.Max` when the folder was not counted: the silhouette then stands alone.
        folder:     bool   = false
        inside:     [..] const FolderItem = []
        held:       u64    = Swag.U64.Max
        emptyLabel: string = ""
    }
}

// Presentation of a virtualized file cell, independent of its host's selection and layout model.
struct Options
{
    public
    {
        fit:         Fit  = .Cover     // Image fitting policy.
        hovered:     bool              // Whether the pointer is over the cell.
        selected:    bool              // Whether the host's selection contains the item.
        focused:     bool              // Whether the host shows its keyboard-focus ring on the item.
        showCaption: bool = true       // False displays only the image in its cell.
        nameTick:    u64               // Animation step for an overflowing active name; zero leaves it at the start.

        // Optional custom preview, called synchronously between the ground and the state overlays.
        //
        // Return true when it painted the preview, false to use the texture or fallback. Restore
        // any painter state changed by the callback before returning.
        previewPainter: maybe func||(*Wnd, *Painter, Math.Rectangle)->bool

        // Optional replacement for the leading metadata text, called synchronously during paint.
        //
        // The rectangle uses host-local logical pixels and excludes the trailing detail and its
        // inset. Painting is clipped to that rectangle. The callback replaces `Content.facts`,
        // borrows its arguments only for this call, and must restore any painter state it changes.
        // It is not called when captions are hidden or no leading metadata space remains.
        factsPainter: maybe func||(*Wnd, *Painter, Math.Rectangle)

        hoverOpacity:     f32 = 1     // Strength of the hovered background, from zero to one.
        selectionOpacity: f32 = 1     // Strength of the selection ring, from zero to one.
        imageOpacity:     f32 = 1     // Strength of the texture or of what a folder holds, from zero to one, over the icon that gives way; a custom preview applies its own.
    }
}

// Returns the logical height reserved below an image for its name and metadata.
func captionHeight(host: *Wnd)->f32
{
    let metrics = host.themeMetrics()
    return metrics.fileTile_NameGap + metrics.fileTile_NameHeight + metrics.fileTile_FactsHeight
}

// Returns the cell around `imageRect`: the area a hovered or selected tile fills and the edge of
// its focus ring.
//
// The cell reaches [[Gui.ThemeMetrics.fileTile_CellPadding]] beyond the image on every side and
// below the caption when `showCaption` is true. The host reserves that air between neighbours.
func cellRect(host: *Wnd, imageRect: Math.Rectangle, showCaption = true)->Math.Rectangle
{
    var result = imageRect
    if showCaption
    {
        result.height += captionHeight(host)
    }

    result.inflate(host.themeMetrics().fileTile_CellPadding)
    return result
}

// Returns the number of steps in one name-scroll cycle, or zero if the name fits.
//
// Supply the image width in logical pixels: the name has the whole width of the tile. Pass successive
// steps to [[Gui.FileTile.Options.nameTick]] and stop at the returned count to leave the name at rest.
func nameScrollTicks(host: *Wnd, name: string, width: f32)->u64
{
    if width <= 0
    {
        return 0
    }

    let overflow = Painter.measureStringSnapped(name, nnFont(host.font().regular), deviceScale: host.deviceScale()) - width
    return overflow > 0 ? nameScrollCycle(cast(u64, Math.ceil(overflow))) : 0
}

private func nameScrollCycle(distance: u64)->u64 => (distance + NameScrollPauseTicks) * 2

private func captionLead(host: *Wnd, icon: Icon, width: f32)->f32
{
    let lead = icon.isValid() ? icon.sizeX + host.themeMetrics().iconText_Margin : 0
    return lead < width ? lead : 0
}

// Paints one visible cell in host-local coordinates, borrowing all arguments for this call.
//
// `imageRect` excludes the caption; the caption extends by [[Gui.FileTile.captionHeight]].
// Hover and selection fill the whole [[Gui.FileTile.cellRect]], which reaches beyond the image,
// and keyboard focus rings it. The host must reserve that space between cells. Empty image
// areas paint nothing. Returns whether
// an active name overflows; the host may advance `nameTick` and repaint to reveal the whole name.
#[Swag.Discardable]
func paint(host: *Wnd, painter: *Painter, imageRect: Math.Rectangle, content: *const Content, options: Options = {})->bool
    where ends any FontCache.fonts
    where ends any FontCache.glyphCaches
    where ends painter
{
    if imageRect.width <= 0 or imageRect.height <= 0
    {
        return false
    }

    let colors  = host.themeColors()
    let metrics = host.themeMetrics()
    let radius  = metrics.corner_Control
    painter.setAntialiased(true)

    // The pointer and the choice mark the whole cell, under the picture: the picture is never
    // covered, tinted or enlarged by the state of its cell.
    let cell       = cellRect(host, imageRect, options.showCaption)
    let cellRadius = radius + metrics.fileTile_CellPadding
    if options.selected
    {
        let ground = options.hovered ? Color.lerp(colors.fileTile_SelectedBk, colors.fileTile_SelectedHotBk, options.hoverOpacity) : colors.fileTile_SelectedBk
        painter.fillRoundRect(cell, cellRadius, cellRadius, ground)
        let line = metrics.fileTile_SelectionLine
        var edge = cell
        edge.inflate(-line * 0.5)
        let ink = colors.fileTile_SelectedLine
        painter.drawRoundRect(edge, cellRadius - line * 0.5, cellRadius - line * 0.5, fadeColor(ink, options.selectionOpacity), line)
    }
    else if options.hovered
    {
        let hot = colors.fileTile_HotBk
        painter.fillRoundRect(cell, cellRadius, cellRadius, fadeColor(hot, options.hoverOpacity))
    }

    if content.folder
    {
        paintFolder(host, painter, imageRect, content, options.imageOpacity)
    }
    else
    {
        painter.fillRoundRect(imageRect, radius, radius, colors.raised)

        // The icon leaves under the picture that comes in, so the cell never goes blank.
        if options.imageOpacity < 1 and content.texture.isValid()
        {
            paintIcon(painter, imageRect, content.icon, fadeColor(colors.faintText, 1 - options.imageOpacity))
        }

        let custom = options.previewPainter and options.previewPainter(host, painter, imageRect)
        if not custom and content.texture.isValid()
        {
            paintImage(host, painter, imageRect, content.texture, options.fit, opacity: options.imageOpacity)
        }
        else if not custom and content.specimen.kind != .None
        {
            paintSpecimen(host, painter, imageRect, ref content.specimen)
        }
        else if not custom
        {
            paintIcon(painter, imageRect, content.icon, colors.faintText)
            if content.placeholder.count != 0
            {
                let font = host.theme().createDefaultFontFs(metrics.fileTile_FactsFontSize)
                painter.drawString(imageRect.x + metrics.fileTile_Inset, font.opticalLineTop(imageRect.bottom() - metrics.fileTile_Inset), content.placeholder, font, colors.faintText)
            }
        }
    }

    if content.badge.count != 0
    {
        let font = host.theme().createDefaultFontFs(metrics.fileTile_FactsFontSize, .Bold)
        let text = Painter.measureString(content.badge, font)
        let pad  = metrics.fileTile_BadgePadding
        let gap  = metrics.fileTile_NameGap
        let size = Math.Point{Math.ceil(text.width) + 2 * pad, Math.ceil(font.height) + pad}
        if size.x + 2 * gap <= imageRect.width and size.y + 2 * gap <= imageRect.height
        {
            let chip = Math.Rectangle{imageRect.right() - size.x - gap, imageRect.bottom() - size.y - gap, size.x, size.y}
            painter.fillRoundRect(chip, radius, radius, colors.surface)
            painter.drawString(chip.x + pad, font.opticalLineTop(chip.vertCenter()), content.badge, font, colors.text)
        }
    }

    if options.focused
    {
        host.theme().drawFocusRing(painter, cell, cellRadius)
    }

    if options.showCaption
    {
        return paintCaption(host, painter, imageRect, content, options)
    }

    return false
}

// Paints the icon of a cell in the middle of its image area.
private func paintIcon(painter: *Painter, rect: Math.Rectangle, icon: Icon, ink: Color)
{
    let glyph = icon
    glyph.paint(painter, Math.round(rect.horzCenter() - glyph.sizeX * 0.5), Math.round(rect.vertCenter() - glyph.sizeY * 0.5), ink)
}

// Adds a folder outline to `path`: a body with rounded corners under a tab whose end falls at
// 45 degrees, `tab` deep and spanning `share` of the width.
private func folderPath(path: *LinePath, rect: Math.Rectangle, tab, share, radius, tabRadius: f32)
{
    let x0 = rect.x
    let y0 = rect.y
    let x1 = rect.right()
    let y1 = rect.bottom()
    let tw = Math.round(rect.width * share)
    path.start(x0, y1 - radius)
    path.lineTo(x0, y0 + tabRadius)
    path.bezierTo(x0 + tabRadius, y0, x0, y0)
    path.lineTo(x0 + tw, y0)
    path.lineTo(x0 + tw + tab, y0 + tab)
    path.lineTo(x1 - radius, y0 + tab)
    path.bezierTo(x1, y0 + tab + radius, x1, y0 + tab)
    path.lineTo(x1, y1 - radius)
    path.bezierTo(x1 - radius, y1, x1, y1)
    path.lineTo(x0 + radius, y1)
    path.bezierTo(x0, y1 - radius, x0, y1)
    path.close()
}

// Paints a folder in the image area: its silhouette, then what it holds in a small grid.
private func paintFolder(host: *Wnd, painter: *Painter, rect: Math.Rectangle, content: *const Content, opacity: f32)
{
    let colors  = host.themeColors()
    let metrics = host.themeMetrics()
    let tab     = metrics.fileTile_FolderTab

    // The hairline sits on the pixel grid, half a pixel inside the area.
    var edge = rect
    edge.inflate(-0.5)
    var path: LinePath
    folderPath(ref path, edge, tab, metrics.fileTile_FolderShare, metrics.corner_Control, metrics.corner_Chip)
    painter.fillPath(ref path, colors.fileTile_FolderBk)
    painter.drawPath(ref path, colors.fileTile_FolderBorder, 1)

    if content.held == Swag.U64.Max
    {
        return
    }

    let inset = metrics.fileTile_FolderInset
    let body  = Math.Rectangle{rect.x + inset, rect.y + tab + inset, rect.width - 2 * inset, rect.height - tab - 2 * inset}
    if body.width <= 0 or body.height <= 0
    {
        return
    }

    let mono = host.theme().createDefaultFontFs(metrics.fileTile_FactsFontSize)
    if content.held == 0
    {
        if content.emptyLabel.count != 0
        {
            let width = Painter.measureStringSnapped(content.emptyLabel, mono, deviceScale: host.deviceScale())
            painter.drawString(Math.round(body.horzCenter() - width * 0.5), mono.opticalLineTop(body.vertCenter()), content.emptyLabel, mono, colors.softText)
        }

        return
    }

    // Past four items, the fourth slot counts the rest.
    let more  = content.held > 4
    let shown = Math.min(content.inside.count, more ? 3 : content.held)
    let slots = more ? shown + 1 : shown
    if slots == 0
    {
        return
    }

    var pictures: u64
    for ref item in content.inside[0 until shown] where item.texture.isValid() and not item.folder
    {
        pictures += 1
    }

    let ground       = Color.lerpRgb(colors.fileTile_FolderBk, colors.ground, FolderContentsOpacity)
    let gap          = metrics.fileTile_FolderGap
    let halfW        = Math.round((body.width - gap) * 0.5)
    let halfH        = Math.round((body.height - gap) * 0.5)
    let fit: Fit     = pictures == 1 ? .Contain : .Cover
    let pictureInset = slots == 1 ? metrics.fileTile_Inset : gap
    for slot in slots
    {
        var cell: Math.Rectangle
        switch slots
        {
        case 1:
            cell = body

        case 2:
            cell = Math.Rectangle{body.x + cast(f32, slot) * (halfW + gap), body.y, halfW, body.height}

        case 3:

            // Three items: the first stands tall, the two others share the other column.
            let lead = Math.round((body.width - gap) * 0.58)
            if slot == 0
            {
                cell = Math.Rectangle{body.x, body.y, lead, body.height}
            }
            else
            {
                cell = Math.Rectangle{body.x + lead + gap, body.y + cast(f32, slot - 1) * (halfH + gap), body.width - lead - gap, halfH}
            }

        default:
            cell = Math.Rectangle{body.x + cast(f32, slot % 2) * (halfW + gap), body.y + cast(f32, slot / 2) * (halfH + gap), halfW, halfH}
        }

        painter.fillRoundRect(cell, metrics.corner_Chip, metrics.corner_Chip, fadeColor(ground, opacity))
        if slot >= shown
        {
            let label = Format.toString("+%", content.held - shown)
            let width = Painter.measureStringSnapped(label, mono, deviceScale: host.deviceScale())
            let ink   = colors.softText.withAlphaF32(FolderContentsOpacity * opacity)
            painter.drawString(Math.round(cell.horzCenter() - width * 0.5),
                               mono.opticalLineTop(cell.vertCenter()),
                               label,
                               mono,
                               ink)
            continue
        }

        paintFolderItem(host, painter, cell, content.inside[slot], fit, pictureInset, opacity)
    }
}

// Paints one item a folder holds in its slot.
private func paintFolderItem(host: *Wnd, painter: *Painter, cell: Math.Rectangle, item: FolderItem, fit: Fit, pictureInset, opacity: f32)
{
    let colors  = host.themeColors()
    let metrics = host.themeMetrics()
    let radius  = metrics.corner_Chip
    if item.texture.isValid() and not item.folder
    {
        paintImage(host, painter, cell, item.texture, fit, radius, item.source, FolderContentsOpacity * opacity, inset: pictureInset)
        return
    }

    if item.folder
    {
        // A smaller silhouette of the same cut stands for a folder within.
        let width  = Math.round(cell.width * 0.56)
        let height = Math.round(Math.min(cell.height * 0.48, width * 0.75))
        if width < 8 or height < 6
        {
            return
        }

        let small = Math.Rectangle{Math.round(cell.horzCenter() - width * 0.5), Math.round(cell.vertCenter() - height * 0.5), width, height}
        var path: LinePath
        folderPath(ref path, small, Math.round(height * 0.16), metrics.fileTile_FolderShare + 0.05, radius * 0.5, radius * 0.5)
        painter.fillPath(ref path, colors.fileKind_Folder.withAlphaF32(FolderContentsOpacity * opacity))
        return
    }

    if item.icon.isValid() and item.icon.sizeX <= cell.width and item.icon.sizeY <= cell.height
    {
        let glyph = item.icon
        let ink   = colors.faintText.withAlphaF32(FolderContentsOpacity * opacity)
        glyph.paint(painter, Math.round(cell.horzCenter() - glyph.sizeX * 0.5), Math.round(cell.vertCenter() - glyph.sizeY * 0.5), ink)
    }
}

private func paintImage(host: *Wnd, painter: *Painter, rect: Math.Rectangle, texture: Texture, fit: Fit, corner = -1.0, source: Math.Rectangle = {}, opacity = 1.0, inset = -1.0)
{
    let radius = corner < 0 ? host.themeMetrics().corner_Control : corner
    let whole  = source.width <= 0 or source.height <= 0
    let sx     = whole ? 0 : source.x
    let sy     = whole ? 0 : source.y
    let tw     = whole ? cast(f32, texture.width) : source.width
    let th     = whole ? cast(f32, texture.height) : source.height
    if tw <= 0 or th <= 0
    {
        return
    }

    let scale = Math.max(rect.width / tw, rect.height / th)
    let sw    = rect.width / scale
    let sh    = rect.height / scale
    var brush = Brush.createTexture(texture)
    brush.setOpacityF32(opacity)
    brush.uvMode = .FillSubRect
    brush.uvRect = Math.Rectangle{sx + (tw - sw) * 0.5, sy + (th - sh) * 0.5, sw, sh}
    if fit == .Poster and tw > th
    {
        brush.setOpacityF32(0.16 * opacity)
        painter.fillRoundRect(rect, radius, radius, brush)
        let zoom   = Math.min(rect.width / tw, rect.height / th)
        let width  = Math.round(tw * zoom)
        let height = Math.round(th * zoom)
        let frame  = Math.Rectangle{Math.round(rect.horzCenter() - width * 0.5), Math.round(rect.vertCenter() - height * 0.5), width, height}
        var picture = Brush.createTexture(texture)
        picture.setOpacityF32(opacity)
        painter.fillRoundRect(frame, radius, radius, picture)
    }
    else if fit == .Contain
    {
        var room    = rect
        let padding = inset < 0 ? host.themeMetrics().fileTile_Inset : inset
        room.inflate(-Math.min(padding, Math.min(rect.width, rect.height) * 0.5))
        let zoom   = Math.min(room.width / tw, room.height / th)
        let width  = Math.round(tw * zoom)
        let height = Math.round(th * zoom)
        let frame  = Math.Rectangle{Math.round(room.horzCenter() - width * 0.5), Math.round(room.vertCenter() - height * 0.5), width, height}
        brush.uvMode = whole ? .Fill : .FillSubRect
        brush.uvRect = {sx, sy, tw, th}
        painter.fillRoundRect(frame, radius, radius, brush)
    }
    else
    {
        painter.fillRoundRect(rect, radius, radius, brush)
    }
}

private func paintCaption(host: *Wnd, painter: *Painter, tile: Math.Rectangle, content: *const Content, options: Options)->bool
{
    let metrics = host.themeMetrics()
    let colors  = host.themeColors()
    let rect    = Math.Rectangle{tile.x, tile.bottom() + metrics.fileTile_NameGap, tile.width, metrics.fileTile_NameHeight}

    let font   = nnFont(host.font().regular)
    let width  = Painter.measureStringSnapped(content.name, font, deviceScale: host.deviceScale())
    let active = options.hovered or options.selected
    painter.pushClippingRect(rect)
    if active and width > rect.width
    {
        let distance = cast(u64, Math.ceil(width - rect.width))
        let phase    = options.nameTick % nameScrollCycle(distance)
        let end      = distance + NameScrollPauseTicks
        var offset: u64
        if phase > NameScrollPauseTicks and phase <= end
        {
            offset = phase - NameScrollPauseTicks
        }
        else if phase > end and phase <= end + NameScrollPauseTicks
        {
            offset = distance
        }
        else if phase > end + NameScrollPauseTicks
        {
            offset = nameScrollCycle(distance) - phase
        }

        painter.drawString(rect.x - cast(f32, offset), font.opticalLineTop(rect.vertCenter()), content.name, font, colors.text)
    }
    else
    {
        let text = Painter.elideStringMiddle(content.name, font, rect.width, host.deviceScale())
        painter.drawString(rect.x, font.opticalLineTop(rect.vertCenter()), text, font, colors.text)
    }

    painter.popClippingRect()

    let mono   = host.theme().createDefaultFontFs(metrics.fileTile_FactsFontSize)
    let facts  = Math.Rectangle{tile.x, rect.bottom(), tile.width, metrics.fileTile_FactsHeight}
    let y      = mono.opticalLineTop(facts.vertCenter())
    let detail = Painter.elideString(content.detail, mono, facts.width, host.deviceScale())
    var right  = facts.right()
    painter.pushClippingRect(facts)
    if not detail.isEmpty()
    {
        right -= Painter.measureStringSnapped(detail, mono, deviceScale: host.deviceScale())
        painter.drawString(right, y, detail, mono, colors.softText)
        right -= metrics.fileTile_Inset
    }

    // The name starts at the edge of its tile. The glyph starts the line of facts and keeps
    // its kind color when one is defined.
    var left = facts.x
    let lead = captionLead(host, content.captionIcon, right - left)
    if lead > 0
    {
        let glyph = content.captionIcon
        glyph.paint(painter, left, Math.round(facts.vertCenter() - glyph.sizeY * 0.5), options.selected ? colors.arc : colors.faintText)
        left += lead
    }

    let leading = Math.Rectangle{left, facts.y, Math.max(right - left, 0), facts.height}
    if options.factsPainter and leading.width > 0
    {
        painter.pushClippingRect(leading)
        options.factsPainter(host, painter, leading)
        painter.popClippingRect()
    }
    else if not options.factsPainter
    {
        let label = Painter.elideString(content.facts, mono, leading.width, host.deviceScale())
        painter.drawString(leading.x, y, label, mono, colors.softText)
    }

    painter.popClippingRect()
    return active and width > rect.width
}
