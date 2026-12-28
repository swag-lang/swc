#global private

using Swag, Core, Pixel

// The retained form renderings (see FormCache) are an invisible optimization: whatever
// mix of cached, scaled, and freshly rendered forms a repaint composites, the pixels
// must be the ones a from-scratch render of every form produces. Comparisons across
// two different bake frames tolerate one least-significant antialiasing step: the
// software rasterizer is bit-exact within a frame, but the batching context of another
// frame can move an edge sample by one. A stale or misplaced cache produces large
// deltas and still fails.
const CrossBakeTolerance = Pixel.Testing.ImageGoldenOptions{maxChannelDelta: 2}

// A Gaussian form shadow keeps nonzero alpha in its retained mask.
#test
{
    var f: HeadlessFixture
    f.setup(520, 380)
    defer f.shutdown()
    let arrow = testAddArrow(f.capture, 50, 50, 150, 120)
    f.gui.paint(f.main)
    let cache    = unwrap f.capture.findFormCache(arrow)
    let target   = unwrap cache.shadow.contentTarget
    var mask     = f.editView.app().renderer.readRenderTarget(target, 0, 0, target.colorBuffer.width, target.colorBuffer.height)
    var maxAlpha = 0_u8
    for y in 0 until mask.height
    {
        for x in 0 until mask.width
        {
            maxAlpha = Math.max(maxAlpha, mask.pixelColor(x, y).a)
        }
    }

    Swag.require(maxAlpha > 40)

    let shadowTexture = cache.shadow.contentTarget.colorBuffer.handle
    var exported      = f.capture.toImage()
    Swag.require(exported.pixelColor(100, 94).r < 250)

    arrow.paintShadow = false
    f.capture.invalidateFormCache(arrow)
    f.gui.paint(f.main)
    Swag.require(cache.shadow.contentTarget == null)

    arrow.paintShadow = true
    f.capture.invalidateFormCache(arrow)
    f.gui.paint(f.main)
    Swag.require(cache.shadow.contentTarget != null and cache.shadow.contentTarget.colorBuffer.handle != shadowTexture)
}

func testPopulate(capture: *Capture)
{
    // Cache invalidation needs varied forms and a complete 2x zoom, not a desktop-sized image.
    capture.width, capture.widthOrg   = 200
    capture.height, capture.heightOrg = 150
    capture.backImg = Image.create(200, 150, .BGRA8)
    discard testAddShape(capture, 10, 10, 50, 35)
    let rotated = testAddShape(capture, 75, 10, 45, 30)
    rotated.rotate = 35
    discard testAddArrow(capture, 15, 65, 65, 90)
    discard testAddLine(capture, 80, 65, 120, 95)
    let text = testAddText(capture, 125, 20, 60, 30)
    text.text     = "Cache"
    text.fontSize = 24
    discard testAddStep(capture, 150, 75, 20, 20)

    var polyPoints: Array!{Math.Vector2}
    polyPoints.add({15, 110})
    polyPoints.add({45, 102.5})
    polyPoints.add({55, 130})
    polyPoints.add({25, 137.5})
    discard testAddPolygon(capture, polyPoints.toSlice())

    var drawPoints: Array!{Math.Vector2}
    drawPoints.add({75, 110})
    drawPoints.add({95, 120})
    drawPoints.add({115, 112.5})
    drawPoints.add({130, 127.5})
    discard testAddDraw(capture, drawPoints.toSlice())

    discard testAddShape(capture, 140, 105, 45, 30, .Highlight)
}

// Cached repaints stay correct when the capture is unchanged, a form moves, or text is edited.
#test
{
    var f: HeadlessFixture
    f.setup(520, 380)
    defer f.shutdown()
    testPopulate(f.capture)

    var cold = f.gui.render(f.main)
    var warm = f.gui.render(f.main)
    Pixel.Testing.assertImagesNear(ref cold, ref warm, "paintcache.warm")

    // Moving a form reuses its layer and translates its quad.
    f.capture.selection.add(0)
    with let u = f.capture.newUndo(.OffsetSelection)
    {
        .newPosX = 30
        .newPosY = 12
    }

    f.capture.pushUndo(u)

    var moved = f.gui.render(f.main)
    f.capture.invalidateAllFormCaches()
    var fresh = f.gui.render(f.main)
    Pixel.Testing.assertImagesNear(ref fresh, ref moved, "paintcache.moved", CrossBakeTolerance)

    // Editing the text must invalidate its layer before the next paint.
    f.capture.selection.clear()
    f.capture.selection.add(4)
    let edit = f.capture.newUndo(.SetText)
    edit.text = "Edited"
    f.capture.pushUndo(edit)

    var edited = f.gui.render(f.main)
    f.capture.invalidateAllFormCaches()
    fresh = f.gui.render(f.main)
    Pixel.Testing.assertImagesNear(ref fresh, ref edited, "paintcache.edited", CrossBakeTolerance)
}

// A zoom first draws the retained renderings scaled, then sharpens a few forms per
// repaint; once nothing is left stale the result must equal a from-scratch render.
#test
{
    var f: HeadlessFixture
    f.setup(520, 380)
    defer f.shutdown()
    testPopulate(f.capture)
    f.gui.paint(f.main)

    f.editView.setZoom(2)
    let captureRect = f.editView.getCaptureRect()
    Swag.require(captureRect.x >= 0 and
                 captureRect.y >= 0 and
                 captureRect.right() <= f.editView.position.width and
                 captureRect.bottom() <= f.editView.position.height)
    Swag.require(f.editView.zoomTimer != null)
    f.gui.fireTimer(f.editView.zoomTimer)
    var settled: Pixel.Image
    for _ in 12
    {
        settled = f.gui.render(f.main)
        if not f.capture.cacheNeedsRefine
        {
            break
        }
    }

    Swag.require(not f.capture.cacheNeedsRefine)

    f.capture.invalidateAllFormCaches()
    var fresh = f.gui.render(f.main)
    Pixel.Testing.assertImagesNear(ref fresh, ref settled, "paintcache.zoom", CrossBakeTolerance)
}

// A form larger than the editor retains the visible part at the current zoom.
// Repainting and a zoom step reuse that layer; settling and scrolling bake a new view.
#test
{
    var f: HeadlessFixture
    f.setup(520, 380)
    defer f.shutdown()

    var points: Array!{Math.Vector2}
    points.add({-1000, -1000})
    points.add({1300, -1000})
    points.add({-1000, 1300})
    let polygon = testAddPolygon(f.capture, points.toSlice())
    polygon.paintShadow = true
    polygon.borderSize  = 23

    f.editView.setZoom(4)
    f.gui.paint(f.main)
    let cache = unwrap f.capture.findFormCache(polygon)
    Swag.require(cache.clipped)
    let view = f.editView.clientRect()
    Swag.require(cache.layer.width <= view.width + 200 and cache.layer.height <= view.height + 200)
    let texture = cache.layer.contentTarget!.colorBuffer.handle

    var warm = f.gui.render(f.main)
    Swag.require(cache.layer.contentTarget.colorBuffer.handle == texture)
    f.capture.invalidateAllFormCaches()
    var fresh = f.gui.render(f.main)
    Pixel.Testing.assertImagesNear(ref fresh, ref warm, "paintcache.clipped", CrossBakeTolerance)

    let bakedZoom    = cache.zoom
    let bakedTexture = cache.layer.contentTarget.colorBuffer.handle
    f.gui.moveMouse({260, 190})
    f.editView.setZoom(4.1, mouseCenter: true)
    Swag.require(f.editView.zoomTimer != null)
    f.gui.paint(f.main)
    Swag.require(cache.zoom == bakedZoom and cache.layer.contentTarget.colorBuffer.handle == bakedTexture)
    f.editView.setZoom(4.2, mouseCenter: true)
    f.gui.paint(f.main)
    Swag.require(cache.zoom == bakedZoom and cache.layer.contentTarget.colorBuffer.handle == bakedTexture)
    f.gui.fireTimer(f.editView.zoomTimer)
    f.gui.paint(f.main)
    Swag.require(cache.zoom == 4.2)

    f.editView.setZoom(4.1, mouseCenter: true)
    f.gui.paint(f.main)
    Swag.require(cache.zoom == 4.2)
    f.gui.fireTimer(f.editView.zoomTimer)
    f.gui.paint(f.main)
    Swag.require(cache.zoom == 4.1)

    let oldOrigin  = cache.origin
    let oldTexture = cache.layer.contentTarget.colorBuffer.handle
    f.editView.scrollPos.x += 24
    f.gui.paint(f.main)
    Swag.require(cache.origin == oldOrigin and cache.layer.contentTarget.colorBuffer.handle == oldTexture)

    f.editView.scrollPos.x += cache.layer.width
    f.gui.paint(f.main)
    Swag.require(cache.origin.x != oldOrigin.x)
}

// A text whose fill lets the capture through shows the capture inside its glyphs, not the colour
// of its border: the border is a ring around the glyphs, painted only where they are not.
#test
{
    var f: HeadlessFixture
    f.setup(520, 380)
    defer f.shutdown()

    f.capture.width, f.capture.widthOrg   = 240
    f.capture.height, f.capture.heightOrg = 160
    f.capture.backImg = Image.create(240, 160, .BGRA8)
    f.capture.backImg.fill(Color.fromArgb(0xFF0000FF))
    f.capture.dirtyBackImg = true

    with let text = testAddText(f.capture, 20, 20, 200, 120)
    {
        .text        = "I"
        .fontSize    = 110
        .boldSize    = 4
        .borderSize  = 6
        .borderColor = Color.fromArgb(Argb.White)
        .backColor   = Color.fromArgb(128, Argb.Red)
        .paintShadow = false
    }

    f.gui.paint(f.main)
    var exported = f.capture.toImage()

    // The middle of the stem: half red over the blue capture, with no white under it.
    let inside = exported.pixelColor(120, 80)
    Swag.require(inside.b > 90 and inside.r > 90 and inside.g < 40)
}

// Moving a selection re-renders the image forms that moved, whose pixels come from the
// background under them, and keeps the retained rendering of an effect left in place: the
// background it shows did not change.
#test
{
    var f: HeadlessFixture
    f.setup(520, 380)
    defer f.shutdown()
    let still = testAddImage(f.capture, 200, 150, 80, 60)
    still.kind = .Blur
    let moved = testAddImage(f.capture, 20, 20, 60, 40)
    moved.kind = .Pixelate
    discard testAddShape(f.capture, 120, 20, 50, 30)
    f.gui.paint(f.main)

    let stillCache = unwrap f.capture.findFormCache(still)
    let movedCache = unwrap f.capture.findFormCache(moved)
    Swag.require(not stillCache.dirty and not movedCache.dirty)

    f.capture.selection.add(1)
    f.capture.selection.add(2)
    with let undo = f.capture.newUndo(.OffsetSelection)
    {
        .newPosX = 10
        .newPosY = 5
    }

    f.capture.pushUndo(undo)
    Swag.require(movedCache.dirty and not stillCache.dirty)
}

// A new picture of the same shape replaces the background texture in place, as each frame of
// an animation does, and the forms that bake the background still see that it changed.
#test
{
    var f: HeadlessFixture
    f.setup(520, 380)
    defer f.shutdown()
    f.gui.paint(f.main)
    let handle = f.capture.backTexture.handle
    let serial = f.capture.serialBackTexture

    f.capture.backImg.fill(Argb.Red)
    f.capture.dirtyBackImg = true
    var shown = f.gui.render(f.main)
    Swag.require(f.capture.backTexture.handle == handle and f.capture.serialBackTexture == serial + 1)

    let rect   = f.editView.getCaptureRect()
    let center = f.editView.localToSurface(Math.Point{rect.x + rect.width * 0.5, rect.y + rect.height * 0.5})
    let color  = shown.pixelColor(cast(s32, center.x), cast(s32, center.y))
    Swag.require(color.r > 200 and color.g < 60 and color.b < 60)

    f.capture.backImg      = Image.create(200, 100, .BGRA8)
    f.capture.dirtyBackImg = true
    f.gui.paint(f.main)
    Swag.require(f.capture.backTexture.width == 200 and f.capture.serialBackTexture == serial + 2)
}

// Typing the words of a form in place re-renders that form alone: its words leave it for the
// fields, then come back when the typing ends. The other forms keep their retained renderings.
#test
{
    var f: HeadlessFixture
    f.setup(520, 380)
    defer f.shutdown()
    testPopulate(f.capture)
    f.gui.paint(f.main)

    let text      = f.capture.forms[4]
    let textCache = unwrap f.capture.findFormCache(text)
    let shape     = unwrap f.capture.findFormCache(f.capture.forms[0])
    Swag.require(not textCache.dirty and not shape.dirty)

    f.editView.beginTextEdit(text)
    Swag.require(f.editView.isEditingText())
    Swag.require(textCache.dirty and not shape.dirty)

    f.gui.paint(f.main)
    Swag.require(not textCache.dirty)

    f.editView.endTextEdit(keep: false)
    Swag.require(textCache.dirty and not shape.dirty)
}

// Drawing a large mark bakes its shadow at a small size on every move. The release brings the full
// mask back, and a mark whose full mask is already small has it from the start.
#test
{
    var f: HeadlessFixture
    f.setup(1300, 900)
    defer f.shutdown()
    f.capture.width, f.capture.widthOrg   = 1000
    f.capture.height, f.capture.heightOrg = 600
    f.capture.backImg = Image.create(1000, 600, .BGRA8)
    f.capture.backImg.fill(Argb.White)
    f.capture.dirtyBackImg = true
    f.main.mdlFormShape.paintShadow = true
    f.main.editMode        = .Shape
    f.editView.setZoom(1)
    f.gui.fireTimer(f.editView.zoomTimer)

    for large in [false, true]
    {
        let start = f.imagePoint({40, large ? 260.0 : 30.0})
        let end   = f.imagePoint(large ? Math.Point{940, 560} : {200, 150})
        f.gui.moveMouse(start)
        f.gui.mouseDown(start)
        f.gui.moveMouse(end)
        Swag.require(f.capture.mouseMode == .Creating)
        var drawn = f.gui.render(f.main)

        let cache  = unwrap f.capture.findFormCache(f.capture.forms.back())
        let moving = cache.shadow.contentTarget!.colorBuffer.handle
        Swag.require(cache.shadow.contentTarget.colorBuffer.width <= GestureFormShadowDim)
        Swag.require(cache.shadowDraft == large)
        f.gui.paint(f.main)
        Swag.require(cache.shadow.contentTarget.colorBuffer.handle == moving)

        f.gui.mouseUp(end)
        f.capture.selection.clear()
        f.gui.moveMouse({2, 2})
        var rest = f.gui.render(f.main)
        Swag.require(not cache.shadowDraft)
        Swag.require(not large or cache.shadow.contentTarget.colorBuffer.width > 900)

        f.capture.invalidateAllFormCaches()
        var fresh = f.gui.render(f.main)
        Pixel.Testing.assertImagesNear(ref fresh, ref rest, "paintcache.gesture.rest", CrossBakeTolerance)

        // The smaller mask of the gesture stays close to the one at rest. A gesture that ends
        // without a last change of the form still brings the full mask back.
        f.capture.interactiveMove = true
        f.capture.invalidateAllFormCaches()
        drawn = f.gui.render(f.main)
        Pixel.Testing.assertImagesNear(ref fresh, ref drawn, "paintcache.gesture.moving", {maxChannelDelta: 20})
        f.capture.endInteractiveMove()
        rest = f.gui.render(f.main)
        Pixel.Testing.assertImagesNear(ref fresh, ref rest, "paintcache.gesture.ended", CrossBakeTolerance)
    }
}

// Turning a mark, undoing the turn and resetting it all draw the retained layers at another angle.
#test
{
    var f: HeadlessFixture
    f.setup(520, 380)
    defer f.shutdown()
    testPopulate(f.capture)
    f.gui.paint(f.main)

    let text   = f.capture.forms[4]
    let cache  = unwrap f.capture.findFormCache(text)
    let layer  = cache.layer.contentTarget!.colorBuffer.handle
    let shadow = cache.shadow.contentTarget!.colorBuffer.handle
    f.capture.selection.add(4)

    let turn = f.capture.newUndo(.SetTypedValue)
    turn.valU32 = cast #bit (u32, 30.0_f32)
    turn.valRef = unwrap Reflection.findField(BaseForm, #nameof(BaseForm.rotate))
    f.capture.pushUndo(turn)

    for step in 4
    {
        switch step
        {
        case 1:  f.capture.undo()
        case 2:  f.capture.redo()
        case 3:  f.capture.pushUndo(f.capture.newUndo(.ResetRotation))
        default: break
        }

        let base: *BaseForm = text
        Swag.require(base.rotate == (step == 0 or step == 2 ? 30.0 : 0.0))
        var turned = f.gui.render(f.main)
        Swag.require(cache.layer.contentTarget.colorBuffer.handle == layer and
                     cache.shadow.contentTarget.colorBuffer.handle == shadow)

        // The comparison bakes new layers, so it ends the scenario of the retained ones.
        if step == 3
        {
            f.capture.undo()
            turned = f.gui.render(f.main)
            f.capture.invalidateAllFormCaches()
            var fresh = f.gui.render(f.main)
            Pixel.Testing.assertImagesNear(ref fresh, ref turned, "paintcache.turned", CrossBakeTolerance)
        }
    }
}
