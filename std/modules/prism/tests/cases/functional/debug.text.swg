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
    const sizes: [?] struct {width, height: u32, density: f32, fits: bool} = [
        {640, 360, 1, true}, {344, 200, 1, true}, {760, 168, 1.5, true},
        {550, 265, 1.25, true}, {20, 128, 1, false}, {200, 32, 2, false}]

    var hud: DebugDraw.Hud
    hud.set(.TopLeft, "debug-view", "Indirect diffuse lighting", DebugDraw.Hud.Forever)
    hud.set(.TopLeft, "animation", "Animation paused", DebugDraw.Hud.Forever)
    for anchor in DebugDraw.HudAnchor where anchor != .TopLeft
    {
        hud.post(anchor, "Cooking resources", DebugDraw.Hud.Forever)
        hud.post(anchor, "Ready", DebugDraw.Hud.Forever)
    }

    for dimensions, index in sizes
    {
        let style = DebugDraw.HudStyle{}.scaled(dimensions.density)
        hud.setStyle(style)
        var frame: DebugDraw.Frame
        frame.reset({})
        var writer  = frame.writer()
        let context = OverlayContext{width: dimensions.width / 2, height: dimensions.height / 2,
                                     outputWidth: dimensions.width, outputHeight: dimensions.height}
        let now = 1000 + index * DebugDraw.HudLogFadeMs * 2
        hud.emitAt(ref context, ref writer, now)
        frame.rewind()
        writer = frame.writer()
        hud.emitAt(ref context, ref writer, now + DebugDraw.HudLogFadeMs)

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

// The fast preview must not hide a stall after a large world arrives.
#test
{
    var state: ViewHudState
    var stats = FrameStats{frameIndex: 100, submitNs: 1000000000, frameMs: 16}
    Swag.require(state.submissionPeriod(ref stats) == 16)
    stats.frameIndex += 2
    stats.submitNs += 1000000000
    Swag.require(state.submissionPeriod(ref stats) == 500)
    stats.frameIndex = 0
    Swag.require(state.submissionPeriod(ref stats) == 16)
}

// The view lists at the top left the render settings that differ from their defaults, and the
// owner's badges in their place.
#test
{
    var hud:      DebugDraw.Hud
    var state:    ViewHudState
    var settings: RenderSettings
    state.updateModes(ref hud, settings)
    Swag.require(hud.badges.items.isEmpty())

    settings.screenSpace.debugView = .Normals
    settings.mode                  = .Neutral
    state.updateModes(ref hud, settings)
    Swag.require(hud.badges.items.count == 2 and not hud.badges.items[0].dismissible)
    Swag.require(hud.lineCount(.TopLeft) == 0 and hud.lineCount(.BottomRight) == 0)

    state.owner.owned = true
    state.owner.reset = String.from("Reset all")
    state.owner.items.add({key: String.from("wireframe"), label: String.from("Wireframe")})
    state.updateModes(ref hud, settings)
    Swag.require(hud.badges.items.count == 1 and
                 hud.badges.items[0].key == "wireframe" and
                 hud.badges.reset == "Reset all")

    state.settings.modes = false
    state.updateModes(ref hud, settings)
    Swag.require(hud.badges.items.isEmpty())
}

// Every picture other than the usual one has its badge.
#test
{
    var hud:   DebugDraw.Hud
    var state: ViewHudState
    for mode in RenderMode
    {
        state.updateModes(ref hud, RenderSettings{mode: mode})
        Swag.require(hud.badges.items.count == (mode == .Lit ? 0 : 1))
    }

    for view in ScreenSpaceDebugView
    {
        var settings: RenderSettings
        settings.screenSpace.debugView = view
        state.updateModes(ref hud, settings)
        Swag.require(hud.badges.items.count == (view == .None ? 0 : 1))
    }

    for view in ProbeDebugView
    {
        var settings: RenderSettings
        settings.globalIllumination.debugView = view
        state.updateModes(ref hud, settings)
        Swag.require(hud.badges.items.count == (view == .None ? 0 : 1))
    }

    for mode in FinalGatherMode
    {
        var settings: RenderSettings
        settings.screenSpace.diffuse.finalGather = mode
        state.updateModes(ref hud, settings)
        let lights = mode == .Off or mode == .Adaptive
        Swag.require(hud.badges.items.count == (lights ? 0 : 1))
    }
}

// The log shows the shaders that compile, and the pipelines that wait for them. Without a compilation,
// the pipelines find their shaders in the cache and have no line.
#test
{
    var hud:  DebugDraw.Hud
    var view: View
    view.activity.hud = ref hud
    let log = ref view.activity
    reportViewPipelines(log, {queued: 3, cooking: 2, cooked: 4})
    Swag.require(view.cookStats().pipelines.queued == 3 and not hud.hasGroup(PrepareGroup))

    reportViewShaders(log, 1, 2)
    Swag.require(hud.hasGroup(PrepareGroup) and hud.groups[0].title.isEmpty() and hud.groups[0].rows.count == 2)
    Swag.require(hud.groups[0].rows[0].label == "Shaders" and hud.groups[0].rows[0].progress.active == 2)
    Swag.require(hud.groups[0].rows[1].label == "Pipelines" and hud.groups[0].rows[1].progress.total == 9)

    reportViewShaders(log, 3, 0)
    Swag.require(hud.hasGroup(PrepareGroup) and view.cookStats().shaders.cooked == 3)
    reportViewPipelines(log, {cooked: 9})
    Swag.require(not hud.hasGroup(PrepareGroup))
}

// Completed categories keep their final counts while other kinds continue cooking.
#test
{
    var hud: DebugDraw.Hud
    var activity = ViewActivityLog{hud: ref hud}
    reportViewShaders(ref activity, 0, 0)
    Swag.require(not hud.hasGroup(PrepareGroup) and hud.lineCount(.BottomRight) == 0)

    reportViewCook(ref activity, .Textures, .Queued)
    reportViewCook(ref activity, .Textures, .Queued)
    reportViewCook(ref activity, .Textures, .Started)
    Swag.require(hud.hasGroup(PrepareGroup) and hud.groups[0].rows.count == 1)
    let started = hud.groups[0].rows[0].progress
    Swag.require(started.active == 1 and started.done == 0 and started.total == 2)

    reportViewCook(ref activity, .Textures, .Finished)
    reportViewShaders(ref activity, 1, 0)
    Swag.require(hud.hasGroup(PrepareGroup) and hud.groups[0].rows.count == 1)
    reportViewCook(ref activity, .Environment, .Started)
    Swag.require(hud.hasGroup(PrepareGroup) and hud.groups[0].rows.count == 2)
    reportViewCook(ref activity, .Environment, .Finished)
    let finished = ref hud.groups[0].rows[1]
    Swag.require(hud.groups[0].rows.count == 2 and finished.key == "environment" and finished.finishedAt != 0)
    Swag.require(finished.progress.active == 0 and finished.progress.done == 1 and finished.progress.total == 1)
    Swag.require(hud.groups[0].rows[0].progress.done == 1 and hud.groups[0].rows[0].progress.total == 2)
    Swag.require(hud.lineCount(.BottomRight) == 0)

    // A queued cook whose request was released holds the group open until the streaming is idle.
    settleViewCooks(ref activity, false)
    Swag.require(hud.hasGroup(PrepareGroup))
    settleViewCooks(ref activity, true)
    Swag.require(not hud.hasGroup(PrepareGroup) and hud.lineCount(.BottomRight) == 0)

    // Each category retains its total across preparation batches until a new scene starts.
    let labels: [ViewCookKinds] string = ["Shaders", "Lighting", "Mesh cooks", "Texture cooks",
                                          "Visible meshes", "Visible textures", "Pipelines"]
    for kind in ViewCook
    {
        discard resetViewCooks(ref activity)
        for _ in 2
        {
            reportViewCook(ref activity, kind, .Started)
            reportViewCook(ref activity, kind, .Failed)
        }

        Swag.require(not hud.hasGroup(PrepareGroup) and hud.lineCount(.BottomRight) == 0 and hud.warningCount() == 1)
        Swag.require(hud.warnings[0].severity == .Warning and
                     hud.warnings[0].text == Format.toString("%: 2 failed", labels[cast(u32, kind)]))
    }
}

// A cook completed before the first frame still reaches the log, holds, then fades away.
#test
{
    var hud: DebugDraw.Hud
    var activity = ViewActivityLog{hud: ref hud}
    let lines    = ref hud.logs[cast(u32, DebugDraw.HudAnchor.BottomRight)].lines

    settleViewCooks(ref activity, false)
    Swag.require(not hud.hasGroup(PrepareGroup) and lines.isEmpty())
    reportViewCook(ref activity, .Textures, .Started)

    settleViewCooks(ref activity, false)
    Swag.require(lines.isEmpty() and hud.groups.count == 1 and hud.groups[0].title.isEmpty())
    reportViewCook(ref activity, .Textures, .Finished)
    settleViewCooks(ref activity, false)
    Swag.require(not hud.hasGroup(PrepareGroup) and lines.isEmpty())

    settleViewCooks(ref activity, true)
    Swag.require(not hud.hasGroup(PrepareGroup) and lines.isEmpty())

    let group = ref hud.groups[0]
    let first = group.finishedAt + 5000
    group.advance(first)
    let fading = first + DebugDraw.HudLogFadeMs + DebugDraw.HudLogHoldMs
    Swag.require(group.rows[0].opacity > 0 and group.rows[0].opacity < 1)
    group.advance(fading)
    Swag.require(group.rows.count == 1 and group.rows[0].opacity == 1)
    group.advance(fading + DebugDraw.HudLogFadeMs / 2)
    Swag.require(group.rows.count == 1 and group.rows[0].opacity == 0.5)
    group.advance(fading + DebugDraw.HudLogFadeMs)
    Swag.require(group.rows.isEmpty())
}

// The log keeps a row for what the view still misses and for the cooks that wait for memory, even
// while nothing runs, and its totals count the whole scene.
#test
{
    var hud: DebugDraw.Hud
    var log: ViewActivityLog
    log.hud = ref hud
    reportViewLoads(ref log, {meshVisible: 20, imageVisible: 8}, 0)
    Swag.require(not hud.hasGroup(PrepareGroup))

    reportViewCook(ref log, .Meshes, .Started)
    reportViewCook(ref log, .Meshes, .Finished)
    Swag.require(not hud.hasGroup(PrepareGroup))
    reportViewLoads(ref log, {meshVisible: 20, meshMissing: 5, meshFailed: 1, imageVisible: 8}, 3)
    Swag.require(hud.hasGroup(PrepareGroup))

    let cooking = ref hud.groups[0].rows[0]
    Swag.require(cooking.key == "meshes" and cooking.progress.done == 1 and cooking.progress.waiting == 3 and cooking.progress.total == 4)
    let missing = ref hud.groups[0].rows[1]
    Swag.require(missing.key == "visible-meshes" and missing.progress.done == 15 and missing.progress.total == 19)

    reportViewLoads(ref log, {meshVisible: 20, meshMissing: 1, meshFailed: 1, imageVisible: 8}, 0)
    Swag.require(not hud.hasGroup(PrepareGroup))
}

// An empty streaming queue does not mean that the shaders have finished compiling.
#test
{
    var hud:  DebugDraw.Hud
    var view: View
    view.activity.hud = ref hud
    let log      = ref view.activity
    let observer = unwrap viewPipelineObserver(log)
    observer.queue(.Queued)
    reportViewCook(log, .Shaders, .Started)
    settleViewCooks(log, true)
    Swag.require(hud.hasGroup(PrepareGroup) and hud.groups[0].rows.count == 2)
    discard resetViewCooks(log)
    Swag.require(view.cookStats().shaders.cooking == 1 and view.cookStats().pipelines.queued == 1)
    let ticket = observer.begin("material.Opaque", queued: true)
    Swag.require(view.cookStats().pipelines.queued == 0 and view.cookStats().pipelineName == "material.Opaque")
    reportViewCook(log, .Shaders, .Finished)
    Swag.require(hud.hasGroup(PrepareGroup))
    observer.finish(ticket, true)
    Swag.require(not hud.hasGroup(PrepareGroup))

    // A queued pipeline given up before it began leaves the total.
    observer.queue(.Queued)
    observer.queue(.Dropped)
    Swag.require(view.cookStats().pipelines.queued == 0 and not hud.hasGroup(PrepareGroup))
}

// Pipeline creation keeps its own activity and name even when it reads a cached shader.
#test
{
    var hud:  DebugDraw.Hud
    var view: View
    view.activity.hud = ref hud
    let started = beginViewPipeline(ref view.activity, "Probe trace")
    let active  = view.cookStats()
    Swag.require(active.shaders.cooking == 0 and
                 active.pipelines.cooking == 1 and
                 active.pipelineName == "Probe trace")
    Swag.require(view.takeActivity() == .Shaders)

    reportViewCook(ref view.activity, .Environment, .Finished)
    endViewPipeline(ref view.activity, started, true)
    let completed = view.cookStats()
    Swag.require(completed.pipelines.cooked == 1 and completed.pipelineName.isEmpty())
    Swag.require(not hud.hasGroup(PrepareGroup) and hud.lineCount(.BottomRight) == 0)

    let failed  = beginViewPipeline(ref view.activity, "Reflection trace")
    let pending = beginViewPipeline(ref view.activity, "Reflection resolve")
    endViewPipeline(ref view.activity, failed, false)
    Swag.require(hud.warningCount() == 1)
    Swag.require(hud.warnings[0].text == "Reflection trace: 1 failed")
    endViewPipeline(ref view.activity, pending, true)
    Swag.require(not hud.hasGroup(PrepareGroup) and hud.warningCount() == 1)
    let secondFailure = beginViewPipeline(ref view.activity, "Shadow trace")
    endViewPipeline(ref view.activity, secondFailure, false)
    Swag.require(hud.warningCount() == 1 and hud.warnings[0].text == "Pipelines: 2 failed")
}

// Pipeline preparations may overlap, including native work that outlives a scene upload.
#test
{
    var hud:  DebugDraw.Hud
    var view: View
    view.activity.hud = ref hud
    let bvh   = beginViewPipeline(ref view.activity, "Ray tracing acceleration structures")
    let trace = beginViewPipeline(ref view.activity, "Probe trace")
    Swag.require(bvh != trace and view.cookStats().pipelineName == "Probe trace")

    let reflection = beginViewPipeline(ref view.activity, "Reflection trace")
    let resolve    = beginViewPipeline(ref view.activity, "Reflection resolve")
    endViewPipeline(ref view.activity, trace, true)
    Swag.require(view.cookStats().pipelineName == "Reflection resolve")
    endViewPipeline(ref view.activity, resolve, true)
    Swag.require(view.cookStats().pipelineName == "Reflection trace")
    endViewPipeline(ref view.activity, reflection, true)
    let active = view.cookStats()
    Swag.require(active.pipelines.cooking == 1 and active.pipelines.cooked == 3)
    Swag.require(active.pipelineName == "Ray tracing acceleration structures")

    discard resetViewCooks(ref view.activity)
    let reset = view.cookStats()
    Swag.require(reset.pipelines.cooking == 1 and
                 reset.pipelines.cooked == 0 and
                 reset.pipelineName == active.pipelineName)

    endViewPipeline(ref view.activity, bvh, true)
    let completed = view.cookStats()
    Swag.require(completed.pipelines.cooked == 1 and completed.pipelineName.isEmpty())
    Swag.require(not hud.hasGroup(PrepareGroup) and hud.lineCount(.BottomRight) == 0)
}

// Close marks and the reset link react to the pointer: a badge reports its key, a log message its
// identity, which closes it.
#test
{
    var hud:     DebugDraw.Hud
    let emitter: DebugDraw.IEmitter     = ref hud
    let badges:  [2] DebugDraw.HudBadge = [
        {key: String.from("wireframe"), label: String.from("Wireframe"),
         command: String.from("prism.view.render.view.normals"), shortcut: String.from("Ctrl B")},
        {key: String.from("exposure"), label: String.from("Exposure"), value: String.from("+1 EV"), tone: .Setting}]
    hud.setBadges("Modified rendering", "Reset all", badges)
    let runs: [1] DebugDraw.HudRun = [{String.from("hangar.hdr not found")}]
    hud.post(.BottomRight, DebugDraw.HudMessage{category: "Sky", runs: runs, icon: .Warning, dismissible: true}, DebugDraw.Hud.Forever)
    hud.openGroup("prepare", "Preparing scene")
    hud.setProgress("prepare", "textures", "Cooking textures", {done: 3, active: 1, total: 8})

    var frame: DebugDraw.Frame
    frame.reset({})
    var writer  = frame.writer()
    let context = OverlayContext{width: 640, height: 360, outputWidth: 640, outputHeight: 360}
    emitter.emit(ref context, ref writer)

    var counts:  [4] u32
    var message: DebugDraw.HudTarget
    for area in hud.areas
    {
        counts[cast(u32, area.target.kind)] += 1
        let center = area.bounds.center()
        Swag.require(hud.hit(center.x, center.y) == area.target)
        Swag.require((area.target.kind == .Message) == (center.x > 320 and center.y > 180))
        if area.target.kind == .Message
        {
            message = area.target
        }
    }

    Swag.require(counts[cast(u32, DebugDraw.HudTargetKind.Badge)] == 2)
    Swag.require(counts[cast(u32, DebugDraw.HudTargetKind.ResetBadges)] == 1)
    Swag.require(counts[cast(u32, DebugDraw.HudTargetKind.Message)] == 1)
    Swag.require(hud.hit(320, 180).kind == .None)

    hud.dismiss(message.id)
    Swag.require(hud.lineCount(.BottomRight) == 0 and hud.hasGroup("prepare"))
}

// A row tells in the color of a warning how many units wait.
#test
{
    var hud: DebugDraw.Hud
    hud.openGroup("prepare", "Preparing scene")
    hud.setProgress("prepare", "textures", "Cooking textures", {done: 120, active: 1, failed: 2, total: 234, waiting: 7})
    hud.groups[0].advance(Time.monotonicMilliseconds() - DebugDraw.HudLogFadeMs)
    let emitter: DebugDraw.IEmitter = ref hud
    var frame:   DebugDraw.Frame
    frame.reset({})
    var writer  = frame.writer()
    let context = OverlayContext{width: 640, height: 360, outputWidth: 640, outputHeight: 360}
    emitter.emit(ref context, ref writer)

    let accent = DebugDraw.packColor(DebugDraw.hudIconColor(.Warning))
    var glyphs: Array!{u32}
    for index in frame.blockCount()
    {
        let block = frame.block(index)
        if block.kind == .Glyph
        {
            for ref record in block.records[0 until block.used] where record.color == accent
            {
                glyphs.add(cast #bit (u32, record.b.z))
            }
        }
    }

    Swag.require(glyphs.count == 8 and glyphs[0] == DebugDraw.glyphIndex('7') and glyphs[1] == DebugDraw.glyphIndex('w'))
}

// A new message waits for briefly held rows before displacing one with a fade.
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
    var draw      = DebugDraw.HudDraw{writer: ref writer, now: 1000}
    let placement = DebugDraw.HudPanelPlacement{{400, 280}, 340, 220, .BottomRight}
    panel.draw(ref draw, lines.toSlice(), [], placement)
    Swag.require(panel.hidden == 2 and panel.rows.count == 5)
    Swag.require(panel.rows[0].line.id == 7 and panel.rows[0].slot == 0)

    // Two visible entries update in alternating order and keep their positions.
    lines[5].serial = 8
    draw.now        = 1010
    panel.draw(ref draw, lines.toSlice(), [], placement)
    Swag.require(panel.rows[0].slot == 0 and panel.rows[1].slot == 1)
    Swag.require(panel.rows[1].line.serial == 8)
    lines[6].serial = 9
    draw.now        = 1020
    panel.draw(ref draw, lines.toSlice(), [], placement)
    Swag.require(panel.rows[0].slot == 0 and panel.rows[1].slot == 1)
    Swag.require(panel.rows[0].line.serial == 9)

    lines.add({id: 8, serial: 10})
    draw.now = 1030
    panel.draw(ref draw, lines.toSlice(), [], placement)
    Swag.require(panel.hidden == 3 and panel.rows.count == 5 and panel.rows[4].visible)

    draw.now = 2070
    panel.draw(ref draw, lines.toSlice(), [], placement)
    draw.now = 2090
    panel.draw(ref draw, lines.toSlice(), [], placement)
    Swag.require(panel.hidden == 3 and panel.rows.count == 6)
    Swag.require(panel.rows[0].line.id == 7 and panel.rows[0].slot > 0 and panel.rows[0].slot < 1)
    Swag.require(not panel.rows[4].visible and panel.rows[4].opacity > 0 and panel.rows[4].opacity < 1)
    Swag.require(panel.rows[5].line.id == 8 and panel.rows[5].visible)

    draw.now = 2350
    panel.draw(ref draw, lines.toSlice(), [], placement)
    Swag.require(panel.rows.count == 5)
    lines.removeAtOrdered(6)
    draw.now = 2380
    panel.draw(ref draw, lines.toSlice(), [], placement)
    Swag.require(panel.hidden == 2 and panel.rows.count == 6)
    Swag.require(not panel.rows[0].visible and panel.rows[0].opacity > 0 and panel.rows[0].opacity < 1)
}

// A message longer than its column wraps between words on up to three rows of the log, and a
// warning longer than its band grows the band.
#test
{
    var runs: Array!{DebugDraw.HudRun}
    runs.add({String.from("Unreadable LOD: keeping the resident levels of this very long asset until it loads again")})
    var lines: Array!{DebugDraw.HudLine}
    lines.add({id: 1, serial: 1, runs: #move runs})
    var frame: DebugDraw.Frame
    frame.reset({})
    var writer    = frame.writer()
    var panel: DebugDraw.HudLogPanel
    var draw      = DebugDraw.HudDraw{writer: ref writer, now: 1000}
    let placement = DebugDraw.HudPanelPlacement{{400, 280}, 340, 220, .BottomRight}
    panel.draw(ref draw, lines.toSlice(), [], placement)
    Swag.require(panel.rows.count == 1 and panel.rows[0].span == 3 and panel.hidden == 0)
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

// A skipped or failed request from the previous scene cannot consume a new queue entry
// or restore the previous scene's warning.
#test
{
    var hud: DebugDraw.Hud
    var log = ViewActivityLog{hud: ref hud}
    var old: Streaming.RequestDesc
    trackViewCook(ref old, ref log, .Meshes, true, log.cookGeneration)
    let queueOld = unwrap old.queued
    queueOld()
    reportViewCookProblem(ref log, .Meshes, "Old mesh", "Previous scene warning", generation: log.cookGeneration)
    Swag.require(hud.warningCount() == 1)

    let current = resetViewCooks(ref log)
    Swag.require(hud.warningCount() == 0)
    var request: Streaming.RequestDesc
    trackViewCook(ref request, ref log, .Meshes, true, current)
    (unwrap request.queued)()
    (unwrap old.skipped)(.Decode)
    queueOld()
    reportViewCook(ref log, .Meshes, .Failed, generation: current - 1)
    reportViewCookProblem(ref log, .Meshes, "Old mesh", "Late warning", generation: current - 1)
    let meshes = ref log.cooks[cast(u32, ViewCook.Meshes)]
    Swag.require(meshes.queued == 1 and meshes.failed == 0 and hud.warningCount() == 0)

    (unwrap request.skipped)(.Decode)
    Swag.require(meshes.queued == 0 and meshes.failed == 1)
}

// A closed warning stays out of sight when it is set again. An error cannot be closed.
#test
{
    var hud: DebugDraw.Hud
    hud.setWarning("materials", "3 approximated materials", .Warning)
    hud.setWarning("device", "Device lost", .Error)
    hud.closeWarning("materials")
    hud.closeWarning("device")
    hud.setWarning("materials", "4 approximated materials", .Warning)
    Swag.require(not hud.showsWarning(ref hud.warnings[0]) and hud.showsWarning(ref hud.warnings[1]))
    hud.reopenWarnings()
    Swag.require(hud.showsWarning(ref hud.warnings[0]))
}

private func drawHud(hud: *DebugDraw.Hud, now: u64)
{
    var frame: DebugDraw.Frame
    frame.reset({})
    var writer  = frame.writer()
    let context = OverlayContext{width: 640, height: 360, outputWidth: 640, outputHeight: 360}
    hud.emitAt(ref context, ref writer, now)
}

// A warning too long for its line scrolls to its end and back, then rests; a short one never moves. A text that changes
// meanwhile keeps its place.
#test
{
    var hud: DebugDraw.Hud
    hud.setWarning("short", "Disk cache full", .Warning, .Storage)
    drawHud(ref hud, hud.warnings[0].shownAt + 3000)
    Swag.require(not hud.isAnimating())
    hud.setWarning("long", "84 textures, 12 meshes and 7 environments waiting for the memory of the machine", .Warning, .Memory)
    let shown = hud.warnings[1].shownAt
    drawHud(ref hud, shown + 3000)
    Swag.require(hud.isAnimating())
    hud.setWarning("long", "83 textures, 12 meshes and 7 environments waiting for the memory of the machine", .Warning, .Memory)
    Swag.require(hud.warnings[1].shownAt == shown)
    settleHud(ref hud, shown + 31_000)
    Swag.require(not hud.isAnimating())
}

// Draws enough frames from `now` for every fade and slide to end.
private func settleHud(hud: *DebugDraw.Hud, now: u64)
{
    for frame in 60_u64
    {
        drawHud(hud, now + frame * 16)
    }
}

// Warnings fade in and out, and those that stay slide up to the place of the one that left. A view
// that stood still for long does not skip the animation.
#test
{
    var hud: DebugDraw.Hud
    drawHud(ref hud, 1000)
    hud.setWarning("first", "Disk cache full", .Warning, .Storage)
    hud.setWarning("second", "CPU throttled: 15% speed", .Warning, .Processor)
    drawHud(ref hud, 1016)
    let panel = ref hud.warningPanel
    Swag.require(panel.rows.count == 2 and panel.rows[0].opacity > 0 and panel.rows[0].opacity < 0.5 and hud.isAnimating())
    settleHud(ref hud, 1032)
    let below = panel.rows[1].top
    Swag.require(panel.rows[0].opacity == 1 and panel.rows[0].top == 0 and below > 0 and not hud.isAnimating())

    hud.removeWarning("first")
    drawHud(ref hud, 60_000)
    Swag.require(panel.rows.count == 2 and not panel.rows[0].visible and panel.rows[0].opacity < 1)
    Swag.require(panel.rows[1].opacity == 1 and panel.rows[1].top > 0 and panel.rows[1].top < below and hud.isAnimating())
    settleHud(ref hud, 60_016)
    Swag.require(panel.rows.count == 1 and panel.rows[0].warning.key == "second" and panel.rows[0].top == 0 and not hud.isAnimating())

    hud.removeWarning("second")
    settleHud(ref hud, 90_000)
    Swag.require(not panel.isVisible() and panel.height == 0 and not hud.isAnimating())
}

// A log line stands on the ground its message asks for, and loses it with its next message.
#test
{
    var hud: DebugDraw.Hud
    let runs: [1] DebugDraw.HudRun = [{String.from("Profiling, 12 frames")}]
    hud.set(.BottomRight, "profile", {category: "Profile", runs: runs, ground: .Capture}, DebugDraw.Hud.Forever)
    let now = Time.monotonicMilliseconds()
    drawHud(ref hud, now)
    Swag.require(hud.panel.rows.count == 1 and hud.panel.rows[0].line.ground == .Capture)
    hud.set(.BottomRight, "profile", {category: "Profile", runs: runs}, DebugDraw.Hud.Forever)
    drawHud(ref hud, now + 16)
    Swag.require(hud.panel.rows[0].line.ground == .None)
}
