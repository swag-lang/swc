#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// The debug font holds every printable ASCII character in one atlas, as distance fields.
#test
{
    let font = DebugDraw.debugFont()
    Swag.require(font.ready and font.width == DebugDraw.AtlasWidth and font.height >= 32 and font.height <= 1024)
    Swag.require(font.pixels.count == cast(u64, font.width) * font.height * 4)
    Swag.require(font.ascender > 0 and
                 font.descender > 0 and
                 font.lineHeight >= font.ascender + font.descender - 1)

    // A space has an advance and no box; a letter has both, its field crossing the outline.
    Swag.require(font.glyphs[0].width == 0 and font.advances[0] > 0)
    let a = font.glyphs[DebugDraw.glyphIndex('A')]
    Swag.require(a.width > 2 * DebugDraw.AtlasSpread and a.height > 2 * DebugDraw.AtlasSpread and a.top > 0)
    var inside, outside: bool
    for row in a.height
    {
        for column in a.width
        {
            let texel = font.pixels[((cast(u64, a.y) + row) * font.width + a.x + column) * 4 + 3]
            inside  = inside or texel > 160
            outside = outside or texel < 96
        }
    }

    Swag.require(inside and outside)

    // The font is monospaced; characters it does not hold draw as a question mark.
    Swag.require(font.advances[DebugDraw.glyphIndex('i')] == font.advances[DebugDraw.glyphIndex('W')])
    Swag.require(DebugDraw.glyphIndex(0xE9) == DebugDraw.glyphIndex('?') and DebugDraw.glyphIndex(10) == DebugDraw.glyphIndex('?'))
    let bold   = DebugDraw.glyphIndex('A', .Bold)
    let italic = DebugDraw.glyphIndex('A', .Italic)
    Swag.require(bold != italic and font.glyphs[bold].height != 0 and font.glyphs[italic].height != 0)
    Swag.require(font.glyphs[DebugDraw.iconGlyph(.Shaders)].width == DebugDraw.IconBitmapSize)
}

// Text is measured from its advances and lines, its padding around.
#test
{
    let font    = DebugDraw.debugFont()
    let scale   = 20.0 / cast(f32, DebugDraw.AtlasEm)
    let advance = font.advances[DebugDraw.glyphIndex('x')] * scale
    let one     = DebugDraw.measureText("abcd", {size: 20, padding: 2})
    Swag.require(Math.isEqualEpsilon(one.x, advance * 4 + 4, 1e-3))
    Swag.require(Math.isEqualEpsilon(one.y, (font.ascender + font.descender) * scale + 4, 1e-3))

    let two = DebugDraw.measureText("ab\nabcdef", {size: 20, padding: 0})
    Swag.require(Math.isEqualEpsilon(two.x, advance * 6, 1e-3))
    Swag.require(Math.isEqualEpsilon(two.y, (font.lineHeight + font.ascender + font.descender) * scale, 1e-3))
}

// Each visible character is one glyph record and a background one rectangle; text placed on the
// view is drawn in front.
#test
{
    var frame: DebugDraw.Frame
    frame.reset({})
    var writer = frame.writer()
    writer.text({1, 2, 3}, "Hi there\nok", {size: 16, color: {1, 0, 0, 1}, background: {0, 0, 0, 0.5}, align: .Center, vertical: .Bottom})
    writer.screenText(10, 20, "fps")
    writer.screenRect(0, 0, 100, 40, {0, 0, 0, 0.5})

    var glyphs, rects, screen: u32
    for i in frame.blockCount()
    {
        let block = frame.block(i)
        if block.style.screen
        {
            Swag.require(block.style.depth == .Front)
            screen += block.used
        }
        else if block.kind == .Glyph
        {
            glyphs += block.used
            let record = block.records[0]
            Swag.require(record.a == Vector3{1, 2, 3} and record.color == 0xFF0000FF and record.width == 16)
            Swag.require(cast #bit (u32, record.b.z) == DebugDraw.glyphIndex('H'))
        }
        else if block.kind == .Rect
        {
            rects += block.used
            let record = block.records[0]
            let size   = DebugDraw.measureText("Hi there\nok", {size: 16})
            Swag.require(Math.isEqualEpsilon(record.b.x, -size.x * 0.5, 1e-3) and Math.isEqualEpsilon(record.b.y, -size.y, 1e-3))
            Swag.require(Math.isEqualEpsilon(record.b.z, size.x, 1e-3) and Math.isEqualEpsilon(record.width, size.y, 1e-3))
        }
    }

    Swag.require(glyphs == 9 and rects == 1 and screen == 4)

    // A transparent background draws no rectangle.
    frame.reset({})
    writer = frame.writer()
    writer.text({0, 0, 0}, "a b")
    Swag.require(frame.recordCount() == 2)
}

// One panel per occupied anchor keeps its shared style and inset in output pixels.
#test
{
    const sizes: [?] {width, height: u32, density: f32, fits: bool} = [
        {640, 360, 1, true}, {344, 200, 1, true}, {760, 168, 1.5, true},
        {550, 265, 1.25, true}, {20, 128, 1, false}, {200, 32, 2, false}]

    var hud:     DebugDraw.Hud
    let emitter: DebugDraw.IEmitter = ref hud
    hud.set(.TopLeft, "debug-view", "Indirect diffuse lighting", DebugDraw.Hud.Forever)
    hud.set(.TopLeft, "animation", "Animation paused", DebugDraw.Hud.Forever)
    for anchor in DebugDraw.HudAnchor where anchor != .TopLeft
    {
        hud.post(anchor, "Cooking resources", DebugDraw.Hud.Forever)
        hud.post(anchor, "Ready", DebugDraw.Hud.Forever)
    }

    for dimensions in sizes
    {
        let style = DebugDraw.HudStyle{}.scaled(dimensions.density)
        hud.setStyle(style)
        var frame: DebugDraw.Frame
        frame.reset({})
        var writer  = frame.writer()
        let context = OverlayContext{width: dimensions.width / 2, height: dimensions.height / 2,
                                     outputWidth: dimensions.width, outputHeight: dimensions.height}
        emitter.emit(ref context, ref writer)

        if not dimensions.fits
        {
            Swag.require(frame.recordCount() == 0)
            continue
        }

        const Epsilon = 1e-3_f32
        let width  = cast(f32, dimensions.width)
        let height = cast(f32, dimensions.height)
        var anchors: [DebugDraw.HudAnchorCount] bool
        var bands:   Array!{Rectangle}
        for i in frame.blockCount()
        {
            let block = frame.block(i)
            if block.kind != .Rect
            {
                continue
            }

            for record in block.records[0 until block.used]
            {
                let band = Rectangle{record.b.x, record.b.y, record.b.z, record.width}
                Swag.require(band.x >= style.margin - Epsilon and band.y >= style.margin - Epsilon)
                Swag.require(band.right() <= width - style.margin + Epsilon and band.bottom() <= height - style.margin + Epsilon)
                Swag.require(record.color == DebugDraw.packColor(style.veil))
                Swag.require(record.a.z == style.radius)
                for other in bands
                {
                    let overlapX = Math.min(band.right(), other.right()) - Math.max(band.x, other.x)
                    let overlapY = Math.min(band.bottom(), other.bottom()) - Math.max(band.y, other.y)
                    Swag.require(overlapX <= Epsilon or overlapY <= Epsilon)
                }

                bands.add(band)
                let left   = Math.isEqualEpsilon(band.x, style.margin, Epsilon)
                let center = Math.isEqualEpsilon(band.horzCenter(), width * 0.5, 0.5)
                let right  = Math.isEqualEpsilon(band.right(), width - style.margin, Epsilon)
                let top    = Math.isEqualEpsilon(band.y, style.margin, Epsilon)
                let bottom = Math.isEqualEpsilon(band.bottom(), height - style.margin, Epsilon)
                let column = left ? 0 : center ? 1 : right ? 2 : 3
                if column < 3 and (top or bottom)
                {
                    anchors[(bottom ? 3 : 0) + column] = true
                }
            }
        }

        Swag.require(bands.count == DebugDraw.HudAnchorCount)
        for reachedMargin, index in anchors
        {
            Swag.require(reachedMargin, Format.toString("anchor % at % x % (scale %)", index, dimensions.width, dimensions.height, dimensions.density))
        }
    }
}

// The view publishes active modes in the top-left panel and removes them when they end.
#test
{
    var hud:      DebugDraw.Hud
    var state:    ViewHudState
    var settings: RenderSettings
    state.updateModes(ref hud, settings, [])
    Swag.require(hud.lineCount(.TopLeft) == 0)

    settings.screenSpace.debugView = .Normals
    settings.neutralLighting       = true
    let players: [1] AnimationPlayer = [{clip: 0, paused: true}]
    state.updateModes(ref hud, settings, players)
    Swag.require(hud.lineCount(.TopLeft) == 3)
    state.updateModes(ref hud, settings, players)
    Swag.require(hud.lineCount(.TopLeft) == 3)
    Swag.require(hud.lineCount(.BottomRight) == 0)

    settings.neutralLighting = false
    state.updateModes(ref hud, settings, [])
    Swag.require(hud.lineCount(.TopLeft) == 1)
    state.settings.modes = false
    state.updateModes(ref hud, settings, [])
    Swag.require(hud.lineCount(.TopLeft) == 0)
}

// Cache hits are silent, while work updates one line per category.
#test
{
    var hud: DebugDraw.Hud
    var activity = ViewActivityLog{hud: ref hud}
    reportViewShaders(ref activity, 3, 3)
    Swag.require(hud.lineCount(.BottomRight) == 0)

    reportViewCook(ref activity, .Environment, .Started)
    Swag.require(hud.lineCount(.BottomRight) == 1)
    reportViewCook(ref activity, .Environment, .Finished)
    Swag.require(hud.lineCount(.BottomRight) == 1)
    reportViewShaders(ref activity, 4, 3)
    Swag.require(hud.lineCount(.BottomRight) == 2)
}

// The panel prioritizes recent entries and animates the rows through a change in capacity.
#test
{
    var lines: Array!{DebugDraw.HudLine}
    for i in 7
    {
        lines.add({id: i + 1, serial: i + 1})
    }

    var frame: DebugDraw.Frame
    frame.reset({})
    var writer    = frame.writer()
    var panel: DebugDraw.HudLogPanel
    let style     = DebugDraw.HudStyle{}
    let placement = DebugDraw.HudPanelPlacement{{400, 280}, 340, 220, .BottomRight}
    panel.draw(ref writer, lines.toSlice(), placement, style, 1000)
    Swag.require(panel.hidden == 2 and panel.rows.count == 5)
    Swag.require(panel.rows[0].line.id == 7 and panel.rows[0].slot == 0)

    // Two visible entries update in alternating order and keep their positions.
    lines[5].serial = 8
    panel.draw(ref writer, lines.toSlice(), placement, style, 1010)
    Swag.require(panel.rows[0].slot == 0 and panel.rows[1].slot == 1)
    Swag.require(panel.rows[1].line.serial == 8)
    lines[6].serial = 9
    panel.draw(ref writer, lines.toSlice(), placement, style, 1020)
    Swag.require(panel.rows[0].slot == 0 and panel.rows[1].slot == 1)
    Swag.require(panel.rows[0].line.serial == 9)

    lines.add({id: 8, serial: 10})
    panel.draw(ref writer, lines.toSlice(), placement, style, 1030)
    Swag.require(panel.hidden == 3 and panel.rows.count == 6)
    Swag.require(panel.rows[0].line.id == 7 and panel.rows[0].slot > 0 and panel.rows[0].slot < 1)
    Swag.require(not panel.rows[4].visible and panel.rows[4].opacity > 0 and panel.rows[4].opacity < 1)
    Swag.require(panel.rows[5].line.id == 8 and panel.rows[5].visible)

    panel.draw(ref writer, lines.toSlice(), placement, style, 1300)
    Swag.require(panel.rows.count == 5)
    lines.removeAtOrdered(6)
    panel.draw(ref writer, lines.toSlice(), placement, style, 1330)
    Swag.require(panel.hidden == 2 and panel.rows.count == 6)
    Swag.require(not panel.rows[0].visible and panel.rows[0].opacity > 0 and panel.rows[0].opacity < 1)
}

// Text through the renderer: the overlay uploads the font once, names its glyph table, atlas and
// sampler in the push constants, and draws backgrounds, then glyphs, one indirect draw each.
#test
{
    var scene:     Scene
    let corners:   [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    var primitive: Primitive
    primitive.positions.add(corners)
    let indices: [3] u32 = [0, 1, 2]
    primitive.indices.add(indices)
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = studioRenderer(gpu)
    renderer.settings.screenSpace.enabled = false
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 64, height: 32})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    let overlay = Memory.new!{DebugDraw.Overlay}()
    let drawn: IRenderOverlay = overlay
    defer
    {
        drawn.release(gpu)
        Memory.delete(overlay)
    }

    var grid:        DebugDraw.Grid
    let gridOverlay: IRenderOverlay = ref grid
    defer gridOverlay.release(gpu)
    grid.set({visible: true})

    let frame  = overlay.begin()
    var writer = frame.writer()
    writer.text({0, 0, 0}, "node 12", {background: {0, 0, 0, 0.6}})
    writer.screenText(4, 4, "60 fps")
    overlay.publish()

    let overlays: [2] IRenderOverlay = [drawn, gridOverlay]
    let first = device.submissions.count
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    let stats = overlay.stats()
    Swag.require(stats.glyphs == 11 and stats.rects == 1 and stats.lines == 0)

    let push = overlay.drawer.push
    Swag.require(push.glyphs != 0 and push.atlas != 0 and push.sampler != 0)
    Swag.require(overlay.font.texture.isValid() and overlay.font.table.isValid())

    // The 3D label stays in the scene. The screen glyphs draw after the grid and the output,
    // loading the display color and clearing its depth.
    var sceneDraw, gridDraw, output, screen: Command
    var sceneAt, gridAt, outputAt, screenAt = Swag.U64.Max
    for i in first until device.submissions.count
    {
        let submission = device.submissions[i]
        let begin      = submission.commands[0]
        if begin.kind != .BeginPass
        {
            continue
        }

        if begin.target.id == target.id
        {
            if begin.keep
            {
                screen   = begin
                screenAt = i
            }
            else
            {
                output   = begin
                outputAt = i
            }
        }
        else
        {
            for command in submission.commands
            {
                if command.kind == .DrawIndirect
                {
                    sceneDraw = begin
                    sceneAt   = i
                }
                else if command.kind == .SetPipeline and command.pipeline.id == grid.pipeline.id
                {
                    gridDraw = begin
                    gridAt   = i
                }
            }
        }
    }

    Swag.require(sceneAt < gridAt and gridAt < outputAt and outputAt < screenAt)
    Swag.require(sceneDraw.keep and gridDraw.keep and sceneDraw.target.id == gridDraw.target.id)
    Swag.require(not output.keep and output.target.id == target.id)
    Swag.require(screen.kind == .BeginPass and
                 screen.target.id == target.id and
                 screen.keep and
                 screen.clearKeptDepth and
                 screen.clearDepth == 1)

    // The scene background, then its glyphs, then the glyphs on the view, in front.
    var draws: Array!{Command}
    for i in first until device.submissions.count
    {
        for command in device.submissions[i].commands where command.kind == .DrawIndirect
        {
            draws.add(command)
        }
    }

    Swag.require(draws.count == 3 and draws[0].count == 1 and draws[1].count == 1 and draws[2].count == 1)
}
