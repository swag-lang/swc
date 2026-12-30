#global private

using Swag, Core

// Clicks the row at `index`.
func clickRow(host: *Testing.HeadlessHost, list: *ListCtrl, index: u32, modifiers = Input.KeyModifiers.None, x = 150_f32)
{
    let position = list.listView.surfaceRect()
    let y        = (index + 0.5) * list.lineHeight() - list.scrollWnd.scrollPosition().y
    host.click({position.x + x, position.y + y}, modifiers: modifiers)
}

func requireSelection(list: *ListCtrl, names: string)
{
    var result: String
    for line in list.selectedLines()
    {
        result += line!.itemAt(0).name.text.toString()
    }

    Swag.require(result == names)
}

func createLetters(host: *Testing.HeadlessHost, names: string)->*ListCtrl
{
    host.setup(240, 400)
    let list = ListCtrl.createSimple(ref host.root, {0, 0, 220, 380})
    list.setSelectionMode(.Multi)
    for i in names.count
    {
        list.createLine(names[i until i + 1])
    }

    list.computeLayout()
    host.root.applyLayout()
    host.focus(list.listView)
    return list
}

// Clicks with Shift all extend the range from the row where it started, and so do the keys after them.
#test
{
    var host: Testing.HeadlessHost
    let list = createLetters(ref host, "abcdefg")
    clickRow(ref host, list, 3)
    clickRow(ref host, list, 5, .Shift)
    requireSelection(list, "def")
    clickRow(ref host, list, 1, .Shift)
    requireSelection(list, "bcd")
    host.keyPress(.Up, .Shift)
    requireSelection(list, "abcd")

    // A plain click starts another range.
    clickRow(ref host, list, 6)
    clickRow(ref host, list, 5, .Shift)
    requireSelection(list, "fg")
}

// The start of the range follows its row when the rows move.
#test
{
    var host: Testing.HeadlessHost
    let list = createLetters(ref host, "gfedcba")
    clickRow(ref host, list, 1)
    host.keyPress(.Down, .Shift)
    requireSelection(list, "fe")

    // f is now the sixth row and e, which has the focus, the fifth.
    list.sort(0)
    host.keyPress(.Up, .Shift)
    requireSelection(list, "fed")
}

// Collapsing hides the rows that were shown, whatever was added under their parent since.
#test
{
    var host: Testing.HeadlessHost
    let list = createLetters(ref host, "abc")
    let root = unwrap list.lineAt(0)
    list.createLine("a1", parentLine: root)
    list.expand(root)
    list.createLine("a2", parentLine: root)
    Swag.require(list.lineCount() == 4)
    list.collapse(root)
    Swag.require(list.lineCount() == 3)
    Swag.require(list.lineAt(1)!.itemAt(0).name.text == "b" and list.lineAt(2)!.itemAt(0).name.text == "c")
    list.expand(root)
    Swag.require(list.lineCount() == 5)
}

// Checking a selection with the mouse leaves its rows without a box alone, as the keyboard does.
#test
{
    var host: Testing.HeadlessHost
    let list = createLetters(ref host, "abc")
    list.lineAt(0)!.canCheck = true
    list.lineAt(2)!.canCheck = true
    list.selectLines(0, 2)
    clickRow(ref host, list, 0, x: 6)
    Swag.require(list.checkedLines().count == 2)
    Swag.require(list.isLineChecked(0) and not list.isLineChecked(1) and list.isLineChecked(2))
}
