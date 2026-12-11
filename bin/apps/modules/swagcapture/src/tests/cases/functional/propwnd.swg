#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, File

func testFindItem(prop: *PropWnd, name: string)->maybe *PropertiesItem
{
    for item in prop.grid.items
    {
        let it = unwrap item
        if it.typeValue.name == name
        {
            return it
        }
    }

    return null
}

func testItemIndex(prop: *PropWnd, name: string)->u64
{
    for item, idx in prop.grid.items
    {
        if item!.typeValue.name == name
        {
            return idx
        }
    }

    Swag.require(false)
    return 0
}

// Collects the controls of the head of the panel whose tooltip is `tip`, in display order.
func testCollectStyleButtons(wnd: *Wnd, tip: string, result: *Array!{*IconButton})
{
    for child in wnd.children
    {
        if child is IconButton as button where button.toolTip == tip
        {
            result.add(button)
        }

        testCollectStyleButtons(child, tip, result)
    }
}

func testHasStyleTip(prop: *PropWnd, tip: string)->bool
{
    var buttons: Array!{*IconButton}
    testCollectStyleButtons(prop.topLayout, tip, ref buttons)
    return not buttons.isEmpty()
}

func testFindStyleButtons(prop: *PropWnd, tip: string)->Array!{*IconButton}
{
    var result: #returntype
    testCollectStyleButtons(prop.topLayout, tip, ref result)
    return result
}

// The shape inspector aligns its style choices and routes scrollbar input away from the resize edge.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let prop = testSetupPropWnd(ref f)
    f.main.editMode = .Shape
    prop.selectionHasChanged()
    f.gui.pump()

    let dashes = testFindStyleButtons(prop, appStrings().ui_PropDash)
    Swag.require(dashes.count == 4)
    for kind, index in FormShapeKindValues
    {
        let shapes = testFindStyleButtons(prop, shapeChoiceName(kind))
        Swag.require(shapes.count == 1)
        let shape = shapes[0].surfaceRect()
        let dash  = dashes[index].surfaceRect()
        Swag.require(shape.x == dash.x and shape.width == dash.width)
    }

    let body = unwrap prop.parent
    body.resize(body.position.width, 260)
    body.applyLayout()
    f.gui.pump()

    let scroll  = prop.grid.scrollWnd
    let metrics = scroll.themeMetrics()
    Swag.require(scroll.scrollSize.y > scroll.position.height)
    Swag.require(scroll.surfaceRect().right() == prop.surfaceRect().right())
    scroll.setScrollPos(0, 0)

    var grip = scroll.localToSurface(Math.Point{scroll.clientRect().right() - metrics.scrollBar_EdgeInset - metrics.scrollBar_HitSize + 2,
                                                scroll.clientRect().height * 0.65})
    scroll.surface!.surfaceToScreen(ref grip)
    f.gui.moveMouse(grip)
    f.gui.mouseDown(grip)
    Swag.require(f.gui.app.mouseCapture() == scroll and scroll.scrollPosition().y > 0)
    f.gui.mouseUp(grip)
    Swag.require(f.gui.app.mouseCapture() == null)

    var edge = scroll.localToSurface(Math.Point{scroll.clientRect().right() - 1, scroll.clientRect().height * 0.65})
    scroll.surface.surfaceToScreen(ref edge)
    f.gui.moveMouse(edge)
    f.gui.mouseDown(edge)
    Swag.require(f.gui.app.mouseCapture() != scroll)
    f.gui.mouseUp(edge)
}

// Editing a tool's defaults with no selection leaves the document clean.
#[Swag.TestTag("capture.interaction")]
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let prop = testSetupPropWnd(ref f)
    f.main.editMode = .Text
    prop.selectionHasChanged()
    f.gui.pump()
    f.capture.changed = false
    let model = unwrap prop.getSelectedForm!{FormText}()
    let value = model.fontSize == 48 ? 36_f32 : 48_f32
    let size  = unwrap testFindItem(prop, #nameof(FormText.fontSize))
    size.sliderBox.setValue(value)
    Swag.require(model.fontSize == value)
    Swag.require(not f.capture.changed and not f.capture.canUndo())
}

// A grid command still invalidates its original form after selecting another one.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let prop = testSetupPropWnd(ref f)
    let text = test-addText(f.capture, 20, 20, 120, 80)
    text.text     = "Size"
    text.fontSize = 24
    discard test-addShape(f.capture, 200, 20, 60, 60)
    f.capture.selection.add(0)
    prop.selectionHasChanged()
    f.gui.pump()
    f.gui.paint(f.main)

    testFindItem(prop, #nameof(FormText.fontSize))!.sliderBox.setValue(48)
    Swag.require(text.fontSize == 48)
    var edited = f.gui.render(f.main)
    f.capture.invalidateAllFormCaches()
    var fresh = f.gui.render(f.main)
    Pixel.Testing.assertImagesNear(ref fresh, ref edited, "propwnd.cache.edit", {maxChannelDelta: 2})

    f.capture.selection.clear()
    f.capture.selection.add(1)
    prop.selectionHasChanged()
    f.gui.pump()
    f.gui.paint(f.main)
    f.capture.changed = false
    f.capture.undo()
    Swag.require(text.fontSize == 24 and f.capture.changed)
    var undone = f.gui.render(f.main)
    f.capture.invalidateAllFormCaches()
    fresh = f.gui.render(f.main)
    Pixel.Testing.assertImagesNear(ref fresh, ref undone, "propwnd.cache.undo", {maxChannelDelta: 2})
    f.capture.redo()
    Swag.require(text.fontSize == 48)
    var redone = f.gui.render(f.main)
    f.capture.invalidateAllFormCaches()
    fresh = f.gui.render(f.main)
    Pixel.Testing.assertImagesNear(ref fresh, ref redone, "propwnd.cache.redo", {maxChannelDelta: 2})

    f.capture.selection.clear()
    prop.selectionHasChanged()
    f.capture.changed = false
    f.capture.undo()
    Swag.require(text.fontSize == 24 and f.capture.changed)
}

// Replacing the editor document from history retargets the panel after the old capture
// is released. With no form selected, the controls edit the live tool model.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let prop = testSetupPropWnd(ref f)

    let oldShape = test-addShape(f.capture, 10, 10, 40, 40)
    oldShape.borderSize = 7
    f.capture.selection.add(0)
    f.capture.selectionHasChanged()

    let oldPath = testTempCapturePath()
    defer discard catch File.delete(oldPath)
    f.capture.file    = oldPath
    f.capture.changed = true
    expect f.capture.save()

    let next = Memory.new!{Capture}()
    next.width, next.widthOrg   = 120
    next.height, next.heightOrg = 80
    next.backImg = Gui.Testing.indexedImage(120, 80)
    discard test-addShape(next, 20, 20, 40, 30)
    let nextPath = testTempCapturePath()
    defer discard catch File.delete(nextPath)
    next.file    = nextPath
    next.changed = true
    expect next.save()
    Memory.delete(next)

    f.main.recentWnd = RecentWnd.create(f.main, f.main)
    f.main.recentWnd.addRecent(nextPath, Gui.Testing.indexedImage(32, 20), front: false)
    f.main.recentWnd.recentView.requestSelect(0)
    f.main.recentWnd.loadJob!.task.wait()
    f.gui.pump()

    let current = unwrap f.main.editWnd.getCapture()
    Swag.require(current.file == nextPath)
    Swag.require(current.selection.isEmpty())

    let border = unwrap testFindItem(prop, #nameof(BaseForm.borderSize))
    border.sliderBox.setValue(12)
    Swag.require(Math.isEqualEpsilon(f.main.mdlFormShape.borderSize, 12, 0.001))
}

// Lines, arrows and freehand paths expose the same adjustable outer contour. It is hidden for
// pixel selections, whose rendering is prescribed by the selection tool rather than its form.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let prop = testSetupPropWnd(ref f)

    let line = test-addLine(f.capture, 10, 10, 100, 10)
    f.capture.selection.add(0)
    prop.selectionHasChanged()
    f.gui.pump()

    let outline = unwrap testFindItem(prop, #nameof(FormLine.outlineSize))
    Swag.require((outline.sliderBox != null))
    Swag.require(outline.sliderBox.label.name == "Outline")
    Swag.require(outline.sliderBox.slider.minimum() == MinOutlineSize)
    Swag.require(outline.sliderBox.slider.maximum() == MaxOutlineSize)
    outline.sliderBox.setValue(4)
    Swag.require(Math.isEqualEpsilon(line.outlineSize, 4, 0.001))
    Swag.require(testHasStyleTip(prop, appStrings().ui_PropColor))
    Swag.require(testHasStyleTip(prop, appStrings().ui_PropOutline))

    f.capture.selection.clear()
    let arrow = test-addArrow(f.capture, 10, 30, 100, 30)
    f.capture.selection.add(1)
    prop.selectionHasChanged()
    f.gui.pump()
    testFindItem(prop, #nameof(FormLine.outlineSize))!.sliderBox.setValue(5)
    Swag.require(Math.isEqualEpsilon(arrow.outlineSize, 5, 0.001))

    f.capture.selection.clear()
    var points: Array!{Math.Vector2}
    points.add({10, 50})
    points.add({100, 50})
    let draw = test-addDraw(f.capture, points.toSlice())
    f.capture.selection.add(2)
    prop.selectionHasChanged()
    f.gui.pump()
    testFindItem(prop, #nameof(FormDraw.outlineSize))!.sliderBox.setValue(6)
    Swag.require(Math.isEqualEpsilon(draw.outlineSize, 6, 0.001))

    draw.subKind = .PixSel
    prop.selectionHasChanged()
    f.gui.pump()
    Swag.require(not testFindItem(prop, #nameof(FormDraw.outlineSize))!.line.isVisible())
}

// FormArrow embeds FormLine, so the start and end glyphs must read and write the embedded caps
// rather than treating the arrow as an unrelated form type.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let prop = testSetupPropWnd(ref f)

    let arrow = test-addArrow(f.capture, 10, 30, 100, 30)
    arrow.beginCap = .SquareAnchor
    f.capture.selection.add(0)
    prop.selectionHasChanged()
    f.gui.pump()

    // One glyph per line end, the current one checked.
    let starts = testFindStyleButtons(prop, appStrings().ui_PropStart)
    Swag.require(starts.count == LineCapStyle.count)
    Swag.require(starts[cast(u64, LineCapStyle.SquareAnchor)].isChecked)
    Swag.require(not starts[cast(u64, LineCapStyle.ArrowAnchor)].isChecked)

    // The panel rebuilds after a choice, since a line end decides which size rows it shows.
    f.gui.clickWnd(starts[cast(u64, LineCapStyle.ArrowAnchor)])
    f.gui.pump()
    Swag.require(arrow.beginCap == .ArrowAnchor)
    let rebuilt = testFindStyleButtons(prop, appStrings().ui_PropStart)
    Swag.require(rebuilt[cast(u64, LineCapStyle.ArrowAnchor)].isChecked)
    Swag.require(not rebuilt[cast(u64, LineCapStyle.SquareAnchor)].isChecked)
}

// The dashes are a row of glyphs like the line ends: every style but `Pattern`, which takes its
// lengths from the pen and has nothing to show on its own.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let prop = testSetupPropWnd(ref f)

    let line = test-addLine(f.capture, 10, 30, 100, 30)
    line.dashStyle = .DashDot
    f.capture.selection.add(0)
    prop.selectionHasChanged()
    f.gui.pump()

    // The glyphs are None, Dot, Dash, DashDot: the second one is Dot.
    let dashes = testFindStyleButtons(prop, appStrings().ui_PropDash)
    Swag.require(dashes.count == DashStyle.count - 1)
    Swag.require(dashes[3].isChecked)

    f.gui.clickWnd(dashes[1])
    f.gui.pump()
    Swag.require(line.dashStyle == .Dot)
    let rebuilt = testFindStyleButtons(prop, appStrings().ui_PropDash)
    Swag.require(rebuilt[1].isChecked and not rebuilt[3].isChecked)
}

// A selected text form generates the full grid: retargeted outline slider, joins combo
// without `JoinStyle.None`, and the compact x/y and w/h rows
// appended at the very end. Every row spans the panel width.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let prop = testSetupPropWnd(ref f)

    let tf = test-addText(f.capture, 10, 20, 100, 50)
    f.capture.selection.add(0)
    prop.selectionHasChanged()
    f.gui.pump()

    // The border-size row is generated by the grid and retargeted for a text form
    let border = unwrap testFindItem(prop, #nameof(BaseForm.borderSize))
    Swag.require((border.sliderBox != null))
    Swag.require(border.sliderBox.label.name == "Outline")
    Swag.require(border.sliderBox.slider.minimum() == MinTextBorderSize)
    Swag.require(border.sliderBox.slider.maximum() == MaxTextBorderSize)
    let labelWidth = Math.ceil(Painter.measureString(border.sliderBox.label.name.text, unwrap border.sliderBox.label.font().regular).width)
    Swag.require(border.sliderBox.labelWidth >= labelWidth)

    // The joins row is a generated combo omitting JoinStyle.None: Round selects index 1
    let joins = unwrap testFindItem(prop, #nameof(BaseForm.joinStyle))
    Swag.require((joins.comboBox != null))
    Swag.require(joins.comboBox.items.count == 4)
    Swag.require(tf.joinStyle == .Round)
    Swag.require(joins.comboBox.selectedIndex == 1)

    // The words are typed in place and their alignment across the box is in the mini-bar: the
    // inspector sets the face, then its size, then its style, then how the lines stand down.
    Swag.require(not testFindItem(prop, #nameof(FormText.text))!.line.isLocallyVisible())
    Swag.require(not testFindItem(prop, #nameof(FormText.alignHorz))!.line.isLocallyVisible())
    Swag.require(not testFindItem(prop, #nameof(FormText.alignVert))!.line.isLocallyVisible())
    Swag.require(testItemIndex(prop, #nameof(FormText.fontName)) < testItemIndex(prop, #nameof(FormText.fontSize)))
    Swag.require(testItemIndex(prop, #nameof(FormText.fontSize)) < testItemIndex(prop, #nameof(FormText.fontStyle)))
    Swag.require(testItemIndex(prop, #nameof(FormText.fontStyle)) < testItemIndex(prop, #nameof(FormText.alignVert)))

    // The style is one row of four segments, each lettered in the style it stands for.
    let style = unwrap testFindItem(prop, #nameof(FormText.fontStyle))
    Swag.require(style.comboBox != null and
                 style.comboBox.flags.has(.Segmented) and
                 style.comboBox.items.count == 4)
    Swag.require(style.comboBox.items[1]!.fontStyle == .Bold)

    // Most specific first: the text form's own fields come before the shared BaseForm
    // block, even though the language declares 'using base' first
    Swag.require(testItemIndex(prop, #nameof(FormText.fontName)) < testItemIndex(prop, #nameof(BaseForm.borderSize)))
    Swag.require(testItemIndex(prop, #nameof(FormText.fontSize)) < testItemIndex(prop, #nameof(BaseForm.borderSize)))

    // The settings stand under the section labels of the pictures: TEXT, then STROKE, then EFFECTS.
    let text    = unwrap testFindItem(prop, "Text")
    let stroke  = unwrap testFindItem(prop, "Stroke")
    let effects = unwrap testFindItem(prop, "Effects")
    Swag.require(text.flags.has(.Category) and text.line.isVisible() and effects.line.isVisible())
    Swag.require(testItemIndex(prop, "Text") < testItemIndex(prop, "Stroke") and testItemIndex(prop, "Stroke") < testItemIndex(prop, "Effects"))
    Swag.require(stroke.line.isVisible())

    // The x/y and w/h rows close the grid. They carry no category separator of their own: each
    // one is named for what it holds, and a heading above them would only repeat it.
    let n = prop.grid.items.count
    Swag.require(n >= 3)
    Swag.require(prop.grid.items[n - 1]!.typeValue.name == appStrings().ui_PropPosition)

    // Rows span the whole panel width (they used to be clamped to editorWidth)
    Swag.require(border.line.position.width > 250)
    Swag.require(border.line.position.width >= prop.grid.position.width - 24)

    // The placeholder section row consumes no vertical room: the first real row
    // starts right at the top of the grid (only its own margin above)
    let sectionIt = unwrap prop.grid.items[0]
    Swag.require(sectionIt.flags.has(.Section))
    Swag.require(sectionIt.line.position.height == 0)
    Swag.require(sectionIt.line.margin.y == 0 and sectionIt.line.margin.w == 0)
}

// Clicking inside the grid must never yank the scroll back to the top: neither on a
// row, nor on its editors, nor in the dead zone between two rows (a missed hit used
// to fall back to selecting — and revealing — the first row).
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let prop = testSetupPropWnd(ref f)

    discard test-addText(f.capture, 10, 20, 100, 50)
    f.capture.selection.add(0)
    prop.selectionHasChanged()
    f.gui.pump()

    // Scroll all the way down: the pane is made shorter than its content first.
    let body = unwrap prop.parent
    body.resize(body.position.width, 300)
    body.applyLayout()
    f.gui.pump()
    prop.grid.scrollWnd.setScrollPos(0, 10000)
    let sc = prop.grid.scrollWnd.scrollPosition()
    Swag.require(sc.y > 0)

    let posItemX = unwrap testFindItem(prop, appStrings().ui_PropPosition)
    let stackX   = posItemX.line.children[0]
    f.gui.clickWnd((assume cast(*EditCtrl, stackX.children[0]).edit))
    f.gui.pump()
    Swag.require(prop.grid.scrollWnd.scrollPosition().y == sc.y)

    // Focusing an editor may rebuild property-row widgets. Resolve them again after
    // every pump instead of retaining pointers into the previous window tree.
    let posItemY = unwrap testFindItem(prop, appStrings().ui_PropPosition)
    let stackY   = posItemY.line.children[0]
    let editY    = assume cast(*EditCtrl, stackY.children[1]).edit
    f.gui.clickWnd(editY)
    f.gui.pump()
    Swag.require(prop.grid.scrollWnd.scrollPosition().y == sc.y)

    let posItemLine = unwrap testFindItem(prop, appStrings().ui_PropPosition)
    f.gui.clickWnd(posItemLine.line)
    f.gui.pump()
    Swag.require(prop.grid.scrollWnd.scrollPosition().y == sc.y)

    // Dead zone just above the row (inside the separator margin)
    let posItemDead = unwrap testFindItem(prop, appStrings().ui_PropPosition)
    var pt = posItemDead.line.surfaceRect().center()
    pt.y = posItemDead.line.surfaceRect().y - 8
    posItemDead.line.surface!.surfaceToScreen(ref pt)
    f.gui.click(pt)
    f.gui.pump()
    Swag.require(prop.grid.scrollWnd.scrollPosition().y == sc.y)
}

// The position strip holds X, Y, W and H in one row; a value typed in one of them moves or sizes
// the selected object.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let prop = testSetupPropWnd(ref f)

    let text = test-addText(f.capture, 10, 20, 100, 50)
    f.capture.selection.add(0)
    prop.selectionHasChanged()
    f.gui.pump()

    let strip = unwrap testFindItem(prop, appStrings().ui_PropPosition)
    let boxes = strip.line.children[0]
    Swag.require(boxes.children.count == 4)
    let width = (assume cast(*EditCtrl, boxes.children[2])).edit
    Swag.require(width.text() == "100")

    width.setText("140")
    width.sigCommitted.call(width)
    f.gui.pump()
    Swag.require(text.w == 140)

    // A cleared or out-of-range field must not collapse the object to zero on blur.
    for invalid in ["", "0", "invalid"]
    {
        width.setFocus()
        width.setText(invalid)
        f.main.setFocus()
        Swag.require(text.w == 140)
    }
}

// A selected step form hides the whole border/joins block and gets no position/size rows.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let prop = testSetupPropWnd(ref f)

    discard test-addStep(f.capture, 10, 20, 100, 50)
    f.capture.selection.add(0)
    prop.selectionHasChanged()
    f.gui.pump()

    let border = testFindItem(prop, #nameof(BaseForm.borderSize))
    Swag.require(border != null and not border.line.isVisible())
    let joins = testFindItem(prop, #nameof(BaseForm.joinStyle))
    Swag.require(joins != null and not joins.line.isVisible())

    // The stroke section has nothing left to show and leaves; the effects stay.
    Swag.require(not testFindItem(prop, "Stroke")!.line.isVisible())
    Swag.require(testFindItem(prop, "Effects")!.line.isVisible())

    Swag.require(testFindItem(prop, appStrings().ui_PropPosition) == null)
    Swag.require(testFindItem(prop, appStrings().ui_PropSize) == null)
}

// A pixel-selection shape hides the whole style content, separators included (no
// visible row is left in their groups).
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let prop = testSetupPropWnd(ref f)

    discard test-addShape(f.capture, 10, 20, 100, 50, subKind: .PixSel)
    f.capture.selection.add(0)
    prop.selectionHasChanged()
    f.gui.pump()

    let border = testFindItem(prop, #nameof(BaseForm.borderSize))
    Swag.require(border != null and not border.line.isVisible())
    let round = testFindItem(prop, #nameof(FormShape.roundSize))
    Swag.require(round != null and not round.line.isVisible())
    Swag.require(not testFindItem(prop, "Effects")!.line.isVisible() and not testFindItem(prop, "Shape")!.line.isVisible())
}

// A line end that cannot be resized does not offer the row that would resize it.
//
// The four plain ends are the terminal of the stroke itself and are as wide as it is thick; only
// the anchors are decorations the size rows scale. Offering the row for all of them left two
// sliders that silently did nothing.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let prop = testSetupPropWnd(ref f)

    with let line = test-addLine(f.capture, 10, 20, 100, 50)
    {
        .beginCap = .Round
        .endCap   = .ArrowAnchor
    }

    f.capture.selection.add(0)
    prop.selectionHasChanged()
    f.gui.pump()

    let start = testFindItem(prop, #nameof(FormLine.startSize))
    let end   = testFindItem(prop, #nameof(FormLine.endSize))
    Swag.require(start != null and not start.line.isVisible())
    Swag.require(end != null and end.line.isVisible())

    // Picking an anchor for the other end brings its row back, on the next frame: the style cell
    // sits outside the grid, so the panel rebuilds itself to re-read the rule.
    prop.pushTypedValue(cast(u32, LineCapStyle.RoundAnchor), FormLine, #nameof(FormLine.beginCap), true)
    f.gui.runFrames(2)

    Swag.require(testFindItem(prop, #nameof(FormLine.startSize))!.line.isVisible())
}

// A French session shows the generated rows in French.
//
// Every row here comes from a compile-time attribute literal, so this exercises the whole
// chain: the resolver Swag Capture installs, the key lookup against the reference English, and
// the rebuild the panel does when the notification arrives.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let prop = testSetupPropWnd(ref f)

    // Whatever this test switches to, the next one starts on the reference wording.
    defer discard catch f.gui.app.setLanguage(Gui.ReferenceLanguage)

    discard test-addText(f.capture, 10, 20, 100, 50)
    f.capture.selection.add(0)
    prop.selectionHasChanged()
    f.gui.pump()

    // A slider row carries its label, and a combo row its entries. Both come from an
    // attribute literal: #[Name("Size")] and the JoinStyle case names.
    Swag.require(testFindItem(prop, #nameof(FormText.fontSize))!.sliderBox.label.name == "Size")
    Swag.require(testFindItem(prop, #nameof(BaseForm.joinStyle))!.comboBox.items[1]!.name.text == "Round")

    expect f.gui.app.setLanguage("fr")

    // The resolver answers from the live table, so it is French before a single row is built.
    Swag.require(Properties.resolveText("Size") == "Taille")

    f.gui.notify(.LanguageChanged)
    f.gui.pump()

    Swag.require(testFindItem(prop, #nameof(FormText.fontSize))!.sliderBox.label.name == "Taille")
    Swag.require(testFindItem(prop, #nameof(BaseForm.joinStyle))!.comboBox.items[1]!.name.text == "Arrondi")

    f.capture.selection.clear()
    discard test-addShape(f.capture, 20, 20, 80, 40)
    f.capture.selection.add(1)
    prop.selectionHasChanged()
    f.gui.pump()

    let thickness     = testFindItem(prop, #nameof(BaseForm.borderSize))!.sliderBox
    let expectedWidth = Math.ceil(Painter.measureString(thickness.label.name.text, unwrap thickness.label.font().regular).width)
    Swag.require(thickness.label.name == "Épaisseur")
    Swag.require(thickness.labelWidth >= expectedWidth)
    Swag.require(testFindItem(prop, "Effects")!.label.name == "EFFETS")
}

// A retained callout swatch can repaint between the selection change and the panel rebuild.
#[Swag.TestTag("capture.interaction")]
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let prop = testSetupPropWnd(ref f)
    discard test-addCallout(f.capture, 10, 10, 120, 60)
    discard test-addShape(f.capture, 180, 10, 80, 60)
    f.capture.selection.add(0)
    prop.selectionHasChanged()
    f.gui.pump()

    let buttons = testFindStyleButtons(prop, appStrings().act_Text)
    Swag.require(buttons.count == 1)
    let button = buttons[0]
    let paint  = unwrap button.iconPainter
    var calls: u32
    button.iconPainter = func|paint = ref paint, calls = ref calls|(btn, bc, pos, flags)
    {
        deref calls += 1
        (deref paint)(btn, bc, pos, flags)
    }

    f.capture.selection.clear()
    f.capture.selection.add(1)
    f.gui.paint(f.main)
    Swag.require(calls > 0)
    Swag.require(prop.getSelectedForm!{FormCallout}() == null)
}

// The timed inspector edits seconds as undoable form spans and restores the whole recording.
#test
{
    var fixture: HeadlessFixture
    fixture.setup()
    defer fixture.shutdown()
    let prop    = testSetupPropWnd(ref fixture)
    let capture = fixture.capture
    capture.media = .Animation
    capture.timeline.duration = 300_000
    let shape = test-addShape(capture, 10, 10, 40, 40)
    capture.selection.add(0)
    prop.selectionHasChanged()

    var start: maybe *EditBox
    var end:   maybe *EditBox
    var whole: maybe *PushButton
    for item in prop.grid.items
    {
        let it = unwrap item
        for child in it.line.children
        {
            if child is EditCtrl as ctrl
            {
                if it.typeValue.name == "time.start"
                {
                    start = ctrl.edit
                }

                if it.typeValue.name == "time.end"
                {
                    end = ctrl.edit
                }
            }

            if child is PushButton as button
            {
                if it.typeValue.name == "time.whole"
                {
                    whole = button
                }
            }
        }
    }

    Swag.require(start and end and whole)

    start.setText("0.15")
    start.sigCommitted.call(start)
    Swag.require(shape.timeStart == 150_000)
    capture.undo()
    Swag.require(shape.timeStart == 0)

    end.setText("0.2")
    end.sigCommitted.call(end)
    Swag.require(shape.timeEnd == 200_000)
    whole.sigPressed.call(whole)
    Swag.require(shape.timeStart == 0 and shape.timeEnd == 0)
    capture.undo()
    Swag.require(shape.timeEnd == 200_000)
}

// A property editor is built for the kind that was selected, and the painters and handlers it
// installs run again long after that: the panel is rebuilt from an event and a frame is not, so
// by the time one of them fires the selection may be another kind entirely. They ask for the
// selection as the kind they were made for, and must be told it is not one rather than handed
// another form's bytes to read as that kind.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let prop = testSetupPropWnd(ref f)

    discard test-addShape(f.capture, 10, 10, 40, 40)
    let text = test-addText(f.capture, 60, 10, 100, 40)
    text.text = "Swag"

    f.capture.selection.add(0)
    prop.selectionHasChanged()
    prop.applyLayout()
    Swag.require(prop.getSelectedForm!{FormShape}() != null)

    // Move the selection to the text form without telling the panel, which is the window every
    // repaint between an editor being built and being rebuilt falls into.
    f.capture.selection.clear()
    f.capture.selection.add(1)

    Swag.require(prop.getSelectedForm!{FormShape}() == null)
    Swag.require(prop.getSelectedForm!{FormStep}() == null)
    Swag.require(prop.getSelectedForm!{FormLine}() == null)
    Swag.require(prop.getSelectedForm!{FormCallout}() == null)
    Swag.require(prop.getSelectedForm!{FormText}() != null)
}

// Returns the value the first row of `count` glyph choices under `wnd` has checked, as the
// kind of a shape is; the maximum when no glyph is checked.
func testFirstCheckedChoice(wnd: *Wnd, count: u64)->u64
{
    for child in wnd.children
    {
        if child.itf is IconButton as glyph where glyph.flags.has(.Radio) and wnd.children.count == count
        {
            for other in wnd.children where (assume cast(*IconButton, other)).isChecked
            {
                return cast(u64, other.userData)
            }

            return Swag.U64.Max
        }

        let found = testFirstCheckedChoice(child, count)
        if found != Swag.U64.Max - 1
        {
            return found
        }
    }

    return Swag.U64.Max - 1
}

// The first frame makes the first preset of each set the model of its tool: the properties of
// the inspector follow, rather than showing the model as it was before.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    let prop = testSetupPropWnd(ref f)
    f.main.editMode = .Shape
    f.main.mdlFormShape.kind = .Ellipse
    prop.selectionHasChanged()
    f.gui.pump()
    Swag.require(testFirstCheckedChoice(prop, FormShapeKind.count) == cast(u64, FormShapeKind.Ellipse))

    (assume cast(*FormShape, f.main.quickWnd.qsShape.forms[0])).kind = .Rectangle
    f.main.quickWnd.setDefault()
    f.gui.pump()
    Swag.require(f.main.mdlFormShape.kind == .Rectangle)
    Swag.require(testFirstCheckedChoice(prop, FormShapeKind.count) == cast(u64, FormShapeKind.Rectangle))
}
