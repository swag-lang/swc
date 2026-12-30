#global internal
#global namespace Viewers.DiskUsage

using Core, Gui, Pixel

private const TileLimit     = 2048_u64
private const TileGap       = 4.0
private const MinTileSide   = 3.0
private const MinFlameRow   = 16.0
private const GroupInset    = 8.0
private const HeadingHeight = 24.0

enum MapMode
{
    Treemap
    Sunburst
    Flame
}

private struct Sector
{
    entry:     u32
    first:     f32
    last:      f32
    inner:     f32
    outer:     f32
    remainder: bool
    path:      LinePath
}

private struct Tile
{
    entry:       u32
    rect:        Math.Rectangle
    remainder:   bool
    headingRect: Math.Rectangle
    depth:       u32
}

private struct WeightedEntry
{
    entry:     u32
    bytes:     u64
    remainder: bool
}

private struct BandLayout
{
    bounds:         Math.Rectangle
    center:         Math.Point
    hole:           f32
    firstThickness: f32
    thickness:      f32
    count:          u32
    root:           u32
}

private func polarPoint(center: Math.Point, radius, angle: f32)->Math.Point
{
    return {center.x + Math.sin(angle) * radius, center.y - Math.cos(angle) * radius}
}

private func makeSectorPath(path: *LinePath, center: Math.Point, sector: *const Sector)
{
    let span = sector.last - sector.first

    // Sample both arcs at the same angles, so the end edges follow the radius.
    let step  = Math.min(Math.ConstF32.Pi / 12, Math.sqrt(1.6 / sector.outer))
    let count = cast(u64, Math.ceil(span / step))
    let start = polarPoint(center, sector.outer, sector.first)
    path.start(start.x, start.y)
    for index in count
    {
        let angle = sector.first + span * cast(f32, index + 1) / cast(f32, count)
        let point = polarPoint(center, sector.outer, angle)
        path.lineTo(point.x, point.y)
    }

    for index in reversed(count + 1)
    {
        let angle = sector.first + span * cast(f32, index) / cast(f32, count)
        let point = polarPoint(center, sector.inner, angle)
        path.lineTo(point.x, point.y)
    }

    path.close()
}

// A path selects the same palette color across scans and navigation.
func mapColorIndex(path: string)->u32
{
    #static if #os == Swag.TargetOs.Windows
    {
        let folded = String.toLower(path)
        return Hash.Crc32.compute(cast([..] const u8, folded.toString()))
    }
    else
    {
        return Hash.Crc32.compute(cast([..] const u8, path))
    }
}

// Absolute nesting keeps the two tones alternating even after zooming into a folder.
func mapAlternateTone(path: string)->bool
{
    var alternate: bool
    for byte in cast([..] const u8, path) where Path.isDirectorySeparator(byte)
    {
        alternate = not alternate
    }

    return alternate
}

func mapTileColor(colors: *const ThemeColors, index: u32, alternate: bool)->Color
{
    let palette = [colors.fileKind_Code, colors.fileKind_Image, colors.fileKind_Video,
                   colors.fileKind_Audio, colors.fileKind_Document, colors.fileKind_Archive]
    let base  = palette[index % palette.count].toHsl()
    let shift = cast(f32, (index >> 16) % 17) / 360.0
    let hue   = Math.wrap(base.h + shift - 8.0 / 360.0, 0.0, 1.0)
    let light = colors.ground.toHsl().l > 0.5
    let tone  = light ? (alternate ? 0.83 : 0.64) : (alternate ? 0.55 : 0.36)
    return Color.fromHsl(hue, Math.max(base.s, 0.78), tone)
}

func mapLabelInk(background, preferred: Color)->Color
{
    return preferred.contrastRatio(background) >= 4.5 ? preferred : background.contrasting()
}

struct TreemapColors
{
    base:      Color
    shade:     Color
    highlight: Color
    text:      Color
    detail:    Color
}

func mapTreemapColors(background: Color, colors: *const ThemeColors, shaded: bool)->TreemapColors
{
    let text = mapLabelInk(background, colors.text)
    if not shaded
    {
        return {background, background, background, text, mapLabelInk(background, colors.softText)}
    }

    let base      = background.ensuredContrast(text, 4.55)
    let shade     = Color.darker(base, 0.22).ensuredContrast(text, 4.55)
    let highlight = Color.lighter(base, 0.28).ensuredContrast(text, 4.55)
    let soft      = colors.softText
    let detail    = soft.contrastRatio(shade) >= 4.5 and soft.contrastRatio(highlight) >= 4.5 ? soft : text
    return {base, shade, highlight, text, detail}
}

struct Map
{
    using wnd:  Wnd
    late panel: *Panel
    tiles:      Array!{Tile}
    sectors:    Array!{Sector}
    mode:       MapMode
    geometry:   Math.Rectangle
    bands:      BandLayout
    hovered:    u32 = NoEntry

    // The outline comes in on the entry under the pointer while it goes out of the one it left.
    hoverPresence: f32
    left:          u32 = NoEntry
    leftPresence:  f32
    hoverPath:     String
    pointer:       Math.Point
    pointerInside: bool
    layoutPaths:   Array!{String}
    layoutMode:    MapMode
    layoutPending: bool
}

impl Map
{
    func create(parent: *Wnd, panel: *Panel)->*Map
        where result from nothing
        where ends parent.children
    {
        with let result = Wnd.create!{Map}(parent, "scope.diskUsage.map")
        {
            .panel           = panel
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
        }

        return result
    }

    mtd refreshTiles()
        where ends any Application.animator
    {
        if .pointerInside and
           .hovered != NoEntry and
           .mode == .layoutMode and
           .geometry == .clientRect() and
           .retainLayout()
        {
            .layoutPending = true
        }
        else
        {
            .layout(.clientRect())
        }

        .syncHover()
        .invalidate()
    }

    // Retain the rectangles under the pointer while rebinding them to the new projection.
    private mtd retainLayout()->bool
    {
        var indices: HashTable!{String, u32}
        for node, index in .panel.projected.map
        {
            indices.add(node.entry.path, cast(u32, index))
        }

        var remap: Array!{u32}
        remap.resize(.layoutPaths.count)
        for path, index in .layoutPaths
        {
            if let found = indices.tryFind(path)
            {
                remap[index] = found.value
            }
            else
            {
                remap[index] = NoEntry
            }
        }

        for tile in .tiles where remap[tile.entry] == NoEntry
        {
            return false
        }

        for sector in .sectors where remap[sector.entry] == NoEntry
        {
            return false
        }

        for ref tile in .tiles
        {
            tile.entry = remap[tile.entry]
        }

        for ref sector in .sectors
        {
            sector.entry = remap[sector.entry]
        }

        .rememberPaths()
        return true
    }

    private mtd rememberPaths()
    {
        .layoutPaths.clear()
        for node in .panel.projected.map
        {
            .layoutPaths.add(node.entry.path)
        }
    }

    private mtd layout(rect: Math.Rectangle)
    {
        .tiles.clear()
        .sectors.clear()
        .geometry      = rect
        .layoutMode    = .mode
        .layoutPending = false
        .rememberPaths()
        if .panel.projected.map.isEmpty()
        {
            return
        }

        let root  = ref .panel.projected.map[0]
        var first = 0_u32
        if not root.entry.id and
           root.children.count == 1 and
           root.bytes == .panel.projected.map[root.children[0]].bytes
        {
            first = root.children[0]
        }

        switch #complete .mode
        {
        case .Treemap:
            var content = rect
            content.applyPadding({0, 4, 0, 0})
            .layoutChildren(first, content, 0)

        case .Sunburst, .Flame:
            .layoutBandChart(first, rect)
        }
    }

    private mtd layoutBandChart(root: u32, bounds: Math.Rectangle)
    {
        let depth = Math.max(1_u32, .panel.projected.mapDepth - (root ? 1 : 0))
        .bands = {bounds: bounds, center: bounds.center(), root: root}
        if .mode == .Sunburst
        {
            let radius    = Math.max(0, Math.min(bounds.width, bounds.height) / 2 - 8)
            let hole      = radius * 0.29
            let available = radius - hole
            if available < 12
            {
                return
            }

            .bands.hole  = hole
            .bands.count = Math.min(depth, cast(u32, (available + TileGap) / (12 + TileGap)))
            let outerRings = cast(f32, .bands.count - 1)
            let ringSpace  = available - outerRings * TileGap
            let even       = ringSpace / cast(f32, .bands.count)

            // Give the first directory level room for names while keeping the outer rings readable.
            .bands.firstThickness = even + Math.min(16, (even - 12) * outerRings / 2)
            .bands.thickness      = outerRings ? (ringSpace - .bands.firstThickness) / outerRings : even
        }
        else
        {
            .bands.bounds.applyPadding({0, GroupInset, 0, GroupInset})
            let available = .bands.bounds.height
            if available < MinFlameRow
            {
                return
            }

            .bands.count = Math.min(depth, cast(u32, (available + TileGap) / (MinFlameRow + TileGap)))
        }

        .layoutBands(root, 0, 1, 0)
        if .mode == .Flame and not .tiles.isEmpty()
        {
            .fitFlameRows()
        }
    }

    private mtd fitFlameRows()
    {
        var levels: u32
        for tile in .tiles
        {
            levels = Math.max(levels, tile.depth + 1)
        }

        let count = cast(f32, levels)
        let extra = .bands.bounds.height - count * MinFlameRow - (count - 1) * TileGap

        // Broader rows near the base get more room. Ignore deeper levels whose bars were too narrow to draw.
        let step = extra / (count * (count + 1) / 2)
        var rows: Array!{Math.Rectangle}
        rows.reserve(levels)
        let edge   = .bands.bounds.bottom()
        var bottom = edge
        var used   = 0.0_f32
        for index in levels
        {
            used += MinFlameRow + step * cast(f32, levels - index)
            let top = Math.round(edge - used - TileGap * cast(f32, index))
            rows.add({y: top, height: bottom - top})
            bottom = top - TileGap
        }

        for ref tile in .tiles
        {
            let row = ref rows[tile.depth]
            tile.rect.y      = row.y
            tile.rect.height = row.height
        }
    }

    private mtd layoutBands(parent: u32, first, last: f32, depth: u32)
    {
        let total = .panel.projected.map[parent].bytes
        if depth >= .bands.count or not total
        {
            return
        }

        var accounted = 0_u64
        var cursor    = first
        for child in .panel.projected.map[parent].children
        {
            let item = ref .panel.projected.map[child]
            if not item.bytes
            {
                continue
            }

            accounted += item.bytes
            let next = first + (last - first) * cast(f32, cast(f64, accounted) / cast(f64, total))
            if .addBand(child, cursor, next, depth) and item.entry.directory
            {
                .layoutBands(child, cursor, next, depth + 1)
            }

            cursor = next
            if .tiles.count + .sectors.count >= TileLimit
            {
                return
            }
        }

        if accounted and accounted < total
        {
            discard .addBand(parent, cursor, last, depth, remainder: true)
        }
    }

    private mtd addBand(entry: u32, first, last: f32, depth: u32, remainder = false)->bool
    {
        if .tiles.count + .sectors.count >= TileLimit
        {
            return false
        }

        let step = .bands.thickness + TileGap
        if .mode == .Sunburst
        {
            let inner  = depth ? .bands.hole + .bands.firstThickness + TileGap + cast(f32, depth - 1) * step : .bands.hole
            let outer  = inner + (depth ? .bands.thickness : .bands.firstThickness)
            let radius = (inner + outer) / 2
            let gap    = TileGap / (2 * radius)
            let start  = first * Math.ConstF32.TwoPi + gap
            let end    = last * Math.ConstF32.TwoPi - gap
            if (end - start) * radius < MinTileSide
            {
                return false
            }

            .sectors.add({entry: entry, first: start, last: end, inner: inner, outer: outer, remainder: remainder})
            let sector = .sectors.backPtr()
            makeSectorPath(ref sector.path, .bands.center, sector)
        }
        else
        {
            let bounds = .bands.bounds
            let left   = Math.round(bounds.x + first * bounds.width) + (first > 0 ? TileGap / 2 : 0)
            let right  = Math.round(bounds.x + last * bounds.width) - (last < 1 ? TileGap / 2 : 0)
            if right - left < MinTileSide
            {
                return false
            }

            .tiles.add({entry: entry, rect: {x: left, width: right - left}, remainder: remainder, depth: depth})
        }

        return true
    }

    private mtd layoutChildren(parent: u32, bounds: Math.Rectangle, depth: u32)
    {
        if bounds.width < MinTileSide or
           bounds.height < MinTileSide or
           depth >= 24 or
           .tiles.count >= TileLimit
        {
            return
        }

        var children: Array!{WeightedEntry}
        var bytes = 0_u64
        for child in .panel.projected.map[parent].children
        {
            let size = .panel.projected.map[child].bytes
            if size
            {
                children.add({child, size})
                bytes += size
            }
        }

        let total = .panel.projected.map[parent].bytes
        if bytes and total > bytes
        {
            children.add({parent, total - bytes, true})
            bytes = total
        }

        .split(children.toSlice(), bytes, bounds, depth)
    }

    private mtd split(children: [..] const WeightedEntry, bytes: u64, bounds: Math.Rectangle, depth: u32)
    {
        if not children.count or .tiles.count >= TileLimit
        {
            return
        }

        if children.count == 1
        {
            if children[0].remainder
            {
                .tiles.add({entry: children[0].entry, rect: bounds, remainder: true})
            }
            else
            {
                .layoutTile(children[0].entry, bounds, depth)
            }

            return
        }

        var cut        = 1_u64
        var firstBytes = children[0].bytes
        while cut + 1 < children.count and
              firstBytes < bytes / 2 and
              children[cut].bytes <= bytes / 2 - firstBytes
        {
            firstBytes += children[cut].bytes
            cut        += 1
        }

        let horizontal = bounds.width >= bounds.height
        let span       = horizontal ? bounds.width : bounds.height
        let usable     = span - TileGap
        let part       = cast(f32, cast(f64, firstBytes) / cast(f64, bytes))
        let firstSpan  = Math.round(usable * part)
        let secondSpan = usable - firstSpan
        if firstSpan < MinTileSide or secondSpan < MinTileSide
        {
            // An unpaintable sliver is smaller than the space reserved for a separator.
            if firstBytes >= bytes - firstBytes
            {
                .split(children[until cut], firstBytes, bounds, depth)
            }
            else
            {
                .split(children[cut to], bytes - firstBytes, bounds, depth)
            }

            return
        }

        var first  = bounds
        var second = bounds
        if horizontal
        {
            first.width  = firstSpan
            second.x     += firstSpan + TileGap
            second.width = secondSpan
        }
        else
        {
            first.height  = firstSpan
            second.y      += firstSpan + TileGap
            second.height = secondSpan
        }

        .split(children[until cut], firstBytes, first, depth)
        .split(children[cut to], bytes - firstBytes, second, depth)
    }

    private mtd layoutTile(index: u32, rect: Math.Rectangle, depth: u32)
    {
        let entry = ref .panel.projected.map[index]
        if not entry.entry.directory or
           entry.children.isEmpty() or
           rect.width < 56 or
           rect.height < HeadingHeight + GroupInset + 16
        {
            .tiles.add({entry: index, rect: rect})
            return
        }

        let heading = Math.Rectangle{rect.x + GroupInset, rect.y, rect.width - 2 * GroupInset, HeadingHeight}
        .tiles.add({entry: index, rect: rect, headingRect: heading})
        var content = rect
        content.applyPadding({GroupInset, HeadingHeight, GroupInset, GroupInset})
        .layoutChildren(index, content, depth + 1)
    }
}

private impl IWnd for Map
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let client = .clientRect()
        if client != .geometry
        {
            .layout(client)
            .syncHover()
        }

        let painter = evt.paintContext.painter
        let theme   = .theme()
        let colors  = .themeColors()
        let body    = theme.createDefaultFont(11)
        let mono    = theme.createDefaultFontFs(10)
        if .tiles.isEmpty() and .sectors.isEmpty()
        {
            painter.drawString(client.x, body.opticalLineTop(client.y + 20), texts().ui_Empty, body, colors.softText)
            return
        }

        switch #complete .mode
        {
        case .Treemap:  .paintTreemap(painter, theme, colors, body, mono)
        case .Sunburst: .paintSunburst(painter, theme, colors)
        case .Flame:    .paintFlame(painter, theme, colors, body, mono)
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if evt.kind == .Leave
        {
            .pointerInside = false
            .clearHover()
            if .layoutPending
            {
                .layout(.clientRect())
                .invalidate()
            }

            evt.accepted = false
            return
        }

        if evt.button == .Right and (evt.kind == .Pressed or evt.kind == .Released)
        {
            let target = .entryAt(.surfaceToLocal(evt.surfacePos))
            if target == NoEntry
            {
                evt.accepted = false
            }
            else if evt.kind == .Pressed
            {
                .panel.selectEntry(.panel.projected.map[target].entry.id)
            }
            else
            {
                .panel.showSelectionMenu(evt.surfacePos)
            }

            return
        }

        if evt.kind != .Move and ((evt.kind != .Pressed and evt.kind != .DoubleClick) or evt.button != .Left)
        {
            evt.accepted = false
            return
        }

        .pointer       = .surfaceToLocal(evt.surfacePos)
        .pointerInside = .clientRect().contains(.pointer)
        let entry = .entryAt(.pointer)
        if entry == NoEntry
        {
            if .hovered != NoEntry
            {
                .app().toolTip.hide()
            }

            .clearHover()
            evt.accepted = false
            return
        }

        // One control draws every entry, so it asks for the tip of each: the pointer enters it once.
        let previous = .hovered
        .handleTile(entry, evt.kind)
        if evt.kind == .Move and .hovered != previous
        {
            .app().toolTip.show(me, evt.surfacePos, .toolTip)
        }
    }
}

private impl Map
{
    mtd entryAt(point: Math.Point)->u32
    {
        if .mode == .Sunburst
        {
            let x      = point.x - .bands.center.x
            let y      = point.y - .bands.center.y
            let radius = Math.sqrt(x * x + y * y)
            let angle  = Math.wrap(Math.atan2(x, -y), 0_f32, Math.ConstF32.TwoPi)
            for sector in .sectors where radius >= sector.inner and
                                         radius <= sector.outer and
                                         angle >= sector.first and
                                         angle <= sector.last
            {
                return sector.remainder ? NoEntry : sector.entry
            }

            return NoEntry
        }

        // A folder answers on its heading, and the gaps around its content belong to the nearest
        // entry: crossing from one to the next never lights the folder that holds them both.
        let reach    = .mode == .Flame ? TileGap * TileGap : Swag.F32.Max
        var found    = NoEntry
        var distance = reach
        if not .clientRect().contains(point)
        {
            return found
        }

        for index in reversed(.tiles.count)
        {
            let tile = ref .tiles[index]
            var rect = tile.rect
            if not tile.headingRect.isEmpty()
            {
                rect.height = HeadingHeight
            }

            let dx = Math.max(rect.x - point.x, 0, point.x - rect.right())
            let dy = Math.max(rect.y - point.y, 0, point.y - rect.bottom())
            let d  = dx * dx + dy * dy
            if d < distance
            {
                distance = d
                found    = tile.remainder ? NoEntry : tile.entry
                if d == 0
                {
                    break
                }
            }
        }

        return found
    }

    mtd moveHover(id: u32)
    {
        if id == .hovered
        {
            return
        }

        .left          = .hovered
        .leftPresence  = .hoverPresence
        .hovered       = id
        .hoverPresence = 0
        .invalidate()
        if not .surface or .app().isReducedMotion()
        {
            .hoverPresence = 1
            .leftPresence  = 0
            return
        }

        var options: AnimationOptions
        options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds)
        options.easing   = .EaseOut
        let animator = ref .app().animator
        discard animator.animateF32(me, AnimationChannel.from("Scope.Map.Hot"), 0, 1, func(map, value) { map.hoverPresence = value }, options)
        discard animator.animateF32(me, AnimationChannel.from("Scope.Map.Left"), .leftPresence, 0, func(map, value) { map.leftPresence = value }, options)
    }

    // Returns how present the outline of an entry is: whole when chosen, or as its hover fades.
    mtd outlinePresence(id: u32)->f32
    {
        if id == .panel.query.selected
        {
            return 1
        }

        return id == .hovered ? .hoverPresence : (id == .left ? .leftPresence : 0)
    }

    // Outlines an entry on the very edge and corners its ground was filled with, in whole pixels.
    mtd paintOutline(painter: *Painter, rect: Math.Rectangle, corner: f32, ink: Color, chosen: bool, presence: f32)
    {
        var color = ink
        color.a = cast(u8, cast(f32, color.a) * presence)
        let scale = .deviceScale()
        var pen   = Pen.createSolid(color, Math.max(Math.round((chosen ? 1.5 : 1.0) * scale), 1) / scale)
        pen.borderPos = .Inside
        if corner > 0
        {
            painter.drawRoundRect(rect, corner, corner, pen)
        }
        else
        {
            painter.drawRect(rect, pen)
        }
    }

    mtd syncHover()
    {
        if not .pointerInside
        {
            return
        }

        let entry = .entryAt(.pointer)
        if entry == NoEntry
        {
            .clearHover()
        }
        else
        {
            .handleTile(entry, .Move)
        }
    }

    mtd clearHover()
    {
        if .hovered != NoEntry
        {
            .moveHover(NoEntry)
            .hoverPath = {}
            .toolTip.clear()
        }
    }
}

func flameCaption(title: string, font: *Font, width, scale: f32, file: bool)->String
    where ends any FontCache.fonts
    where ends any FontCache.glyphCaches
{
    if not file
    {
        return Painter.elideString(title, font, width, scale)
    }

    if Painter.measureStringSnapped(title, font, deviceScale: scale) <= width
    {
        return String.from(title)
    }

    let extension = Path.extension(title) orelse ""
    let stem      = title[until title.count - extension.count]
    let end       = Utf8.byteIndex(stem, cast(Utf8.RuneIndex, 2)).index
    let prefix    = stem[until cast(u64, end)]
    let room      = width - Painter.measureStringSnapped("…", font, deviceScale: scale)
    let tailRoom  = room - Painter.measureStringSnapped(prefix, font, deviceScale: scale) - 1
    let suffix    = Painter.measureStringSnapped(extension, font, deviceScale: scale)
    if tailRoom <= 0 or suffix > tailRoom
    {
        return Painter.elideString(title, font, width, scale)
    }

    let share = Math.min(Math.max(0.45 * room, suffix + 1), tailRoom) / room
    return Painter.elideStringMiddle(title, font, width, scale, tailShare: share)
}

private impl Map
{
    mtd paintSunburst(painter: *Painter, theme: *Theme, colors: *const ThemeColors)
    {
        let body = theme.createDefaultFont(11, .SemiBold)
        for ref sector in .sectors
        {
            let node       = ref .panel.projected.map[sector.entry]
            let entry      = ref node.entry
            let background = .tileColor(node, sector.remainder, colors)
            painter.fillPath(ref sector.path, background)
            let chosen   = entry.id == .panel.query.selected
            let presence = .outlinePresence(entry.id)
            if not sector.remainder and presence > 0
            {
                var border = (chosen ? colors.arc : colors.softText).ensuredContrast(background, 3.0)
                border.a = cast(u8, cast(f32, border.a) * presence)
                var outline = Pen.createSolid(border, chosen ? 1.5 : 1.0)
                outline.borderPos = .Inside
                painter.drawPath(ref sector.path, outline)
            }

            if entry.directory and not sector.remainder
            {
                .paintSectorLabel(painter, sector, entry.name, body, colors.text, background)
            }
        }

        if .bands.hole >= 18
        {
            let inspected = .hovered == NoEntry ? .panel.query.selected : .hovered
            if let index = .panel.projected.mapIndex.tryFind(inspected)
            {
                let font  = theme.createDefaultFontFs(15)
                let value = displaySize(.panel.projected.map[index.value].bytes)
                .paintCenter(painter, value, font, colors.text)
            }
            else
            {
                let name = .panel.projected.map[.bands.root].entry.name
                .paintCenter(painter, name.isEmpty() ? texts().ui_Overview : name.toString(), body, colors.softText)
            }
        }
    }

    mtd paintCenter(painter: *Painter, text: string, font: *Font, ink: Color)
    {
        let label = Painter.elideString(text, font, .bands.hole * 1.65)
        let width = Painter.measureString(label, font).width
        painter.drawString(.bands.center.x - width / 2, font.opticalLineTop(.bands.center.y), label, font, ink)
    }

    mtd paintSectorLabel(painter: *Painter, sector: *const Sector, name: string, font: *Font, foreground, background: Color)
    {
        let radius     = (sector.inner + sector.outer) / 2
        let angle      = (sector.first + sector.last) / 2
        let halfHeight = font.height / 2 + 2
        if sector.outer - radius < halfHeight or (sector.last - sector.first) * radius < 34
        {
            return
        }

        let halfWidth = Painter.measureString(name, font).width / 2
        let span      = sector.last - sector.first

        // A horizontal label may have more room away from the midpoint on the sides of the ring.
        for fraction in [0.5_f32, 0.31, 0.69, 0.16, 0.84]
        {
            let at     = sector.first + fraction * span
            let center = polarPoint(.bands.center, radius, at)
            let rect   = Math.Rectangle{center.x - halfWidth - 2, center.y - halfHeight, 2 * halfWidth + 4, 2 * halfHeight}
            if not .labelFitsSector(sector, rect, angle)
            {
                continue
            }

            let ink = mapLabelInk(background, foreground)
            painter.drawString(center.x - halfWidth, font.opticalLineTop(center.y), name, font, ink)
            return
        }
    }

    mtd labelFitsSector(sector: *const Sector, rect: Math.Rectangle, angle: f32)->bool
    {
        let center = .bands.center
        let nearX  = Math.clamp(center.x, rect.x, rect.right()) - center.x
        let nearY  = Math.clamp(center.y, rect.y, rect.bottom()) - center.y
        let inner  = sector.inner + 2
        let outer  = sector.outer - 2
        if nearX * nearX + nearY * nearY < inner * inner
        {
            return false
        }

        let halfAngle = Math.min(Math.ConstF32.PiBy2, (sector.last - sector.first) / 2)
        for x in [rect.x - center.x, rect.right() - center.x]
        {
            for y in [rect.y - center.y, rect.bottom() - center.y]
            {
                let offset = Math.wrap(Math.atan2(x, -y) - angle, -Math.ConstF32.Pi, Math.ConstF32.Pi)
                if x * x + y * y > outer * outer or Math.abs(offset) >= halfAngle
                {
                    return false
                }
            }
        }

        return true
    }

    mtd paintFlame(painter: *Painter, theme: *Theme, colors: *const ThemeColors, body, mono: *Font)
    {
        let heading = theme.createDefaultFont(11, .SemiBold)
        for tile in .tiles
        {
            let node       = ref .panel.projected.map[tile.entry]
            let entry      = ref node.entry
            let background = .tileColor(node, tile.remainder, colors)
            painter.fillRect(tile.rect, background)
            let chosen   = entry.id == .panel.query.selected
            let presence = .outlinePresence(entry.id)
            if not tile.remainder and presence > 0
            {
                let border = chosen ? colors.arc : colors.softText
                .paintOutline(painter, tile.rect, 0, border.ensuredContrast(background, 3.0), chosen, presence)
            }

            if tile.rect.width >= 34 and tile.rect.height >= 20
            {
                var caption = tile.rect
                let inset   = tile.rect.width >= 96 ? GroupInset : TileGap
                caption.applyPadding({inset, 0, inset, 0})
                let title = tile.remainder ? texts().ui_MapRemainder : entry.name.toString()
                let font  = entry.directory ? heading : body
                .paintFlameLabel(painter, caption, title, font, mono, colors, background, tile.remainder ? 0 : node.bytes, not tile.remainder and not entry.directory)
            }
        }
    }

    mtd paintFlameLabel(painter: *Painter, bounds: Math.Rectangle, title: string, font, mono: *Font, colors: *const ThemeColors, background: Color, bytes: u64, file: bool)
    {
        let tall   = bounds.height >= 48
        let center = tall ? bounds.y + 16 : bounds.vertCenter()
        let scale  = .deviceScale()
        var width  = bounds.width
        if bytes and (tall or width >= 120)
        {
            let value   = displaySize(bytes)
            let reading = Painter.measureStringSnapped(value, mono, deviceScale: scale)
            if reading <= width and (tall or width - reading >= 100)
            {
                let ink = mapLabelInk(background, colors.softText)
                let x   = tall ? bounds.x : bounds.right() - reading
                let y   = tall ? center + 16 : center
                painter.drawString(x, mono.opticalLineTop(y), value, mono, ink)
                if not tall
                {
                    width -= reading + 12
                }
            }
        }

        let ink     = mapLabelInk(background, colors.text)
        let caption = flameCaption(title, font, width, scale, file)
        painter.drawString(bounds.x, font.opticalLineTop(center), caption, font, ink)
    }

    mtd tileColor(node: *const MapEntry, remainder: bool, colors: *const ThemeColors)->Color
    {
        if remainder
        {
            return colors.raised
        }

        let background = mapTileColor(colors, node.colorIndex, node.alternateTone)
        let entry      = ref node.entry
        if .panel.query.hasTypeFilter and
           not entry.directory and
           entry.extension != .panel.query.typeFilter
        {
            return Color.lerp(colors.ground, background, 0.35)
        }

        return background
    }

    mtd paintTreemap(painter: *Painter, theme: *Theme, colors: *const ThemeColors, body, mono: *Font)
    {
        let headingFont = theme.createDefaultFont(11, .SemiBold)
        let corner      = .themeMetrics().corner_Chip
        for tile in .tiles
        {
            let node       = ref .panel.projected.map[tile.entry]
            let entry      = ref node.entry
            let group      = not tile.headingRect.isEmpty()
            let chosen     = not tile.remainder and entry.id == .panel.query.selected
            let presence   = tile.remainder ? 0 : .outlinePresence(entry.id)
            var background = .tileColor(node, tile.remainder, colors)
            if not tile.remainder
            {
                background = background.adjustSaturation(-0.14)
            }

            let shaded = not tile.remainder and Math.min(tile.rect.width, tile.rect.height) >= 8
            let paint  = mapTreemapColors(background, colors, shaded)
            var brush  = Brush.createSolid(paint.base)
            if shaded
            {
                // Project the whole rectangle onto the same 45-degree axis, even for long tiles.
                let center = Math.Vector2{tile.rect.horzCenter(), tile.rect.vertCenter()}
                let span   = (tile.rect.width + tile.rect.height) * 0.25
                let offset = Math.Vector2{span, -span}
                brush = Brush.createLinearGradient(center - offset, center + offset, paint.shade, paint.highlight)
                brush.addGradientStop(0.67, paint.base)
            }

            if group
            {
                painter.fillRoundRect(tile.rect, corner, corner, brush)
            }
            else
            {
                painter.fillRect(tile.rect, brush)
            }

            if presence > 0
            {
                let ink    = chosen ? colors.arc : colors.softText
                let edge   = ink.contrastRatio(paint.shade) < ink.contrastRatio(paint.highlight) ? paint.shade : paint.highlight
                var border = ink.ensuredContrast(edge, 3.0)
                if border.contrastRatio(paint.shade) < 3.0 or border.contrastRatio(paint.highlight) < 3.0
                {
                    border = paint.text
                }

                .paintOutline(painter, tile.rect, group ? corner : 0, border, chosen, presence)
            }

            if group
            {
                let title = Path.fileName(entry.path) orelse entry.name.toString()
                .paintBandLabel(painter, tile.headingRect, title, headingFont, mono, paint, node.bytes)
            }
            else if tile.rect.width >= (entry.directory ? 48 : 70) and tile.rect.height >= 20
            {
                let caption = tile.remainder ? texts().ui_MapRemainder : entry.name.toString()
                let detail  = not tile.remainder and tile.rect.height >= 42 ? displaySize(node.bytes) : String{}
                .paintTreemapLabel(painter, tile.rect, caption, detail, body, mono, paint)
            }
        }
    }

    mtd paintBandLabel(painter: *Painter, heading: Math.Rectangle, title: string, font, mono: *Font, paint: TreemapColors, bytes: u64)
    {
        let center       = heading.vertCenter()
        var captionWidth = heading.width
        if bytes and heading.width >= 120
        {
            let value = displaySize(bytes)
            let width = Painter.measureString(value, mono).width
            if heading.width - width >= 100
            {
                painter.drawString(heading.right() - width, mono.opticalLineTop(center), value, mono, paint.detail)
                captionWidth -= width + 12
            }
        }

        let caption = Painter.elideString(title, font, captionWidth)
        painter.drawString(heading.x, font.opticalLineTop(center), caption, font, paint.text)
    }

    mtd paintTreemapLabel(painter: *Painter, tile: Math.Rectangle, caption, detail: string, body, mono: *Font, paint: TreemapColors)
    {
        let x      = tile.x + GroupInset
        let center = tile.bottom() - (detail.count ? 27 : 13)
        let text   = Painter.elideString(caption, body, tile.width - 2 * GroupInset)
        painter.drawString(x, body.opticalLineTop(center), text, body, paint.text)
        if detail.count
        {
            painter.drawString(x, mono.opticalLineTop(center + 14), detail, mono, paint.detail)
        }
    }

    // Names an entry in full, then says how much it takes, its share, and the files a folder holds.
    mtd describe(index: u32)->String
    {
        let node  = ref .panel.projected.map[index]
        let total = .panel.projected.allocated ? .panel.projected.root.allocated : .panel.projected.root.bytes
        var text  = Format.toString("%\n%", node.entry.path, displaySize(node.bytes))
        if total
        {
            text += Format.toString(" · %{f1}%%", 100.0 * cast(f64, node.bytes) / cast(f64, total))
        }

        if node.entry.directory
        {
            text += " · "
            text += Format.toString(texts().ui_Complete, Viewer.groupThousands(node.entry.files))
        }

        return text
    }

    mtd handleTile(entry: u32, kind: MouseEvent.Kind)
    {
        let item = ref .panel.projected.map[entry].entry
        if kind == .Move
        {
            let changed = .hoverPath != item.path
            .moveHover(item.id)
            if changed
            {
                .hoverPath = item.path
                .toolTip   = .describe(entry)
            }
        }
        else if kind == .DoubleClick and item.directory
        {
            .panel.enterDirectory(item.id)
        }
        else
        {
            .panel.selectEntry(item.id)
        }
    }
}
