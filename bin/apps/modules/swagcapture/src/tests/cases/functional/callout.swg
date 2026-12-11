#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// The callout bound encloses both the body box and the freely-placed tail tip.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let cf = test-addCallout(f.capture, 10, 10, 40, 20)

    // Body is 10,10 → 50,30; test-addCallout drops the tail below at (22, 60).
    Swag.require(cf.tailY == 60)
    let b = cf.IForm.boundRect()
    Swag.require(b.x == 10)
    Swag.require(b.y == 10)
    Swag.require(b.right() == 50)
    Swag.require(b.bottom() == 60)
}

// Point 0 of a callout is the tail tip; MovePoint undo moves it and restores it.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let cf = test-addCallout(f.capture, 0, 0, 40, 20)
    let tx = cf.tailX
    let ty = cf.tailY

    var mp = f.capture.newUndo(.MovePoint)
    mp.baseForm = cf
    mp.pointIdx = 0
    mp.newPosX  = 5
    mp.newPosY  = -7
    f.capture.pushUndo(mp)
    Swag.require(cf.tailX == tx + 5)
    Swag.require(cf.tailY == ty - 7)

    f.capture.undo()
    Swag.require(cf.tailX == tx)
    Swag.require(cf.tailY == ty)

    // Moving the whole form drags the tail along with the body.
    cf.IForm.moveForm(3, 4)
    Swag.require(cf.tailX == tx + 3)
    Swag.require(cf.tailY == ty + 4)
}

// SetText edits a callout's text (reusing the FormText undo path) with undo/redo.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let cf = test-addCallout(f.capture, 5, 5, 60, 30)
    cf.text = "old"
    f.capture.selection.add(0)

    var u = f.capture.newUndo(.SetText)
    u.text = "new"
    f.capture.pushUndo(u)
    Swag.require(cf.text == "new")

    f.capture.undo()
    Swag.require(cf.text == "old")

    f.capture.redo()
    Swag.require(cf.text == "new")
}

// Edit-mode plumbing recognizes the callout in both directions.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let cf = test-addCallout(f.capture, 0, 0, 40, 20)
    Swag.require(MainWnd.formToEditMode(cf) == .Callout)

    f.main.updateEditMode(cf)
    Swag.require(f.main.editMode == .Callout)
    Swag.require(Swag.kindOf(f.main.editModeToModel(.Callout)) == FormCallout)
}

// SetText must flag the render dirty so the displayed FormText glyphs actually refresh
// (regression guard for the shared formEditableText/formEditableTextDirty helpers).
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let text = test-addText(f.capture, 0, 0, 100, 40)
    text.text    = "old"
    text.isDirty = false
    f.capture.selection.add(0)

    var u = f.capture.newUndo(.SetText)
    u.text = "new"
    f.capture.pushUndo(u)
    Swag.require(text.text == "new")
    Swag.require(text.isDirty)
}

// Font name and style edits reuse the shared FormText undo paths for a callout.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    with let cf = test-addCallout(f.capture, 0, 0, 60, 30)
    {
        .fontName  = "old"
        .fontStyle = .Regular
    }

    f.capture.selection.add(0)

    var us = f.capture.newUndo(.SetFontStyle)
    us.fontStyle = .Bold
    f.capture.pushUndo(us)
    Swag.require(cf.fontStyle == .Bold)
    f.capture.undo()
    Swag.require(cf.fontStyle == .Regular)

    var uf = f.capture.newUndo(.SetFont)
    uf.text      = "Arial"
    uf.fontStyle = .Italic
    f.capture.pushUndo(uf)
    Swag.require(cf.fontName == "Arial")
    Swag.require(cf.fontStyle == .Italic)
    f.capture.undo()
    Swag.require(cf.fontName == "old")
    Swag.require(cf.fontStyle == .Regular)
}

// Painting a callout emits body/tail/text geometry without crashing, and hit-testing
// covers the body while far-away points miss.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    with let cf = test-addCallout(f.capture, 20, 20, 120, 60)
    {
        .text        = "Hi!"
        .backColor   = ColorBlue
        .borderColor = Argb.White
        .textColor   = Argb.White
    }

    var painter: Painter
    painter.begin(layoutOnly: true)
    var cxt: FormPaintContext
    cxt.z = 1
    cf.IForm.paint(ref painter, cxt)
    painter.end()
    Swag.require(painter.commandBuffer.count > 0)

    Swag.require(cf.IForm.hitTest({80, 50}, 1))
    Swag.require(not cf.IForm.hitTest({500, 500}, 1))
}

// copy propagates callout style (not text) and isSame tracks style changes.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    with let cf = test-addCallout(f.capture, 0, 0, 40, 20)
    {
        .roundSize = 22
        .fontSize  = 30
        .textColor = ColorRed
        .text      = "content"
    }

    var copy: FormCallout
    cf.IForm.copy(ref copy, cf)
    Swag.require(cf.IForm.isSame(ref copy))
    Swag.require(copy.roundSize == 22)
    Swag.require(copy.text.isEmpty())

    copy.roundSize += 1
    Swag.require(not cf.IForm.isSame(ref copy))
}

// The tail base stays on the straight part of an edge, clear of the rounded corners,
// even when the tip points toward a corner (regression: it used to attach at the sharp
// corner past the arc, leaving a gap/overshoot where tail meets body).
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let cf = test-addCallout(f.capture, 0, 0, 100, 60)
    cf.roundSize = 20
    let cr = 20.0

    // Tip well past the bottom-left corner: base must sit on the bottom straight span.
    let bl = cf.tailBase({-40, 100}, cf.roundSize)
    Swag.require(bl.edge == .Bottom)
    Swag.require(bl.p0.y == 60 and bl.p1.y == 60)
    Swag.require(bl.p0.x >= cr - 0.01)
    Swag.require(bl.p1.x <= 100 - cr + 0.01)

    // Tip past the top-right corner picks the right edge; base stays off the corners.
    let cf2 = test-addCallout(f.capture, 0, 0, 60, 100)
    cf2.roundSize = 20
    let tr = cf2.tailBase({100, -40}, cf2.roundSize)
    Swag.require(tr.edge == .Right)
    Swag.require(tr.p0.x == 60 and tr.p1.x == 60)
    Swag.require(tr.p0.y >= cr - 0.01)
    Swag.require(tr.p1.y <= 100 - cr + 0.01)
}

// Callouts survive the copy/paste clipboard round-trip with text and geometry intact.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    with let cf = test-addCallout(f.capture, 12, 14, 50, 25)
    {
        .text      = "hello"
        .roundSize = 18
        .tailX     = 4
        .tailY     = 90
    }

    var clip: CaptureClipboardForms
    clip.add(cf)

    var forms = clip.toForms(f.capture)
    defer Capture.freeForms(forms)

    Swag.require(forms.count == 1)
    Swag.require(Swag.kindOf(forms[0]) == FormCallout)
    let c2 = assume cast(*FormCallout, forms[0])
    Swag.require(c2.text == "hello")
    Swag.require(c2.roundSize == 18)
    Swag.require(c2.tailX == 4)
    Swag.require(c2.tailY == 90)
    Swag.require(c2.capture == f.capture)
}
