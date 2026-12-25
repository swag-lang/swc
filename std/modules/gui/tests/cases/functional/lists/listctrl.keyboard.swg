#global private

using Swag, Core, Pixel

// Two sections around a separator, with one branch open: what a places panel shows.
struct KeyboardList
{
    host:      Testing.HeadlessHost
    late list: *ListCtrl
    changes:   u32
}

impl KeyboardList
{
    // Rows: 0 Pinned (heading), 1 Music, 2 Drives (heading), 3 Data, 4 Archive, 5 Maps,
    // 6 separator, 7 Élan, 8 my notes, 9 Mail.
    mtd setup(flags: ListFlags)
    {
        .host.setup(240, 400)
        with .list = ListCtrl.createSimple(ref .host.root, {0, 0, 220, 380})
        {
            .updateFlags(add: flags)
            .createSectionHeading("Pinned")
            .createLine("Music")
            .createSectionHeading("Drives")
            let data = .createLine("Data")
            .createLine("Archive", parentLine: data)
            .createLine("Maps", parentLine: data)
            let rule = .createLine("mark")
            rule.separator = true
            .createLine("Élan")
            .createLine("my notes")
            .createLine("Mail")
            .computeLayout()
            .expand(data)
            .sigSelectionChanged += func|keyboard = me|(_) { keyboard.changes += 1 }
        }

        .host.root.applyLayout()
        .host.focus(.list.listView)
        .host.finishAnimations()

        // Letters typed one after the other are one word however long the machine takes.
        .list.listView.typeAheadDelay = Swag.U64.Max
    }

    mtd typeKey(key: Input.Key, character: rune, modifiers: Input.KeyModifiers = None)
    {
        .host.keyPress(key, modifiers)
        .host.sendRune(key, character, modifiers)
    }

    // Ends the prefix, as a pause in typing does.
    mtd waitTyping()
    {
        .list.listView.typed.clear()
    }
}

// Left and Right fold, then walk: to the parent row, and to the first child row.
#test
{
    var keyboard: KeyboardList
    keyboard.setup(.BranchKeys)
    let list = keyboard.list
    list.setFocusedIndex(5)

    keyboard.host.keyPress(.Left)
    Swag.require(list.focusIndex == 3 and list.isLineSelected(3) and list.lineCount() == 10)
    keyboard.host.keyPress(.Left)
    Swag.require(list.focusIndex == 3 and list.lineCount() == 8)
    keyboard.host.keyPress(.Left)
    Swag.require(list.focusIndex == 3 and list.lineCount() == 8)

    keyboard.host.keyPress(.Right)
    Swag.require(list.focusIndex == 3 and list.lineCount() == 10)
    keyboard.host.keyPress(.Right)
    Swag.require(list.focusIndex == 4 and list.isLineSelected(4))
    keyboard.host.keyPress(.Right)
    Swag.require(list.focusIndex == 4)

    // The window around the list may read these as Back and Forward.
    keyboard.host.keyPress(.Left, .Alt)
    keyboard.host.keyPress(.Left, .Control)
    Swag.require(list.focusIndex == 4 and list.lineCount() == 10)
}

// Without the option Left and Right only fold.
#test
{
    var keyboard: KeyboardList
    keyboard.setup(.None)
    let list = keyboard.list
    list.setFocusedIndex(5)
    keyboard.host.keyPress(.Left)
    Swag.require(list.focusIndex == 5 and list.lineCount() == 10)

    list.setFocusedIndex(3)
    keyboard.host.keyPress(.Right)
    Swag.require(list.focusIndex == 3 and list.lineCount() == 10)
    keyboard.host.keyPress(.Left)
    Swag.require(list.focusIndex == 3 and list.lineCount() == 8)
}

// A branch read on demand announces its expansion once. Right waits on it until its rows are there.
#test
{
    var expansions: u32
    var keyboard:   KeyboardList
    keyboard.setup(.BranchKeys)
    let list = keyboard.list
    let lazy = list.createLine("Lazy")
    lazy.forceExpandMark = true
    list.computeLayout()
    let row = list.lineCount() - 1
    list.setFocusedIndex(row)

    list.sigExpanded += func|ref expansions|(_, _) { expansions += 1 }
    keyboard.host.keyPress(.Right)
    keyboard.host.keyPress(.Right)
    Swag.require(expansions == 1 and lazy.expanded and list.focusIndex == row)

    // The rows arrive the way a folder tree adds them.
    list.collapse(lazy)
    lazy.forceExpandMark = false
    list.createLine("Child", parentLine: lazy)
    list.expand(lazy)
    keyboard.host.keyPress(.Right)
    Swag.require(list.focusIndex == row + 1)
    Swag.require(list.focusedLine()!.itemAt(0).name.text == "Child")

    // A branch that turned out empty shows no mark, so Left leaves it at once.
    let empty = unwrap list.focusedLine()
    empty.expanded = true
    keyboard.host.keyPress(.Left)
    Swag.require(list.focusedLine() == lazy)
}

// One letter goes to the next row it starts, past headings and separators, and wraps around.
#test
{
    var keyboard: KeyboardList
    keyboard.setup(.TypeAhead)
    let list = keyboard.list
    for row in [1_u32, 5, 8, 9, 1]
    {
        keyboard.typeKey(.M, 'm'_rune)
        Swag.require(list.focusIndex == row and list.isLineSelected(row))
    }

    // Both "Drives" and "Pinned" are headings: only "Data" answers D, and nothing answers P.
    keyboard.waitTyping()
    keyboard.typeKey(.D, 'd'_rune)
    Swag.require(list.focusIndex == 3)
    keyboard.waitTyping()
    keyboard.typeKey(.P, 'p'_rune)
    Swag.require(list.focusIndex == 3)

    // Case does not matter, outside ASCII either.
    keyboard.waitTyping()
    keyboard.host.sendRune(.None, 'é'_rune)
    Swag.require(list.focusIndex == 7)
}

// Letters typed in quick succession make one prefix, a space included, and a pause starts another.
#test
{
    var keyboard: KeyboardList
    keyboard.setup(.TypeAhead)
    let list = keyboard.list
    keyboard.typeKey(.M, 'm'_rune)
    Swag.require(list.focusIndex == 1)
    keyboard.typeKey(.A, 'A'_rune, .Shift)
    Swag.require(list.focusIndex == 5)
    keyboard.typeKey(.I, 'i'_rune)
    Swag.require(list.focusIndex == 9)

    keyboard.waitTyping()
    keyboard.typeKey(.A, 'a'_rune)
    Swag.require(list.focusIndex == 4)

    keyboard.waitTyping()
    keyboard.typeKey(.M, 'm'_rune)
    keyboard.typeKey(.Y, 'y'_rune)
    keyboard.typeKey(.Space, ' '_rune)
    keyboard.typeKey(.N, 'n'_rune)
    Swag.require(list.focusIndex == 8 and list.listView.typed == "my n")

    // Moving with the arrows ends the prefix, so the next letter is a first letter.
    keyboard.host.keyPress(.Up)
    keyboard.host.keyPress(.Up)
    keyboard.typeKey(.A, 'a'_rune)
    Swag.require(list.focusIndex == 4)
}

// Space folds the focused branch again as soon as no prefix is in progress.
#test
{
    var keyboard: KeyboardList
    keyboard.setup(.TypeAhead)
    let list = keyboard.list
    keyboard.typeKey(.D, 'd'_rune)
    keyboard.typeKey(.Space, ' '_rune)
    Swag.require(list.focusIndex == 3 and list.lineCount() == 10)

    keyboard.waitTyping()
    keyboard.typeKey(.Space, ' '_rune)
    Swag.require(list.focusIndex == 3 and list.lineCount() == 8 and list.listView.typed.isEmpty())
}

// Letters reach the shortcuts of the window around the list unless the list reads typed text, and
// always do with Control or Alt held.
#test
{
    for typing in [false, true]
    {
        var keys, characters: u32
        var keyboard:         KeyboardList
        keyboard.setup(typing ? .TypeAhead : .None)
        let list = keyboard.list
        keyboard.host.root.hookOnEvent = func|ref keys, ref characters|(_, evt)
        {
            if evt is KeyEvent as key
            {
                keys       += key.kind == .Pressed ? 1 : 0
                characters += key.kind == .Character ? 1 : 0
            }

            return false
        }

        list.setFocusedIndex(1)
        keyboard.typeKey(.D, 'd'_rune)
        Swag.require(keys == (typing ? 0 : 1) and characters == (typing ? 0 : 1))
        Swag.require(list.focusIndex == (typing ? 3 : 1))

        keys, characters = 0
        list.setFocusedIndex(1)
        list.listView.typed.clear()
        keyboard.typeKey(.D, 'd'_rune, .Control)
        Swag.require(keys == 1 and characters == 1 and list.focusIndex == 1)
        keyboard.host.keyPress(.D, .Alt)
        Swag.require(keys == 2 and list.focusIndex == 1)
    }
}

// A virtual list holds no row to search, so it leaves typed text alone.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 200)
    let list = ListCtrl.createSimple(ref host.root, {0, 0, 220, 180})
    list.updateFlags(add: .TypeAhead | .BranchKeys | .DetachedFocus)
    list.onFillVirtualLine = func(_, line, index)
    {
        line?.setItem(0, index == 2 ? "match" : "row")
    }

    list.setVirtualCount(4)
    host.root.applyLayout()
    list.selectLine(0)
    list.setFocusedIndex(0)
    host.focus(list.listView)
    host.keyPress(.M)
    host.sendRune(.M, 'm'_rune)
    host.keyPress(.Left)
    host.keyPress(.Right)
    Swag.require(list.focusIndex == 0)

    host.keyPress(.Down)
    Swag.require(list.focusIndex == 1 and list.isLineSelected(0) and not list.isLineSelected(1))
}

// A detached focus moves through the rows without touching the selection, and shows where it is.
#test
{
    var keyboard: KeyboardList
    keyboard.setup(.DetachedFocus | .BranchKeys | .TypeAhead)
    let list = keyboard.list
    list.selectLine(5)
    list.setFocusedIndex(5)
    keyboard.changes = 0

    func ringShown(keyboard: *KeyboardList, row: u32)->bool
    {
        let list  = keyboard.list
        let rect  = list.listView.surfaceRect()
        let image = keyboard.host.render()
        let y     = rect.y + row * list.lineHeight() + 1
        return image.pixelColor(cast(s32, rect.horzCenter()), cast(s32, y)) == keyboard.host.theme.colors.focusRing
    }

    Swag.require(not ringShown(ref keyboard, 5))

    // Down passes over the separator, which cannot be chosen.
    keyboard.host.keyPress(.Down)
    Swag.require(list.focusIndex == 7 and ringShown(ref keyboard, 7) and not ringShown(ref keyboard, 5))
    keyboard.typeKey(.D, 'd'_rune)
    Swag.require(list.focusIndex == 3 and ringShown(ref keyboard, 3))
    keyboard.host.keyPress(.Right)
    keyboard.host.keyPress(.End)
    Swag.require(list.focusIndex == 9)
    Swag.require(list.isLineSelected(5) and list.selectedLineCount() == 1 and keyboard.changes == 0)

    // Folding the branch around the focus hides the selected row and keeps it selected.
    list.setFocusedIndex(4)
    list.collapse(unwrap list.lineAt(3))
    Swag.require(list.focusIndex == 3 and list.selectedLineCount() == 0 and keyboard.changes == 0)
    keyboard.host.keyPress(.Right)
    Swag.require(list.isLineSelected(5) and keyboard.changes == 0)

    // The pointer clears the ring.
    keyboard.host.click({80, list.lineHeight() * 1.5})
    keyboard.host.finishAnimations()
    Swag.require(not ringShown(ref keyboard, list.focusIndex))
}

// Without the option the arrows select the row they reach, and folding selects the branch.
#test
{
    var keyboard: KeyboardList
    keyboard.setup(.None)
    let list = keyboard.list
    list.selectLine(5)
    list.setFocusedIndex(5)
    keyboard.changes = 0
    keyboard.host.keyPress(.Up)
    Swag.require(list.isLineSelected(4) and not list.isLineSelected(5) and keyboard.changes == 1)
    list.collapse(unwrap list.lineAt(3))
    Swag.require(list.focusIndex == 3 and list.isLineSelected(3))
}

// Shift still extends the selection of a multiple-selection list whose focus is detached.
#test
{
    var keyboard: KeyboardList
    keyboard.setup(.DetachedFocus)
    let list = keyboard.list
    list.setSelectionMode(.Multi)
    list.selectLine(3)
    list.setFocusedIndex(3)
    keyboard.host.keyPress(.Down, .Shift)
    Swag.require(list.isLineSelected(3) and list.isLineSelected(4))
    keyboard.host.keyPress(.Down)
    Swag.require(list.focusIndex == 5 and list.selectedLineCount() == 2 and not list.isLineSelected(5))
}
