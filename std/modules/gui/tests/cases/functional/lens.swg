#global private

using Swag, Core, Pixel

const LensDynamicCommandId = "lens.dyn"
var LensDynamicCommandStorage: String

// File search keeps one viewport while typing and while new results replace old ones.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    let lens = Lens.View.create(ref host.root)
    var menuCount: u32
    lens.addSource(.File, func|ref menuCount|(results)
    {
        let count = results.query == "many" ? 30_u32 : results.query == "one" ? 1_u32 : 0_u32
        if count
        {
            let section = results.addSection("Files", count)
            for _ in count
            {
                let entry = section.addEntry("Result.txt", Lens.Match{matched: true})
                entry.openMenu = func|ref menuCount|(_, _) { menuCount += 1 }
            }
        }
    })

    lens.open("/")
    let bodyHeight = lens.body().height
    lens.setQuery("/one")
    host.keyPress(.Apps)
    Swag.require(menuCount == 1 and lens.isOpen())
    Swag.require(lens.body().height == bodyHeight)
    lens.setQuery("/many")
    Swag.require(lens.body().height == bodyHeight)
    lens.setQuery("/missing")
    Swag.require(lens.body().height == bodyHeight)
}

// Answers that arrive while the reader is on the list leave the row under the pointer, or the one
// the keys reached, in its place and chosen.
#test
{
    let found = Memory.new!{u64}()
    defer Memory.delete(found)
    deref found = 20
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    defer host.shutdown()
    let lens = Lens.View.create(ref host.root)
    lens.addSource(.File, func|found|(results)
    {
        // Every new answer ranks before the ones already on screen.
        let section = results.addSection("Files", cast(u32, deref found))
        for index in deref found
        {
            section.addEntry(Format.toString("File %", deref found - index), Lens.Match{matched: true})
        }
    })

    // Untouched, the best answer stays chosen.
    lens.open("/file")
    deref found = 21
    lens.update()
    Swag.require(lens.chosenEntry()!.title == "File 21")

    // Under the pointer, the file and its place on screen both stay.
    var point = lens.localToSurface(lens.body().center())
    lens.surface!.surfaceToScreen(ref point)
    host.moveMouse(point)
    host.moveMouse({point.x + 2, point.y})
    let title  = String.from(lens.chosenEntry()!.title)
    let screen = lens.rows[lens.chosen].top - lens.scroll
    Swag.require(title != "File 21")
    for count in [24_u64, 30, 60]
    {
        deref found = count
        lens.update()
        Swag.require(lens.chosenEntry()!.title == title)
        Swag.require(Math.abs(lens.rows[lens.chosen].top - lens.scroll - screen) < 0.5)
    }

    // The keys go on from there, and keep their file too.
    host.keyPress(.Down)
    let next = String.from(lens.chosenEntry()!.title)
    deref found = 70
    lens.update()
    Swag.require(next != title and lens.chosenEntry()!.title == next)

    // Another query starts from its best answer.
    lens.setQuery("/files")
    Swag.require(lens.chosenEntry()!.title == "File 70" and lens.scroll == 0)
}

// Paging controls stay available when a source's last page fits on screen.
#test
{
    let offset = Memory.new!{u64}()
    defer Memory.delete(offset)
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    defer host.shutdown()
    let lens = Lens.View.create(ref host.root)
    lens.addSource(.File, func|offset|(results)
    {
        results.addSection("Files", 3).addEntry(Format.toString("Result %", deref offset + 1))
        results.setPaging(deref offset, 1, 3, func|offset|(page) { deref offset = page })
    })

    lens.open("/pages")
    Swag.require(lens.nextPage.isVisible() and lens.nextPage.isEnabled() and not lens.previousPage.isEnabled())
    host.clickWnd(lens.nextPage)
    Swag.require(deref offset == 1 and lens.chosenEntry()!.title == "Result 2")
    var point = lens.localToSurface(lens.body().center())
    lens.surface!.surfaceToScreen(ref point)
    host.mouseWheel(point, -1)
    Swag.require(deref offset == 2 and lens.chosenEntry()!.title == "Result 3")
    Swag.require(lens.previousPage.isEnabled() and not lens.nextPage.isEnabled())
    host.clickWnd(lens.previousPage)
    Swag.require(deref offset == 1 and lens.chosenEntry()!.title == "Result 2")
    host.keyPress(.Up)
    Swag.require(deref offset == 0 and lens.chosenEntry()!.title == "Result 1")
}

func lensDynamicCommandState(_: *Wnd, evt: IEvent)->bool
{
    if evt is CommandStateEvent as state where state.kind == .Compute and state.id == LensDynamicCommandId
    {
        state.name = "Open Dynamic Document"
        state.updatedFields.add(.Name)
        state.accepted = true
        return true
    }

    return false
}

// A registered command keeps its identifier after the source string changes.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    host.root.hookOnEvent = ref lensDynamicCommandState

    LensDynamicCommandStorage = Core.String.from(LensDynamicCommandId)
    let lens = Lens.View.create(ref host.root)
    lens.addCommand("Dynamic", LensDynamicCommandStorage.toString())
    LensDynamicCommandStorage[0] = 'X'

    lens.open(">open")
    Swag.require(lens.chosenEntry()!.commandId() == LensDynamicCommandId)

    let menu = lens.createCommandMenu()
    Swag.require(menu.items.count == 1 and menu.items[0]!.id == LensDynamicCommandId)
}

// A whole occurrence answers better than characters found in order, and better again at the
// start of a word; the runs it matched are reported in bytes.
#test
{
    let whole = Lens.match("center", "if not .centerGroup {")
    Swag.require(whole.matched and whole.spans.count == 1)
    Swag.require(whole.spans[0].start == 8 and whole.spans[0].count == 6)

    let hump = Lens.match("group", "centerGroup")
    Swag.require(hump.matched and hump.spans[0].start == 6)

    let inside = Lens.match("roup", "centerGroup")
    Swag.require(inside.matched and inside.score < hump.score)

    let scattered = Lens.match("cgr", "centerGroup")
    Swag.require(scattered.matched and scattered.spans.count == 2 and scattered.score < inside.score)
    Swag.require(scattered.spans[0].start == 0 and
                 scattered.spans[1].start == 6 and
                 scattered.spans[1].count == 2)

    Swag.require(not Lens.match("xyz", "centerGroup").matched)
    Swag.require(not Lens.match("centerGroupLonger", "centerGroup").matched)

    let empty = Lens.match("", "anything")
    Swag.require(empty.matched and empty.score == 0 and empty.spans.isEmpty())

    // Case is folded across the whole of Unicode, and the bytes of a wide character are counted.
    let accented = Lens.match("ÉTÉ", "un été chaud")
    Swag.require(accented.matched and accented.spans[0].start == 3 and accented.spans[0].count == 5)
}

// The first character of a query selects the sources that answer it.
#test
{
    let line = Lens.splitPrefix(":42")
    Swag.require(line.prefix == .Line and line.rest == "42")
    Swag.require(Lens.splitPrefix("/main").prefix == .File)
    Swag.require(Lens.splitPrefix(">save").prefix == .Action)
    let plain = Lens.splitPrefix("center")
    Swag.require(plain.prefix == .None and plain.rest == "center")
    Swag.require(Lens.prefixText(.Action) == ">")
}

// The optional application menu is derived from command registrations, including their
// visibility, placement and exclusions; the lens retains every registered command.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    host.root.hookOnEvent = ref lensCommandState

    with let lens = Lens.View.create(ref host.root)
    {
        .addCommand("File", LensOpen)
        .addCommand("File", LensSave, menuGroup: func()->string => "Export")
        .addCommand("File", LensHidden)
        .addCommand("View", LensTheme, inMenu: false)
        .addCommand("View", LensDisabled)
    }

    let menu = lens.createCommandMenu()
    Swag.require(menu.items.count == 3)
    Swag.require(menu.items[0]!.name.text == "File")
    Swag.require(menu.items[1]!.separator)

    let file = menu.items[0]!.popup
    Swag.require(file.items.count == 3 and file.items[0]!.id == LensOpen)
    Swag.require(file.items[1]!.separator and file.items[2]!.name.text == "Export")
    let export = file.items[2]!.popup
    Swag.require(export.items.count == 1 and export.items[0]!.id == LensSave)

    menu.updateState()
    Swag.require(menu.items[2]!.id == LensDisabled and
                 menu.items[2]!.name.text == "Center Disabled" and
                 menu.items[2]!.disabled)

    lens.open(">")
    var foundExcluded: bool
    for section in lens.results.sections where section
    {
        for entry in section.entries where entry.id == LensTheme
        {
            foundExcluded = true
        }
    }

    Swag.require(foundExcluded)
    lens.close()
}

// A change of section between direct commands creates one separator without a menu-only entry.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    host.root.hookOnEvent = ref lensCommandState

    with let lens = Lens.View.create(ref host.root)
    {
        .addCommand("File", LensOpen)
        .addCommand("File", LensSave, menuSection: 1)
    }

    let menu = lens.createCommandMenu()
    Swag.require(menu.items.count == 1)
    let file = menu.items[0]!.popup
    Swag.require(file.items.count == 3)
    Swag.require(file.items[0]!.id == LensOpen and file.items[1]!.separator and file.items[2]!.id == LensSave)
}

// Declared menu families lead the root in their declared order; the lens keeps registration order.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    host.root.hookOnEvent = ref lensCommandState

    with let lens = Lens.View.create(ref host.root)
    {
        .addCommand("File", LensOpen)
        .addCommand("File", LensSave)
        .addCommand("View", LensTheme)
        .addCommand("View", LensDisabled)
        .addCommand("Hidden", LensHidden)
        .addMenuFamily(func()->string => "Hidden")
        .addMenuFamily(func()->string => "View")
    }

    let menu = lens.createCommandMenu()
    Swag.require(menu.items.count == 2)
    Swag.require(menu.items[0]!.name.text == "View" and menu.items[1]!.name.text == "File")

    lens.open(">")
    Swag.require(lens.results.sections[0]!.label == "File" and lens.results.sections[1]!.label == "View")
    lens.close()
}

// Opening the lens shows every source and the commands grouped by family; a hidden command is
// left out and a disabled one cannot be chosen. Typing narrows the rows and marks what matched.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    let lens = lensSetup(ref host)

    lens.open()
    Swag.require(lens.isOpen())
    Swag.require(lens.results.sections.count == 3)
    Swag.require(lens.results.sections[0]!.label == "In this file" and lens.results.sections[0]!.count == 5)
    Swag.require(lens.results.sections[1]!.label == "File" and lens.results.sections[1]!.entries.count == 2)
    Swag.require(lens.results.sections[1]!.entries[1].shortcut == "Ctrl S")

    lens.setQuery("center")
    Swag.require(lens.results.sections.count == 2)
    Swag.require(lens.results.sections[0]!.entries.count == 3)
    Swag.require(lens.results.sections[1]!.label == "View" and lens.results.sections[1]!.entries.count == 2)
    let theme = lens.results.sections[1]!.entries[0]
    Swag.require(theme.title == "Center Theme" and theme.spans.count == 1 and theme.spans[0].count == 6)
    Swag.require(theme.checked and not lens.results.sections[1]!.entries[1].checked)

    // A command that cannot run says why in its detail.
    let disabled = lens.results.sections[1]!.entries[1]
    Swag.require(disabled.disabled and disabled.detail == "Nothing selected" and not disabled.monoDetail)

    // A more precise command precedes a source registered first. A scope keeps navigation local.
    Swag.require(lens.chosenEntry()!.title == "Center Theme")
    lens.setQuery(":center")
    Swag.require(lens.chosenEntry()!.title == "if not .centerGroup {")
    host.keyPress(.Down)
    Swag.require(lens.chosenEntry()!.title == "let group = .centerGroup")
    host.keyPress(.Down)
    Swag.require(lens.chosenEntry()!.title == "else if .fillCenterGroup {")
    host.keyPress(.Up)
    Swag.require(lens.chosenEntry()!.title == "let group = .centerGroup")

    let nothing = "zzz"
    lens.setQuery(nothing)
    Swag.require(lens.rows.isEmpty() and lens.chosenEntry() == null)
}

// A prefix keeps one kind of source: `>` the commands alone, `:` the lines alone.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    let lens = lensSetup(ref host)
    lens.open(">")
    Swag.require(lens.results.prefix == .Action)
    Swag.require(lens.results.sections.count == 2 and lens.results.sections[0]!.label == "File")

    lens.setQuery(":center")
    Swag.require(lens.results.prefix == .Line and lens.results.query == "center")
    Swag.require(lens.results.sections.count == 1 and lens.results.sections[0]!.label == "In this file")
}

// The footer opens the complete command catalogue without typing, and preserves a query when
// narrowing it to actions.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    let lens = lensSetup(ref host)
    lens.addRestSource(func(results) { results.addSection("Selection").addEntry("Duplicate") })
    lens.open()
    Swag.require(lens.results.sections.count == 1)

    host.click(lensFooterActionPosition(lens))
    Swag.require(lens.query() == ">" and lens.isOpen())
    Swag.require(lens.results.sections.count == 2 and lens.chosenEntry()!.id == LensOpen)

    lens.setQuery("center")
    host.click(lensFooterActionPosition(lens))
    Swag.require(lens.query() == ">center" and lens.chosenEntry()!.commandId() == LensTheme)
    Swag.require(host.app.keyboardFocusWnd == ref lens.input.wnd)
}

// Enter closes the lens and posts the chosen command; Escape closes it and gives the keyboard back.
#test
{
    var posted: Array!{String}
    var host:   Testing.HeadlessHost
    host.setup(800, 600)
    let lens       = lensSetup(ref host)
    with let field = EditBox.create(ref host.root, "", {20, 20, 200, 32})
    {
        .setFocus()
    }

    host.root.hookOnEvent = func|posted = ref posted|(wnd, evt)->bool
    {
        if lensCommandState(wnd, evt)
        {
            return true
        }

        if evt is CommandEvent as cmd
        {
            posted.add(cmd.id)
            cmd.accepted = true
            return true
        }

        return false
    }

    lens.open(">save")
    Swag.require(lens.chosenEntry()!.commandId() == LensSave)
    Swag.require(host.app.keyboardFocusWnd == ref lens.input.wnd)
    host.keyPress(.Return)
    Swag.require(not lens.isOpen())
    Swag.require(posted.count == 1 and posted[0] == LensSave)
    Swag.require(host.app.keyboardFocusWnd == ref field.wnd)

    lens.open()
    host.keyPress(.Escape)
    Swag.require(not lens.isOpen() and posted.count == 1)
    Swag.require(host.app.keyboardFocusWnd == ref field.wnd)
}

// A lens opened from neutral ground closes back to neutral ground. Hiding its focused input must
// not seed the first keyboard control behind it and draw a focus ring the reader never requested.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    discard PushButton.create(ref host.root, "First action", {20, 20, 120, 32})
    let lens = lensSetup(ref host)

    host.surface.clearFocus()
    Swag.require(host.app.keyboardFocusWnd == null)
    lens.open()
    Swag.require(host.app.keyboardFocusWnd == ref lens.input.wnd)
    host.keyPress(.Escape)
    Swag.require(not lens.isOpen())
    Swag.require(host.app.keyboardFocusWnd == null)
}

// Search accepts task words in either order, omitted accents, and bounded command misspellings.
#test
{
    let words = Lens.match("  image   save ", "Save as Image…")
    Swag.require(words.matched and words.spans.count == 2)
    Swag.require(words.spans[0].start == 0 and words.spans[1].start == 8)
    Swag.require(not Lens.match("save save", "Save as Image…").matched)
    let accent = Lens.match("ete", "Été")
    Swag.require(accent.matched and accent.spans[0].start == 0 and accent.spans[0].count == 5)
    let decomposed = Lens.match("ete", "E\u0301te\u0301")
    Swag.require(decomposed.matched and decomposed.spans[0].count == 7)
    Swag.require(Lens.match("  \t ", "Save").matched)
    for query in ["captuer", "capturre", "cature", "capxure"]
    {
        Swag.require(Lens.match(query, "Capture Area", tolerateTypos: true).matched)
    }

    Swag.require(not Lens.match("captuer", "Capture").matched)
    Swag.require(not Lens.match("caxtuer", "Capture Area", tolerateTypos: true).matched)
    Swag.require(not Lens.match("svae", "Save", tolerateTypos: false).matched)
    Swag.require(not Lens.match("cat", "Cut", tolerateTypos: true).matched)
    Swag.require(not Lens.match("2025", "2026", tolerateTypos: true).matched)
    Swag.require(not Lens.match("c:/svae", "c:/save", tolerateTypos: true).matched)
    Swag.require(Lens.match("capture", "Capture Area").score > Lens.match("captuer", "Capture Area", tolerateTypos: true).score)

    var host: Testing.HeadlessHost
    host.setup(800, 600)
    let lens = lensSetup(ref host)
    lens.open("svae")
    Swag.require(lens.chosenEntry()!.id == LensSave)
    lens.setQuery("image save")
    Swag.require(lens.chosenEntry()!.id == LensSave)
}

// A click outside the lens closes it without running anything; a row with an action runs it.
#test
{
    var ran = 0
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    let lens = lensSetup(ref host)
    lens.addSource(.None, func|ran = ref ran|(results)
    {
        with let entry = results.addSection("Recent").addEntry("Panel capture")
        {
            .run = func|ran|() { deref ran += 1 }
        }
    })

    lens.open("panel")
    Swag.require(lens.chosenEntry()!.title == "Panel capture")
    host.click({10, 590})
    Swag.require(not lens.isOpen() and ran == 0)

    lens.open("panel")
    lens.runChosen()
    Swag.require(not lens.isOpen() and ran == 1)
}

// The initials of the words answer between a whole occurrence and scattered letters.
#test
{
    let initials = Lens.match("cla", "Capture Last Area")
    Swag.require(initials.matched and initials.spans.count == 3)
    Swag.require(initials.spans[1].start == 8 and initials.spans[2].start == 13)
    Swag.require(initials.score < Lens.match("last", "Capture Last Area").score)
    Swag.require(initials.score > Lens.match("cpa", "Capture Last Area").score)
}

// The families of commands rank by their best command, and a command matched only by scattered
// letters is left out when another answers better; sources retain their internal row order.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    let lens = lensSetup(ref host)
    lens.addCommands("Capture", [LensCapture])
    lens.addCommands("Tools", [LensArrow])

    lens.open("arr")
    Swag.require(lens.chosenEntry()!.title == "Arrow")
    for row in lens.rows
    {
        Swag.require(row.entry == Swag.U64.Max or row.section.entries[row.entry].title != "Capture Area")
    }

    lens.setQuery("center")
    Swag.require(lens.rows[0].section.label == "View")
    Swag.require(lens.chosenEntry()!.title == "Center Theme")
}

// At rest, a lens with a context offers it and the commands chosen last, not every command;
// Escape empties the query before it closes the lens.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    let lens = lensSetup(ref host)
    lens.addRestSource(func(results)
    {
        let section = results.addSection("Selection")
        section.addEntry("Duplicate")
    })

    lens.open()
    Swag.require(lens.rows.count == 2 and lens.rows[0].section.label == "Selection")

    lens.setQuery("save")
    Swag.require(lens.chosenEntry()!.title == "Save as Image…")
    lens.runChosen()
    Swag.require(not lens.isOpen())

    lens.open()
    var labels: Array!{String}
    for row in lens.rows where row.entry == Swag.U64.Max
    {
        labels.add(row.section.label)
    }

    Swag.require(labels.count == 2 and labels[0] == "Selection" and labels[1] == strings().lens_Recent)

    lens.setQuery("x")
    host.keyPress(.Escape)
    Swag.require(lens.isOpen() and lens.query().count == 0)
    host.keyPress(.Escape)
    Swag.require(not lens.isOpen())
}

// An exclusive choice is one row of segments: the keys reach it on the one in force, move along
// it with Left and Right past what cannot be chosen, and Enter runs the segment they chose. On
// another row, Left and Right belong to the query.
#test
{
    var chosen = Swag.U64.Max
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    let lens = lensSetup(ref host)
    lens.addRestSource(func(results)
    {
        results.addSection("Selection").addEntry("Duplicate")
    })
    lens.addRestSource(func|chosen = ref chosen|(results) { addViewAsSection(results, chosen) })

    lens.open()
    Swag.require(lens.inlineChoices.count == 1)
    Swag.require(lens.inlineChoices[0].combo.isVisible())
    Swag.require(lens.inlineChoices[0].combo.position.height > 0)
    Swag.require(lens.rows.count == 4 and lens.rows[3].entry == Lens.InlineRow)
    Swag.require(lens.chosenEntry()!.title == "Duplicate")
    host.keyPress(.Down)
    Swag.require(lens.chosen == 3 and lens.chosenEntry()!.title == "Plain Text")
    host.keyPress(.Right)
    Swag.require(lens.chosenEntry()!.title == "Binary")
    host.keyPress(.Right)
    Swag.require(lens.chosenEntry()!.title == "Binary")
    host.keyPress(.Left)
    host.keyPress(.Left)
    Swag.require(lens.chosenEntry()!.title == "Code")
    host.keyPress(.Up)
    Swag.require(lens.chosenEntry()!.title == "Duplicate")

    lens.setQuery("ab")
    lens.input.setSelection(2, 2)
    host.keyPress(.Left)
    Swag.require(lens.input.selEnd == 1)
    lens.setQuery("")

    // Reached again, the row starts on the choice in force.
    host.keyPress(.Down)
    host.keyPress(.Right)
    host.keyPress(.Return)
    Swag.require(not lens.isOpen() and chosen == 3)

    // Typed into, the row starts on the segment the query answers best.
    lens.addSource(.None, func|chosen = ref chosen|(results) { addViewAsSection(results, chosen) })
    lens.open()
    lens.setQuery("binary")
    Swag.require(lens.chosenEntry()!.title == "Binary")
}

// A pointer click in the child ComboBox chooses and runs its segment.
#test
{
    var chosen = Swag.U64.Max
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    defer host.shutdown()

    let lens = lensSetup(ref host)
    lens.addRestSource(func(results) { results.addSection("Selection").addEntry("Duplicate") })
    lens.addRestSource(func|chosen = ref chosen|(results) { addViewAsSection(results, chosen) })
    lens.open()

    let combo = lens.inlineChoices[0].combo
    var point = combo.localToSurface(Math.Point{combo.position.width - 20, combo.position.height * 0.5})
    combo.surface!.surfaceToScreen(ref point)
    host.click(point)

    Swag.require(not lens.isOpen() and chosen == 3)
}

// Glyph segments keep their names and stay compact while keyboard navigation runs the choice.
#test
{
    var chosen = Swag.U64.Max
    var host: Testing.HeadlessHost
    host.setup(480, 600)
    defer host.shutdown()

    let lens = lensSetup(ref host)
    lens.addRestSource(func|chosen = ref chosen, lens|(results)
    {
        let section = results.addSection("Explorer Layouts")
        section.inline       = true
        section.inlineGlyphs = true
        for title, index in ["Folder and file", "Folder, linked folder and file"]
        {
            with let entry = section.addEntry(title)
            {
                .glyph = lens.theme().icon(index == 0 ? ThemeIcons.Columns : ThemeIcons.Grid, lens.themeMetrics().menuPopup_IconSize)
                .run   = func|chosen, index|() { deref chosen = index }
            }
        }
    })
    lens.open()

    let combo = lens.inlineChoices[0].combo
    Swag.require(combo.segmentContent == .Glyphs and combo.items[1]!.name.text == "Folder, linked folder and file")
    Swag.require(combo.isVisible() and combo.position.width < lens.body().width * 0.5)

    var point = combo.localToSurface(Math.Point{combo.position.width * 0.75, combo.position.height * 0.5})
    combo.surface!.surfaceToScreen(ref point)
    host.moveMouse(point)
    Swag.require(host.app.toolTip.pending and host.app.toolTip.pending.str == combo.items[1]!.name.text)

    host.keyPress(.Right)
    Swag.require(combo.selectedIndex == 1)
    host.keyPress(.Return)
    Swag.require(not lens.isOpen() and chosen == 1)
}

// A single matching segment still runs when it is already selected in the child control.
#test
{
    var chosen = Swag.U64.Max
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    defer host.shutdown()

    let lens = lensSetup(ref host)
    lens.addSource(.None, func|chosen = ref chosen|(results)
    {
        let section = results.addSection("View As")
        section.inline = true
        with let entry = section.addEntry("Binary")
        {
            .run = func|chosen|() { deref chosen = 3 }
        }
    })
    lens.open("binary")
    let combo = lens.inlineChoices[0].combo
    Swag.require(combo.items.count == 1 and combo.selectedIndex == 0)

    var point = combo.localToSurface(Math.Point{combo.position.width * 0.5, combo.position.height * 0.5})
    combo.surface!.surfaceToScreen(ref point)
    host.click(point)

    Swag.require(not lens.isOpen() and chosen == 3)
}

// Refreshing from a populated inline section to none leaves its pooled child out of selection sync.
#test
{
    var showChoices = true
    var chosen      = Swag.U64.Max
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    defer host.shutdown()

    let lens = lensSetup(ref host)
    lens.addRestSource(func(results) { results.addSection("Selection").addEntry("Duplicate") })
    lens.addRestSource(func|showChoices = ref showChoices, chosen = ref chosen|(results)
    {
        if deref showChoices
        {
            addViewAsSection(results, chosen)
        }
    })

    lens.open()
    Swag.require(lens.inlineChoices.count == 1 and lens.inlineChoices[0].combo.isVisible())
    showChoices = false
    lens.refresh()
    Swag.require(lens.inlineChoices[0].row == Swag.U64.Max and not lens.inlineChoices[0].combo.isVisible())
}

// Ctrl Enter runs the chosen setting and keeps the lens open on it, its state asked for again,
// so several settings can be flipped in a row; Enter still runs and closes.
#test
{
    var posted: Array!{String}
    var on = true
    var host:   Testing.HeadlessHost
    host.setup(800, 600)
    let lens = lensSetup(ref host)
    host.root.hookOnEvent = func|posted = ref posted, on = ref on|(wnd, evt)->bool
    {
        if evt is CommandStateEvent as state where state.kind == .Compute and state.id == LensTheme
        {
            state.name    = "Center Theme"
            state.checked = deref on
            state.updatedFields.add(.Name | .Checked)
            state.accepted = true
            return true
        }

        if lensCommandState(wnd, evt)
        {
            return true
        }

        if evt is CommandEvent as cmd
        {
            posted.add(cmd.id)
            if cmd.id == LensTheme
            {
                deref on = not deref on
            }

            cmd.accepted = true
            return true
        }

        return false
    }

    lens.open(">center")
    let theme = unwrap lens.chosenEntry()
    Swag.require(theme.title == "Center Theme" and theme.checkable and theme.checked)

    host.keyPress(.Return, .Control)
    Swag.require(lens.isOpen() and posted.count == 1 and not on)
    Swag.require(lens.chosenEntry()!.title == "Center Theme" and not lens.chosenEntry()!.checked)

    host.keyPress(.Return, .Control)
    Swag.require(lens.isOpen() and posted.count == 2 and on and lens.chosenEntry()!.checked)

    // A command that is no setting is not checkable; Enter runs it and closes.
    lens.setQuery(">save")
    Swag.require(not lens.chosenEntry()!.checkable)
    host.keyPress(.Return)
    Swag.require(not lens.isOpen() and posted.count == 3 and posted[2] == LensSave)
}

// One edit in a multiword task is recoverable; each other word must identify a distinct word.
#test
{
    for query in ["svae image", "image svae", "savve image", "saxe image"]
    {
        let found = Lens.match(query, "Save as Image…", tolerateTypos: true)
        Swag.require(found.matched and found.spans.count == 2)
        Swag.require(found.spans[0].start == 0 and found.spans[1].start == 8)
        Swag.require(found.score < Lens.match("image save", "Save as Image…").score)
    }

    Swag.require(Lens.match("captre area", "Capture Area", tolerateTypos: true).matched)
    Swag.require(Lens.match("captuer région", "Capturer une région", tolerateTypos: true).matched)
    Swag.require(not Lens.match("svae iamge", "Save as Image…", tolerateTypos: true).matched)
    Swag.require(not Lens.match("svae svae", "Save as Image…", tolerateTypos: true).matched)
    Swag.require(not Lens.match("svae 2025", "Save 2026", tolerateTypos: true).matched)
    Swag.require(not Lens.match("svae/image", "save/image", tolerateTypos: true).matched)
}

// Aliases follow the language at query time, preserve command identity, and rank below title words.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    let lens = lensSetup(ref host)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    lens.addCommand("Capture", LensCapture, func()->string => strings().lens_Files == "fichiers" ? "copie écran;image" : "screen grab;image")
    lens.open("screen grab")
    Swag.require(lens.chosenEntry()!.id == LensCapture and lens.chosenEntry()!.spans.isEmpty())
    lens.setQuery("image")
    Swag.require(lens.chosenEntry()!.id == LensSave)
    expect host.app.setLanguage("fr")
    lens.setQuery("copie ecran")
    Swag.require(lens.chosenEntry()!.id == LensCapture and lens.chosenEntry()!.spans.isEmpty())
    lens.setQuery("screen grab")
    Swag.require(lens.chosenEntry() == null)
}

// A disabled exact match stays visible without suppressing the usable approximate alternative.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    let lens = lensSetup(ref host)
    lens.addCommand("Capture", LensCapture, func()->string => "center disabld")
    lens.open("center disabled")
    Swag.require(lens.chosenEntry()!.id == LensCapture)
    lens.setQuery("File")
    Swag.require(lens.chosenEntry()!.id == LensOpen)
    lens.setQuery("Fil")
    for section in lens.results.sections
    {
        for entry in section!.entries
        {
            Swag.require(entry.id != LensOpen and entry.id != LensSave)
        }
    }
}

// A row of more choices than the lens is wide stays inside it, as a list that opens, in a window
// wider than the lens and in a narrower one.
#test
{
    for width in [800.0, 420.0]
    {
        var host: Testing.HeadlessHost
        host.setup(width, 600)
        defer host.shutdown()

        let lens = lensSetup(ref host)
        lens.addRestSource(func(results)
        {
            let section = results.addSection("Filter")
            section.inline = true
            for title in ["All Items", "Captures", "Recordings", "Screen Captures", "Imported Captures", "External Images", "Favorites"]
            {
                discard section.addEntry(title)
            }
        })

        lens.open()
        let combo = lens.inlineChoices[0].combo
        let body  = lens.body()
        let inset = lens.themeMetrics().lens_TextInset
        Swag.require(combo.isVisible())
        Swag.require(combo.position.x >= body.x and combo.position.right() <= body.right() - inset + 1)
    }
}

// Automation lists a command's argument help and posts the same event as the lens.
#test
{
    var received: Array!{String}
    var host:     Testing.HeadlessHost
    host.setup(800, 600)

    host.root.hookOnEvent = func|received = ref received|(_, evt)
    {
        if evt is CommandStateEvent as state where state.kind == .Compute and state.id == "test.open"
        {
            state.name             = "Open Document"
            state.help             = "Open a document in this window."
            state.argumentHelp     = "The absolute document path."
            state.argumentType     = #typeof(LensOpenArguments)
            state.argumentRequired = true
            state.updatedFields.add(.Name)
            state.accepted = true
            return true
        }

        if evt is CommandEvent as command where command.id == "test.open"
        {
            deref received = command.arguments
            return true
        }

        return false
    }

    let lens = Lens.View.create(ref host.root)
    lens.addCommand("File", "test.open")
    let listing = expect lens.listMcpCommands(#raw """{"query":"document"}""")
    Swag.require(Utf8.contains(listing, "test.open"))
    Swag.require(Utf8.contains(listing, "The absolute document path."))
    let missing = expect lens.runMcpCommand(#raw """{"name":"test.open"}""")
    Swag.require(Utf8.contains(missing, "argument_required"))
    Swag.require(received.isEmpty())

    let queued = expect lens.runMcpCommand(#raw """{"name":"test.open","arguments":{"path":"/tmp/test document.txt","readOnly":true}}""")
    Swag.require(Utf8.contains(queued, "queued"))
    Swag.require(received.isEmpty())
    host.pumpPostedEvents()
    Swag.require(received.count == 2)
    Swag.require(received[0] == "path: /tmp/test document.txt" and received[1] == "readOnly: true")
}

// Typed after `>`, the stable name of a command makes the query a command line: its arguments are
// read as tokens, its help stands under it, and Enter runs it through the MCP route.
#test
{
    var received: Array!{String}
    var host:     Testing.HeadlessHost
    host.setup(800, 600)
    lensConsoleHost(ref host, ref received)

    let lens = Lens.View.create(ref host.root)
    lens.addCommand("File", "test.open")

    // The name alone cannot run a command that needs arguments.
    lens.open(">test.open")
    let line = unwrap lens.results.sections[0]
    Swag.require(lens.results.sections.count == 2)
    Swag.require(line.page and line.invocation)
    Swag.require(Utf8.contains(line.note, "Open a document in this window.") and Utf8.contains(line.note, "Use the absolute document path"))
    Swag.require(line.entries.count == 1 and line.entries[0].title == "Open Document")
    Swag.require(line.entries[0].disabled and line.entries[0].detail == strings().lens_NeedsArguments)

    // The help page opens on the command, then says what it is for and why it cannot run yet.
    Swag.require(lens.rows[0].entry == 0)
    Swag.require(lens.rows[1].entry == Lens.NoteRow and lens.rows[1].height > 0)
    let lines = lens.noteLines(line)
    Swag.require(lines[lines.count - 1].reason and lines[lines.count - 1].text == strings().lens_NeedsArguments)

    // A quoted path stays one token; Enter closes the lens and queues the command.
    lens.setQuery(">test.open path: \"/tmp/my file.txt\" readOnly: true")
    let entry = unwrap lens.chosenEntry()
    Swag.require(not entry.disabled)
    Swag.require(entry.arguments.count == 2 and entry.arguments[0] == "path: /tmp/my file.txt")
    lens.runChosen()
    Swag.require(not lens.isOpen() and received.isEmpty())
    host.pumpPostedEvents()
    Swag.require(received.count == 2)
    Swag.require(received[0] == "path: /tmp/my file.txt" and received[1] == "readOnly: true")

    // `>` alone offers the command lines run last, ready to run again.
    lens.open(">")
    let history = unwrap lens.results.sections[0]
    Swag.require(history.label == strings().lens_Recent and history.invocation)
    Swag.require(history.entries[0].title == "test.open path: \"/tmp/my file.txt\" readOnly: true")
    Swag.require(history.entries[0].arguments.count == 2)

    // An open quote leaves the line unusable as typed, and says so.
    lens.setQuery(">test.open \"/tmp/unfinished")
    Swag.require(lens.results.sections[0]!.entries[0].disabled)
    Swag.require(lens.results.sections[0]!.entries[0].detail == strings().lens_UnclosedQuote)

    // A handle alone is a search, which opens the help page of the one command it finds.
    lens.setQuery(">open")
    Swag.require(lens.results.sections[0]!.page and lens.foundCommand)

    // The title of a command, typed whole, is a search for it, not a handle and arguments.
    lens.setQuery(">Open Document")
    Swag.require(lens.foundCommand and lens.results.sections[0]!.entries[0].commandId() == "test.open")

    // A handle followed by arguments is read as the stable name, which the line then spells.
    lens.setQuery(">open /tmp/a.txt readOnly:true")
    Swag.require(lens.results.sections[0]!.invocation)
    Swag.require(lens.chosenEntry()!.bindId == "test.open" and lens.chosenEntry()!.arguments.count == 2)
    lens.runChosen()
    host.pumpPostedEvents()
    Swag.require(received.count == 2 and received[0] == "path: /tmp/a.txt" and received[1] == "readOnly: true")
    lens.setQuery(">test.missing")
    Swag.require(lens.results.sections.isEmpty() or not lens.results.sections[0]!.invocation)
}

// `Tab` writes the chosen command into the input after `>`, and the examples a source supplies
// come back as command lines of their own.
#test
{
    var received: Array!{String}
    var host:     Testing.HeadlessHost
    host.setup(800, 600)
    lensConsoleHost(ref host, ref received)

    let lens = Lens.View.create(ref host.root)
    lens.addCommand("File", "test.open")
    lensConsoleExamples(lens, ref host.root)

    lens.open(">open")
    Swag.require(lens.foundCommand and lens.results.sections[0]!.entries[0].commandId() == "test.open")
    host.keyPress(.Tab)
    Swag.require(lens.query() == ">test.open ")

    let examples = unwrap lens.results.sections[lens.results.sections.count - 1]
    Swag.require(examples.label == strings().lens_Examples and examples.invocation)
    Swag.require(examples.entries.count == 2 and examples.entries[0].title == "test.open path: /tmp/example.txt")
    Swag.require(examples.entries[1].title == "test.open path: \"/tmp/release notes.md\"")

    // The line without its arguments cannot run, so the keys stand on the first argument, then
    // reach the example, which Tab writes in turn.
    Swag.require(lens.chosenEntry()!.title == "path:")
    host.keyPress(.Down)
    host.keyPress(.Down)
    Swag.require(unwrap lens.chosenEntry() == ref examples.entries[0])
    Swag.require(lens.completeCommandLine())
    Swag.require(lens.query() == ">test.open path: /tmp/example.txt")

    // Once the path is given, Tab writes the name of the argument the line still lacks.
    Swag.require(lens.completeCommandLine())
    Swag.require(lens.query() == ">test.open path: /tmp/example.txt readOnly: ", lens.query())
}

// Running a command by name reports why it did not run, or queues it with its tokens.
#test
{
    var received: Array!{String}
    var host:     Testing.HeadlessHost
    host.setup(800, 600)
    lensConsoleHost(ref host, ref received)

    let lens = Lens.View.create(ref host.root)
    lens.addCommand("File", "test.open")

    let missing = expect lens.runCommand("test.open", [])
    Swag.require(missing.status == .ArgumentRequired and Utf8.startsWith(missing.reason, "Use the absolute"))
    Swag.require((expect lens.runCommand("test.unknown", [])).status == .Unavailable)

    let queued = expect lens.runCommand("test.open", ["path: /tmp/a.txt"])
    Swag.require(queued.status == .Queued)
    host.pumpPostedEvents()
    Swag.require(received.count == 1 and received[0] == "path: /tmp/a.txt")

    // A control names the arguments it gives, and only they reach the command.
    host.root.sendCommand!{LensOpenArguments}("test.open", {path: "/tmp/b c.txt", readOnly: true})
    Swag.require(received.count == 2 and received[0] == "path: /tmp/b c.txt" and received[1] == "readOnly: true")
    host.root.postCommand!{LensOpenArguments}("test.open", {path: "/tmp/d.txt"})
    host.pumpPostedEvents()
    Swag.require(received.count == 1 and received[0] == "path: /tmp/d.txt")
}

// The commands of a catalog source are listed, completed and run by the lens as its own, and
// MCP reaches them by name without naming their target.
#test
{
    var zoom: s32
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    let lens = Lens.View.create(ref host.root)
    lensCatalogSource(lens, ref zoom)

    // A search finds them under the label of their target, a declined one with its reason.
    lens.open(">view")
    let section = unwrap lens.results.sections[0]
    Swag.require(section.label == "Model View" and section.invocation)
    Swag.require(section.entries[0].bindId == "test.view.zoom" and section.entries[0].catalogTarget == "view.1")
    lens.setQuery(">reset view")
    let reset = ref lens.results.sections[0]!.entries[0]
    Swag.require(lens.foundCommand and
                 reset.declined and
                 reset.disabled and
                 reset.detail == "The zoom is already reset.")

    // Chosen without the arguments it needs, a command is written after `>` instead of run.
    lens.setQuery("zoom")
    Swag.require(lens.chosenEntry()!.bindId == "test.view.zoom")
    lens.runChosen()
    Swag.require(lens.isOpen() and lens.query() == ">test.view.zoom " and zoom == 0)

    // Typed by name, the command becomes a command line with its argument help.
    lens.setQuery(">test.view.zoom zoom: 150")
    let line = unwrap lens.results.sections[0]
    Swag.require(line.page and Utf8.contains(line.note, "Use zoom:"))
    Swag.require(not line.entries[0].disabled and line.entries[0].arguments.count == 2)
    lens.runChosen()
    Swag.require(zoom == 150 and not lens.isOpen())
    Swag.require(lens.resultToast != null and lens.resultToast.isLocallyVisible())
    Swag.require(lens.resultToast.message == "test.view.zoom zoom: 150" and lens.resultToast.detail == "zoom: 150")

    // A refusal of its target shows in the toast, which says why.
    lens.open(">test.view.zoom zoom: nine")
    lens.runChosen()
    Swag.require(lens.resultToast.tone == .Failure and not lens.resultToast.detail.isEmpty() and zoom == 150)

    // The history offers both lines again on their target, the refused one first, to be corrected.
    lens.open(">")
    let history = unwrap lens.results.sections[0]
    Swag.require(history.entries[0].title == "test.view.zoom zoom: nine")
    Swag.require(history.entries[1].title == "test.view.zoom zoom: 150")
    Swag.require(history.entries[1].catalogTarget == "view.1")
    lens.close()

    // By name, the command runs at once and hands its record to the receiver.
    var answered: s32
    let outcome = expect lens.runCommand("test.view.status", [], func|ref answered|(value) fail
    {
        if value is LensZoomRecord as record
        {
            answered = record.zoom
        }
    })
    Swag.require(outcome.status == .Completed and outcome.target == "view.1" and answered == 150)
    Swag.require((expect lens.runCommand("test.view.zoom", [])).status == .ArgumentRequired)

    // MCP lists them and runs them without their target, answering with their record.
    let listing = expect lens.listMcpCommands(#raw """{"query":"zoom"}""")
    Swag.require(Utf8.contains(listing, "test.view.zoom") and Utf8.contains(listing, "view.1"))
    let status = expect lens.runMcpCommand(#raw """{"name":"test.view.status"}""")
    Swag.require(Utf8.contains(status, "150"))
    let named = expect lens.runMcpCommand(#raw """{"name":"test.view.zoom","target":"view.1","arguments":{"zoom":75}}""")
    Swag.require(zoom == 75 and Utf8.contains(named, "75"))
    let missing = expect lens.runMcpCommand(#raw """{"name":"test.view.zoom","target":"view.1"}""")
    Swag.require(Utf8.contains(missing, "argument_required"))
    let gone = expect lens.runMcpCommand(#raw """{"name":"test.view.zoom","target":"view.2","arguments":{"zoom":5}}""")
    Swag.require(Utf8.contains(gone, "unavailable") and zoom == 75)
}

// A record a command answers reads as its fields, nested records kept whole.
#test
{
    Swag.require(Lens.readableRecord("{}").isEmpty())
    Swag.require(Lens.readableRecord(#raw """{"text":"one\ntwo\u0001three","path":"C:\\new"}""") == #raw """text: one two three, path: C:\new""")
    Swag.require(Lens.readableRecord(#raw """{"zoom":150,"status":"ready"}""") == "zoom: 150, status: ready")
    Swag.require(Lens.readableRecord(#raw """{"at":{"x":1,"y":2},"tags":["a b","c\"d"]}""") == #raw """at: {x: 1, y: 2}, tags: [a b, c"d]""")
}

// A settings command offers the options its record declares, then the values an option takes,
// and runs once the line names them.
#test
{
    var owner: LensSettingsOwner
    var host:  Testing.HeadlessHost
    host.setup(800, 600)
    let lens = Lens.View.create(ref host.root)
    lensSettingsSource(lens, ref owner)

    // With its name alone, the line offers every option, each with what it takes.
    lens.open(">test.settings.set ")
    let options = unwrap lens.results.sections[1]
    Swag.require(options.table and options.entries.count == 4)
    Swag.require(options.entries[2].title == "render.volumetricFog:" and options.entries[2].detail == "true | false")
    Swag.require(options.entries[3].detail == "Low | High")

    // The table says what each option does, so the sentence on all of them is left out.
    Swag.require(options.entries[0].about == "Whether the grid shows.")
    Swag.require(not Utf8.contains(lens.results.sections[0]!.note, "name: value"))

    // A typed part that starts no option narrows the options, scattered letters included; the line
    // names no option yet, so the keys stand on the first one, which Enter writes into the line.
    lens.setQuery(">test.settings.set vf")
    Swag.require(lens.results.sections[0]!.entries[0].disabled)
    Swag.require(lens.results.sections[0]!.entries[0].detail == Format.toString(strings().lens_UnknownOption, "vf"))
    Swag.require(lens.chosenEntry()!.title == "render.volumetricFog:")
    lens.runChosen()
    Swag.require(lens.isOpen() and lens.query() == ">test.settings.set render.volumetricFog: ")

    // Under a bool or an enum option being typed, its values.
    let values = unwrap lens.results.sections[1]
    Swag.require(values.entries.count == 6 and values.entries[2].title == "render.volumetricFog:")
    Swag.require(values.entries[3].argument == .Value and
                 values.entries[3].title == "true" and
                 values.entries[4].title == "false")
    lens.setQuery(">test.settings.set render.fogQuality: h")
    Swag.require(lens.chosenEntry()!.title == "High")
    lens.runChosen()
    Swag.require(owner.adopted == 1 and owner.settings.render.fogQuality == .High and not lens.isOpen())

    // An option that waits for its value holds the others back.
    lens.open(">test.settings.set render.fogQuality: ")
    Swag.require(lens.chosenEntry()!.title == "Low")

    // The options given already show their value and cannot be chosen again.
    lens.setQuery(">test.settings.set render.volumetricFog: true ")
    let rest = unwrap lens.results.sections[1]
    Swag.require(rest.entries.count == 4 and rest.entries[2].argument == .Given)
    Swag.require(rest.entries[2].detail == "true" and rest.entries[2].disabled and not rest.entries[0].disabled)
    lens.runChosen()
    Swag.require(owner.adopted == 2 and
                 owner.settings.render.volumetricFog and
                 owner.settings.render.fogQuality == .High)
}

// The words that begin a console line name a command by its last segments, by prefixes of them,
// or by the humps of a camel-case one; the longest run of words that answers one command is its
// name, and an equal answer from two commands names none.
#test
{
    let names = ["capture.screen.area", "capture.screen.recordActiveWindow", "scope.viewer.sort", "scope.viewer.copy", "capture.screen.copy"]

    let area = Lens.NameResolution.resolve("area delay: 2", names)
    Swag.require(area.status == .Found and area.name == "capture.screen.area" and area.rest == "delay: 2")
    Swag.require(Lens.NameResolution.resolve("screen area", names).name == "capture.screen.area")
    Swag.require(Lens.NameResolution.resolve("screen.area", names).name == "capture.screen.area")
    Swag.require(Lens.NameResolution.resolve("capture area", names).name == "capture.screen.area")
    Swag.require(Lens.NameResolution.resolve("capture.screen.area", names).rest == "")

    // Humps, with the app prefix optional.
    Swag.require(Lens.NameResolution.resolve("raw", names).name == "capture.screen.recordActiveWindow")
    Swag.require(Lens.NameResolution.resolve("recAW", names).name == "capture.screen.recordActiveWindow")
    Swag.require(Lens.NameResolution.resolve("rec", names).name == "capture.screen.recordActiveWindow")

    // The arguments are the words that name no command.
    let sort = Lens.NameResolution.resolve("sort 2 desc", names)
    Swag.require(sort.name == "scope.viewer.sort" and sort.rest == "2 desc")
    Swag.require(Lens.NameResolution.resolve("sort column:2", names).rest == "column:2")

    // Two commands answer equally well, so none is guessed; a prefix is told apart by its app.
    Swag.require(Lens.NameResolution.resolve("copy", names).status == .Ambiguous)
    Swag.require(Lens.NameResolution.resolve("screen copy", names).name == "capture.screen.copy")
    Swag.require(Lens.NameResolution.resolve("viewer copy", names).name == "scope.viewer.copy")
    Swag.require(Lens.NameResolution.resolve("-area", names).status == .None)
    Swag.require(Lens.NameResolution.resolve("unknown 2", names).status == .None)
    Swag.require(Lens.NameResolution.resolve("", names).status == .None)
}

struct LensSortArguments
{
    column:     u32
    descending: bool
    delay:      u32
    mode:       LensSortMode
    title:      String
}

struct LensListArguments
{
    title: String
    paths: Array!{String}
}

enum LensSortMode
{
    List
    Grid
}

// The words after a command name are read as its options and spelled as `name: value`: named
// values, bare words in the order of the fields, bool names, enum values and shortened
// names.
#test
{
    func read(words: [..] const string)->Lens.ArgumentResolution
    {
        var tokens: Array!{String}
        for word in words
        {
            tokens.add(String.from(word))
        }

        return Lens.ArgumentResolution.resolve(tokens.toSlice(), #typeof(LensSortArguments))
    }

    func readSettings(words: [..] const string)->Lens.ArgumentResolution
    {
        var tokens: Array!{String}
        for word in words
        {
            tokens.add(String.from(word))
        }

        return Lens.ArgumentResolution.resolve(tokens.toSlice(), #typeof(LensViewSettings))
    }

    let positional = read(["2", "desc"])
    Swag.require(positional.tokens.count == 2 and
                 positional.tokens[0] == "column: 2" and
                 positional.tokens[1] == "descending: true")

    let named = read(["column:2", "delay: 5", "!descending"])
    Swag.require(named.tokens.count == 3 and
                 named.tokens[0] == "column: 2" and
                 named.tokens[1] == "delay: 5" and
                 named.tokens[2] == "descending: false")
    Swag.require(read(["no-desc"]).tokens[0] == "descending: false")

    // An enum value goes to its option wherever it stands, and a text takes what no other takes.
    let grid = read(["grid", "3", "Hello"])
    Swag.require(grid.tokens[0] == "mode: Grid" and
                 grid.tokens[1] == "column: 3" and
                 grid.tokens[2] == "title: Hello")

    // A typed line splits a name from its value, the name may be shortened, and a last name waits.
    let split = read(["column:", "2", "desc:", "true", "title:", "a: b", "del:"])
    Swag.require(split.tokens.count == 4 and
                 split.tokens[0] == "column: 2" and
                 split.tokens[1] == "descending: true")
    Swag.require(split.tokens[2] == "title: a: b" and split.tokens[3] == "delay:" and split.problem.isEmpty())

    // The old dashes name nothing: the word is a value like any other.
    Swag.require(read(["--column=2"]).tokens[0] == "title: --column=2")

    // A nested option is named by its own last segment, with or without its group.
    Swag.require(readSettings(["fog:high"]).tokens[0] == "render.fogQuality: High")
    Swag.require(readSettings(["vol"]).tokens[0] == "render.volumetricFog: true")
    Swag.require(readSettings(["fog:", "low"]).tokens[0] == "render.fogQuality: Low")
    Swag.require(readSettings(["grid", "vol"]).tokens.count == 2)

    // A shortened name that starts two options is not guessed.
    let ambiguous = read(["d:", "3"])
    Swag.require(ambiguous.problem == "d" and ambiguous.tokens[0] == "d:")
    Swag.require(ambiguous.tokens.count == 2 and ambiguous.tokens[1] == "3")

    // A list takes every word up to the next option.
    var list: Array!{String}
    list.add(String.from("paths:"))
    list.add(String.from("a"))
    list.add(String.from("b"))
    let listed = Lens.ArgumentResolution.resolve(list.toSlice(), #typeof(LensListArguments))
    Swag.require(listed.tokens.count == 2 and
                 listed.tokens[0] == "paths: a" and
                 listed.tokens[1] == "b" and
                 listed.hint == "[title]")

    // A canonical line stays as it is, and a word nothing takes is kept.
    Swag.require(read(["column: 2", "descending: true"]).tokens[1] == "descending: true")
    Swag.require(read(["column: 2", "stray"]).tokens[1] == "title: stray")
    Swag.require(read([]).tokens.isEmpty())
}

// A command that declares its options is typed with bare words, which the line spells as options.
#test
{
    var owner: LensSettingsOwner
    var host:  Testing.HeadlessHost
    host.setup(800, 600)
    let lens = Lens.View.create(ref host.root)
    lensSettingsSource(lens, ref owner)

    // The command is named by its last segments, a bool by its shortened name, an enum by a value.
    lens.setQuery(">settings set grid high")
    let entry = unwrap lens.chosenEntry()
    Swag.require(entry.bindId == "test.settings.set" and not entry.disabled)
    Swag.require(entry.arguments.count == 2 and
                 entry.arguments[0] == "gridVisible: true" and
                 entry.arguments[1] == "render.fogQuality: High")
    lens.runChosen()
    Swag.require(owner.settings.gridVisible and owner.settings.render.fogQuality == .High)

    // A shortened option name that fits two options is declined, and says why.
    lens.setQuery(">settings set render.v: true render.g: true")
    Swag.require(lens.chosenEntry()!.arguments[0] == "render.volumetricFog: true")
    lens.setQuery(">settings set render: true")
    Swag.require(lens.results.sections[0]!.entries[0].disabled)
}

// `Tab` completes a search to what the commands it lists share, then goes through them; from a
// command line it writes the normalized line, then the options the line can go on with. A line
// that runs says what it can still be given.
#test
{
    var owner: LensSettingsOwner
    var host:  Testing.HeadlessHost
    host.setup(800, 600)
    let lens = Lens.View.create(ref host.root)
    lensSettingsSource(lens, ref owner)

    lens.open(">test.settings")
    Swag.require(lens.completeCommandLine() and lens.query() == ">test.settings.")
    Swag.require(lens.completeCommandLine())
    let first = String.from(lens.query())
    Swag.require(Utf8.startsWith(first.toString(), ">test.settings.") and first != ">test.settings.")
    Swag.require(lens.completeCommandLine())
    let second = String.from(lens.query())
    Swag.require(Utf8.startsWith(second.toString(), ">test.settings.") and second != first)
    Swag.require(lens.completeCommandLine() and lens.query() == first)

    // The line says what it can still be given, and Tab goes on to its options.
    lens.setQuery(">settings set grid")
    let line = unwrap lens.chosenEntry()
    Swag.require(not line.disabled)
    Swag.require(line.signature == "[render.globalIllumination] [render.volumetricFog] [render.fogQuality]")
    Swag.require(lens.completeCommandLine() and lens.query() == ">test.settings.set gridVisible: true")
    Swag.require(lens.completeCommandLine() and Utf8.startsWith(lens.query(), ">test.settings.set gridVisible: true render."))
}

// The shortest handle of each command is the fewest last segments that name it alone; commands that
// end alike need one more, and a name that needs every segment has no short handle.
#test
{
    let names  = ["capture.screen.area", "capture.screen.copy", "scope.viewer.copy", "scope.viewer.sort", "a.b", "x.a.b"]
    let report = Lens.HandleReport.audit(names)
    Swag.require(report.count == 6)
    Swag.require(Lens.NameResolution.resolve("a.b", names).name == "a.b")
    Swag.require(report[0].handle == "area" and report[0].hasShort and report[0].shared.isEmpty())
    Swag.require(report[1].handle == "screen.copy" and report[1].shared == "scope.viewer.copy")
    Swag.require(report[2].handle == "viewer.copy" and report[2].shared == "capture.screen.copy")
    Swag.require(report[3].handle == "sort")

    // `a.b` also ends the longer name, which keeps its whole name as its handle.
    Swag.require(report[4].handle == "a.b" and not report[4].hasShort)
    Swag.require(report[5].handle == "x.a.b" and not report[5].hasShort)
}

// The lens lists the names its console reads, once each, for an application test to audit.
#test
{
    var zoom: s32
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    let lens = Lens.View.create(ref host.root)
    lensCatalogSource(lens, ref zoom)
    let names = lens.commandNames()
    Swag.require(names.count == 3 and names[0] == "test.view.zoom")
    let report = Lens.HandleReport.audit(CommandLine.argumentViews(names.toSlice()).toSlice())
    Swag.require(report[0].handle == "zoom" and report[2].handle == "reset")
}

// `>` is a console: a part of a stable name finds its command and `Tab` writes the whole name,
// while a plain search reads titles alone.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 560)
    let lens = lensSetup(ref host)
    lens.open(">lens.sa")
    Swag.require(lens.chosenEntry()!.commandId() == LensSave)
    Swag.require(lens.completeCommandLine())
    Swag.require(Latin1.trim(lens.query()) == Format.toString(">%", LensSave))
    Swag.require(lens.chosenEntry()!.commandId() == LensSave)

    lens.setQuery("test")
    for section in lens.results.sections
    {
        for ref entry in section!.entries
        {
            Swag.require(entry.commandId() != LensSave)
        }
    }
}

// The console answers with the command that was named, even one that cannot run now. Letters
// scattered in a title it does not show bring no row, and a row found by its title shows it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    defer host.shutdown()

    let lens = lensSetup(ref host)
    lens.addSource(.Action, func(results)
    {
        let section = results.addSection("View As")
        section.inline = true
        for title in ["Digits and tabs", "Words"]
        {
            with let entry = section.addEntry(title)
            {
                .id = "test.viewer.choose"
                .arguments.add("viewer: text")
            }
        }
    })

    lens.open(">disab")
    for section in lens.results.sections where section!.label == "View As"
    {
        Swag.require(section.entries.isEmpty())
    }

    lens.setQuery(">tabs")
    let row = unwrap lens.chosenEntry()
    Swag.require(row.commandId() == "test.viewer.choose" and lens.rowNote(row) == "Digits and tabs")

    lens.setQuery(">view as")
    let section = unwrap lens.results.sections[0]
    Swag.require(section.label == "View As" and section.entries.count == 2)
}

// The keyboard goes back where it was, also after the lens opened twice, and nowhere when the
// command that ran under the open lens destroyed that control.
#test
{
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    defer host.shutdown()
    let lens  = Lens.View.create(ref host.root)
    let field = EditBox.create(ref host.root, "text", {10, 10, 100, 24})
    field.setFocus()
    lens.open("/")
    lens.open(">")
    Swag.require(lens.input.hasFocus() and lens.returnFocus == field)
    lens.close()
    Swag.require(field.hasFocus())

    lens.open()
    field.destroyNow()
    lens.close()
    Swag.require(not lens.isOpen() and not lens.input.hasFocus())
}

// The picture and the choice that the keys reached stay chosen when more answers arrive, wherever
// their strip and their line went.
#test
{
    let found = Memory.new!{u64}()
    defer Memory.delete(found)
    var host: Testing.HeadlessHost
    host.setup(800, 600)
    defer host.shutdown()
    let lens = Lens.View.create(ref host.root)
    lens.addRestSource(func|found|(results)
    {
        for index in deref found
        {
            results.addSection("Files").addEntry(Format.toString("File %", index))
        }

        let choice = results.addSection("Choice")
        choice.inline = true
        for name in ["Small", "Medium", "Large"]
        {
            choice.addEntry(name)
        }

        let strip = results.addSection("Pictures")
        for index in 4
        {
            strip.addPicture(Format.toString("Picture %", index))
        }
    })

    lens.open()
    host.keyPress(.Right)
    Swag.require(lens.chosenEntry()!.title == "Medium")
    lens.update()
    Swag.require(lens.chosenEntry()!.title == "Medium")
    deref found = 2
    lens.update()
    Swag.require(lens.chosenEntry()!.title == "Medium")

    host.keyPress(.Down)
    host.keyPress(.Right)
    host.keyPress(.Right)
    Swag.require(lens.chosenStrip() and lens.chosenPicture == 2)
    lens.update()
    Swag.require(lens.chosenStrip() and lens.chosenPicture == 2)
    deref found = 5
    lens.update()
    Swag.require(lens.chosenStrip()!.label == "Pictures" and lens.chosenPicture == 2)
}
