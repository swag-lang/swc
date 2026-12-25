#global private

using Swag, Core, Gui.Properties, Pixel

struct PropHeadlessData
{
    count:   s32          = 42
    label:   maybe string = "hello"
    enabled: bool         = true
}

struct PropHeadlessHiddenData
{
    visible: s32 = 1

    #[Properties.Hidden]
    persistedOnly: s32 = 2
}

struct PropHeadlessCustomData
{
    origin: Math.Point = {10, 20}
    count:  s32        = 3
}

enum PropHeadlessChoice
{
    Low
    Mid
    High
}

struct PropHeadlessEnumData
{
    choice: PropHeadlessChoice = .Mid
}

// Carries one of each presentation attribute a text resolver has to reach.
struct PropHeadlessResolvedData
{
    #[Category("Numbers"), Name("Count")]
    count: s32 = 42

    #[Name("Line"), BoolCombo("Straight", "Bezier")]
    bezier: bool
}

struct PropHeadlessSliderData
{
    #[SliderMinMax(0, 100)]
    volume: s32 = 50

    #[SliderMinMax(0, 10)]
    level: s32 = 5
}

struct PropHeadlessFontData
{
    #[Properties.FontName]
    face: String
}

// The separator after the default face is not an entry in the system font table.
#[Swag.TestTag("properties.font")]
#test
{
    // A test run sees no installed font, so the table the editor lists is supplied here: the
    // mapping between rows and names is what is tested, not what a machine has installed.
    Swag.require(Pixel.FontFamily.enumerateSystemFontNames().isEmpty())
    Properties.setFontNames(["Test Mono", "Test Sans", "Test Serif"])
    defer Properties.setFontNames([])

    var host: Testing.HeadlessHost
    host.setup(320, 200)
    var data: PropHeadlessFontData
    let prop = Properties.create(ref host.root, {0, 0, 300, 180}, .Panel)
    prop.addStruct(data)
    let item  = unwrap findFieldItem(prop, #nameof(PropHeadlessFontData.face))
    let combo = item.comboBox
    Swag.require(combo != null and combo.items.count == 5)
    for index in [2_u32, cast(u32, combo.items.count - 1)]
    {
        let name: String = combo.items[index]!.name.text
        combo.setSelectedIndex(index)
        Swag.require(data.face == name)
        prop.refresh()
        Swag.require(combo.selectedIndex == index)
    }

    combo.setSelectedIndex(0)
    Swag.require(data.face.isEmpty())
    prop.refresh()
    Swag.require(combo.selectedIndex == 0)
}

struct PropHeadlessGroupedData
{
    #[Category("Numbers")]
    count: s32 = 42

    label: maybe string = "hello"

    #[Category("Flags")]
    enabled: bool = true
}

struct PropHeadlessRoData
{
    normal: s32 = 1

    #[Properties.ReadOnly]
    locked: s32 = 2

    dynamic: s32 = 3
}

struct PropMoveElem
{
    id: s32 = 0
}

struct PropMoveData
{
    dyn:  Array!{PropMoveElem}
    stat: [3] s32
}

var g_PropRoDynamic: bool

impl IPropertyNotify for PropHeadlessRoData
{
    mtd impl isItemReadOnly(_: *Properties, item: *PropertiesItem)->bool
    {
        if item.typeValue.name == #nameof(PropHeadlessRoData.dynamic)
        {
            return g_PropRoDynamic
        }

        return false
    }
}

// The grid creates an implicit section and one row per field, then clears its rows and selection.
#test
{
    var data: PropHeadlessData
    var host: Testing.HeadlessHost
    host.setup(260, 320)
    let prop = Properties.create(ref host.root, {0, 0, 240, 300})
    prop.setEditorWidth(280)
    prop.setUsingFieldsLast(true)
    prop.setRevertButtonsVisible(false)
    prop.addStruct(data)

    Swag.require(prop.editorWidth == 280)
    Swag.require(prop.usingFieldsLast)
    Swag.require(not prop.revertButtonsVisible)
    Swag.require(prop.items.count == 4)
    Swag.require(prop.items[0]!.flags.has(.Section))

    prop.focusNavigation()
    Swag.require(prop.selItem != null)
    prop.setFilter("no matching property")
    Swag.require(not prop.items[1]!.line.isVisible())

    prop.clear()
    Swag.require(prop.items.isEmpty())
    Swag.require(not prop.selItem)
}

// The number that names an array element is text built for its row, which keeps it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 480)
    var data: PropMoveData
    data.dyn.resize(2)
    let prop = Properties.create(ref host.root, {0, 0, 240, 460})
    prop.addStruct(data)

    var names: Array!{string}
    for item in prop.items
    {
        let parent = item!.parent
        if parent and (parent.type == #typeof(data.stat) or parent.type == #typeof(data.dyn))
        {
            names.add(item.typeValue.name orelse "")
        }
    }

    let expected: [5] string = ["0", "1", "0", "1", "2"]
    Swag.require(names.count == expected.count)
    for name, index in names
    {
        Swag.require(name == expected[index])
    }
}

// A field kept for persistence can opt out of a generated editor without leaving its structure.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 180)
    var data: PropHeadlessHiddenData
    let prop = Properties.create(ref host.root, {0, 0, 240, 160})
    prop.addStruct(data)

    Swag.require(prop.items.count == 2)
    Swag.require(prop.items[1]!.typeValue.name == #nameof(PropHeadlessHiddenData.visible))
    Swag.require(data.persistedOnly == 2)
}

// PropertiesCtrl keeps visible grid rows after the same staged layout sequence
// used by the gui4 example: create at a placeholder height, add structs, then
// dock into its final parent.
#test
{
    var host: Testing.HeadlessHost
    host.setup(1240, 820)
    let page = Wnd.create!{Wnd}(ref host.root, {24, 104, 1192, 666})

    var data: PropHeadlessGroupedData
    let ctrl = PropertiesCtrl.create(page, {0, 0, 560, 10}, .Grid, .SectionTabs | .SectionNavigation | .SearchBar)
    ctrl.dockStyle = .Left
    ctrl.margin.z  = 24
    ctrl.properties.setEditorWidth(300)
    ctrl.properties.setNameColumnWidth(150)
    ctrl.addStruct(data, "Settings")
    ctrl.splitter.setPaneSize(0, 160)
    let paneIt = unwrap ctrl.splitter.items[0]
    paneIt.preserveSize = true

    let preview = Wnd.create!{FrameWnd}(page, {})
    preview.dockStyle = .Center

    page.applyLayout()

    Swag.require(ctrl.position == {0, 0, 560, 666})
    Swag.require(ctrl.splitter.position.width > 0)
    Swag.require(ctrl.splitter.position.height > 0)
    Swag.require(ctrl.properties.position.width > 0)
    Swag.require(ctrl.properties.position.height > 0)
    Swag.require(ctrl.properties.edView.position.width > 0)
    Swag.require(ctrl.properties.edView.position.height > 0)
    Swag.require(ctrl.properties.items.count == 6)
    Swag.require(ctrl.properties.items[0]!.line.isVisible())
    Swag.require(ctrl.properties.items[1]!.line.isVisible())
    Swag.require(ctrl.properties.items[1]!.line.position.height == ctrl.properties.gridLineHeight)
    Swag.require(ctrl.properties.items[1]!.line.position.y >= ctrl.properties.gridLineHeight)
}

// Keyboard navigation reaches the editable rows and returns focus to the grid after editing.
#test
{
    var data: PropHeadlessData
    var host: Testing.HeadlessHost
    host.setup(260, 320)
    let prop = Properties.create(ref host.root, {0, 0, 240, 300})
    prop.addStruct(data)     // [0]=section [1]=count [2]=label [3]=enabled

    prop.focusNavigation()
    Swag.require(prop.selItem == prop.items[1])     // section row is skipped
    Swag.require(host.app.keyboardFocusWnd == cast(maybe *Wnd, prop.edView))

    host.keyPress(Input.Key.Down)
    Swag.require(prop.selItem == prop.items[2])
    host.keyPress(Input.Key.Down)
    Swag.require(prop.selItem == prop.items[3])
    host.keyPress(Input.Key.Down)     // clamp at the last row
    Swag.require(prop.selItem == prop.items[3])
    host.keyPress(Input.Key.Up)
    Swag.require(prop.selItem == prop.items[2])

    host.keyPress(Input.Key.Home)
    Swag.require(prop.selItem == prop.items[1])
    host.keyPress(Input.Key.End)
    Swag.require(prop.selItem == prop.items[3])

    host.keyPress(Input.Key.Home)
    host.keyPress(Input.Key.Return)
    Swag.require(host.app.keyboardFocusWnd == cast(maybe *Wnd, prop.items[1]!.editBox))

    host.keyPress(Input.Key.Escape)
    Swag.require(host.app.keyboardFocusWnd == cast(maybe *Wnd, prop.edView))
}

struct PropHeadlessCancelData
{
    value: s32 = 42
    text:  String

    #[Properties.SliderMinMax(0, 100)]
    bounded: s32 = 10
}

// Cancelling pending text preserves the bound values and creates no change notification or undo.
#test
{
    for kind in [PropertiesKind.Grid, PropertiesKind.List, PropertiesKind.Condensed, PropertiesKind.Panel]
    {
        var host: Testing.HeadlessHost
        host.setup(420, 420)
        var data: PropHeadlessCancelData
        data.text = "before"
        let prop = Properties.create(ref host.root, {0, 0, 400, 400}, kind)
        prop.addStruct(data)
        Swag.require(prop.items.count == 4)

        var changes: u32
        prop.sigValueChanged += func|changes = ref changes|(_, _)
        {
            deref changes += 1
        }

        for index in 1 until prop.items.count
        {
            let item = unwrap prop.items[index]
            let edit = item.sliderBox != null ? item.sliderBox.edit : item.editBox
            edit.setFocus()
            edit.selectAll()
            host.sendRune(Input.Key.A, '9')
            Swag.require(edit.text() == "9")
            host.keyPress(Input.Key.Escape)
            Swag.require(prop.edView.hasFocus())
            Swag.require(data.value == 42 and data.text == "before" and data.bounded == 10,
                         Format.toString("kind %, item %: value %, text %, bounded %", kind, index, data.value, data.text, data.bounded).toString())
            Swag.require(changes == 0 and not prop.canUndo())
        }

        let edit = prop.items[1]!.editBox
        edit.setFocus()
        edit.selectAll()
        host.sendRune(Input.Key.A, '9')
        host.keyPress(Input.Key.Return)
        Swag.require(data.value == 9 and changes == 1 and prop.canUndo())
    }
}

// While editing, Up/Down auto-commit and move the selection back to navigation
// mode on the adjacent row.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 320)
    var data: PropHeadlessData
    let prop = Properties.create(ref host.root, {0, 0, 240, 300})
    prop.addStruct(data)

    prop.focusNavigation()     // count row
    host.keyPress(Input.Key.Return)     // edit count
    Swag.require(host.app.keyboardFocusWnd == cast(maybe *Wnd, prop.items[1]!.editBox))

    host.keyPress(Input.Key.Down)     // commit + move to label row
    Swag.require(prop.selItem == prop.items[2])
    Swag.require(host.app.keyboardFocusWnd == cast(maybe *Wnd, prop.edView))
}

// Tab commits the current edit and starts editing the next editable row.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 320)
    var data: PropHeadlessData
    let prop = Properties.create(ref host.root, {0, 0, 240, 300})
    prop.addStruct(data)

    prop.focusNavigation()
    host.keyPress(Input.Key.Return)     // edit count
    Swag.require(prop.items[1]!.editBox.hasFocus() and not prop.items[1]!.editBox.hasVisibleFocus())
    host.keyPress(Input.Key.Tab)     // -> edit label row
    Swag.require(prop.selItem == prop.items[2] and prop.items[2]!.editBox.hasVisibleFocus())
    host.keyPress(Input.Key.Tab, .Shift)
    Swag.require(prop.selItem == prop.items[1] and prop.items[1]!.editBox.hasVisibleFocus())
}

struct PropHeadlessActionData
{
    #[Description("Visible actions are listed in the preview footer.")]
    visible: bool = true
}

struct PropHeadlessArrayData
{
    origin:  Math.Point = {36, 46}
    actions: Array!{PropHeadlessActionData}
}

// In list mode each row is a vertical StackLayoutCtrl: the name label on top and the
// value editor stacked underneath. Editors that wrap their control in an inner line
// (bool, vector, array count) must not dock-center that line vertically, or it would
// overlap the name label. This asserts every value child sits fully below its label.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 600)
    var data: PropHeadlessArrayData
    data.actions.resize(1)
    let prop = Properties.create(ref host.root, {0, 0, 380, 560}, .List)
    prop.addStruct(data, "S")
    prop.edView.sendResizeEvent()

    // items: [0]=section [1]=origin (vector) [2]=actions (array) [3]=element "0" [4]=visible (bool)
    Swag.require(prop.items[1]!.label != null and prop.items[2]!.label != null and (prop.items[4]!.label != null))

    // For each value row, the inner value line must start at or below the label bottom.
    func assertBelowLabel(item: *PropertiesItem)
    {
        let labelBottom = item.label.position.bottom()
        for c in item.line.children
        {
            if c == cast(maybe *Wnd, item.label)
            {
                continue
            }

            Swag.require(c.position.y >= labelBottom)
        }
    }

    assertBelowLabel(unwrap prop.items[1])     // vector
    assertBelowLabel(unwrap prop.items[2])     // array count editor
    assertBelowLabel(unwrap prop.items[4])     // bool

    // Rows and labels span the whole control (the value editors keep their own cap)
    let originItem = unwrap prop.items[1]
    let rowWidth   = originItem.line.position.width
    Swag.require(rowWidth > cast(f32, prop.editorWidth))
    Swag.require(Math.isEqualEpsilon(originItem.label.position.x, cast(f32, prop.leftMargin), 0.01))
    Swag.require(Math.isEqualEpsilon(originItem.label.position.width, rowWidth - prop.leftMargin - prop.rightMargin, 0.01))

    let actionsItem = unwrap prop.items[2]
    let actionRight = cast(f32, prop.editorWidth) - prop.rightMargin - PropRevertGap
    Swag.require((actionsItem.arrayAddButton != null))
    Swag.require(Math.isEqualEpsilon(actionsItem.label.position.x + actionsItem.arrayAddButton.position.right(), actionRight, 0.01))

    // The description and checkbox share a center, including when the text wraps.
    let chk    = prop.items[4]!.checkBox
    let chkRow = unwrap chk.parent
    var desc: maybe *Label
    for c in chkRow.children
    {
        if c != cast(maybe *Wnd, chk)
        {
            desc = assume cast (*Label, c)
        }
    }

    let descLbl = unwrap desc
    Swag.require(descLbl.textVerticalAlignment == .OpticalCenter)
    Swag.require(chk.position.vertCenter() == descLbl.position.vertCenter())
    Swag.require(chkRow.position.height >= descLbl.position.bottom())     // wrapped info text is not clipped
}

struct PropHeadlessColorData
{
    f0, f1, f2, f3, f4, f5, f6, f7: s32
    tint: Pixel.Color
    f8, f9, f10, f11, f12, f13:     s32
}

// While an editor popup (e.g. the color picker) is open the grid is modal: mouse wheel
// events over the list are swallowed so it cannot scroll out from under the anchored
// popup. Clearing the popup restores scrolling.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 200)
    var data: PropHeadlessColorData
    let prop = Properties.create(ref host.root, {0, 0, 280, 180}, .List)
    prop.addStruct(data, "S")
    prop.edView.sendResizeEvent()

    Swag.require(prop.scrollWnd.scrollSize.y > prop.position.height)     // content overflows -> scrollable

    func sendWheel(p: *Properties, deltaY: f32)
    {
        var wheel = MouseEvent{kind: .Wheel}
        wheel.delta.y    = deltaY
        wheel.surfacePos = {20, 90}
        p.edView.sendEvent(ref wheel)
    }

    // Control: with no popup, the wheel scrolls the list.
    let y0 = prop.scrollWnd.scrollPosition().y
    sendWheel(prop, -6)     // scroll down
    let y1 = prop.scrollWnd.scrollPosition().y
    Swag.require(y1 != y0)

    // Modal: with a popup open, the same wheel is swallowed and the list stays put.
    let popup = Wnd.create!{Wnd}(ref host.root, {})
    prop.editPopup = popup
    sendWheel(prop, -6)
    Swag.require(prop.scrollWnd.scrollPosition().y == y1)

    // Clearing the popup restores scrolling.
    prop.editPopup = null
    sendWheel(prop, 6)     // scroll back up
    Swag.require(prop.scrollWnd.scrollPosition().y != y1)
}

func findIconButton(w: *Wnd)->maybe *IconButton
{
    for c in w.children
    {
        if c is IconButton as button
        {
            return button
        }

        let sub = findIconButton(c)
        if sub
        {
            return sub
        }
    }

    return null
}

// The modal block must swallow only wheel events, not hover/leave: otherwise the popup
// trigger button never receives its MouseLeave and stays stuck in the hot state after
// the popup closes. A MouseLeave while the popup is open must still clear the button.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 200)
    var data: PropHeadlessColorData
    let prop = Properties.create(ref host.root, {0, 0, 280, 180}, .List)
    prop.addStruct(data, "S")
    prop.edView.sendResizeEvent()

    let btn = unwrap findIconButton(prop.items[9]!.line)     // the color swatch button

    // Hover the button (no popup yet) -> hot.
    host.sendMouseEvent(btn, .Enter, {0, 0}, .Left, .None)
    Swag.require(btn.isHot)

    // With a popup open, a MouseLeave must still reach the button and clear the hover.
    let popup = Wnd.create!{Wnd}(ref host.root, {})
    prop.editPopup = popup
    host.sendMouseEvent(btn, .Leave, {0, 0}, .Left, .None)
    Swag.require(not btn.isHot)
}

// In navigation mode, Space toggles a bool row's checkbox in place.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 320)
    var data: PropHeadlessData     // enabled = true
    let prop = Properties.create(ref host.root, {0, 0, 240, 300})
    prop.addStruct(data)

    prop.focusNavigation()
    host.keyPress(Input.Key.End)     // enabled (checkbox) row
    let chk = prop.items[3]!.checkBox
    Swag.require(chk.isChecked())

    host.keyPress(Input.Key.Space)
    Swag.require(not chk.isChecked())
    host.keyPress(Input.Key.Space)
    Swag.require(chk.isChecked())
}

// Navigating a slider row: Right steps the slider track and focuses it (auto-commit
// model), a further Right keeps stepping, Down commits and moves to the next row.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    var data: PropHeadlessSliderData     // volume=50, level=5
    let prop = Properties.create(ref host.root, {0, 0, 300, 200})
    prop.addStruct(data, "S")     // [0]=section [1]=volume [2]=level
    prop.edView.sendResizeEvent()

    prop.focusNavigation()
    Swag.require(prop.selItem == prop.items[1])     // section is not navigable in list mode

    // The very first Right in navigation steps the slider and focuses it (so the
    // value changes immediately, not only on the second press).
    host.keyPress(Input.Key.Right)
    let volumeSlider = prop.items[1]!.sliderBox
    Swag.require(volumeSlider.value() > 50)
    Swag.require(data.volume > 50)
    Swag.require(host.app.keyboardFocusWnd == cast(maybe *Wnd, volumeSlider.slider))

    // A further Right keeps stepping (now in edit mode on the focused slider).
    let v1 = volumeSlider.value()
    host.keyPress(Input.Key.Right)
    Swag.require(volumeSlider.value() > v1)

    // Down auto-commits and moves to the next row, back in navigation mode.
    host.keyPress(Input.Key.Down)
    Swag.require(prop.selItem == prop.items[2])
    Swag.require(host.app.keyboardFocusWnd == cast(maybe *Wnd, prop.edView))
}

// Enter on a slider row edits its value box like a plain editbox row: it focuses the
// inner EditBox and selects its text so the value can be typed over right away.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    var data: PropHeadlessSliderData     // volume=50, level=5
    let prop = Properties.create(ref host.root, {0, 0, 300, 200})
    prop.addStruct(data, "S")     // [0]=section [1]=volume [2]=level
    prop.edView.sendResizeEvent()

    prop.focusNavigation()
    Swag.require(prop.selItem == prop.items[1])

    let edit = prop.items[1]!.sliderBox.edit

    // Enter focuses the value box (not the slider track) and selects its whole text.
    host.keyPress(Input.Key.Return)
    Swag.require(host.app.keyboardFocusWnd == cast(maybe *Wnd, edit))
    Swag.require(edit.selBeg == 0 and edit.selEnd == (edit.text()).count)
    Swag.require((edit.text()).count > 0)
}

// Editing an enum row: Enter focuses the combo, Left/Right change the selection
// (reaching the combo, not intercepted) and write back to the data.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 200)
    var data: PropHeadlessEnumData     // choice = Mid (index 1)
    let prop = Properties.create(ref host.root, {0, 0, 280, 180})
    prop.addStruct(data, "E")     // [0]=section [1]=choice
    prop.edView.sendResizeEvent()

    prop.focusNavigation()
    Swag.require(prop.selItem == prop.items[1])
    let combo = prop.items[1]!.comboBox
    Swag.require(combo.selectedIndex == 1)     // Mid

    // Enter opens the drop-down popup. The grid keeps the keyboard focus and forwards
    // the keys to the popup (so they never leak to page navigation outside the grid).
    host.keyPress(Input.Key.Return)
    Swag.require(combo.popup != null)
    Swag.require(host.app.keyboardFocusWnd == cast(maybe *Wnd, prop.edView))

    let pview = assume cast (*PopupListView, combo.popup.scrollWnd.view)
    Swag.require(pview.hotIdx == 1)     // highlight starts on the current value

    // Down moves the highlight only; the committed value stays until Enter.
    host.keyPress(Input.Key.Down)     // highlight Mid -> High
    Swag.require(pview.hotIdx == 2)
    Swag.require(combo.selectedIndex == 1)     // not committed yet
    Swag.require(data.choice == .Mid)

    // A per-frame mouse-move outside the popup must not wipe the keyboard highlight.
    host.sendMouseEvent(cast(*Wnd, pview), MouseEvent.Kind.Move, {2, 2}, Input.MouseButton.Left, Input.KeyModifiers.None)
    Swag.require(pview.hotIdx == 2)

    // Enter commits the highlighted item (writes the data) and closes the edit.
    host.keyPress(Input.Key.Return)
    host.pump()
    Swag.require(combo.selectedIndex == 2)
    Swag.require(data.choice == .High)
    Swag.require(combo.popup == null)
    Swag.require(host.app.keyboardFocusWnd == cast(maybe *Wnd, prop.edView))
}

// A row with a custom/composite editor (e.g. a Math.Point) is navigable and can be
// activated: Enter focuses the first inner editor, Down auto-commits to the next row.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    var data: PropHeadlessCustomData
    let prop = Properties.create(ref host.root, {0, 0, 300, 180})
    prop.addStruct(data, "C")     // [0]=section [1]=origin [2]=count
    prop.edView.sendResizeEvent()

    prop.focusNavigation()
    Swag.require(prop.selItem == prop.items[1])     // the custom 'origin' row is selectable

    host.keyPress(Input.Key.Return)     // edit -> focus the first inner editbox
    let f = unwrap host.app.keyboardFocusWnd
    Swag.require(f is EditBox)

    host.keyPress(Input.Key.Down)     // commit + move to the next row
    Swag.require(prop.selItem == prop.items[2])
    Swag.require(host.app.keyboardFocusWnd == cast(maybe *Wnd, prop.edView))
}

// focusNavigation keeps the already-selected row (so clicking a header/custom row does not
// jump the selection to the first item).
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    var data: PropHeadlessCustomData
    let prop = Properties.create(ref host.root, {0, 0, 300, 180})
    prop.addStruct(data, "C")

    prop.setSelItem(prop.items[1])     // as if 'origin' was just clicked
    prop.focusNavigation()
    Swag.require(prop.selItem == prop.items[1])     // kept, not reset to the first row
}

// A named section becomes the first item and is registered.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 320)
    var data: PropHeadlessData
    let prop = Properties.create(ref host.root, {0, 0, 240, 300})
    prop.addStruct(data, "Settings")

    Swag.require(prop.items.count == 4)
    Swag.require(prop.items[0]!.flags.has(.Section))
    Swag.require(prop.sections.count == 1)
}

// PropertiesCtrl grid keeps deterministic line and editor heights.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 180)
    var data: PropHeadlessData
    let ctrl = PropertiesCtrl.create(ref host.root, {0, 0, 320, 120}, .Grid, .None)
    ctrl.addStruct(data, "Settings")
    ctrl.properties.edView.sendResizeEvent()

    Swag.require(ctrl.properties.items.count == 4)
    let it0 = unwrap ctrl.properties.items[0]
    let it1 = unwrap ctrl.properties.items[1]
    let it2 = unwrap ctrl.properties.items[2]
    let it3 = unwrap ctrl.properties.items[3]
    Swag.require(it0.line.position.y == 2)
    Swag.require(it1.line.position.y == 38)
    Swag.require(it2.line.position.y == 74)
    Swag.require(it3.line.position.y == 110)
    Swag.require(it0.line.position.height == 32)
    Swag.require(it1.line.position.height == 32)
    Swag.require(it2.line.position.height == 32)
    Swag.require(it3.line.position.height == 32)
    Swag.require(it0.line.position.width > 0)

    let countItem = it1
    Swag.require(countItem.label.position == {0, 0, ctrl.properties.gridColumnSize, 32})
    ctrl.properties.setNameColumnWidth(150)
    Swag.require(countItem.label.position == {0, 0, 150, 32})
    Swag.require(countItem.editBox.position.height == ctrl.properties.themeMetrics().editBox_Height)
    Swag.require(countItem.editBox.position.y == Math.round((countItem.line.position.height - countItem.editBox.position.height) * 0.5))
    Swag.require(ctrl.properties.scrollWnd.scrollSize.y > ctrl.properties.position.height)
}

// Properties list keeps rows visible after being docked with a filter bar, as
// used by the second page of gui4.
#test
{
    var host: Testing.HeadlessHost
    host.setup(1240, 820)
    let page = Wnd.create!{Wnd}(ref host.root, {24, 104, 1192, 666})

    let filter = EditBox.create(page, "")
    filter.dockStyle = .Top
    filter.margin    = {16, 16, 16, 4}

    var dataA: PropHeadlessGroupedData
    var dataB: PropHeadlessGroupedData
    var dataC: PropHeadlessGroupedData
    let prop = Properties.create(page, {}, .List)
    prop.dockStyle = .Center
    prop.margin    = {16, 8, 16, 16}
    prop.addStruct(dataA, "Appearance")
    prop.addStruct(dataB, "Content")
    prop.addStruct(dataC, "Layout")

    page.applyLayout()

    Swag.require(prop.items.count == 18)
    let it0 = unwrap prop.items[0]
    let it1 = unwrap prop.items[1]
    Swag.require(it0.line.isVisible())
    Swag.require(it1.line.isVisible())
    Swag.require(it0.line.position.height > 0)
    Swag.require(it1.line.position.y > it0.line.position.y)
    Swag.require(it0.label.position.height > 0)
    Swag.require(it1.label.position.height > 0)
    Swag.require(prop.scrollWnd.scrollSize.y > prop.position.height)
}

//
// Multi-selection editing: the grid edits several instances of the same struct at once.
//

enum MultiChoice
{
    Low
    Mid
    High
}

#[Swag.EnumFlags]
enum MultiBadges
{
    #[Description("Adds a star marker.")]
    Star

    #[Description("Locks the tile.")]
    Lock

    #[Description("Pins the tile.")]
    Pin
}

struct MultiTile
{
    count:  s32         = 0
    flag:   bool        = false
    name:   String
    choice: MultiChoice = .Low
    badges: MultiBadges
    tint:   Pixel.Color
    pos:    Math.Point  = {0, 0}
}

// Condensed enum-flag rows keep the marker and its wording in two adjacent cells. The checkbox
// must not take the Center dock used by full-cell editors, which would overlap the label.
#test
{
    var host: Testing.HeadlessHost
    host.setup(520, 420)

    var data: MultiTile
    let prop = Properties.create(ref host.root, {0, 0, 500, 400}, .Condensed)
    prop.addStruct(data, "Tile")

    host.root.applyLayout()
    host.pump()

    let option      = unwrap findFieldItem(prop, #nameof(MultiBadges.Star))
    let optionLabel = assume cast (*Label, option.line.children[1])
    Swag.require(option.checkBox.dockStyle == .Left)
    Swag.require(option.line.position.height == prop.gridLineHeight)
    Swag.require(optionLabel.position.x - option.checkBox.position.right() >= PropCondensedCheckTextGap)
    Swag.require(option.checkBox.position.vertCenter() == optionLabel.position.vertCenter())
    Swag.require(optionLabel.textVerticalAlignment == .OpticalCenter)
}

// A compact row owns the complete bounds of its controls, including nested editors and
// action buttons. Opening a choice fits its standard-height editor, then restores the pitch.
#test
{
    var data: PropCondensedEditorData
    data.values.add(12)

    var host: Testing.HeadlessHost
    host.setup(520, 520, dpiScale: 1.5)
    let prop = Properties.create(ref host.root, {0, 0, 500, 500}, .Condensed)
    prop.addStruct(data, "Settings")
    let title = unwrap findFieldItem(prop, #nameof(PropCondensedEditorData.title))
    title.label.setText("Confirm Linked Overwrite")
    prop.edView.sendResizeEvent()
    host.root.applyLayout()
    host.pump()
    Swag.require(title.label.itf.measureContent({}).x <= title.label.position.width)

    func assertEditorsFit(row: *Wnd, parent: *Wnd)
    {
        for child in parent.children where child.isLocallyVisible()
        {
            if child is EditBox or
               child is ComboBox or
               child is Slider or
               child is IconButton or
               child is CheckButton
            {
                let rect = child.rectRelativeTo(row)
                Swag.require(rect.y >= 0 and rect.bottom() <= row.position.height)
            }

            assertEditorsFit(row, child)
        }
    }

    for item in prop.items where item!.line.isVisible()
    {
        assertEditorsFit(item.line, item.line)
    }

    let rate   = unwrap findFieldItem(prop, #nameof(PropCondensedEditorData.rate))
    let combo  = rate.comboBox
    let bounds = combo.position
    prop.setSelItem(rate)
    prop.focusNavigation()
    host.keyPress(Input.Key.Return)
    let popup = unwrap combo.popup
    Swag.require(combo.position.height >= combo.themeMetrics().comboBox_Height)
    Swag.require(popup.surfaceRect().y == combo.surfaceRect().bottom())
    Swag.require(popup.position.width < combo.position.width)
    assertEditorsFit(rate.line, rate.line)
    host.keyPress(Input.Key.Down)
    host.keyPress(Input.Key.Return)
    Swag.require(data.rate == .Disabled and combo.popup == null)
    Swag.require(combo.position == bounds)
    assertEditorsFit(rate.line, rate.line)

    let level = unwrap findFieldItem(prop, #nameof(PropCondensedEditorData.level))
    prop.setSelItem(level)
    prop.focusNavigation()
    host.keyPress(Input.Key.Return)
    Swag.require(level.sliderBox.edit.hasFocus())
    assertEditorsFit(level.line, level.line)
}

// Edits applied through the grid write into every selected instance.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 360)
    var t0, t1, t2: MultiTile
    let prop = Properties.create(ref host.root, {0, 0, 300, 340}, .List)

    var bases: Array!{*u8}
    bases.add(cast(*u8, ref t0))
    bases.add(cast(*u8, ref t1))
    bases.add(cast(*u8, ref t2))
    prop.addStructMulti(MultiTile, bases.toSlice(), "S")
    prop.edView.sendResizeEvent()

    let countItem = unwrap findFieldItem(prop, "count")
    Swag.require(prop.instanceCount(countItem) == 3)
    Swag.require(not prop.fieldIsMixed(countItem))     // all start equal (0)

    // Edit the native field: all three instances change together.
    countItem.editBox.setText("9")
    prop.validateNative(countItem)
    Swag.require(t0.count == 9 and t1.count == 9 and t2.count == 9)

    // Bool toggle propagates to all.
    let flagItem = unwrap findFieldItem(prop, "flag")
    flagItem.checkBox.toggle()
    Swag.require(t0.flag and t1.flag and t2.flag)

    // Enum selection propagates to all.
    let choiceItem = unwrap findFieldItem(prop, "choice")
    choiceItem.comboBox.setSelectedIndex(2)     // High
    Swag.require(t0.choice == .High and t1.choice == .High and t2.choice == .High)
}

// A field that differs across instances is "mixed": the editor shows no concrete value,
// and editing it resolves the field on every instance.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 360)
    var t0, t1: MultiTile
    t0.count = 1
    t1.count = 2     // differs -> mixed
    t0.flag  = true
    t1.flag  = false     // differs -> mixed

    let prop = Properties.create(ref host.root, {0, 0, 300, 340}, .List)
    var bases: Array!{*u8}
    bases.add(cast(*u8, ref t0))
    bases.add(cast(*u8, ref t1))
    prop.addStructMulti(MultiTile, bases.toSlice(), "S")
    prop.edView.sendResizeEvent()

    let countItem = unwrap findFieldItem(prop, "count")
    Swag.require(prop.fieldIsMixed(countItem))
    Swag.require(countItem.editBox.text() == "")     // blank when mixed

    let flagItem = unwrap findFieldItem(prop, "flag")
    Swag.require(prop.fieldIsMixed(flagItem))
    Swag.require(flagItem.checkBox.state == .Indeterminate)     // indeterminate when mixed

    // Editing the mixed native field sets both instances and clears the mixed state.
    countItem.editBox.setText("7")
    prop.validateNative(countItem)
    Swag.require(t0.count == 7 and t1.count == 7)
    Swag.require(not prop.fieldIsMixed(countItem))
    Swag.require(countItem.editBox.text() == "7")
}

// A single instance behaves exactly like the classic addStruct (no multi state).
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 360)
    var t0: MultiTile
    t0.count = 3
    let prop = Properties.create(ref host.root, {0, 0, 300, 340}, .List)
    var bases: Array!{*u8}
    bases.add(cast(*u8, ref t0))
    prop.addStructMulti(MultiTile, bases.toSlice(), "S")
    prop.edView.sendResizeEvent()

    let countItem = unwrap findFieldItem(prop, "count")
    Swag.require(prop.instanceCount(countItem) == 1)
    Swag.require(not prop.fieldIsMixed(countItem))
    Swag.require(countItem.editBox.text() == "3")

    countItem.editBox.setText("8")
    prop.validateNative(countItem)
    Swag.require(t0.count == 8)
}

func collectEditBoxes(w: *Wnd, out: *Array!{maybe *EditBox})
{
    for c in w.children
    {
        if c is EditBox as edit
        {
            out.add(edit)
        }

        collectEditBoxes(c, out)
    }
}

// Editing one vector component writes that component into every instance while leaving
// the other components (which may legitimately differ) untouched.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 380)
    var t0, t1: MultiTile
    t0.pos = {1, 10}
    t1.pos = {2, 10}     // x differs (mixed), y uniform

    let prop = Properties.create(ref host.root, {0, 0, 300, 360}, .List)
    var bases: Array!{*u8}
    bases.add(cast(*u8, ref t0))
    bases.add(cast(*u8, ref t1))
    prop.addStructMulti(MultiTile, bases.toSlice(), "S")
    prop.edView.sendResizeEvent()

    let posItem = unwrap findFieldItem(prop, "pos")

    // x component differs -> mixed; y component is uniform -> not mixed.
    Swag.require(prop.subFieldIsMixed(posItem, 0, #sizeof(f32)))
    Swag.require(not prop.subFieldIsMixed(posItem, #sizeof(f32), #sizeof(f32)))

    var boxes: Array!{maybe *EditBox}
    collectEditBoxes(posItem.line, ref boxes)
    Swag.require(boxes.count == 2)     // x and y

    // Set x = 5 on the first component box; both instances get x = 5, y is preserved.
    let box0 = unwrap boxes[0]
    box0.setText("5")
    box0.sigCommitted.call(box0)
    Swag.require(t0.pos.x == 5 and t1.pos.x == 5)
    Swag.require(t0.pos.y == 10 and t1.pos.y == 10)     // untouched
    Swag.require(not prop.subFieldIsMixed(posItem, 0, #sizeof(f32)))
}

// Enum-flags multi-edit logic: a bit that disagrees across instances is "mixed", and
// setting one flag bit on every instance preserves the other (differing) bits. Exercised
// through the helpers directly because the EnumFlags attribute is not reflected in a
// test-mode build, so the flag rows would not be constructed here (they are in gui4).
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)
    let prop = Properties.create(ref host.root, {0, 0, 180, 100}, .List)

    var b0, b1: MultiBadges
    b0 = .Star
    b1 = MultiBadges.Star | MultiBadges.Lock     // Star shared, Lock only on b1

    var item: PropertiesItem
    item.type = MultiBadges
    item.dataInstances.add(cast(*u8, ref b0))
    item.dataInstances.add(cast(*u8, ref b1))

    let starMask = cast(u64, cast(s32, MultiBadges.Star))
    let lockMask = cast(u64, cast(s32, MultiBadges.Lock))
    let pinMask  = cast(u64, cast(s32, MultiBadges.Pin))

    Swag.require(not prop.flagBitIsMixed(ref item, starMask))     // shared -> uniform
    Swag.require(prop.flagBitIsMixed(ref item, lockMask))         // disagrees -> mixed
    Swag.require(not prop.flagBitIsMixed(ref item, pinMask))      // neither has it -> uniform

    // Set Pin on every instance: Lock stays only on b1, Star stays on both.
    prop.writeEnumBit(ref item, pinMask, true)
    Swag.require(cast(bool, (b0 & MultiBadges.Pin)) and cast(bool, (b1 & MultiBadges.Pin)))
    Swag.require(not cast(bool, (b0 & MultiBadges.Lock)))
    Swag.require(cast(bool, (b1 & MultiBadges.Lock)))
    Swag.require(cast(bool, (b0 & MultiBadges.Star)) and cast(bool, (b1 & MultiBadges.Star)))

    // Clearing a shared bit clears it everywhere.
    prop.writeEnumBit(ref item, starMask, false)
    Swag.require(not cast(bool, (b0 & MultiBadges.Star)) and not cast(bool, (b1 & MultiBadges.Star)))
}

// Dynamic strings are compared and propagated by content (they own a heap buffer).
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 360)
    var t0, t1: MultiTile
    t0.name = "alpha"
    t1.name = "beta"     // differs -> mixed

    let prop = Properties.create(ref host.root, {0, 0, 300, 340}, .List)
    var bases: Array!{*u8}
    bases.add(cast(*u8, ref t0))
    bases.add(cast(*u8, ref t1))
    prop.addStructMulti(MultiTile, bases.toSlice(), "S")
    prop.edView.sendResizeEvent()

    let nameItem = unwrap findFieldItem(prop, "name")
    Swag.require(prop.fieldIsMixed(nameItem))
    Swag.require(nameItem.editBox.text() == "")

    nameItem.editBox.setText("shared")
    prop.validateDynamicString(nameItem)
    Swag.require(t0.name == "shared" and t1.name == "shared")
    Swag.require(not prop.fieldIsMixed(nameItem))

    // Same content in distinct buffers must not read as mixed.
    t0.name = "same"
    t1.name = "same"
    Swag.require(not prop.fieldIsMixed(nameItem))
}

// A color (struct via the built-in ColorEditor) reports mixed and propagates as a whole value.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 360)
    var t0, t1: MultiTile
    t0.tint = Pixel.Argb.Red
    t1.tint = Pixel.Argb.Blue     // differs -> mixed

    let prop = Properties.create(ref host.root, {0, 0, 300, 340}, .List)
    var bases: Array!{*u8}
    bases.add(cast(*u8, ref t0))
    bases.add(cast(*u8, ref t1))
    prop.addStructMulti(MultiTile, bases.toSlice(), "S")
    prop.edView.sendResizeEvent()

    let tintItem = unwrap findFieldItem(prop, "tint")
    Swag.require(prop.fieldIsMixed(tintItem))

    // Make them equal and refresh: no longer mixed.
    t1.tint = Pixel.Argb.Red
    prop.refresh()
    Swag.require(not prop.fieldIsMixed(tintItem))
}

//
// Per-item validation (info / warning / error) state.
//

struct ValData
{
    name:  String
    count: s32 = 5
}

impl Gui.IPropertyNotify for ValData
{
    mtd impl validateItem(_: *Gui.Properties, item: *Gui.PropertiesItem)->Gui.PropValidationResult
    {
        switch item.typeValue.crc
        {
        case Reflection.fieldCrc(ValData, #nameof(ValData.name)):
            if .name.isEmpty()
            {
                return {.Error, "Name is required."}
            }

        case Reflection.fieldCrc(ValData, #nameof(ValData.count)):
            if .count > 100
            {
                return {.Warning, "Count is unusually large."}
            }
        }

        return {}
    }
}

// Validation is computed from the bound struct on build and after each change.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 240)
    var data: ValData     // name empty -> error, count ok
    let prop = Properties.create(ref host.root, {0, 0, 280, 220}, .List)
    prop.addStruct(data, "S")
    prop.edView.sendResizeEvent()

    let nameItem  = unwrap findFieldItem(prop, "name")
    let countItem = unwrap findFieldItem(prop, "count")

    Swag.require(nameItem.validation == .Error)     // empty name flagged on build
    Swag.require(nameItem.validationMsg == "Name is required.")
    Swag.require(countItem.validation == .None)
    Swag.require(nameItem.validationLabel != null and nameItem.validationLabel.isVisible())

    // The message is led by a dot in its tone, no glyph: the words start past the dot and its gap.
    let dotMetrics = host.theme.metrics
    Swag.require(not nameItem.validationLabel.icon.isValid())
    Swag.require(nameItem.validationLabel.textPadding.x == dotMetrics.embInfo_DotSize + dotMetrics.embInfo_DotGap)
    Swag.require(nameItem.validationLabel.textColor == host.theme.colors.critical)

    // Editing into an invalid range raises a warning.
    countItem.editBox.setText("150")
    prop.validateNative(countItem)
    Swag.require(data.count == 150)
    Swag.require(countItem.validation == .Warning)
    Swag.require(countItem.validationMsg == "Count is unusually large.")

    // Fixing the name clears its error.
    nameItem.editBox.setText("hello")
    prop.validateDynamicString(nameItem)
    Swag.require(nameItem.validation == .None)
}

// A validation set manually (no notify interface) is kept across refreshes.
#test
{
    var host: Testing.HeadlessHost
    host.setup(280, 220)
    var data: PropHeadlessData     // no IPropertyNotify
    let prop = Properties.create(ref host.root, {0, 0, 260, 200}, .List)
    prop.addStruct(data)
    prop.edView.sendResizeEvent()

    let it = unwrap findFieldItem(prop, "count")

    prop.setItemValidation(it, .Error, "bad value")
    Swag.require(it.validation == .Error and it.validationMsg == "bad value")

    // updateValidation must not clobber a manual state when there is no notify interface.
    prop.updateValidation()
    Swag.require(it.validation == .Error)

    prop.setItemValidation(it, .None)
    Swag.require(it.validation == .None)
}

// Read-only fields gray (disable) their editor, while staying visible. Covers both the
// ReadOnly attribute and the dynamic isItemReadOnly notify API, including toggling at runtime.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 360)
    g_PropRoDynamic = true

    var data: PropHeadlessRoData
    let prop = Properties.create(ref host.root, {0, 0, 240, 340})
    prop.addStruct(data)

    let normalItem  = unwrap findFieldItem(prop, #nameof(PropHeadlessRoData.normal))
    let lockedItem  = unwrap findFieldItem(prop, #nameof(PropHeadlessRoData.locked))
    let dynamicItem = unwrap findFieldItem(prop, #nameof(PropHeadlessRoData.dynamic))
    Swag.require(normalItem.editBox != null and lockedItem.editBox != null and (dynamicItem.editBox != null))

    // Edit-box editors stay focusable but become read-only. The editable field is not; the
    // read-only fields (attribute + dynamic) are. They are not changeable either.
    Swag.require(not normalItem.editBox.flags.has(.ReadOnly))
    Swag.require(lockedItem.editBox.flags.has(.ReadOnly))
    Swag.require(dynamicItem.editBox.flags.has(.ReadOnly))
    Swag.require(prop.canChangeItem(normalItem))
    Swag.require(not prop.canChangeItem(lockedItem))
    Swag.require(not prop.canChangeItem(dynamicItem))

    // Clearing the dynamic flag releases only that field; the attribute one stays locked.
    g_PropRoDynamic = false
    prop.setCurrentSection(Swag.U32.Max)
    Swag.require(not dynamicItem.editBox.flags.has(.ReadOnly))
    Swag.require(prop.canChangeItem(dynamicItem))
    Swag.require(lockedItem.editBox.flags.has(.ReadOnly))
    Swag.require(not prop.canChangeItem(lockedItem))
}

// Reordering array elements (static + dynamic) and removing a dynamic element by the correct
// index, including struct arrays whose element rows are interleaved with their field rows.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 520)
    var data: PropMoveData
    data.dyn.resize(3)
    data.dyn[0].id = 10
    data.dyn[1].id = 20
    data.dyn[2].id = 30
    data.stat[0]   = 1
    data.stat[1]   = 2
    data.stat[2]   = 3

    let prop = Properties.create(ref host.root, {0, 0, 280, 500}, .List)
    prop.addStruct(data)

    let dynArr = unwrap findFieldItem(prop, #nameof(PropMoveData.dyn))
    var elems: Array!{maybe *PropertiesItem}
    for it in prop.items where it!.parent == dynArr
    {
        elems.add(it)
    }

    Swag.require(elems.count == 3)

    // Move element 0 down -> [20,10,30], then element 2 up -> [20,30,10].
    prop.moveArrayValue(unwrap elems[0], 1)
    Swag.require(data.dyn[0].id == 20 and data.dyn[1].id == 10 and data.dyn[2].id == 30)
    prop.moveArrayValue(unwrap elems[2], -1)
    Swag.require(data.dyn[0].id == 20 and data.dyn[1].id == 30 and data.dyn[2].id == 10)

    // Move at the boundaries is a no-op.
    prop.moveArrayValue(unwrap elems[0], -1)
    Swag.require(data.dyn[0].id == 20)

    // Remove the element at index 1 (id 30) -> [20,10]. Used to compute an out-of-bounds index
    // for struct arrays with more than one element.
    prop.removeArrayValue(unwrap elems[1])
    Swag.require(data.dyn.count == 2 and data.dyn[0].id == 20 and data.dyn[1].id == 10)

    // Static array reorder: [1,2,3], move index 0 down -> [2,1,3].
    let statArr = unwrap findFieldItem(prop, #nameof(PropMoveData.stat))
    var statElems: Array!{maybe *PropertiesItem}
    for it in prop.items where it!.parent == statArr
    {
        statElems.add(it)
    }

    Swag.require(statElems.count == 3)
    prop.moveArrayValue(unwrap statElems[0], 1)
    Swag.require(data.stat[0] == 2 and data.stat[1] == 1 and data.stat[2] == 3)
}

// Dynamic-array bookkeeping must not overwrite the application's public row payload.
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 240)
    var data: PropMoveData
    data.dyn.resize(1)

    let prop = Properties.create(ref host.root, {0, 0, 280, 220}, .List)
    prop.addStruct(data)
    let arrayItem    = unwrap findFieldItem(prop, #nameof(PropMoveData.dyn))
    var payload: s32 = 42
    arrayItem.userData0 = cast(maybe *void, ref payload)

    prop.appendArrayValue(arrayItem)

    Swag.require(data.dyn.count == 2)
    Swag.require(arrayItem.userData0 == cast(maybe *void, ref payload))
}

// The context-menu commands run through the shared gui action system (ActionProperties /
// IActionUI): update() computes each item's enabled state, execute() performs the change via a
// real CommandEvent — no hardcoded result-string switch.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 520)
    var data: PropMoveData
    data.dyn.resize(3)
    data.dyn[0].id = 10
    data.dyn[1].id = 20
    data.dyn[2].id = 30

    let prop = Properties.create(ref host.root, {0, 0, 280, 500}, .List)
    prop.addStruct(data)

    // Copy the first element's 'id' field (value 10) and read it back from the clipboard.
    let idField = unwrap findFieldItem(prop, #nameof(PropMoveElem.id))
    prop.menuItem = idField
    prop.sendCommandEvent(ActionProperties.Copy)
    var got: s32
    Swag.require(Clipboard.getTypedValue(ref got, unwrap idField.type) and got == 10)

    let dynArr = findFieldItem(prop, #nameof(PropMoveData.dyn))
    var elems: Array!{maybe *PropertiesItem}
    for it in prop.items where it!.parent == dynArr
    {
        elems.add(it)
    }

    Swag.require(elems.count == 3)

    // update(): Move Up is disabled on the first element, enabled on the second.
    prop.menuItem = elems[0]
    var st = prop.sendComputeCommandStateEvent(ActionProperties.MoveUp)
    Swag.require(st.updatedFields.has(.Disabled) and st.disabled)
    prop.menuItem = elems[1]
    st = prop.sendComputeCommandStateEvent(ActionProperties.MoveUp)
    Swag.require(st.updatedFields.has(.Disabled) and not st.disabled)

    // execute(): Move Up on element 1 reorders the underlying array, dispatched through the real
    // CommandEvent path (sendCommandEvent updates state first, then sends the command).
    prop.sendCommandEvent(ActionProperties.MoveUp)
    Swag.require(data.dyn[0].id == 20 and data.dyn[1].id == 10 and data.dyn[2].id == 30)
}

struct PropHeadlessAngleData
{
    rot:  PropHeadlessAngle
    name: maybe string = "x"
}

// A registered IPropertyEditor that claims a type overrides the built-in dispatch: the struct
// is not expanded into its sub-fields, the editor's construct runs once per field of that type,
// and its item.sigRefresh drives the displayed value.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 320)
    var data: PropHeadlessAngleData

    let prop = Properties.create(ref host.root, {0, 0, 240, 300})
    g_PropAngleEditorCalls = 0
    prop.addStruct(data)

    // The editor ran once for 'rot'; the struct was NOT expanded into a 'deg' child row, so
    // items = [section, rot, name].
    Swag.require(g_PropAngleEditorCalls == 1)
    Swag.require(prop.items.count == 3)

    let rot = unwrap findFieldItem(prop, #nameof(PropHeadlessAngleData.rot))
    Swag.require((rot.editBox != null))
    Swag.require(rot.numChilds == 0)
    Swag.require(rot.editBox.text() == "45 deg")

    // A plain field next to it still uses the built-in editor.
    let name = findFieldItem(prop, #nameof(PropHeadlessAngleData.name))
    Swag.require(name != null and (name.editBox != null))

    // The registry resolves the editor for the angle type, but not for an unrelated one.
    Swag.require(Properties.findEditor(PropHeadlessAngle) != null)
    Swag.require(Properties.findEditor(maybe string) == null)
}

// --- Reset to default -------------------------------------------------------

struct PropDefaultData
{
    count:   s32          = 42
    name:    maybe string = "hello"     // static string: read-only, never resettable
    enabled: bool         = true
}

var g_PropDefResetCalls:    s32
var g_PropDefForceModified: bool

struct PropDefaultCustom
{
    val: s32 = 5
}

impl IPropertyNotify for PropDefaultCustom
{
    // Force the modified state regardless of the actual value (the customizable test).
    mtd impl isItemAtDefault(_: *Properties, item: *PropertiesItem)->PropDefaultState
    {
        if item.typeValue.name == #nameof(PropDefaultCustom.val)
        {
            return g_PropDefForceModified ? .Modified : .AtDefault
        }

        return .Auto
    }

    // Take over the reset itself.
    mtd impl resetItemToDefault(_: *Properties, item: *PropertiesItem)->bool
    {
        if item.typeValue.name == #nameof(PropDefaultCustom.val)
        {
            g_PropDefResetCalls += 1
            return true
        }

        return false
    }
}

// Built-in detection: a field equal to its declared default is not modified; editing it flags the
// row (isModified + a visible revert button) and Properties.resetItemDefault restores the value.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 320)
    var data: PropDefaultData
    let prop = Properties.create(ref host.root, {0, 0, 240, 300})
    prop.addStruct(data)

    let countItem = unwrap findFieldItem(prop, #nameof(PropDefaultData.count))

    // The default value comes from a real default-constructed instance of the struct.
    Swag.require(countItem.defaultData != null)
    Swag.require(deref cast(*const s32, countItem.defaultData) == 42)

    // Freshly built: at default -> not modified, no revert button, cannot... still resettable type.
    Swag.require(not countItem.isModified)
    Swag.require(prop.canReset(countItem))
    Swag.require(countItem.revertButton == null or not countItem.revertButton.isVisible())

    // Static string field is read-only -> never resettable and never modified.
    let nameItem = unwrap findFieldItem(prop, #nameof(PropDefaultData.name))
    Swag.require(not prop.canReset(nameItem))
    Swag.require(not nameItem.isModified)

    // Bool list rows span the whole row (the side description wraps over the control
    // width). List mode has NO revert button: a modified row is marked by the painted
    // vertical accent bar (VSCode-style), and reset lives in the context menu.
    let enabledItem = unwrap findFieldItem(prop, #nameof(PropDefaultData.enabled))
    Swag.require((enabledItem.checkBox != null))
    data.enabled = false
    prop.updateStates()
    Swag.require(enabledItem.isModified)
    Swag.require(enabledItem.revertButton == null)
    let contentWidth = cast(f32, prop.editorWidth) - prop.leftMargin - prop.rightMargin
    Swag.require(enabledItem.checkBox.parent!.position.width > contentWidth)

    // Edit the value away from its default: the row becomes modified (no button either).
    countItem.editBox.setText("99")
    prop.validateNative(countItem)
    Swag.require(data.count == 99)
    Swag.require(countItem.isModified)
    Swag.require(countItem.revertButton == null)

    // Reset (the context-menu action path) restores the declared default.
    prop.resetItemDefault(countItem)
    Swag.require(data.count == 42)
    Swag.require(not countItem.isModified)
}

// The "Reset to default" context-menu command goes through the shared action system: update()
// disables it while the value is at its default and enables it once modified; execute() resets.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 320)
    var data: PropDefaultData
    let prop = Properties.create(ref host.root, {0, 0, 240, 300})
    prop.addStruct(data)

    let countItem = unwrap findFieldItem(prop, #nameof(PropDefaultData.count))
    prop.menuItem = countItem

    // At default: the command exists but is disabled.
    var st = prop.sendComputeCommandStateEvent(ActionProperties.ResetDefault)
    Swag.require(st.updatedFields.has(.Disabled) and st.disabled)

    // After a change: enabled, and executing it restores the default.
    data.count = 7
    prop.updateStates()
    Swag.require(countItem.isModified)
    st = prop.sendComputeCommandStateEvent(ActionProperties.ResetDefault)
    Swag.require(st.updatedFields.has(.Disabled) and not st.disabled)

    prop.sendCommandEvent(ActionProperties.ResetDefault)
    Swag.require(data.count == 42 and not countItem.isModified)
}

// The test and the reset are both customizable through IPropertyNotify: isItemAtDefault forces the
// modified state (even though the value equals the default), and resetItemToDefault handles reset.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 320)
    g_PropDefResetCalls    = 0
    g_PropDefForceModified = true

    var data: PropDefaultCustom
    let prop = Properties.create(ref host.root, {0, 0, 240, 300})
    prop.addStruct(data)

    let valItem = unwrap findFieldItem(prop, #nameof(PropDefaultCustom.val))

    // Value equals the declared default (5), but the override forces "modified".
    Swag.require(deref cast(*const s32, unwrap valItem.data) == 5)
    Swag.require(valItem.isModified)

    // Reset is taken over by the notify interface: our handler runs, the built-in copy does not.
    prop.resetItemDefault(valItem)
    Swag.require(g_PropDefResetCalls == 1)

    // Flipping the override back reports "at default".
    g_PropDefForceModified = false
    prop.updateStates()
    Swag.require(not valItem.isModified)
}

// Grid mode: the revert column is reserved on the right of every resettable row (docked, present
// even while at default), so the value editor keeps a constant width; toggling the arrow on/off
// never resizes it. Mirrors the Godot/Unreal revert column.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 320)
    var data: PropDefaultData
    let prop = Properties.create(ref host.root, {0, 0, 340, 300}, .Grid)
    prop.addStruct(data)

    let countItem = unwrap findFieldItem(prop, #nameof(PropDefaultData.count))
    Swag.require((countItem.editBox != null))

    // The revert arrow is docked to the right of the row (the trailing action margin) and present
    // from the start; while at its default the arrow is hidden (disabled) but the column stays
    // reserved so the editor keeps a constant width.
    let btn = countItem.revertButton
    Swag.require(btn.dockStyle == .Right)
    Swag.require(btn.isDisabled())
    let editWidthClean = countItem.editBox.position.width

    // Change the value: the arrow becomes active WITHOUT resizing the editor.
    data.count = 5
    prop.updateStates()
    Swag.require(countItem.isModified and not btn.isDisabled())
    Swag.require(countItem.editBox.position.width == editWidthClean)

    // Reset hides the arrow again; the editor width is still unchanged.
    btn.isHot              = true
    btn.isIn               = true
    btn.isPressed          = true
    btn.isPressing         = true
    btn.aniBk.themeCrc     = 42_u32
    host.app.mouseEnterWnd = btn
    host.app.setMouseCaptureRaw(btn)
    prop.resetItemDefault(countItem)
    Swag.require(not countItem.isModified and btn.isDisabled())
    Swag.require(countItem.editBox.position.width == editWidthClean)
    Swag.require(not btn.icon.isValid())
    Swag.require(not btn.isHot)
    Swag.require(not btn.isIn)
    Swag.require(not btn.isPressed)
    Swag.require(not btn.isPressing)
    Swag.require(btn.aniBk.themeCrc == Swag.U32.Max)
    Swag.require(host.app.mouseEnterWnd == null)
    Swag.require(host.app.mouseCaptureWnd == null)
}

// Condensed grid mode: the revert button is sized to the condensed editor height, then docked
// right; this keeps it vertically centered in the thin row instead of overflowing from the top.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 320)
    var data: PropDefaultData
    let prop = Properties.create(ref host.root, {0, 0, 340, 300}, .Condensed)
    prop.addStruct(data)

    let countItem = unwrap findFieldItem(prop, #nameof(PropDefaultData.count))
    Swag.require((countItem.revertButton != null))

    let btn = countItem.revertButton
    Swag.require(btn.position.height == PropCondensedControlHeight)
    Swag.require(Math.isEqualEpsilon(btn.position.vertCenter(), countItem.line.clientRect().vertCenter(), 0.01))

    data.count = 5
    prop.updateStates()
    Swag.require(countItem.isModified and not btn.isDisabled())
    Swag.require(btn.position.height == PropCondensedControlHeight)
    Swag.require(Math.isEqualEpsilon(btn.position.vertCenter(), countItem.line.clientRect().vertCenter(), 0.01))
}

// Multi-selection: a field is "modified" when it differs from the default in ANY edited instance,
// and reset writes the declared default into every instance.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 360)
    var t0, t1: PropDefaultData
    t0.count = 42     // at default
    t1.count = 7      // differs

    let prop = Properties.create(ref host.root, {0, 0, 300, 340}, .List)
    var bases: Array!{*u8}
    bases.add(cast(*u8, ref t0))
    bases.add(cast(*u8, ref t1))
    prop.addStructMulti(PropDefaultData, bases.toSlice(), "S")

    let countItem = unwrap findFieldItem(prop, #nameof(PropDefaultData.count))
    Swag.require(countItem.isModified)     // one instance differs

    prop.resetItemDefault(countItem)
    Swag.require(t0.count == 42 and t1.count == 42)
    Swag.require(not countItem.isModified)
}

// Undo/redo of a scalar field edit: each commit records one step; undo/redo walk the timeline;
// canUndo/canRedo track the edges; a no-op change records nothing; a new edit after undo drops
// the redo tail.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 320)
    var data: PropHeadlessData
    let prop = Properties.create(ref host.root, {0, 0, 240, 300})
    prop.addStruct(data)

    let it = unwrap findFieldItem(prop, #nameof(PropHeadlessData.count))
    Swag.require(not prop.canUndo() and not prop.canRedo())

    // Writing the same value back records nothing.
    deref cast(*s32, unwrap it.data) = 42
    prop.commitItemChange(it)
    Swag.require(not prop.canUndo())

    // Two real edits.
    deref cast(*s32, it.data) = 100
    prop.commitItemChange(it)
    Swag.require(data.count == 100 and prop.canUndo() and not prop.canRedo())

    deref cast(*s32, it.data) = 7
    prop.commitItemChange(it)
    Swag.require(data.count == 7)

    prop.undo()
    Swag.require(data.count == 100 and prop.canUndo() and prop.canRedo())
    prop.undo()
    Swag.require(data.count == 42 and not prop.canUndo())

    prop.redo()
    Swag.require(data.count == 100)
    prop.redo()
    Swag.require(data.count == 7 and not prop.canRedo())

    // New edit after undo truncates the redo tail.
    prop.undo()     // -> 100
    prop.undo()     // -> 42
    deref cast(*s32, it.data) = 55
    prop.commitItemChange(it)
    Swag.require(data.count == 55 and not prop.canRedo())
    prop.undo()
    Swag.require(data.count == 42)
}

// Undo/redo of a dynamic String field (copied by content, not by raw bytes).
#test
{
    var host: Testing.HeadlessHost
    host.setup(300, 360)
    var data: MultiTile
    data.name = "alpha"
    let prop = Properties.create(ref host.root, {0, 0, 280, 340}, .List)
    prop.addStruct(data)

    let it = unwrap findFieldItem(prop, #nameof(MultiTile.name))

    deref cast(*String, unwrap it.data) = "beta"
    prop.commitItemChange(it)
    Swag.require(data.name == "beta")

    prop.undo()
    Swag.require(data.name == "alpha")
    prop.redo()
    Swag.require(data.name == "beta")
}

// Undo/redo across a multi-selection edit restores every edited instance.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 360)
    var t0, t1: PropHeadlessData     // both count = 42
    let prop = Properties.create(ref host.root, {0, 0, 300, 340}, .List)
    var bases:  Array!{*u8}
    bases.add(cast(*u8, ref t0))
    bases.add(cast(*u8, ref t1))
    prop.addStructMulti(PropHeadlessData, bases.toSlice(), "S")

    let it = unwrap findFieldItem(prop, #nameof(PropHeadlessData.count))

    deref cast(*s32, unwrap it.data) = 100     // edit instance 0; hasChanged propagates
    prop.commitItemChange(it)
    Swag.require(t0.count == 100 and t1.count == 100)

    prop.undo()
    Swag.require(t0.count == 42 and t1.count == 42)
    prop.redo()
    Swag.require(t0.count == 100 and t1.count == 100)
}

// Ctrl+Z / Ctrl+Y (and Ctrl+Shift+Z) drive undo/redo while the grid is in navigation mode.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 320)
    var data: PropHeadlessData
    let prop = Properties.create(ref host.root, {0, 0, 240, 300})
    prop.addStruct(data)
    prop.focusNavigation()

    let it = unwrap findFieldItem(prop, #nameof(PropHeadlessData.count))
    deref cast(*s32, unwrap it.data) = 100
    prop.commitItemChange(it)
    Swag.require(data.count == 100)

    host.keyPress(Input.Key.Z, Input.KeyModifiers.Control)
    Swag.require(data.count == 42)
    host.keyPress(Input.Key.Y, Input.KeyModifiers.Control)
    Swag.require(data.count == 100)
    host.keyPress(Input.Key.Z, Input.KeyModifiers.Control)
    Swag.require(data.count == 42)
    host.keyPress(Input.Key.Z, Input.KeyModifiers.Control | Input.KeyModifiers.Shift)
    Swag.require(data.count == 100)
}

// --- Nested subgroups (#3) and decorators (#5) ------------------------------

struct PropDecorData
{
    #[Category("Transform")]
    px: s32 = 1

    #[Category("Transform/Advanced")]
    shear: s32 = 2

    #[Category("Physics")]
    #[Heading("Body")]
    #[Gap(16)]
    #[HelpBox("Affects simulation")]
    mass: s32 = 3
}

// A "/"-separated Category opens nested subgroups (the shared prefix is reused across siblings),
// and the Heading / Gap / HelpBox decorators inject header / spacer / note rows above the field.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 480)
    var data: PropDecorData
    let prop = Properties.create(ref host.root, {0, 0, 340, 460}, .Grid)
    prop.addStruct(data, "S")
    prop.edView.sendResizeEvent()

    // Nested categories: Transform is a top-level group (level 0); Advanced is nested under it
    // (level 1, reusing the same Transform header); Physics is a second top-level group (level 0).
    let transform = unwrap findFieldItem(prop, "Transform")
    let advanced  = unwrap findFieldItem(prop, "Advanced")
    let physics   = unwrap findFieldItem(prop, "Physics")
    Swag.require(transform.flags.has(.Category) and transform.level == 0)
    Swag.require(advanced.flags.has(.Category) and advanced.level == 1)
    Swag.require(physics.flags.has(.Category) and physics.level == 0)
    Swag.require(advanced.parent == transform)     // subgroup nested under its prefix

    // Fields indent with their group depth: a top-level field is at indent 0, a subgroup field one
    // step further, and the subgroup header lines up with the fields it groups.
    let px    = unwrap findFieldItem(prop, #nameof(PropDecorData.px))
    let shear = unwrap findFieldItem(prop, #nameof(PropDecorData.shear))
    Swag.require(prop.itemIndent(px) == 0)
    Swag.require(prop.itemIndent(transform) == 0)
    Swag.require(prop.itemIndent(shear) > prop.itemIndent(px))
    Swag.require(prop.itemIndent(advanced) == prop.itemIndent(shear))     // subgroup header aligns with its field

    // The three decorators on 'mass' produced three extra rows before it, all under Physics.
    var spacer, heading, note: maybe *PropertiesItem
    for it in prop.items
    {
        let item = unwrap it
        if item.flags.has(.Spacer)
        {
            spacer = item
        }

        if item.flags.has(.Header)
        {
            heading = item
        }

        if item.flags.has(.Note)
        {
            note = item
        }
    }

    let spacerIt  = unwrap spacer
    let headingIt = unwrap heading
    let noteIt    = unwrap note
    Swag.require(headingIt.parent == physics and spacerIt.parent == physics and noteIt.parent == physics)
    Swag.require(headingIt.typeValue.name == "Body")
    Swag.require(spacerIt.line.position.height == 16)     // Gap(16)
    Swag.require((noteIt.label != null))     // the info bar label

    // Decorators are inert: not focusable and never expandable.
    Swag.require(headingIt.flags.has(.NoFocus) and spacerIt.flags.has(.NoFocus) and noteIt.flags.has(.NoFocus))
    Swag.require(headingIt.numChilds == 0 and spacerIt.numChilds == 0 and noteIt.numChilds == 0)
}

struct PropHeadlessFontStyleData
{
    style = Pixel.FontFamilyStyle.Regular
}

struct PropHeadlessPanelStringData
{
    #[Properties.Name("A longer dynamic field name")]
    dynamic: String

    #[Properties.Name("Fixed text"), Properties.EditSize(420)]
    fixed: string = "Read only"
}

// Panel string fields keep a persistent, aligned label. A placeholder stops naming a field as
// soon as it contains a value, and the static-string variant must not fall back to a stacked row.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 260)

    var data: PropHeadlessPanelStringData
    data.dynamic = "Editable"
    let prop = Properties.create(ref host.root, {0, 0, 300, 240}, kind: .Panel)
    prop.addStruct(data)
    host.root.applyLayout()
    host.pump()

    let dynamic     = unwrap findFieldItem(prop, #nameof(PropHeadlessPanelStringData.dynamic))
    let fixed       = unwrap findFieldItem(prop, #nameof(PropHeadlessPanelStringData.fixed))
    let dynamicCtrl = assume cast (*EditCtrl, dynamic.line.children[1])
    let fixedCtrl   = assume cast (*EditCtrl, fixed.line.children[1])
    Swag.require(not dynamic.label.isVisible() and not fixed.label.isVisible())
    Swag.require(dynamicCtrl.label.text() == "A longer dynamic field name" and
                 fixedCtrl.label.text() == "Fixed text")
    Swag.require(dynamicCtrl.label.flags.has(.Ellipsis) and
                 dynamicCtrl.label.toolTip == dynamicCtrl.label.text())
    Swag.require(dynamicCtrl.label.position.width == fixedCtrl.label.position.width)
    Swag.require(dynamicCtrl.edit.position.x == fixedCtrl.edit.position.x)
    Swag.require(dynamicCtrl.edit.text() == "Editable" and fixedCtrl.edit.text() == "Read only")
    Swag.require(fixedCtrl.edit.flags.has(.ReadOnly))
    Swag.require(fixedCtrl.edit.position.right() <= fixedCtrl.position.width)

    prop.setPosition({0, 0, 520, 240})
    Swag.require(prop.captionWidth(dynamicCtrl.label) <= dynamicCtrl.label.position.width -
                 dynamicCtrl.label.textPadding.z)
    Swag.require(dynamicCtrl.label.toolTip.isEmpty())
    Swag.require(dynamicCtrl.edit.position.x == fixedCtrl.edit.position.x)
    Swag.require(dynamicCtrl.edit.position.right() <= dynamicCtrl.position.width)
    Swag.require(fixedCtrl.edit.position.right() <= fixedCtrl.position.width)
    prop.setPosition({0, 0, 700, 240})
    Swag.require(fixedCtrl.edit.position.width == 420)
}

// The FontFamilyStyle editor is one row of four segments, each lettered "Aa" in the style it
// stands for; choosing one writes that style, and the row follows the field.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 320)
    var data: PropHeadlessFontStyleData
    let prop = Properties.create(ref host.root, {0, 0, 240, 300}, kind: .Panel)
    prop.addStruct(data)
    host.root.applyLayout()
    host.pump()

    // items[0] is the implicit section.
    let item  = unwrap prop.items[1]
    let combo = item.comboBox
    Swag.require(combo != null and combo.flags.has(.Segmented) and combo.items.count == 4)
    for style, i in [FontFamilyStyle.Regular, FontFamilyStyle.Bold, FontFamilyStyle.Italic, FontFamilyStyle.BoldItalic]
    {
        Swag.require(combo.items[i]!.fontStyle == style)
    }

    combo.setSelectedIndex(1)
    Swag.require(data.style == .Bold)
    combo.setSelectedIndex(3)
    Swag.require(data.style == .BoldItalic)
    combo.setSelectedIndex(0)
    Swag.require(data.style == .Regular)

    data.style = .Italic
    prop.refresh()
    Swag.require(combo.selectedIndex == 2)
}

struct PropHeadlessUsingBase
{
    baseVal: s32
}

struct PropHeadlessUsingDerived
{
    using base: PropHeadlessUsingBase
    ownVal:     s32
}

// usingFieldsLast walks the struct's own fields before recursing into its 'using'
// bases, so a derived type edits its most specific fields first.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 320)

    func indexOf(prop: *Properties, name: string)->u64
    {
        for item, idx in prop.items
        {
            if item!.typeValue.name == name
            {
                return idx
            }
        }

        Swag.require(false)
        return 0
    }

    var data: PropHeadlessUsingDerived

    // Declaration order by default: the 'using' base fields come first
    let prop0 = Properties.create(ref host.root, {0, 0, 240, 300})
    prop0.addStruct(data)
    Swag.require(indexOf(prop0, "baseVal") < indexOf(prop0, "ownVal"))

    // Most specific first with usingFieldsLast
    let prop1 = Properties.create(ref host.root, {0, 0, 240, 300})
    prop1.setUsingFieldsLast(true)
    prop1.addStruct(data)
    Swag.require(indexOf(prop1, "ownVal") < indexOf(prop1, "baseVal"))
}

enum PropFilterChoice
{
    Hidden
    Low
    Medium
    High
}

struct PropFilterData
{
    choice = PropFilterChoice.Medium
}

// An enum value outside the declared cases must not masquerade as the first choice.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 320)

    var data: PropHeadlessEnumData
    deref cast(*u32, ref data.choice) = 99

    let prop = Properties.create(ref host.root, {0, 0, 240, 300})
    prop.addStruct(data)

    let item = unwrap prop.items[1]
    Swag.require(item.comboBox != null)
    Swag.require(item.comboBox.selectedIndex == Swag.U32.Max)
}

// Double-clicking an inter-row gap clears the selection without dereferencing a missing row.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 320)

    var data: PropHeadlessData
    let prop = Properties.create(ref host.root, {0, 0, 240, 300}, .Panel)
    prop.addStruct(data)
    prop.edView.sendResizeEvent()

    var point: Math.Point
    var foundGap = false
    for index in 0 until prop.items.count - 1
    {
        let row  = prop.items[index]!.line
        let next = prop.items[index + 1]!.line
        if next.position.y <= row.position.bottom()
        {
            continue
        }

        let gapY = (row.position.bottom() + next.position.y) * 0.5
        point = prop.edView.localToSurface(Math.Point{prop.edView.position.width * 0.5, gapY})
        prop.surface!.surfaceToScreen(ref point)
        foundGap = true
        break
    }

    Swag.require(foundGap)

    let selectedRow   = prop.items[1]!.line
    var selectedPoint = prop.edView.localToSurface(Math.Point{
        prop.edView.position.width * 0.5,
        selectedRow.position.y + selectedRow.position.height * 0.5})
    prop.surface!.surfaceToScreen(ref selectedPoint)
    host.click(selectedPoint)
    Swag.require(prop.selItem == prop.items[1])

    host.click(point)
    Swag.require(not prop.selItem)

    host.doubleClick(point)
    Swag.require(not prop.selItem)
}

struct PropFilterHost {}

impl IPropertyNotify for PropFilterHost
{
    mtd impl isEnumValueVisible(_: *Properties, _: *PropertiesItem, enumValue: Swag.TypeValue)->bool => enumValue.name != "Hidden"
}

// The host notify can hide enum values (isEnumValueVisible): the combo omits them and
// the selection/write-back mapping stays correct through the remaining entries.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 320)
    var data: PropFilterData
    var ntfy: PropFilterHost
    let prop = Properties.create(ref host.root, {0, 0, 240, 300})
    prop.setNotify(ref ntfy)
    prop.addStruct(data)

    let item = unwrap prop.items[1]
    Swag.require((item.comboBox != null))
    Swag.require(item.comboBox.items.count == 3)

    // Medium is enum value 2 but combo slot 1 (Hidden is filtered out)
    Swag.require(item.comboBox.selectedIndex == 1)

    // Selecting the last combo slot writes the matching enum value back
    item.comboBox.setSelectedIndex(2)
    Swag.require(data.choice == .High)
    item.comboBox.setSelectedIndex(0)
    Swag.require(data.choice == .Low)
}

// A String field naming a document, and one holding free text beside it.
struct PropDropData
{
    #[Properties.Name("Source"), Properties.FilePath]
    source: String

    #[Properties.Name("Note")]
    note: String
}

// A file dropped on a FilePath field fills it, and commits with the focus like a typed value.
#test
{
    // The focused editor commits during host teardown, while its data is still alive.
    var data: PropDropData
    var host: Testing.HeadlessHost
    host.setup(420, 200)
    let prop = Properties.create(ref host.root, {0, 0, 420, 200}, .List)
    prop.addStruct(data, "S")
    prop.edView.sendResizeEvent()
    host.root.applyLayout()
    host.pump()

    let sourceItem = unwrap findFieldItem(prop, "source")
    let noteItem   = unwrap findFieldItem(prop, "note")

    Swag.require(host.dropFilesOnWnd(sourceItem.editBox, ["c:/assets/mesh.obj"]) == DropEffect.Copy)
    Swag.require(sourceItem.editBox.text() == "c:/assets/mesh.obj")

    // The editor holds it until the focus leaves, which is when a typed value lands too.
    prop.validateDynamicString(sourceItem)
    Swag.require(data.source == "c:/assets/mesh.obj")

    // A field that did not ask for paths refuses them and keeps what it had.
    Swag.require(host.dropFilesOnWnd(noteItem.editBox, ["c:/assets/mesh.obj"]) == DropEffect.None)
    Swag.require(noteItem.editBox.text() == "")
}

struct PropSameCategData
{
    #[Properties.Category("Debug"), Properties.Name("First"), Properties.Description("A long description that should wrap over the full control width, not over the value column")]
    first: bool
    #[Properties.Category("Debug"), Properties.Name("Second")]
    second: bool
    #[Properties.Category("Debug"), Properties.Name("Third")]
    third: bool
}

// Consecutive fields sharing the same Category reuse the open header instead of
// creating new segments (regression: the empty 'until' range used to panic).
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    var data: PropSameCategData
    let opt = PropertiesCtrl.create(ref host.root, flags: .SectionTabs | .SearchBar)
    opt.dockStyle = .Center
    opt.addStruct(data, "Application")

    host.root.applyLayout()
    host.pump()

    // One section + one category header + the three fields
    var categs = 0
    for item in opt.properties.items
    {
        if item!.flags.has(.Category)
        {
            categs += 1
        }
    }

    Swag.require(categs == 1)
    Swag.require(opt.properties.items.count == 5)

    // The bool description spans the control width, not the value column
    var descItem: maybe *PropertiesItem
    for item in opt.properties.items
    {
        if item!.typeValue.name == "first"
        {
            descItem = item
        }
    }

    let descIt = unwrap descItem
    Swag.require((descIt.checkBox != null))
    Swag.require(descIt.checkBox.parent!.position.width > cast(f32, opt.properties.editorWidth))
}

enum PropAlignChoice { A, B, C }

struct PropAlignData
{
    #[Properties.Name("Slide"), Properties.SliderMinMax(0, 100)]
    slide: f32 = 10
    #[Properties.Name("Choice")]
    choice = PropAlignChoice.A
    #[Properties.Name("Count")]
    count: s32 = 5
}

// List mode: every value editor (slider, combo, edit box) shares the same fixed edit
// width, so their right edges line up — and stay lined up after the control is resized
// (regression: anchored widths drifted with the resize history).
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    var data: PropAlignData
    let prop = Properties.create(ref host.root, {0, 0, 400, 560}, .List)
    prop.addStruct(data, "S")
    host.root.applyLayout()
    host.pump()

    func assertAligned(prop: *Properties)
    {
        var right = -1.0_f32
        for item in prop.items
        {
            let it = unwrap item
            var w: maybe *Wnd
            if it.sliderBox != null
            {
                w = it.sliderBox
            }
            else if it.comboBox != null
            {
                w = it.comboBox
            }
            else if it.editBox != null
            {
                w = it.editBox
            }

            if not w
            {
                continue
            }

            let wnd = w
            if right < 0
            {
                right = wnd.position.right()
            }

            Swag.require(Math.isEqualEpsilon(wnd.position.right(), right, 0.01))
        }

        Swag.require(right > 0)
    }

    assertAligned(prop)

    // Grow then shrink the control: the editors must not drift
    prop.setPosition({0, 0, 760, 560})
    host.root.applyLayout()
    host.pump()
    assertAligned(prop)

    prop.setPosition({0, 0, 300, 560})
    host.root.applyLayout()
    host.pump()
    assertAligned(prop)
}

// A field the resolver claims shows its answer; a field it declines keeps the declared
// wording, and the module's own strings answer after it.
#test
{
    // Whatever this test installs, the next one starts with the declared strings.
    defer Properties.setTextResolver(null)

    Swag.require(Properties.resolveText("Thickness") == "Thickness")

    Properties.setTextResolver(func(key: string)->maybe string
    {
        switch key
        {
        case "Thickness": return "Epaisseur"
        case "Debug":     return "Diagnostics"
        }

        return null
    })

    Swag.require(Properties.resolveText("Thickness") == "Epaisseur")
    Swag.require(Properties.resolveText("Count") == "Count")

    // An installed resolver outranks the module's own wording for the same key, and the
    // module still answers for the keys the resolver declines.
    Swag.require(Properties.resolveText("Debug") == "Diagnostics")
    Swag.require(Properties.resolveText("Show Clip Rect") == strings().prop_ShowClipRect)

    Properties.setTextResolver(null)
    Swag.require(Properties.resolveText("Thickness") == "Thickness")
}

// Every generated row goes through the resolver: the field label, the category header,
// and the two entries of a boolean combo.
#test
{
    defer Properties.setTextResolver(null)
    Properties.setTextResolver(func(key: string)->maybe string
    {
        switch key
        {
        case "Numbers":  return "Nombres"
        case "Count":    return "Nombre"
        case "Straight": return "Droite"
        case "Bezier":   return "Courbe"
        }

        return null
    })

    var host: Testing.HeadlessHost
    host.setup(600, 400)

    var data: PropHeadlessResolvedData
    let prop = Properties.create(ref host.root, {0, 0, 560, 360})
    prop.addStruct(data)
    host.root.applyLayout()
    host.pump()

    var sawCategory, sawLabel, sawCombo = false
    for item in prop.items
    {
        let it = unwrap item
        if it.label == null
        {
            continue
        }

        if it.label.text() == "NOMBRES"
        {
            sawCategory = true
        }

        if it.label.text() == "Nombre"
        {
            sawLabel = true
        }

        if it.comboBox != null and
           it.comboBox.items.count == 2 and
           it.comboBox.items[0]!.name.text == "Droite"
        {
            sawCombo = true
        }
    }

    Swag.require(sawCategory)
    Swag.require(sawLabel)
    Swag.require(sawCombo)
}

// Filtering is stronger than the persisted disclosure state: a match remains reachable through
// a collapsed branch, and clearing the query restores that branch to its previous state.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 320)

    var data: PropHeadlessGroupedData
    let prop = Properties.create(ref host.root, {0, 0, 340, 300}, .Grid)
    prop.addStruct(data, "Settings")

    let numbers = unwrap findFieldItem(prop, "Numbers")
    let count   = unwrap findFieldItem(prop, #nameof(PropHeadlessGroupedData.count))
    prop.collapseAll()
    Swag.require(not numbers.flags.has(.Expanded) and not count.line.isVisible())

    prop.setFilter("Count")
    Swag.require(numbers.line.isVisible() and count.line.isVisible())
    Swag.require(not numbers.flags.has(.Expanded))

    prop.setFilter("")
    Swag.require(not numbers.flags.has(.Expanded) and not count.line.isVisible())
}

// A search counts the fields it found by their own words, and finds where in the name to mark.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 320)

    var data: PropHeadlessGroupedData
    let prop = Properties.create(ref host.root, {0, 0, 340, 300}, .Grid)
    prop.addStruct(data, "Settings")
    Swag.require(prop.matchCount() == 0)

    let count = unwrap findFieldItem(prop, #nameof(PropHeadlessGroupedData.count))
    prop.setFilter("OUN")
    Swag.require(prop.matchCount() == 1)
    Swag.require(prop.matchesName(count))
    discard host.render()

    prop.setFilter("nothing of the kind")
    Swag.require(prop.matchCount() == 0)
}

// The modified-only view composes with default tracking and updates immediately when an edit is
// reset. expandModified opens only the path that contains the changed field.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 360)

    var data: PropHeadlessGroupedData
    let prop = Properties.create(ref host.root, {0, 0, 340, 340}, .Grid)
    prop.addStruct(data, "Settings")

    let count   = unwrap findFieldItem(prop, #nameof(PropHeadlessGroupedData.count))
    let enabled = unwrap findFieldItem(prop, #nameof(PropHeadlessGroupedData.enabled))
    let numbers = unwrap findFieldItem(prop, "Numbers")
    let flags   = unwrap findFieldItem(prop, "Flags")

    data.enabled = false
    prop.updateStates()
    Swag.require(enabled.isModified and not count.isModified)

    prop.collapseAll()
    prop.expandModified()
    Swag.require(not numbers.flags.has(.Expanded) and flags.flags.has(.Expanded))
    Swag.require(not count.line.isVisible() and enabled.line.isVisible())

    prop.expandAll()
    Swag.require(count.line.isVisible() and enabled.line.isVisible())

    prop.setModifiedOnly(true)
    Swag.require(prop.modifiedOnly)
    Swag.require(not count.line.isVisible() and enabled.line.isVisible())

    prop.resetItemDefault(enabled)
    Swag.require(not enabled.isModified and not enabled.line.isVisible())
    prop.setModifiedOnly(false)
    Swag.require(count.line.isVisible() and enabled.line.isVisible())
}

// Returns the count the section list writes after the section `index`.
func sectionCountText(ctrl: *PropertiesCtrl, index: u64)->string => ctrl.sectionLines[index].items[1]!.name.text

// The editor changes presentation at run time: the rows are built again from the same
// structure, with its values and the search in force, and the section list counts the fields
// each section lets through.
#test
{
    var host: Testing.HeadlessHost
    host.setup(720, 520)

    var data: PropCtrlGoldenData
    data.opacity = 0.4
    let ctrl = PropertiesCtrl.create(ref host.root, {0, 0, 720, 520}, .Grid, .SectionNavigation | .SearchBar)
    ctrl.addStruct(data)
    host.root.applyLayout()
    host.pump()

    Swag.require(ctrl.sectionLines.count == 6)
    let firstSection = String.from(ctrl.sectionLines[0].items[0]!.name.text)
    ctrl.setSectionIcon(firstSection, host.theme.icon(.Options, 16))
    Swag.require(ctrl.sectionLines[0].items[0]!.icon.isValid() and ctrl.list.isLineSelected(0))
    for expected, index in ["2", "2", "1", "2", "1", "1"]
    {
        Swag.require(sectionCountText(ctrl, index) == expected)
    }

    ctrl.search.setText("op")
    Swag.require(ctrl.properties.matchCount() == 3)
    for expected, index in ["2", "0", "0", "1", "1", "0"]
    {
        Swag.require(sectionCountText(ctrl, index) == expected)
    }

    for kind in [PropertiesKind.Panel, .List, .Condensed, .Grid]
    {
        ctrl.setKind(kind)
        host.root.applyLayout()
        host.pump()
        Swag.require(ctrl.properties.kind == kind and ctrl.properties.matchCount() == 3)
        Swag.require(ctrl.sectionLines.count == 6 and sectionCountText(ctrl, 3) == "1")
        Swag.require(ctrl.sectionLines[0].items[0]!.icon.isValid())

        // A slider shows the value the data holds, whatever the presentation.
        let opacity = unwrap findFieldItem(ctrl.properties, #nameof(PropCtrlGoldenData.opacity))
        Swag.require(opacity.sliderBox != null and Math.abs(opacity.sliderBox.value() - 0.4) < 0.001)
    }

    ctrl.search.setText("")
    Swag.require(sectionCountText(ctrl, 1) == "2")
}

// Submitting a live filter leaves the property dialog open and keeps the query in effect.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 440)

    let dlg = Dialog.create(ref host.surface, 440, 320, title: "Options")
    dlg.addButton("Done", Dialog.BtnNo)
    dlg.addButton("Close", Dialog.BtnCancel, true)

    var data: PropHeadlessData
    let ctrl = PropertiesCtrl.create(dlg.createContentView(), flags: .SectionTabs | .SearchBar)
    ctrl.dockStyle = .Center
    ctrl.addStruct(data, "General")

    var checked: bool
    host.app.sigFrame += func|ref host, ctrl, ref checked|(_)
    {
        if checked
        {
            return
        }

        checked = true
        ctrl.search.setFocus()
        ctrl.search.setText("count")
        host.keyPress(.Return)
        Swag.require(not ctrl.search.hasFocus() and ctrl.properties.matchCount() == 1)
        Swag.require(ctrl.search.text() == "count")

        ctrl.search.setFocus()
        host.keyPress(.Escape)
        Swag.require(not ctrl.search.hasFocus() and ctrl.search.text() == "count")
        Swag.require(host.clickModalButton(Dialog.BtnNo))
    }

    let result = dlg.doModal()
    Swag.require(checked and result == Dialog.BtnNo)
}

// The same section icon also survives a tabbed grid's presentation changes.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 440)
    var data: PropHeadlessData
    let ctrl = PropertiesCtrl.create(ref host.root, flags: .SectionTabs | .SearchBar)
    ctrl.addStruct(data, "General")
    ctrl.setSectionIcon("General", host.theme.icon(.Options, 16))
    Swag.require(ctrl.tab.items[1]!.icon.isValid())
    ctrl.tab.setSelectedIndex(1)
    Swag.require(ctrl.properties.currentSectionIndex == 0)
    ctrl.setKind(.Grid)
    Swag.require(ctrl.tab.items[1]!.icon.isValid())
    Swag.require(ctrl.tab.selectedIndex == 0 and
                 ctrl.properties.currentSectionIndex >= ctrl.properties.sections.count)

    // Clearing the tab bar emits an empty selection while the sections are rebuilt.
    ctrl.clear()
    Swag.require(ctrl.properties.sections.isEmpty() and ctrl.tab.items.count == 1)
    ctrl.addStruct(data, "General")
    ctrl.tab.setSelectedIndex(1)
    Swag.require(ctrl.properties.currentSectionIndex == 0)
}

// The marks of a row in each presentation: a slider reads its value as a figure with no box
// until it is edited, a Condensed warning is a stroke in the margin that says its words on
// hover, and a changed field of a panel names itself with its own control.
#test
{
    for kind in [PropertiesKind.List, .Grid, .Condensed, .Panel]
    {
        var host: Testing.HeadlessHost
        host.setup(520, 620)

        var data: PropGoldenData
        data.opacity = 0.4
        data.caption = "Main card of the dashboard, in its long version"
        let ctrl = PropertiesCtrl.create(ref host.root, {0, 0, 520, 620}, kind, .None)
        ctrl.addStruct(data, "Inspector")
        host.root.applyLayout()
        host.pump()

        let opacity = unwrap findFieldItem(ctrl.properties, #nameof(PropGoldenData.opacity))
        Swag.require(opacity.isModified and
                     opacity.sliderBox != null and
                     opacity.sliderBox.edit.form == .Transparent)

        let caption = unwrap findFieldItem(ctrl.properties, #nameof(PropGoldenData.caption))
        Swag.require(caption.validation == .Warning and caption.validationLabel != null)
        Swag.require(ctrl.properties.marksInMargin(caption) == (kind == .Condensed))
        Swag.require(caption.validationLabel.isVisible() == (kind != .Condensed))

        // A panel names a field with its control, from the leading edge, where its mark follows.
        if kind == .Panel
        {
            Swag.require(opacity.sliderBox.label.textHorizontalAlignment == .Left)
        }
    }
}
