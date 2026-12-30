#global private

using Core, Core.Math, Pixel, Gui.Properties, Swag

struct PropChangeInner
{
    #[Name("Points")]
    points: Array!{PropChangePoint}
    after:  s32
}

struct PropChangePoint
{
    x: s32
}

struct PropChangeData
{
    inner: PropChangeInner
    last:  s32
}

struct PropChangeSlider
{
    #[SliderMinMax(0, 100)]
    volume: s32 = 50
    #[SliderMinMax(0, 1)]
    ratio:  f64 = 0.5
    #[SliderMinMax(0, 100)]
    other:  s32 = 20
}

struct PropChangeSwitched
{
    enabled: bool = true
    size:    s32
}

struct PropChangeGroup
{
    options: PropChangeSwitched
}

struct PropChangeNames
{
    names: [3] String
}

struct PropChangeMixed
{
    title: String
    color: Color
    size:  Vector2
    count: s32
    exact: f64
}

struct PropChangeCategorized
{
    #[Category("Stroke")]
    width: s32
}

struct PropChangeCategories
{
    strokes: Array!{PropChangeCategorized}
    #[Category("Fill")]
    fill:    s32
}

struct PropChangeFont
{
    #[FontName]
    face:  String
    style: FontFamilyStyle
}

func rowOf(prop: *Properties, name: string)->*PropertiesItem
{
    var result: maybe *PropertiesItem
    for it in prop.items where it!.typeValue.name == name and it.data
    {
        result = it
        break
    }

    return unwrap result
}

func editsUnder(wnd: *Wnd, boxes: *Array!{*EditBox})
{
    if wnd is EditBox as box
    {
        boxes.add(box)
        return
    }

    for child in wnd.children
    {
        editsUnder(child, boxes)
    }
}

// The rows of an array are made again when its count changes: nothing keeps an old one, and the
// rows above still count what is under them.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 600)
    var data: PropChangeData
    data.inner.points.resize(4)
    let prop   = Properties.create(ref host.root, {0, 0, 380, 580}, .Grid)
    let header = Wnd.create!{Wnd}(ref host.root, Math.Rectangle{0, 0, 100, 20})
    prop.setHeader(header)
    prop.addStruct(data)

    let points = rowOf(prop, "points")
    let group  = rowOf(prop, "inner")
    let before = group.numChilds
    prop.setSelItem(rowOf(prop, "3"))
    prop.hotItem = prop.selItem
    prop.removeArrayValue(unwrap prop.selItem)
    Swag.require(data.inner.points.count == 3)
    Swag.require(prop.selItem == points and not prop.hotItem)
    Swag.require(group.numChilds == before - 2)
    Swag.require(header.parent == prop.edView and not header.isPendingDestroy)
    for it, i in prop.items
    {
        Swag.require(prop.edView.children[i + 1] == it!.line)
    }

    data.inner.points.resize(6)
    prop.refresh()
    Swag.require(group.numChilds == before + 4)
    Swag.require(rowOf(prop, "5").parent == points and rowOf(prop, "last").data == cast(*u8, ref data.last))
    discard host.renderSettled(ref host.root)
}

// Showing a value never changes it, even one that the track of its slider cannot reach.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)
    var data: PropChangeSlider
    let prop = Properties.create(ref host.root, {0, 0, 380, 280}, .Grid)
    prop.addStruct(data)
    var changes: u32
    prop.sigValueChanged += func|ref changes|(_, _) { changes += 1 }

    data.volume = 300
    data.ratio  = 0.1
    prop.refresh()
    Swag.require(data.volume == 300 and data.ratio == 0.1)
    Swag.require(changes == 0 and not prop.canUndo())

    let row = rowOf(prop, "volume")
    row.sliderBox.slider.setValue(40)
    Swag.require(data.volume == 40 and data.ratio == 0.1 and changes == 1)
    prop.undo()
    Swag.require(data.volume == 300 and data.ratio == 0.1)
}

// A drag is one step to undo, although every move reloads the other rows.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)
    var data: PropChangeSlider
    let prop = Properties.create(ref host.root, {0, 0, 380, 280}, .Grid)
    prop.addStruct(data)
    discard host.renderSettled(ref host.root)

    let slider = rowOf(prop, "volume").sliderBox.slider
    let area   = slider.surfaceRect()
    host.mouseDown(area.center())
    for step in 1 to 5
    {
        host.moveMouse({area.horzCenter() + step * 8, area.vertCenter()})
    }

    host.mouseUp({area.horzCenter() + 40, area.vertCenter()})
    Swag.require(data.volume > 50)
    prop.undo()
    Swag.require(data.volume == 50 and not prop.canUndo())
}

// A host can fill the grid again when it hears of a change, and an undo then shows in the new rows.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)
    var data: PropChangeSlider
    let prop = Properties.create(ref host.root, {0, 0, 380, 280}, .Grid)
    prop.addStruct(data)
    var other: UndoManager
    prop.setExternalUndoMgr(ref other)
    var fills: u32
    prop.sigValueChanged += func|prop, data = ref data, ref fills|(_, item)
    {
        if item
        {
            fills += 1
            prop.clear()
            prop.addStruct(deref data)
        }
    }

    rowOf(prop, "volume").sliderBox.slider.setValue(75)
    Swag.require(fills == 1 and data.volume == 75)
    prop.undo()
    Swag.require(data.volume == 50 and rowOf(prop, "volume").sliderBox.value() == 50)
}

// Undoing the switch of a group brings back the look of its rows, also after another presentation.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)
    var data: PropChangeGroup
    let prop = Properties.create(ref host.root, {0, 0, 380, 280}, .List)
    prop.addStruct(data)
    Swag.require(prop.switchGroup(rowOf(prop, "options"), false))
    Swag.require(not data.options.enabled and rowOf(prop, "size").faded)
    prop.undo()
    Swag.require(data.options.enabled and not rowOf(prop, "size").faded)

    prop.redo()
    prop.setKind(.Grid)
    Swag.require(rowOf(prop, "size").faded)
    prop.undo()
    Swag.require(data.options.enabled and not rowOf(prop, "size").faded)
}

// Moving an element moves it in every edited instance, and each one keeps its own text.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)
    var first, second: PropChangeNames
    for i in 3
    {
        first.names[i]  = Format.toString("first name that owns its memory, %", i)
        second.names[i] = Format.toString("second name that owns its memory, %", i)
    }

    let prop = Properties.create(ref host.root, {0, 0, 380, 280}, .Grid)
    prop.addStructMulti(PropChangeNames, [cast(*u8, ref first), cast(*u8, ref second)])
    prop.moveArrayValue(rowOf(prop, "0"), 1)
    Swag.require(first.names[0] == "first name that owns its memory, 1" and first.names[1] == "first name that owns its memory, 0")
    Swag.require(second.names[0] == "second name that owns its memory, 1" and second.names[1] == "second name that owns its memory, 0")
}

// The keyboard can go through the boxes of values that differ, or that show fewer digits than
// they hold, without changing anything.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)
    var first  = PropChangeMixed{"one", .fromArgb(255, 1, 2, 3), {1.1, 2}, 1, 0.1234567890123}
    var second = PropChangeMixed{"two", .fromArgb(255, 4, 5, 6), {3, 0.05}, 2, 7.0000000001}
    for two in [false, true]
    {
        let prop = Properties.create(ref host.root, {0, 0, 380, 280}, .Grid)
        if two
        {
            prop.addStructMulti(PropChangeMixed, [cast(*u8, ref first), cast(*u8, ref second)])
        }
        else
        {
            prop.addStruct(first)
        }

        var boxes: Array!{*EditBox}
        for it in prop.items
        {
            editsUnder(it!.line, ref boxes)
        }

        Swag.require(boxes.count == 6)
        for box in boxes
        {
            box.setFocus()
        }

        prop.edView.setFocus()
        Swag.require(not prop.canUndo())
        prop.destroyNow()
    }

    Swag.require(first.title == "one" and second.title == "two")
    Swag.require(first.color == .fromArgb(255, 1, 2, 3) and second.color == .fromArgb(255, 4, 5, 6))
    Swag.require(first.size == {1.1, 2} and second.size == {3, 0.05})
    Swag.require(first.count == 1 and second.count == 2)
    Swag.require(first.exact == 0.1234567890123 and second.exact == 7.0000000001)
}

// The categories inside the elements of an array are not places to go to: they come and go.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 600)
    var data: PropChangeCategories
    data.strokes.resize(2)
    let prop = Properties.create(ref host.root, {0, 0, 380, 580}, .Grid)
    prop.addStruct(data)
    Swag.require(prop.sections.count == 1)
    Swag.require(prop.sections[0].item!.typeValue.name == "Fill")

    prop.removeArrayValue(rowOf(prop, "1"))
    Swag.require(prop.sections.count == 1 and prop.sectionFieldCount(0) == 1)
}

// A face is taken as it was listed, and styles that differ show none of them.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 300)
    var first  = PropChangeFont{"One", .Bold}
    var second = PropChangeFont{"One", .Italic}
    Properties.setFontNames(["One", "Two", "Three"])
    let prop = Properties.create(ref host.root, {0, 0, 380, 280}, .Grid)
    prop.addStructMulti(PropChangeFont, [cast(*u8, ref first), cast(*u8, ref second)])

    let style = rowOf(prop, "style").comboBox
    Swag.require(style.selectedIndex == Swag.U32.Max)
    style.setSelectedIndex(0)
    Swag.require(first.style == .Regular and second.style == .Regular)
    prop.undo()
    Swag.require(first.style == .Bold and second.style == .Italic and style.selectedIndex == Swag.U32.Max)

    let face = rowOf(prop, "face").comboBox
    Properties.setFontNames(["Other"])
    face.setSelectedIndex(4)
    Swag.require(first.face == "Three" and second.face == "Three")
}
