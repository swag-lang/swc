#global public
#global namespace Lens

using Core, Pixel

// The searchable command door of an application, and the source of its optional command menu.
//
// This is the lens of the charter. It opens near the top third of its window, at most
// [[Gui.ThemeMetrics.lens_Width]] wide, on the surface ground with the floating corner and shadow,
// and defocuses the work behind it. A 64 px input takes the query; the results stand under it grouped
// under section labels, one row per entry with its glyph or number, the characters the query
// matched highlighted, and the chosen row on the Arc selection ground. The keys are listed at its
// foot. `↑` `↓` choose, Enter runs the chosen row, `Esc` or a click outside closes it.
//
// An application feeds it two ways:
//
// - **Commands** — [[Gui.Lens.View.addCommand]] registers a command identifier under a family
//   label, such as "File". The lens reads its label, glyph, shortcut and state from the owner's
//   command routing each time it opens, exactly as a menu does, and posts the command when it is
//   chosen. Every command of an application is registered, so every command can be found.
// - **Sources** — [[Gui.Lens.View.addSource]] registers a [[Gui.Lens.Provider]] that answers a
//   query with sections of its own: the lines of a document, its symbols, files to open, recent
//   captures. A source answers the unprefixed query and the one of its [[Gui.Lens.Prefix]];
//   commands answer the unprefixed query and `>`.
//
// After `>`, first words that name a command of the window turn the query into a command line, as
// a console reads one. The stable name does, and so does a shorter handle followed by arguments,
// such as `screen area` or `raw` for `capture.screen.recordActiveWindow`, as
// [[Gui.Lens.NameResolution]] reads it. The words that follow are its argument tokens; for a command
// that declares its options they may be written `name:value`, as bare values, as a bool name or with
// a shortened option name, as [[Gui.Lens.ArgumentResolution]] reads them, and the line spells them
// as `name: value`. Tokens are split by [[Core.CommandLine.tokenize]], and Enter runs it through [[Gui.Lens.View.runCommand]],
// the route MCP uses. The lens shows the command, its argument help and the examples of the
// window, and `>` alone lists the command lines run last. A line that runs lists in faint type the
// options it can still be given, such as `[column:u32] [descending]`. From a search, `Tab` writes
// what the stable names of the commands listed share, when that goes further than what is typed,
// else the chosen command, and pressed again goes through the others. From a command line, it writes
// the chosen row with its arguments, then the options the line can go on with.
//
// Opened with nothing typed, the lens is a palette of what can be done here and now, not a list
// of everything: the sections of the rest sources ([[Gui.Lens.View.addRestSource]]) — the actions
// of the object in hand — then the commands chosen last. An application that declares neither
// still lists all its commands at rest. Typed into, sections rank by their best match. Declared
// aliases, family names and dotted parts of command names also find commands without changing their labels.
// Sources keep their own row order, while commands rank from the best answer down. Commands
// matched only by scattered letters or a typo are left out when usable commands answer precisely.
//
// Applications open the lens with `Ctrl Space` by calling [[Gui.Lens.View.open]].
// [[Gui.Lens.View.createCommandMenu]] builds a classic popup from the same command registrations;
// a command may name a menu subgroup or stay in the lens alone.
//
// ```swag
// with let lens = Lens.View.create(mainWnd)
// {
//     .addCommands(func()->string => appStrings().lens_File, [ActionFile.Open, ActionFile.Save])
//     .addSource(.Line, func|doc|(results)
//     {
//         let section = results.addSection("In this file")
//         for line, index in doc.lines
//         {
//             var found = Lens.match(results.folded, line)
//             if not found.matched
//             {
//                 continue
//             }
//             with let entry = section.addEntry(line, #move found)
//             {
//                 .lead      = Format.toString("%", index + 1)
//                 .monoTitle = true
//             }
//         }
//     })
// }
//
// mainWnd.registerKeyShortcut(.Control, .K, "app.lens")    // and call lens.open() on that command
// ```
struct View
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        readonly
        {
            results: Results                // Answer to the query on screen.
            chosen:  u64 = Swag.U64.Max     // Row the keys and the pointer chose, among `rows`, or `U64.Max`.
            rows:    Array!{Row}            // Section labels and entries, in the order they show.

            chosenPicture: u64     // Picture of the chosen strip the keys stand on; past its pictures, its link.
        }
    }

    #[Swag.View]
    late previousPage: *IconButton
    #[Swag.View]
    late nextPage:     *IconButton
    #[Swag.View]
    late input:        *EditBox
    commands:          Array!{Command}
    sources:           Array!{Source}
    restSources:       Array!{Provider}                // What the lens offers before anything is typed.
    menuFamilies:      Array!{MenuLabelResolver}       // Root families of the command menu placed ahead of the others.
    recent:            Array!{String}                  // Commands chosen last, the latest first.
    helpers:           Array!{CommandHelpResolver}     // Tell what a command is for, asked when the state of the command gives none.
    history:           Array!{String}                  // Command lines run last, without their `>`, the latest first.
    tabCycle:          Array!{String}                  // Queries `Tab` goes through while it is pressed again, one per command the search listed.
    tabAt:             u64                             // Query of `tabCycle` written last.
    tabWritten:        String                          // What `Tab` wrote last, which tells a repeated `Tab` from a key after an edit.
    catalogSources:    Array!{CatalogSource}           // Live command targets the lens lists and runs with its own commands.
    #[Swag.View]
    resultToast:       maybe *Toast                    // Shows what a command of a catalog target answered, created when first needed.
    sectionOrder:      Array!{u64}                     // Sections in the order they show, by index into the results.
    #[Swag.View]
    noticeButton:      maybe *PushButton
    noticeActionWidth: f32
    noticeTextWidth:   f32
    glide:            RowGlide
    scroll:            f32
    pointer:           Math.Point     // Last place of the pointer over the lens, in local coordinates.
    pointerChose:      bool           // Whether the pointer chose the row and still stands on the list.
    #[Swag.View]
    returnFocus:       maybe *Wnd
    hotPicture:        PictureHit
    segment:           u64     // Segment the keys chose in the chosen row of an inline section, by index into its entries.
    inlineChoices:     Array!{InlineChoice}
    aboutTitleWidth:   f32      // Widest title among the rows that can show a description.
    escapeWidth:       f32      // Width of the key that closes the lens, or zero until it is measured again.
    foundCommand:      bool     // Whether the help page on screen is that of the one command a search found.
}

internal struct InlineChoice
{
    #[Swag.View]
    combo:   *ComboBox
    #[Swag.View]
    section: *Section
    row:     u64
    width:   f32     // Width of every segment side by side, with its padding.
}

// A picture of a strip of the lens under a point: the row of the strip, and the picture, or the
// count of pictures of the section for its link.
internal struct PictureHit
{
    row:   u64 = Swag.U64.Max
    index: u64
}

// The `entry` of the [[Gui.Lens.Row]] holding the strip of pictures of its section.
const PictureRow = Swag.U64.Max - 1

// The `entry` of the [[Gui.Lens.Row]] holding every row of an inline section, as segments.
const InlineRow = Swag.U64.Max - 2

// A wrapped line of a section note.
struct NoteLine
{
    text:   string
    reason: bool     // Whether it says why the command line under it cannot run.
}

// The `entry` of the [[Gui.Lens.Row]] holding the note of a section, under its label, or under the
// command line that opens a help page.
const NoteRow = Swag.U64.Max - 3

// The ring of the picture the keys stand on, in a strip of the lens: its gap and its weight.
internal const PictureRingGap   = 2.0
internal const PictureRingWidth = 2.0

// One line of the results of a [[Gui.Lens.View]]: the label of a section, one of its rows, or its strip of pictures.
struct Row
{
    public
    {
        #[Swag.View]
        section: *Section     // Section the line belongs to.
        entry:   u64          // Index of the row in its section, `U64.Max` for the section label, [[Gui.Lens.PictureRow]] for the strip, [[Gui.Lens.InlineRow]] for the segments, [[Gui.Lens.NoteRow]] for the note.
        top:     f32          // Top of the line under the input, before scrolling.
        height:  f32          // Height of the line.
    }
}

// Tells what the command `id` is for, in the language of the application, or answers an empty
// text for a command it does not know. See [[Gui.Lens.View.addHelp]].
public alias CommandHelpResolver = func(id: string)->string

// A command registered on a [[Gui.Lens.View]].
internal struct Command
{
    commandId:   String     // Owns the ID; derive a view only when the registered command is used.
    family:      String
    familyText:  maybe MenuLabelResolver
    aliases:     maybe MenuLabelResolver
    menuFamily:  maybe MenuLabelResolver
    menuGroup:   maybe MenuLabelResolver
    menuSection: u32
    inLens:      bool = true
    inMenu:      bool = true
}

// One currently visible command, with the two menu levels it belongs to.
internal struct MenuCommand
{
    id:      WndId = ""
    family:  String
    group:   String
    section: u32
}

// A source registered on a [[Gui.Lens.View]].
internal struct Source
{
    prefix:   Prefix
    provide:  Provider
    showLink: maybe func||()->bool
}

impl IWnd for View
{
    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        if .owner and .owner.shortcutLens == me
        {
            .owner.shortcutLens = null
        }
    }

    mtd impl onLayout()
    {
        let parent = .parent
        if not parent
        {
            return
        }

        .setPosition(parent.clientRect())
        .placeInput()
        .placeNotice()
        .placePaging()
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let metrics = .themeMetrics()
        let colors  = .themeColors()
        let body    = .body()

        paintFloatingShadow(me, painter, body, metrics.corner_Floating)
        paintFloatingGround(me, painter, body, metrics.corner_Floating)

        // The input band: the query is the edit box; the key that closes the lens stands
        // at its end.
        let small = .theme().createDefaultFont(metrics.defaultFontSize)
        let escX  = body.right() - metrics.lens_TextInset - .escapeRoom()
        paintKeyCaps(me, painter, escX, body.y + metrics.lens_InputHeight * 0.5, LensCloseKey)
        painter.fillRect(Math.Rectangle{body.x, body.y + metrics.lens_InputHeight, body.width, metrics.separator_HairlineSize}, colors.line)

        .paintNotice(painter, body)
        let list = .listRect()
        painter.pushClippingRect(list)
        if .rows.isEmpty() and not .results.pending and .results.query.count > 0
        {
            discard paintTextLine(painter, body.x + metrics.lens_TextInset, list.y + metrics.lens_RowHeight * 0.5, strings().lens_Empty, small, colors.faintText)
        }

        let aboutLeft = .aboutColumn(body)
        for row, index in .rows
        {
            let rect = Math.Rectangle{body.x, list.y + row.top - .scroll, body.width, row.height}
            if rect.bottom() < list.y or rect.y > list.bottom()
            {
                continue
            }

            if row.entry == Swag.U64.Max
            {
                .paintSectionRow(painter, rect, row.section)
            }
            else if row.entry == PictureRow
            {
                .paintPictureRow(painter, rect, row.section)
            }
            else if row.entry == InlineRow
            {
                .paintInlineTitle(painter, rect, index)
            }
            else if row.entry == NoteRow
            {
                .paintNoteRow(painter, rect, row.section)
            }
            else
            {
                let entry = ref row.section.entries[row.entry]
                if entry.argument != .None
                {
                    .paintArgumentRow(painter, rect, row.section, entry, index == .chosen)
                }
                else if .isConsoleRow(entry)
                {
                    .paintCommandRow(painter, rect, row.section, entry, index == .chosen)
                }
                else
                {
                    .paintEntryRow(painter, rect, entry, index == .chosen, aboutLeft)
                }
            }
        }

        painter.popClippingRect()
        .paintFooter(painter, body)
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let pos = .surfaceToLocal(evt.surfacePos)
        switch evt.kind
        {
        case .Move:

            .cursor = Cursor.from(.prefixAt(pos) != .None ? CursorShape.Hand : CursorShape.Arrow)

            // A real child ComboBox owns pointer movement and selection for inline rows.
            let row = .rowAt(pos)
            .pointer = pos
            if row == Swag.U64.Max
            {
                .pointerChose = false
            }
            else if .rows[row].entry != InlineRow and (evt.delta.x != 0 or evt.delta.y != 0)
            {
                .pointerChose = true
                if row != .chosen
                {
                    .chosen = row
                    .invalidate()
                }
            }

            // A picture under the pointer is ringed, and the keys go on from it.
            let hot = .pictureAt(pos)
            if hot.row != .hotPicture.row or hot.index != .hotPicture.index
            {
                .hotPicture = hot
                if hot.row != Swag.U64.Max
                {
                    .chosen        = hot.row
                    .chosenPicture = hot.index
                }

                .invalidate()
            }

        case .Leave:
            .pointerChose = false
            if .hotPicture.row != Swag.U64.Max
            {
                .hotPicture = {}
                .invalidate()
            }

        case .Pressed:
            if evt.button != .Left
            {
                break
            }

            if not .body().contains(pos)
            {
                .close()
                break
            }

            // The source names are also navigation: browsing needs no prefix vocabulary.
            let prefix = .prefixAt(pos)
            if prefix != .None
            {
                var query: String = prefixText(prefix)
                query.append(.results.query)
                .setQuery(query)
                .input.setFocus()
                break
            }

            // A picture or the link of a strip runs at once.
            let picture = .pictureAt(pos)
            if picture.row != Swag.U64.Max
            {
                .runPicture(.rows[picture.row].section, picture.index)
                break
            }

            let row = .rowAt(pos)
            if row != Swag.U64.Max
            {
                if .rows[row].entry == InlineRow
                {
                    break
                }

                .chosen = row
                .runChosen()
            }

        case .Wheel:
            let scroll = -evt.delta.y
            if not .pageAtScrollEdge(scroll)
            {
                .wheelRows(scroll)
            }

        case .Released where evt.button == .Right:
            let row = .rowAt(pos)
            if row != Swag.U64.Max and .rows[row].entry < .rows[row].section.entries.count
            {
                .chosen      = row
                evt.accepted = .showChosenMenu(evt.surfacePos)
            }

        default:
            break
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = evt.kind == .Pressed and .handleKey(evt.key, evt.modifiers)
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .ThemeChanged
        {
            .updateBackdrop()
        }

        // The Escape label is set in the font of the theme, in the words of the language.
        if evt.kind == .ThemeChanged or evt.kind == .LanguageChanged
        {
            .escapeWidth = 0
        }

        if (evt.kind == .ThemeChanged or evt.kind == .LanguageChanged) and .isLocallyVisible()
        {
            .input.setPlaceholder(strings().lens_Placeholder)
            .input.style.setFont(.theme().createDefaultFontFamily(.themeMetrics().lens_InputFontSize))
            .labelPaging()
            .refresh()
        }

        evt.accepted = false
    }
}

// Returns the top of a lens opened over `over`, from the top of `over`: near its top third, and
// clear of the window chrome.
private func restingTop(over: *Wnd, height: f32)->f32
{
    let metrics = over.themeMetrics()
    return Math.max(Math.round(height * metrics.lens_TopRatio), over.stripInset() + metrics.floating_Inset)
}

// Returns where a box `width` wide, opened by a command chosen in a lens over `over`, stands:
// centred where the lens stood, its top on the top of the lens, in surface coordinates.
//
// A command chosen in the lens may ask for more, a zoom or an option sheet. Its box takes the
// place the reader's eyes were on, not the corner of a control the window does not show.
func followUpPoint(over: *Wnd, width: f32)->Math.Point
{
    let rect = over.surfaceRect()
    return {Math.round(rect.horzCenter() - width * 0.5), rect.y + restingTop(over, rect.height)}
}

impl View
{
    // Creates a hidden lens over the top view of `owner`.
    //
    // `owner` routes the commands of the lens: their labels, glyphs and states are computed from
    // it, and a chosen command is posted to it.
    #[Swag.Discardable]
    func create(owner: *Wnd)->*View
    {
        with let result = Wnd.create!{View}(owner.topView(), null, {})
        {
            .owner           = owner
            .dockStyle       = .Float
            .backgroundStyle = .Transparent
            .focusPolicy     = .Click
            .wndFlags.add(.Hidden)
        }

        owner.shortcutLens = result

        let metrics = result.themeMetrics()
        with result.input = EditBox.create(result, "", {})
        {
            .setForm(.Transparent)
            .wndFlags.add(.NoFocusRing)
            .setPlaceholder(strings().lens_Placeholder)
            .style.setFont(result.theme().createDefaultFontFamily(metrics.lens_InputFontSize))
            .sigTextChanged += func|lens = result|(_)
            {
                lens.refresh()
            }

            .hookOnEvent = func|lens = result|(wnd, evt)->bool
            {
                if evt is KeyEvent as key where key.kind == .Pressed
                {
                    if lens.handleKey(key.key, key.modifiers)
                    {
                        key.accepted = true
                        return true
                    }

                    // Typing belongs to the query: a key without a command modifier never
                    // reaches the shortcuts of the window behind the lens.
                    if not key.modifiers.has(.Control) and not key.modifiers.has(.Alt)
                    {
                        wnd.itf.onEvent(evt)
                        key.accepted = true
                        return true
                    }
                }

                return false
            }
        }

        with result.previousPage = IconButton.createQuiet(result, menu: false)
        {
            .dockStyle  = .Float
            .sigPressed += func|lens = result|(_) { lens.pageResults(-1) }
        }

        with result.nextPage = IconButton.createQuiet(result, menu: false)
        {
            .dockStyle  = .Float
            .sigPressed += func|lens = result|(_) { lens.pageResults(1) }
        }

        result.labelPaging()
        return result
    }

    // Registers the command `id` under the section label `family`.
    //
    // The row shows the label, glyph and shortcut the owner computes for the command, and is left
    // out while the command is hidden. A disabled command shows faint and cannot be chosen.
    // `aliases` resolves semicolon-separated alternative phrases in the current language. They
    // find the same command below precise title matches, without highlighting unrelated title bytes.
    // `menuFamily` and `menuGroup` place it in the optional popup; `inMenu: false` keeps it in
    // the lens alone, while `inLens: false` keeps a choice supplied by a lens source in the menu
    // alone. A missing menu family uses the lens family, and a missing group is direct.
    // Adjacent direct commands, or adjacent commands of one group, with different `menuSection` values receive a separator.
    mtd addCommand(family: string, id: WndId, aliases: maybe MenuLabelResolver = null, menuFamily: maybe MenuLabelResolver = null, menuGroup: maybe MenuLabelResolver = null, menuSection: u32 = 0, inLens = true, inMenu = true)
        where ends .commands
    {
        .commands.add(Command{commandId: id, family: family, aliases: aliases,
                              menuFamily: menuFamily, menuGroup: menuGroup, menuSection: menuSection,
                              inLens: inLens, inMenu: inMenu})
    }

    // Registers `resolver`, which tells what a command is for.
    //
    // The lens shows that purpose under the command line of the command, and lists it in MCP
    // discovery. It asks the resolvers in the order they were added for each command whose state
    // gives no help of its own, and keeps the first non-empty answer. A resolver reads its text
    // from the strings of the application, so it follows the language, and answers an empty text
    // for a command it does not know.
    mtd addHelp(resolver: CommandHelpResolver)
        where ends .helpers
    {
        .helpers.add(resolver)
    }

    // Registers the command `id` under a section label read from `family` each time the lens
    // opens, so it follows the language of the application. `aliases` follows the same contract
    // as the overload with a fixed family label.
    mtd addCommand(family: MenuLabelResolver, id: WndId, aliases: maybe MenuLabelResolver = null, menuFamily: maybe MenuLabelResolver = null, menuGroup: maybe MenuLabelResolver = null, menuSection: u32 = 0, inLens = true, inMenu = true)
        where ends .commands
    {
        .commands.add(Command{commandId: id, familyText: family, aliases: aliases,
                              menuFamily: menuFamily, menuGroup: menuGroup, menuSection: menuSection,
                              inLens: inLens, inMenu: inMenu})
    }

    // Registers several commands under the section label `family`.
    mtd addCommands(family: string, ids: [..] const WndId, menuFamily: maybe MenuLabelResolver = null, menuGroup: maybe MenuLabelResolver = null, menuSection: u32 = 0, inLens = true, inMenu = true)
        where ends .commands
    {
        for id in ids
        {
            .addCommand(family, id, menuFamily: menuFamily, menuGroup: menuGroup, menuSection: menuSection, inLens: inLens, inMenu: inMenu)
        }
    }

    // Registers several commands under a section label read from `family` each time the lens opens.
    mtd addCommands(family: MenuLabelResolver, ids: [..] const WndId, menuFamily: maybe MenuLabelResolver = null, menuGroup: maybe MenuLabelResolver = null, menuSection: u32 = 0, inLens = true, inMenu = true)
        where ends .commands
    {
        for id in ids
        {
            .addCommand(family, id, menuFamily: menuFamily, menuGroup: menuGroup, menuSection: menuSection, inLens: inLens, inMenu: inMenu)
        }
    }

    // Places the root family `family` of the command menu ahead of the undeclared ones.
    //
    // Declared families open from the root in the order of their declaration, before every other
    // family, which keeps the order of its first registered command. Declaring a family adds no
    // command: a family without a visible command stays out of the menu. The lens keeps the order
    // of its registrations.
    mtd addMenuFamily(family: MenuLabelResolver)
        where ends .menuFamilies
    {
        .menuFamilies.add(family)
    }

    // Builds a popup menu solely from the registered commands and their current state.
    //
    // Families open from the root, and an optional group opens one further submenu. A family
    // holding one direct command becomes a root action. Separators follow direct command
    // sections and the boundary between direct actions and submenus. Hidden commands are omitted; disabled
    // commands remain visible. The caller opens the result with
    // [[Gui.MenuCtrl.doModal]] and `autoDestroy: true`, or destroys it when no longer needed.
    mtd createCommandMenu()->*MenuCtrl
    {
        let owner = unwrap .ownerOrParent()
        let menu  = MenuCtrl.createPopup(owner, owner: owner)
        var entries:           Array!{MenuCommand}
        var families:          Array!{String}
        var lastRootWasDirect: bool
        var hasRootEntry:      bool

        // Resolve localized placement and visibility before allocating any menu branches.
        for ref command in .commands where command.inMenu
        {
            let state = owner.sendComputeCommandStateEvent(command.commandId.toString())
            if state.updatedFields.has(.Hidden) and state.hidden
            {
                continue
            }

            if (not state.updatedFields.has(.Name) or state.name.isEmpty()) and
               (not state.updatedFields.has(.LongName) or state.longName.isEmpty())
            {
                continue
            }

            let family = command.menuFamily ? command.menuFamily() :
                         (command.familyText ? command.familyText() : command.family.toString())
            if not families.contains(family)
            {
                families.add(family)
            }

            entries.add(MenuCommand{command.commandId.toString(), family, command.menuGroup ? command.menuGroup() : "", command.menuSection})
        }

        // Declared families come first, in the order of their declaration.
        if .menuFamilies.count
        {
            var ordered: Array!{String}
            for declared in .menuFamilies
            {
                let label = declared()
                if families.contains(label) and not ordered.contains(label)
                {
                    ordered.add(label)
                }
            }

            for family in families where not ordered.contains(family)
            {
                ordered.add(family)
            }

            families = #move ordered
        }

        for family in families
        {
            var one:   maybe *const MenuCommand
            var count: u32
            for ref entry in entries where entry.family == family
            {
                one   = entry
                count += 1
            }

            let direct = count == 1 and one and one.group.isEmpty()
            if hasRootEntry and direct != lastRootWasDirect
            {
                menu.addSeparator()
            }

            hasRootEntry      = true
            lastRootWasDirect = direct
            if direct
            {
                menu.addItem(one!.id)
                continue
            }

            let branch = MenuCtrl.createPopup(menu, owner: owner)
            var groups:       Array!{String}
            var groupMenus:   Array!{*MenuCtrl}
            var groupLast:    Array!{u32}
            var hasRow:       bool
            var lastWasGroup: bool
            var lastSection:  u32
            for ref entry in entries where entry.family == family
            {
                if entry.group.isEmpty()
                {
                    if hasRow and (lastWasGroup or entry.section != lastSection)
                    {
                        branch.addSeparator()
                    }

                    branch.addItem(entry.id)
                    hasRow       = true
                    lastWasGroup = false
                    lastSection  = entry.section
                    continue
                }

                var group:      maybe *MenuCtrl
                var groupIndex: u64
                for name, index in groups where deref name == entry.group
                {
                    group      = groupMenus[index]
                    groupIndex = index
                    break
                }

                if not group
                {
                    group = MenuCtrl.createPopup(branch, owner: owner)
                    if hasRow and (not lastWasGroup or entry.section != lastSection)
                    {
                        branch.addSeparator()
                    }

                    groupIndex = groups.count
                    groups.add(entry.group)
                    groupMenus.add(group)
                    groupLast.add(entry.section)
                    branch.addPopup(entry.group, group)
                    hasRow       = true
                    lastWasGroup = true
                    lastSection  = entry.section
                }

                if entry.section != groupLast[groupIndex]
                {
                    group.addSeparator()
                    groupLast[groupIndex] = entry.section
                }

                group.addItem(entry.id)
            }

            menu.addPopup(deref family, branch)
        }

        return menu
    }

    // Opens the registered command menu from the caption's icon button.
    mtd openCommandMenu(button: *IconButton)
    {
        discard .createCommandMenu().doModal(button, autoDestroy: true)
    }

    // Registers a source of rows answering the unprefixed query and the query of `prefix`.
    //
    // With [[Gui.Lens.Prefix.None]], the source answers the unprefixed query only. Sources answer
    // in the order they were added, before the commands. `showLink` controls whether this
    // source's shortcut appears in the footer for the current context.
    mtd addSource(prefix: Prefix, provide: Provider, showLink: maybe func||()->bool = null)
        where ends .sources
    {
        .sources.add(Source{prefix, provide, showLink})
    }

    // Registers a source of the rows the lens offers before anything is typed.
    //
    // A rest source adds the sections of what can be done here and now — the actions of the
    // selection, of the open file, of the stage — and reads the state of the application each time
    // the lens opens. They show in the order they were added, before the commands chosen last.
    mtd addRestSource(provide: Provider)
        where ends .restSources
    {
        .restSources.add(provide)
    }

    // Adds to `section` the rows of the commands `ids`, as the owner of the lens states them now.
    //
    // A hidden command is left out, and with `enabledOnly` one that cannot run now as well. This
    // is how a rest source offers the actions of the object in hand: a selection's commands are
    // registered once, and only those that apply show.
    mtd addCommandRows(section: *Section, ids: [..] const WndId, enabledOnly = false)
        where section.entries keeps ids
        where ends section.entries
    {
        let found = .ownerOrParent()
        if not found
        {
            return
        }

        let owner: *Wnd = found
        for id in ids
        {
            let state = owner.sendComputeCommandStateEvent(id)
            if state.updatedFields.has(.Hidden) and state.hidden
            {
                continue
            }

            if enabledOnly and state.updatedFields.has(.Disabled) and state.disabled
            {
                continue
            }

            var title: String
            if state.updatedFields.has(.LongName)
            {
                title = state.longName
            }
            else if state.updatedFields.has(.Name)
            {
                title = state.name
            }

            if title.isEmpty()
            {
                continue
            }

            with let entry = section.addEntry(title)
            {
                .id         = id
                .about      = me.purposeOf(id, title.toString(), ref state)
                .disabled   = state.updatedFields.has(.Disabled) and state.disabled
                .checked    = state.updatedFields.has(.Checked) and state.checked
                .checkable  = state.updatedFields.has(.Checked)
                .critical   = state.updatedFields.has(.RenderingHint) and state.renderingHint.has(.Critical)
                .monoDetail = true
                if state.updatedFields.has(.Icon)
                {
                    .glyph = state.icon
                }

                if state.updatedFields.has(.Shortcut)
                {
                    .shortcut = state.shortcut
                }

                // A row that cannot run says why; its key stays at the end of the row.
                if .disabled and state.updatedFields.has(.Reason)
                {
                    .detail     = state.reason
                    .monoDetail = false
                }
            }
        }
    }

    // Opens the lens with `query` typed in its input, such as a prefix.
    //
    // The keyboard moves to the input and comes back where it was when the lens closes.
    mtd open(query: string = "")
    {
        .updateBackdrop()
        if not .isOpen()
        {
            .returnFocus = .focusedWindow()
        }

        .escapeWidth = 0
        .input.setPlaceholder(strings().lens_Placeholder)
        .input.style.setFont(.theme().createDefaultFontFamily(.themeMetrics().lens_InputFontSize))
        .labelPaging()
        .itf.onLayout()
        .bringToFront()
        discard .app().animator.arrive(me)
        .input.setText(query, notify: false)
        .input.setSelection(query.count, query.count)
        .input.setFocus()
        .refresh()
    }

    private mtd updateBackdrop()
    {
        let metrics = .themeMetrics()

        // The renderer takes the kernel's support; a Gaussian reaches three standard deviations.
        .backdrop = BackdropEffect{algorithm: .Gaussian,
                                   radius: metrics.lens_BlurRadius * 3,
                                   saturation: metrics.lens_Saturation,
                                   tint: .themeColors().floating_Shadow.withAlphaF32(metrics.lens_TintOpacity)}
    }

    // Closes the lens without running anything.
    mtd close()
        where ends any Application.animator.animations
    {
        if not .isLocallyVisible()
        {
            return
        }

        discard .app().animator.leave(me)
        let back = .returnFocus
        .returnFocus = null

        // A command run with the lens kept open can have destroyed the control that had the keyboard
        if back and holdsWindow(.topView(), back) and back.focusPolicy != .None and back.isVisible()
        {
            back.setFocus()
            return
        }

        // A keyboard shortcut on a neutral surface first seeds its root with fallback focus.
        // That root has no focus policy and cannot accept setFocus on return. Hiding the lens
        // may have focused the first button behind it, so clear that accidental selection.
        .surface?.clearFocus()
    }

    // Reports whether the lens is on screen.
    mtd isOpen()->bool => .isLocallyVisible()

    // Replaces the query, as if the reader typed it.
    mtd setQuery(query: string)
        where ends any EditBox.children
    {
        .input.setText(query, notify: false)
        .input.revealCaret()
        .refresh()
    }

    // Returns the query typed in the input, prefix included.
    mtd query()->string => .input.text()

    // Returns the ordered selection endpoints in the query input.
    mtd querySelection()->struct {first: u64, last: u64}
    {
        return {.input.selectionStartIndex(), .input.selectionEndIndex()}
    }

    // Selects a range of the query input and reveals its caret.
    mtd setQuerySelection(first, last: u64)
    {
        let count = .input.text().count
        .input.setSelection(Math.min(first, count), Math.min(last, count))
        .input.revealCaret()
    }

    // Asks every source and command for the rows of the query on screen again.
    mtd refresh()
    {
        let typed = .input.text()
        let split = splitPrefix(typed)
        for choice in .inlineChoices
        {
            choice.combo.hide()
            choice.combo.clear()
        }

        .results.reset(split.rest, split.prefix)
        .foundCommand = false

        // At rest the lens is a palette of the context and the commands chosen last; an
        // application that declares neither lists everything, as typing an empty query would.
        if typed.count == 0 and (not .restSources.isEmpty() or not .recent.isEmpty())
        {
            for provide in .restSources
            {
                provide(ref .results)
            }

            .addRecentSection()
        }
        else
        {
            // A query that names a command after `>` is a command line, which no source answers.
            let commandLine = split.prefix == .Action and .addCommandLine(split.rest)
            for source in .sources where not commandLine and (split.prefix == .None or source.prefix == split.prefix)
            {
                source.provide(ref .results)
            }

            if split.prefix == .Action and split.rest.count == 0
            {
                .addHistorySection()
            }

            if not commandLine and (split.prefix == .None or split.prefix == .Action)
            {
                .addCommandSections()
                .addCatalogSections()
            }

            if .commands.count and
               not commandLine and
               split.rest.count >= 3 and
               (split.prefix == .None or split.prefix == .Action)
            {
                let title = strings().shortcuts_Open
                let found = match(.results.folded, title)
                if found.matched and found.score >= ClearMatchScore
                {
                    let section    = .results.addSection(strings().lens_Application)
                    with let entry = section.addEntry(title, found)
                    {
                        .glyph = me.theme().icon(.Settings, me.themeMetrics().menuPopup_IconSize)
                        .run   = func|view = me|() { view.showKeyboardShortcuts() }
                    }
                }
            }
        }

        let overrides = .app().shortcutOverrides.toSlice()
        for section in .results.sections
        {
            for ref entry in section!.entries where not entry.bindId.isEmpty() and entry.catalogTarget.isEmpty() and entry.argument == .None
            {
                if let binding = shortcutOverride(overrides, entry.bindId)
                {
                    entry.shortcut = binding.key == .None ? String{} : Input.formatKeyShortcut(binding.modifiers, binding.key)
                }
            }
        }

        .updateNotice()
        .spreadConsoleChoices()
        .rankResults()
        .openSoleCommand()
        .buildRows()
        .buildInlineChoices()
        .app().animator.cancel(.glide.motion)
        .scroll       = 0
        .pointerChose = false
        .hotPicture   = {}
        .chosen       = Swag.U64.Max
        .moveChoice(1)
        .itf.onLayout()
        .invalidate()
    }

    // Asks for the rows of the same query again because its answers changed, such as a search that
    // found more files.
    //
    // Unlike [[refresh]], this keeps the reader's place. The row under the pointer, or else the one
    // the keys reached, stays where it was on screen while others arrive around it, and stays
    // chosen. A list nobody touched keeps its first row chosen.
    mtd update()
    {
        let pointed = .pointerChose
        let anchor  = pointed ? .rowAt(.pointer) : .chosen
        let gliding = .app().animator.isActive(.glide.motion)
        let scroll  = gliding ? .glide.target : .scroll
        let strip   = .chosenStrip()
        let line    = .chosen < .rows.count and .rows[.chosen].entry == InlineRow ? .rows[.chosen].section : null
        let touched = pointed or
                      scroll > 0 or
                      (.chosen != Swag.U64.Max and .chosen != .firstSelectable()) or
                      (strip and .chosenPicture != 0) or
                      (line and .segment != .restingSegment(line))
        if not touched
        {
            .refresh()
            return
        }

        // The rows go with the results they show, so the anchor is kept by what names it.
        var title, detail: String
        var top: f32
        let named = anchor < .rows.count and .rows[anchor].entry < .rows[anchor].section.entries.count
        if named
        {
            let entry = ref .rows[anchor].section.entries[.rows[anchor].entry]
            title     = entry.title
            detail    = entry.detail
            top       = .rows[anchor].top - scroll
        }

        // A strip of pictures or a line of choices goes by its place, and by its label.
        let whole   = strip orelse line
        let label   = whole ? String.from(whole.label) : String{}
        let kind    = strip ? PictureRow : InlineRow
        let picture = .chosenPicture
        let segment = .segment
        let onStrip = .hotPicture.row != Swag.U64.Max
        .refresh()

        .scroll = scroll
        var kept = Swag.U64.Max
        if named
        {
            for row, index in .rows where row.entry < row.section.entries.count and .isSelectable(index)
            {
                let entry = ref row.section.entries[row.entry]
                if entry.title != title or entry.detail != detail
                {
                    continue
                }

                // Of two equal rows, the nearest to where the reader saw it.
                if kept == Swag.U64.Max or Math.abs(row.top - top - scroll) < Math.abs(.rows[kept].top - top - scroll)
                {
                    kept = index
                }
            }

            if kept != Swag.U64.Max
            {
                .scroll = .rows[kept].top - top
            }
        }

        .scroll = Math.clamp(.scroll, 0, .maxScroll())
        if pointed
        {
            // At an end of the list the anchor can move: the choice is what the pointer shows.
            let under = .rowAt(.pointer)
            if under != Swag.U64.Max and .rows[under].entry != InlineRow
            {
                kept = under
            }
        }

        if whole and not named and kept == Swag.U64.Max
        {
            for row, index in .rows where row.entry == kind and row.section.label == label and .isSelectable(index)
            {
                kept     = index
                .segment = segment
                break
            }
        }

        if kept != Swag.U64.Max
        {
            let section = .rows[kept].section
            let count   = section.pictures.count + (section.link.isEmpty() ? 0 : 1)
            .chosen        = kept
            .chosenPicture = .rows[kept].entry == PictureRow and picture < count ? picture : 0
        }

        .hotPicture   = onStrip ? .pictureAt(.pointer) : PictureHit{}
        .pointerChose = pointed
        .placePaging()
        .syncInlineSelection()
        .invalidate()
    }

    // Opens the shared editor for the lens commands and the owner's registered shortcuts.
    //
    // Commands with no default shortcut can also be assigned. `from` optionally identifies
    // an already open options surface that should own the modal editor.
    mtd showKeyboardShortcuts(from: maybe *Surface = null)
    {
        let owner = unwrap .ownerOrParent()
        var commands: Array!{ShortcutCommand}
        for ref command in .commands
        {
            addShortcutCommand(ref commands, owner, command.commandId, null)
        }

        collectShortcutCommands(owner, ref commands)
        for ref chord in .app().defaultUserHotKeys
        {
            addShortcutCommand(ref commands, unwrap chord.target, chord.id, chord, system: true)
        }

        let generated = .shortcutSourceRows()
        for section in generated.sections
        {
            for ref entry in section!.entries where not entry.bindId.isEmpty() and (entry.run or entry.commandId())
            {
                var existing: maybe *ShortcutCommand
                for ref command in commands where command.id == entry.bindId
                {
                    existing = command
                    break
                }

                if not existing
                {
                    existing        = commands.emplaceInitAddress()
                    existing.id     = entry.bindId
                    existing.title  = entry.title
                    existing.source = true
                }

                for chord in [entry.defaultKey, entry.alternateDefaultKey] where chord.key != .None
                {
                    if not hasShortcutChord(existing.defaults.toSlice(), chord)
                    {
                        existing.defaults.add(chord)
                    }
                }
            }
        }

        editKeyboardShortcuts(unwrap (from orelse owner.surface), commands.toSlice())
    }

    private mtd shortcutSourceRows()->Results
    {
        var result: #returntype
        result.reset("", .Action, collectingShortcuts: true)
        for source in .sources where source.prefix == .Action
        {
            source.provide(ref result)
        }

        return result
    }

    internal mtd routeSourceShortcut(target: *Wnd, key: *const KeyEvent)->bool
    {
        if .isOpen()
        {
            return false
        }

        let overrides       = .app().shortcutOverrides.toSlice()
        let generated       = .shortcutSourceRows()
        let chord           = KeyShortcut{key.modifiers, key.key}
        var replacesDefault = false
        for section in generated.sections
        {
            for ref entry in section!.entries where not entry.bindId.isEmpty() and (entry.run or entry.commandId())
            {
                let binding = shortcutOverride(overrides, entry.bindId)
                if not binding
                {
                    continue
                }

                if binding.key == key.key and binding.modifiers == key.modifiers
                {
                    if not entry.disabled
                    {
                        if entry.run
                        {
                            let callback = entry.run
                            runCommandCallback(entry.bindId, ref callback)
                        }
                        else if let receiver = entry.target orelse .ownerOrParent()
                        {
                            let arguments = CommandLine.argumentViews(entry.arguments.toSlice())
                            receiver.sendCommandEvent(entry.commandId(), arguments.toSlice())
                        }
                    }

                    return true
                }

                if sameChord(entry.defaultKey, chord) or sameChord(entry.alternateDefaultKey, chord)
                {
                    replacesDefault = true
                }
            }
        }

        if replacesDefault
        {
            target.sendCommandEvent(target.keyShortcut(key.modifiers, key.key))
        }

        return replacesDefault
    }

    // Moves the choice by `delta` selectable rows, staying on the first or the last one.
    mtd moveChoice(delta: s64)
    {
        var index = .chosen == Swag.U64.Max ? -1_s64 : cast(s64, .chosen)
        var steps = Math.abs(delta)
        let step  = delta < 0 ? -1_s64 : 1_s64
        var last  = index
        while steps > 0
        {
            index += step
            if index < 0 or index >= cast(s64, .rows.count)
            {
                break
            }

            if .isSelectable(cast(u64, index))
            {
                last  = index
                steps -= 1
            }
        }

        if last >= 0 and cast(u64, last) != .chosen
        {
            .chosen        = cast(u64, last)
            .chosenPicture = 0
            let row = .rows[.chosen]
            if row.entry == InlineRow
            {
                .segment = .restingSegment(row.section)
            }

            .revealChosen()
            .syncInlineSelection()
            .invalidate()
        }
    }

    // Selects a visible row with this command and its first argument.
    // Returns false if the current results do not contain it.
    mtd chooseCommand(id: WndId, firstArgument: string)->bool
    {
        for row, index in .rows where row.entry < row.section.entries.count and .isSelectable(index)
        {
            let entry = ref row.section.entries[row.entry]
            if entry.commandId() == id and
               entry.arguments.count and
               entry.arguments[0] == firstArgument
            {
                .chosen        = index
                .chosenPicture = 0
                .revealChosen()
                .invalidate()
                return true
            }
        }

        return false
    }

    // Returns the chosen row, or `null` when nothing is chosen.
    mtd chosenEntry()->maybe *Entry
    {
        if .chosen >= .rows.count
        {
            return null
        }

        let row = .rows[.chosen]
        if row.entry == InlineRow
        {
            return .segment < row.section.entries.count ? ref row.section.entries[.segment] : null
        }

        if row.entry == PictureRow
        {
            return null
        }

        return ref row.section.entries[row.entry]
    }

    // Returns the strip of pictures the keys stand on, or null.
    mtd chosenStrip()->maybe *Section
    {
        if .chosen >= .rows.count or .rows[.chosen].entry != PictureRow
        {
            return null
        }

        return .rows[.chosen].section
    }

    private mtd runPicture(section: *Section, index: u64)
    {
        if index < section.pictures.count
        {
            let picture: Picture = section.pictures[index]
            let owner = .ownerOrParent()
            .close()
            if picture.run
            {
                let callback = picture.run
                runCommandCallback(picture.id orelse "", ref callback)
            }
            else if picture.id and owner
            {
                let arguments = CommandLine.argumentViews(picture.arguments.toSlice())
                owner.postCommandEvent(picture.id, arguments.toSlice())
            }

            return
        }

        let run = section.linkRun
        .close()
        if run
        {
            run()
        }
    }

    // Closes the lens and runs the chosen row, as Enter does.
    //
    // Nothing runs when no row is chosen or the chosen row is disabled. With `keepOpen`, as
    // `Ctrl Enter` asks, the lens stays, its rows are asked for again so a setting shows its new
    // state, and the choice stays on the row that ran.
    mtd runChosen(keepOpen = false)
    {
        // A picture of a strip, or its link, runs as a click does.
        let strip = .chosenStrip()
        if strip
        {
            .runPicture(strip, .chosenPicture)
            return
        }

        let entry = .chosenEntry()
        if not entry or entry.disabled
        {
            return
        }

        // An option of a typed command line is written into the line, for its value to follow.
        if entry.completesOption
        {
            discard .completeCommandLine()
            return
        }

        // The page of a found command stands for the row a search would show, and runs as that row.
        let page = .foundCommand and .rows[.chosen].section.page
        if page and entry.target and entry.arguments.isEmpty()
        {
            let receiver = entry.target
            let command  = entry.bindId
            if keepOpen
            {
                receiver.sendCommandEvent(command)
                .refresh()
            }
            else
            {
                .close()
                receiver.sendCommandEvent(command)
            }

            return
        }

        // A typed command line, its examples and its history run by name, as MCP runs them.
        if .rows[.chosen].section.invocation
        {
            .runInvocation(entry, keepOpen)
            return
        }

        let run       = entry.run
        let id        = entry.commandId()
        let command   = String.from(id orelse entry.bindId.toString())
        let values    = entry.arguments
        let arguments = CommandLine.argumentViews(values.toSlice())
        let receiver  = entry.target
        let target    = receiver orelse .ownerOrParent()
        if entry.id and not entry.target and arguments.isEmpty()
        {
            .remember(command)
        }

        if not keepOpen
        {
            .close()
            if run
            {
                runCommandCallback(command, ref run)
            }
            else if id and receiver
            {
                receiver.sendCommandEvent(command, arguments.toSlice())
            }
            else if id and target
            {
                target.postCommandEvent(command, arguments.toSlice())
            }

            return
        }

        if run
        {
            runCommandCallback(command, ref run)
        }
        else if id and target
        {
            target.sendCommandEvent(command, arguments.toSlice())
        }

        let chosen  = .chosen
        let segment = .segment
        .refresh()
        if chosen < .rows.count and .isSelectable(chosen)
        {
            .chosen  = chosen
            .segment = segment
            .revealChosen()
            .invalidate()
        }
    }
}

private impl View
{
    // The keys of the lens, whichever of its windows holds the keyboard. `Ctrl Enter` runs the
    // chosen row and keeps the lens open, to flip several settings in a row.
    mtd handleKey(key: Input.Key, modifiers: Input.KeyModifiers)->bool
    {
        if (key == .Apps and modifiers == .None) or (key == .F10 and modifiers == .Shift)
        {
            if .chosen >= .rows.count
            {
                return false
            }

            .revealChosen()
            let list   = .listRect()
            let row    = .rows[.chosen]
            let bottom = Math.clamp(list.y + row.top + row.height - .scroll, list.y, list.bottom())
            return .showChosenMenu(.localToSurface(Math.Point{list.x + .themeMetrics().lens_TextInset, bottom}))
        }

        if key == .Return and modifiers == .Control
        {
            .runChosen(keepOpen: true)
            return true
        }

        let page = Math.max(1_s64, cast(s64, .listRect().height / .themeMetrics().lens_RowHeight) - 1)

        // Along a strip of pictures, the arrows go from one picture to the next, then to its link.
        let strip = .chosenStrip()
        if strip and (key == .Left or key == .Right)
        {
            let count = strip.pictures.count + (strip.link.isEmpty() ? 0 : 1)
            if key == .Left and .chosenPicture > 0
            {
                .chosenPicture -= 1
            }
            else if key == .Right and .chosenPicture + 1 < count
            {
                .chosenPicture += 1
            }

            .invalidate()
            return true
        }

        switch key
        {
        case .Up:       .moveResultChoice(-1)
        case .Down:     .moveResultChoice(1)
        case .PageUp:   .moveResultChoice(-page)
        case .PageDown: .moveResultChoice(page)
        case .Return:   .runChosen()
        case .Tab:      return .focusNoticeAction() or .completeCommandLine()
        case .Escape:   .backOut()
        case .Left:     return .moveSegment(-1)
        case .Right:    return .moveSegment(1)
        default:        return false
        }

        return true
    }

    mtd moveResultChoice(delta: s64)
    {
        let before = .chosen
        .pointerChose = false
        .moveChoice(delta)
        if .chosen == before
        {
            discard .changeSourcePage(forward: delta > 0)
        }
    }

    mtd showChosenMenu(position: Math.Point)->bool
    {
        let entry = .chosenEntry()
        if not entry or entry.disabled or not entry.openMenu
        {
            return false
        }

        // The menu can run a modal loop, during which a provider can replace the rows.
        let open = entry.openMenu
        .invalidate()
        open(entry, position)
        if .isOpen() and not .isPendingDestroy
        {
            .input.setFocus()
        }

        return true
    }

    // Moves the chosen segment of a row of segments by one, staying on the first or the last one.
    // Reports false when the chosen row is not one, and the key belongs to the query.
    mtd moveSegment(delta: s64)->bool
    {
        if .chosen >= .rows.count or .rows[.chosen].entry != InlineRow
        {
            return false
        }

        let section = .rows[.chosen].section
        var at      = 0_s64
        for i, pos in section.order where i == .segment
        {
            at = cast(s64, pos)
        }

        var index = at + delta
        while index >= 0 and index < cast(s64, section.order.count)
        {
            let entry = section.order[cast(u64, index)]
            if not section.entries[entry].disabled
            {
                .segment = entry
                .invalidate()
                break
            }

            index += delta
        }

        .syncInlineSelection()
        return true
    }

    // Returns the segment the keys land on when they reach the row of `section`: the one the query
    // answers best, else the one in force, else the first that can be chosen.
    mtd restingSegment(section: *Section)->u64
    {
        var result = Swag.U64.Max
        var best   = Swag.S64.Min
        for i in section.order where not section.entries[i].disabled
        {
            let entry = ref section.entries[i]
            var score = cast(s64, entry.score) * 2
            if entry.checked
            {
                score += 1
            }

            if result == Swag.U64.Max or score > best
            {
                result = i
                best   = score
            }
        }

        return result
    }

    // Groups the matching commands by family, in the order they were registered.
    mtd addCommandSections()
    {
        let owner = .ownerOrParent()
        if not owner
        {
            return
        }

        // The families in the order of their first command, and the family of each command by its
        // index, so that gathering the commands of a family compares numbers rather than labels.
        // A family borrows the label of its first command, which stays put until the next
        // refresh. The lens finds the family of every command on each keystroke, and comparing
        // plain strings in place costs well under half of comparing the owned labels.
        var families: Array!{string}
        var familyOf: Array!{u64}
        familyOf.reserve(.commands.count)
        for ref command in .commands
        {
            var family = Swag.U64.Max
            if command.inLens
            {
                if command.familyText
                {
                    command.family = command.familyText()
                }

                let label = command.family.toString()
                for known, index in families where known == label
                {
                    family = index
                    break
                }

                if family == Swag.U64.Max
                {
                    family = families.count
                    families.add(label)
                }
            }

            familyOf.add(family)
        }

        for family, familyIndex in families
        {
            // A query that spells the whole label of a family brings every command of it. The
            // label is the same for each of them, so it is matched once.
            let familyMatch  = match(.results.folded, family)
            let familyAnswer = familyMatch.matched and
                               familyMatch.spans.count == 1 and
                               familyMatch.spans[0].start == 0 and
                               familyMatch.spans[0].count == family.count

            var section: maybe *Section
            for command, commandIndex in .commands where familyOf[commandIndex] == familyIndex
            {
                let state = owner.sendComputeCommandStateEvent(command.commandId.toString())
                if state.updatedFields.has(.Hidden) and state.hidden
                {
                    continue
                }

                var title: String
                if state.updatedFields.has(.LongName)
                {
                    title = state.longName
                }
                else if state.updatedFields.has(.Name)
                {
                    title = state.name
                }

                if title.isEmpty()
                {
                    continue
                }

                var found = command.find(.results.folded, title, console: .results.prefix == .Action)
                if not found.matched
                {
                    if not familyAnswer
                    {
                        continue
                    }

                    found.matched = true
                    found.score   = ClearMatchScore
                    found.spans.clear()
                }

                if not section
                {
                    section        = .results.addSection(family)
                    section.ranked = true
                }

                // The row keeps the answer it was found with, so the lens does not match it again.
                // An alternative phrase or the family label answers without marking title bytes.
                addCommandEntry(section, command.commandId.toString(), title, state, .purposeOf(command.commandId.toString(), title, state))
                with let entry = section.entries.backPtr()
                {
                    .answered = true
                    .score    = found.score
                    .spans    = #move found.spans
                }
            }
        }
    }

    // Lays the sections out as one column of lines under the input.
    mtd buildRows()
    {
        let metrics = .themeMetrics()
        .rows.clear()
        .aboutTitleWidth = 0

        // The sections in the order the ranking gave them; the strips of pictures close the
        // results, after every row a key can reach.
        var order: Array!{*Section}
        for s in .sectionOrder
        {
            let section = unwrap .results.sections[s]
            if section.pictures.isEmpty()
            {
                order.add(section)
            }
        }

        for section in .results.sections where not section!.pictures.isEmpty()
        {
            order.add(section)
        }

        var y = metrics.lens_RowInset
        for section in order
        {
            if section.order.isEmpty() and section.pictures.isEmpty()
            {
                continue
            }

            // The help page of a command has no label: its command line opens it, over what it is for.
            if section.page
            {
                .rows.add(Row{section, 0, y, metrics.lens_RowHeight + metrics.lens_RowInset})
                y += metrics.lens_RowHeight + metrics.lens_RowInset
            }
            else
            {
                let height = section.table ? metrics.lens_RowInset * 2 : metrics.lens_SectionHeight
                .rows.add(Row{section, Swag.U64.Max, y, height})
                y += height
            }

            let noted = .noteHeight(section)
            if noted > 0
            {
                .rows.add(Row{section, NoteRow, y, noted})
                y += noted
            }

            if section.page
            {
                continue
            }

            if section.inline and not section.order.isEmpty()
            {
                .rows.add(Row{section, InlineRow, y, metrics.lens_RowHeight})
                y += metrics.lens_RowHeight
            }

            for i in section.order where not section.inline
            {
                let entry  = ref section.entries[i]
                let height = .entryHeight(section, entry)
                .rows.add(Row{section, i, y, height})
                y += height
                if not entry.about.isEmpty() and not entry.paint and not .isConsoleRow(entry)
                {
                    .aboutTitleWidth = Math.max(.aboutTitleWidth, Painter.measureStringSnapped(entry.title, .entryTitleFont(entry), deviceScale: .deviceScale()))
                }
            }

            if not section.pictures.isEmpty()
            {
                let height = metrics.lens_PictureHeight + 2 * metrics.lens_PictureGap
                .rows.add(Row{section, PictureRow, y, height})
                y += height
            }
        }
    }

    mtd isSelectable(index: u64)->bool
    {
        let row = .rows[index]
        if row.entry == InlineRow
        {
            for i in row.section.order where not row.section.entries[i].disabled
            {
                return true
            }

            return false
        }

        if row.entry == PictureRow
        {
            return not row.section.pictures.isEmpty()
        }

        if row.entry == NoteRow
        {
            return false
        }

        return row.entry != Swag.U64.Max and not row.section.entries[row.entry].disabled
    }

    // Returns the cell of picture `index` of a strip whose row stands at `rect`; `index` past the
    // pictures is the link.
    mtd pictureRect(rect: Math.Rectangle, section: *Section, index: u64)->Math.Rectangle
    {
        let metrics = .themeMetrics()
        let x       = rect.x + metrics.lens_TextInset + cast(f32, index) * (metrics.lens_PictureWidth + metrics.lens_PictureGap)
        let y       = rect.y + metrics.lens_PictureGap
        if index < section.pictures.count
        {
            return {x, y, metrics.lens_PictureWidth, metrics.lens_PictureHeight}
        }

        let font  = .theme().createDefaultFont(metrics.defaultFontSize)
        let width = Painter.measureString(section.link, font).width
        return {x, y, width, metrics.lens_PictureHeight}
    }

    // Returns the picture, or the link, of a strip under `pos`.
    mtd pictureAt(pos: Math.Point)->PictureHit
    {
        var none: PictureHit
        let list = .listRect()
        if not list.contains(pos)
        {
            return none
        }

        for row, rowIndex in .rows where row.entry == PictureRow
        {
            let rect  = Math.Rectangle{list.x, list.y + row.top - .scroll, list.width, row.height}
            let count = row.section.pictures.count + (row.section.link.isEmpty() ? 0 : 1)
            for i in count where .pictureRect(rect, row.section, i).contains(pos)
            {
                return PictureHit{row: rowIndex, index: i}
            }
        }

        return none
    }

    mtd contentHeight()->f32
    {
        let metrics = .themeMetrics()
        if .rows.isEmpty()
        {
            return .results.query.count > 0 ? metrics.lens_RowHeight + 2 * metrics.lens_RowInset : 0
        }

        let last = .rows.back()
        return last.top + last.height + metrics.lens_RowInset
    }

    // Returns the height of the results shown in at most `room`: all of them, or, at rest, the
    // list cut above the row its foot would cross, so that it never ends on half a row or on a
    // section label alone.
    //
    // The air under a row is not part of what it shows: a row that only loses some of it stays,
    // as a strip of pictures does that loses the gap under its pictures.
    mtd fittedContentHeight(room: f32)->f32
    {
        let whole = .contentHeight()
        if whole <= room
        {
            return whole
        }

        let metrics = .themeMetrics()
        for row, index in .rows
        {
            let bottom = row.top + row.height
            if bottom <= room
            {
                continue
            }

            let air = metrics.lens_RowInset + (row.entry == PictureRow ? metrics.lens_PictureGap : 0)
            if not .isHeading(index) and row.top < room and bottom - room <= air
            {
                return room
            }

            // Keep the viewport stable while the choice moves; scrolling reveals later rows.
            let cut = .rows[.headingStart(index)].top
            return cut > 0 ? Math.min(cut, room) : room
        }

        return room
    }

    // Returns the visible floating card in local coordinates, excluding its backdrop.
    public mtd body()->Math.Rectangle
    {
        let parent  = .parent
        let metrics = .themeMetrics()
        let bounds  = .clientRect()
        let inset   = metrics.floating_Inset
        let width   = Math.min(metrics.lens_Width, bounds.width - 2 * inset)
        let top     = parent ? restingTop(parent, bounds.height) : inset
        let fixed   = metrics.lens_InputHeight + metrics.lens_FooterHeight + 2 * metrics.separator_HairlineSize + .noticeHeight(width)
        let room    = Math.clamp(bounds.height * metrics.lens_MaxHeightRatio, fixed, bounds.height - inset - top)
        if .results.prefix == .File
        {
            return {Math.round(bounds.horzCenter() - width * 0.5), top, width, room}
        }

        let overflow = .contentHeight() > room - fixed or .hasSourcePaging()
        let paging   = overflow ? metrics.quiet_Height : 0
        let height   = fixed + paging + .fittedContentHeight(Math.max(room - fixed - paging, 0))
        return {Math.round(bounds.horzCenter() - width * 0.5), top, width, height}
    }

    // The results, between the input band and the footer.
    mtd listRect()->Math.Rectangle
    {
        let metrics       = .themeMetrics()
        let body          = .body()
        let top           = body.y + metrics.lens_InputHeight + metrics.separator_HairlineSize + .noticeHeight(body.width)
        let bottom        = body.bottom() - metrics.lens_FooterHeight - metrics.separator_HairlineSize
        let available     = Math.max(bottom - top, 0)
        let roomForPaging = available >= metrics.lens_RowHeight + metrics.quiet_Height
        let paging        = .results.prefix == .File ? (roomForPaging ? metrics.quiet_Height : 0) :
                            (.contentHeight() > available or .hasSourcePaging()) ? metrics.quiet_Height : 0
        return {body.x, top, body.width, Math.max(available - paging, 0)}
    }

    // Returns the width of the key that closes the lens. The input is placed again on every
    // keystroke, so it is kept until a change of theme or language, or the next opening, forgets it.
    mtd escapeRoom()->f32
    {
        if .escapeWidth == 0
        {
            .escapeWidth = keyCapsWidth(me, LensCloseKey)
        }

        return .escapeWidth
    }

    mtd placeInput()
    {
        let metrics = .themeMetrics()
        let body    = .body()
        let room    = body.width - 2 * metrics.lens_TextInset - .escapeRoom() - metrics.hintLine_GroupGap
        .input.setPosition(Math.Rectangle{body.x + metrics.lens_TextInset, body.y, room, metrics.lens_InputHeight})
    }

    // Builds real segmented ComboBox children for the inline choice rows.
    mtd buildInlineChoices()
    {
        let metrics = .themeMetrics()
        var index   = 0_u64
        for row, rowIndex in .rows where row.entry == InlineRow
        {
            if index >= .inlineChoices.count
            {
                let combo = ComboBox.create(me, flags: .Segmented)
                combo.focusPolicy = .None
                combo.setTextAlignment(.Center)
                combo.style.setFont(.theme().createDefaultFontFamily(metrics.lens_RowFontSize))
                combo.sigChanged += func|lens = me, choiceIndex = index|(_, selected) { lens.activateInlineChoice(choiceIndex, cast(u64, selected)) }
                combo.sigSegmentReselected += func|lens = me, choiceIndex = index|(_, selected) { lens.activateInlineChoice(choiceIndex, cast(u64, selected)) }
                .inlineChoices.add(InlineChoice{combo, row.section, rowIndex})
            }

            let choice = ref .inlineChoices[index]
            choice.section = row.section
            choice.row     = rowIndex
            choice.combo.clear()
            choice.combo.segmentContent = row.section.inlineGlyphs ? .Glyphs : .Words

            for entryIndex in row.section.order
            {
                let entry = ref row.section.entries[entryIndex]
                let icon  = row.section.inlineGlyphs ? entry.glyph : Icon{}
                let item  = choice.combo.addItem(entry.title, icon: icon)
                item.disabled   = entry.disabled
                item.paint      = entry.paint
                item.paintWidth = entry.paintWidth
            }

            choice.width = Math.ceil(choice.combo.segmentsWidth())

            let resting = .restingSegment(row.section)
            for itemIndex, entryIndex in row.section.order where entryIndex == resting
            {
                choice.combo.setSelectedIndex(cast(u32, itemIndex), notify: false)
            }

            index += 1
        }

        for i in index until .inlineChoices.count
        {
            .inlineChoices[i].combo.hide()
            .inlineChoices[i].row = Swag.U64.Max
        }
    }

    // Keeps the child controls inside the visible list and at their scrolled row positions.
    mtd placeInlineChoices()
    {
        let list    = .listRect()
        let metrics = .themeMetrics()
        for choice in .inlineChoices
        {
            choice.combo.hide()
        }

        var choiceIndex = 0_u64
        for row in .rows where row.entry == InlineRow
        {
            if choiceIndex >= .inlineChoices.count
            {
                break
            }

            let choice = ref .inlineChoices[choiceIndex]
            let combo  = choice.combo
            let height = combo.position.height

            // The words of the first choice stand under the label of the section.
            let inset  = metrics.lens_TextInset - metrics.choice_Padding
            let x      = list.x + inset
            let y      = list.y + row.top - .scroll + (row.height - height) * 0.5

            // A row of more choices than the lens is wide stops at its edge, where the combo
            // gives up its segments for a list that opens rather than running past the lens.
            let width   = Math.min(choice.width, list.width - inset - metrics.lens_TextInset)
            let control = Math.Rectangle{x, y, width, height}
            combo.minSize.x = width
            if control.y >= list.y and control.bottom() <= list.bottom()
            {
                combo.setPosition(control)
                combo.show()
            }

            choiceIndex += 1
        }
    }

    // Lets the Lens own keyboard navigation while the ComboBox owns its selected segment paint.
    mtd syncInlineSelection()
    {
        for choice in .inlineChoices
        {
            if choice.row >= .rows.count
            {
                continue
            }

            let section = choice.section
            let entry   = .chosen == choice.row ? .segment : .restingSegment(section)
            for itemIndex, entryIndex in section.order where entryIndex == entry
            {
                choice.combo.setSelectedIndex(cast(u32, itemIndex), notify: false)
                break
            }
        }
    }

    // A pointer selection in a child ComboBox closes the Lens and runs the corresponding entry.
    mtd activateInlineChoice(choiceIndex, itemIndex: u64)
    {
        if choiceIndex >= .inlineChoices.count
        {
            return
        }

        let choice = ref .inlineChoices[choiceIndex]
        if itemIndex >= choice.section.order.count
        {
            return
        }

        .chosen  = choice.row
        .segment = choice.section.order[itemIndex]
        .runChosen()
    }

    // Gives the paging buttons their words and fits the buttons to them. Measuring them costs more
    // than the rest of a layout, and their width changes only with the language and the theme, so
    // this runs when the lens is created, when it opens and when either changes, not on each layout.
    mtd labelPaging()
    {
        .previousPage.setQuietText(strings().lens_PreviousResults)
        .nextPage.setQuietText(strings().lens_MoreResults)
    }

    // A named pair makes overflow reachable without a wheel or knowledge of the navigation keys.
    mtd placePaging()
    {
        if .previousPage == null or .nextPage == null
        {
            return
        }

        let list = .listRect()
        .scroll = Math.clamp(.scroll, 0, .maxScroll())
        .placeInlineChoices()
        let overflow = .contentHeight() > list.height or .hasSourcePaging()
        .previousPage.show(overflow)
        .nextPage.show(overflow)
        if not overflow
        {
            return
        }

        let metrics = .themeMetrics()
        .previousPage.setPosition({list.x + metrics.lens_TextInset, list.bottom(), .previousPage.position.width, metrics.quiet_Height})
        .nextPage.setPosition({list.right() - metrics.lens_TextInset - .nextPage.position.width, list.bottom(), .nextPage.position.width, metrics.quiet_Height})
        .previousPage.enable(.scroll > 0 or .hasSourcePage(forward: false))
        .nextPage.enable(.scroll < .maxScroll() or .hasSourcePage(forward: true))
    }

    // Returns the row a new list chooses, or `U64.Max` when none can be.
    mtd firstSelectable()->u64
    {
        for index in .rows.count where .isSelectable(index)
        {
            return index
        }

        return Swag.U64.Max
    }

    mtd hasSourcePaging()->bool
    {
        let paging = ref .results.paging
        return paging.show and paging.total > paging.size
    }

    mtd hasSourcePage(forward: bool)->bool
    {
        let paging = ref .results.paging
        return paging.show and (forward ? paging.size < paging.total - paging.offset : paging.offset != 0)
    }

    mtd changeSourcePage(forward: bool)->bool
    {
        if not .hasSourcePage(forward)
        {
            return false
        }

        let paging = .results.paging
        paging.show!(forward ? paging.offset + paging.size : paging.offset - paging.size)
        .refresh()
        if not forward
        {
            .chosen = .rows.count
            .moveChoice(-1)
        }

        return true
    }

    mtd pageAtScrollEdge(direction: f32)->bool
    {
        if direction == 0 or (direction > 0 ? .scroll < .maxScroll() : .scroll > 0)
        {
            return false
        }

        return .changeSourcePage(forward: direction > 0)
    }

    // Returns how far the list scrolls: far enough for its last row, and on to the start of a
    // row, so that the list scrolled to its end does not open on the lower half of one.
    mtd maxScroll()->f32
    {
        let reach = Math.max(.contentHeight() - .listRect().height, 0)
        return reach > 0 ? .rowAlignedScroll(reach, forward: true) : 0
    }

    // Returns `scroll` moved to the start of a row, so the list opens on a whole row rather than
    // on the lower half of one cut by the field above it: `forward`, to the first row that starts
    // at or after it; otherwise to the last row that starts at or before it.
    mtd rowAlignedScroll(scroll: f32, forward: bool)->f32
    {
        let inset  = .themeMetrics().lens_RowInset
        var result = forward ? scroll : 0
        for row in .rows
        {
            let top = row.top - inset
            if forward and top >= scroll - 0.5
            {
                return top
            }

            if not forward and top <= scroll + 0.5
            {
                result = Math.max(top, 0)
            }
        }

        return result
    }

    mtd pageResults(direction: f32)
    {
        if .pageAtScrollEdge(direction)
        {
            .input.setFocus()
            return
        }

        let step = direction * Math.max(.listRect().height - .themeMetrics().lens_RowHeight, .themeMetrics().lens_RowHeight)

        // Back to the start of a row, so a page still overlaps the last one by a row at least;
        // past the start of the next row when one row is taller than a page.
        var target = .rowAlignedScroll(.scroll + step, forward: false)
        if direction > 0 and target <= .scroll
        {
            target = .rowAlignedScroll(.scroll + 1, forward: true)
        }

        .scrollBy(target - .scroll)
        .pointerChose = false
        .chosen       = Swag.U64.Max
        let list = .listRect()
        for row, index in .rows where .isSelectable(index) and
                                      row.top >= .scroll and
                                      row.top + row.height <= .scroll + list.height
        {
            .chosen        = index
            .chosenPicture = 0
            if row.entry == InlineRow
            {
                .segment = .restingSegment(row.section)
            }

            break
        }

        .syncInlineSelection()
        .input.setFocus()
    }

    mtd rowAt(pos: Math.Point)->u64
    {
        let list = .listRect()
        if not list.contains(pos)
        {
            return Swag.U64.Max
        }

        let y = pos.y - list.y + .scroll
        for row, index in .rows where y >= row.top and y < row.top + row.height and .isSelectable(index)
        {
            return index
        }

        return Swag.U64.Max
    }

    mtd wheelRows(rows: f32)
    {
        let step = rows * .themeMetrics().lens_RowHeight
        .glide.step(me, .scroll, step, .maxScroll(), Math.trunc(rows) == rows, func(view, value)
        {
            view.scroll = Math.clamp(value, 0, view.maxScroll())
            view.placePaging()
        })
    }

    mtd scrollBy(delta: f32)
    {
        .app().animator.cancel(.glide.motion)
        .scroll = Math.clamp(.scroll + delta, 0, .maxScroll())
        .placePaging()
        .invalidate()
    }

    mtd revealChosen()
    {
        .app().animator.cancel(.glide.motion)
        if .chosen >= .rows.count
        {
            return
        }

        let list = .listRect()
        let row  = .rows[.chosen]

        // The label of a section, and its note, stay in view with its first row.
        let top = .rows[.headingStart(.chosen)].top

        if top < .scroll
        {
            .scroll = top - .themeMetrics().lens_RowInset
        }
        else if row.top + row.height > .scroll + list.height
        {
            .scroll = .rowAlignedScroll(row.top + row.height - list.height + .themeMetrics().lens_RowInset, forward: true)
        }

        .scroll = Math.clamp(.scroll, 0, .maxScroll())
        .placePaging()
    }

    // Reports whether row `index` heads a section: its label or its note.
    mtd isHeading(index: u64)->bool => .rows[index].entry == Swag.U64.Max or .rows[index].entry == NoteRow

    // Returns the first row of the heading standing right above row `index`, or `index` itself.
    mtd headingStart(index: u64)->u64
    {
        var result = index
        while result > 0 and .isHeading(result - 1)
        {
            result -= 1
        }

        return result
    }

    // Returns the font of a section note and the height of one of its lines.
    mtd noteFont()->struct {font: *Font, lineHeight: f32}
    {
        let font = .theme().createDefaultFont(.themeMetrics().defaultFontSize)
        return {font, Math.round(font.height * 1.4)}
    }

    // Returns why the command line of the help page `section` cannot run. The text belongs to the
    // section, which keeps it for the lines that borrow it.
    mtd pageReason(section: *Section)->string
    {
        let entry = ref section.entries[0]
        section.reason = entry.declined ? refusal(entry) : entry.detail
        return section.reason
    }

    // Returns the lines of the note of `section`, wrapped between the insets of the lens, then the
    // reason the command line of a help page cannot run. The lines borrow the section.
    internal mtd noteLines(section: *Section)->Array!{NoteLine}
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        var result: #returntype
        let font  = .noteFont().font
        let width = .body().width - 2 * .themeMetrics().lens_TextInset
        for line in wrapText(section.note, font, width)
        {
            result.add(NoteLine{text: line})
        }

        if section.page and section.entries[0].disabled
        {
            for line in wrapText(.pageReason(section), font, width)
            {
                result.add(NoteLine{text: line, reason: true})
            }
        }

        return result
    }

    // Returns the height of the note of `section`: its lines, and the air under them; zero without one.
    mtd noteHeight(section: *Section)->f32
    {
        let lines = .noteLines(section)
        return lines.isEmpty() ? 0 : cast(f32, lines.count) * .noteFont().lineHeight + .themeMetrics().lens_RowInset
    }

    // Paints the note of `section` from the left edge of the words of the lens, in the soft ink. The
    // reason its command cannot run now is a caution; what is wrong with the line typed is an error, and
    // what it still needs a hint.
    mtd paintNoteRow(painter: *Painter, rect: Math.Rectangle, section: *Section)
    {
        let colors = .themeColors()
        let note   = .noteFont()
        let left   = rect.x + .themeMetrics().lens_TextInset
        let first  = ref section.entries[0]
        let reason = first.declined ? colors.caution : (section.page and not first.arguments.isEmpty() ? colors.critical : colors.faintText)
        for line, index in .noteLines(section)
        {
            let centerY = rect.y + (cast(f32, index) + 0.5) * note.lineHeight
            discard paintTextLine(painter, left, centerY, line.text, note.font, line.reason ? reason : colors.softText)
        }
    }

    // Reports whether `entry` is a row of the console, which leads with its command.
    mtd isConsoleRow(entry: *const Entry)->bool => .results.prefix == .Action and
                                                   not entry.paint and
                                                   entry.lead.isEmpty() and
                                                   entry.argument == .None

    // Returns the height of the row of `entry` in `section`.
    mtd entryHeight(section: *Section, entry: *const Entry)->f32
    {
        let metrics = .themeMetrics()
        if entry.argument != .None
        {
            let lines = Math.max(1_u64, .argumentAbout(section, entry).count)
            return cast(f32, lines) * .noteFont().lineHeight + metrics.lens_RowInset
        }

        // In the console, what a command is for stands under its name.
        if .isConsoleRow(entry) and not .rowNote(entry).isEmpty()
        {
            return Math.round(metrics.lens_RowHeight + .noteFont().lineHeight * 0.75)
        }

        return metrics.lens_RowHeight
    }

    // Returns the font of the names and values of the arguments of a command.
    mtd argumentFont()->*Font => .theme().createDefaultFontFs(.themeMetrics().lens_RowFontSize - 1)

    // Returns where the columns of the arguments in `section` start, from the left edge of the
    // words of the lens: what each takes, then what it does.
    mtd argumentColumns(section: *Section)->struct {value: f32, about: f32}
    {
        let metrics = .themeMetrics()
        let font    = .argumentFont()
        let scale   = .deviceScale()
        let width   = .body().width - 2 * metrics.lens_TextInset
        var names:  f32
        var values: f32
        for ref entry in section.entries
        {
            if entry.argument == .Value
            {
                values = Math.max(values, Painter.measureStringSnapped(entry.title, font, deviceScale: scale))
                continue
            }

            names  = Math.max(names, Painter.measureStringSnapped(entry.title, font, deviceScale: scale))
            values = Math.max(values, Painter.measureStringSnapped(entry.detail, font, deviceScale: scale))
        }

        let value = Math.min(Math.ceil(names), width * 0.35) + metrics.hintLine_GroupGap
        return {value, value + Math.min(Math.ceil(values), width * 0.25) + metrics.hintLine_GroupGap}
    }

    // Returns the lines that say what the argument `entry` does, wrapped to their column.
    mtd argumentAbout(section: *Section, entry: *const Entry)->Array!{string}
    {
        let width = .body().width - 2 * .themeMetrics().lens_TextInset - .argumentColumns(section).about
        return wrapText(entry.about, .noteFont().font, width)
    }

    // Paints the ground of a row, tinted when it is chosen.
    mtd paintChosenGround(painter: *Painter, rect: Math.Rectangle)
    {
        let metrics = .themeMetrics()
        let radius  = metrics.corner_Control
        painter.setParams(.Antialiased)
        painter.fillRoundRect({rect.x + metrics.lens_RowInset, rect.y, rect.width - 2 * metrics.lens_RowInset, rect.height}, radius, radius, .themeColors().selection)
    }

    // Paints an argument of the typed command in the columns it shares with the others: its name,
    // what it takes, and what it does. One the line gives already shows its value in the ink of the text.
    mtd paintArgumentRow(painter: *Painter, rect: Math.Rectangle, section: *Section, entry: *const Entry, chosen: bool)
    {
        if chosen
        {
            .paintChosenGround(painter, rect)
        }

        let metrics = .themeMetrics()
        let colors  = .themeColors()
        let mono    = .argumentFont()
        let note    = .noteFont()
        let columns = .argumentColumns(section)
        let left    = rect.x + metrics.lens_TextInset
        let centerY = rect.y + (metrics.lens_RowInset + note.lineHeight) * 0.5
        let room    = columns.about - columns.value - metrics.hintLine_GroupGap
        if entry.argument == .Value
        {
            discard paintTextLine(painter, left + columns.value, centerY, entry.title, mono, colors.text, room, .deviceScale())
            return
        }

        let given = entry.argument == .Given
        discard paintTextLine(painter, left, centerY, entry.title, mono, colors.arc, columns.value - metrics.hintLine_GroupGap, .deviceScale())
        discard paintTextLine(painter, left + columns.value, centerY, entry.detail, mono, given ? colors.text : colors.faintText, room, .deviceScale())
        for line, index in .argumentAbout(section, entry)
        {
            discard paintTextLine(painter, left + columns.about, centerY + cast(f32, index) * note.lineHeight, line, note.font, colors.softText)
        }
    }

    // Reports whether a single row can be chosen, which then needs no mark to be told from others.
    mtd hasOneChoice()->bool
    {
        var count = 0
        for _, index in .rows where .isSelectable(index)
        {
            count += 1
        }

        return count == 1
    }

    // Paints a row of the console: its command, the arguments it takes, and under them what it is
    // for. The line that opens a help page is larger, and its help follows as a note.
    mtd paintCommandRow(painter: *Painter, rect: Math.Rectangle, section: *Section, entry: *const Entry, chosen: bool)
    {
        if chosen and not (section.page and .hasOneChoice())
        {
            .paintChosenGround(painter, rect)
        }

        let metrics  = .themeMetrics()
        let colors   = .themeColors()
        let theme    = .theme()
        let left     = rect.x + metrics.lens_TextInset
        let right    = rect.right() - metrics.lens_TextInset
        let small    = theme.createDefaultFont(metrics.defaultFontSize)
        let reason   = refusal(entry)
        let about    = section.page ? String{} : .rowNote(entry)
        let half     = about.count ? .noteFont().lineHeight * 0.5 : 0
        let centerY  = rect.vertCenter() - half
        var trailing = right
        if not entry.shortcut.isEmpty()
        {
            trailing -= keyCapsWidth(me, entry.shortcut)
            paintKeyCaps(me, painter, trailing, centerY, entry.shortcut)
            trailing -= metrics.hintLine_GroupGap
        }

        if entry.checked
        {
            let check = "✓"
            trailing -= Painter.measureString(check, small).width
            discard paintTextLine(painter, trailing, centerY, check, small, entry.disabled ? colors.disabled : colors.arc)
            trailing -= metrics.hintLine_GroupGap
        }

        // Why a command cannot run stands under it, in the place of its help.
        if not entry.detail.isEmpty() and not entry.disabled
        {
            let font  = entry.monoDetail ? theme.createDefaultFontFs(metrics.defaultFontSize - 2) : small
            let width = Math.min(Painter.measureString(entry.detail, font).width, (trailing - left) * 0.5)
            trailing -= width
            discard paintTextLine(painter, trailing, centerY, entry.detail, font, colors.faintText, width + 1)
            trailing -= metrics.hintLine_GroupGap
        }

        // A row that names no command, such as one a source runs itself, keeps its words.
        let command = .consoleTitle(entry)
        let named   = not command.isEmpty()
        let text    = named ? command.toString() : entry.title.toString()
        let size    = metrics.lens_RowFontSize + (section.page ? 4_u32 : 0_u32)
        let mono    = named or entry.monoTitle
        let quiet   = mono ? theme.createDefaultFontFs(size) : theme.createDefaultFont(size)
        let strong  = mono ? theme.createDefaultFontFs(size, .Bold) : quiet

        // The family of a command reads quietly, its own name strongly, its arguments plainly.
        var words = commandWords(text)
        if not mono
        {
            words.first = 0
            words.last  = text.count
        }

        let ink    = entry.critical ? colors.critical : (entry.disabled ? colors.softText : colors.text)
        let top    = strong.opticalLineTop(centerY)
        let family = text[until words.first]
        let own    = text[words.first until words.last]
        let given  = text[words.last until text.count]
        let scale  = .deviceScale()
        let ownX   = left + Painter.measureStringSnapped(family, quiet, deviceScale: scale)
        let givenX = ownX + Painter.measureStringSnapped(own, strong, deviceScale: scale)
        painter.pushClippingRect(Math.Rectangle{left, rect.y, Math.max(trailing - left, 0), rect.height})
        if not section.page
        {
            var found: Match
            var spans = entry.spans.toSlice()
            if named
            {
                found = match(.results.folded, text)
                spans = found.matched and
                        found.score >= ClearMatchScore and
                        Latin1.trim(.results.query) != text ? found.spans.toSlice() : []
            }

            let mark = entry.disabled ? fadeColor(colors.highlight, 0.4) : colors.highlight
            for span in spans where span.start < text.count and span.count <= text.count - span.start
            {
                let first = consoleOffset(text, words.first, words.last, span.start, quiet, strong, scale)
                let last  = consoleOffset(text, words.first, words.last, span.start + span.count, quiet, strong, scale)
                painter.fillRect(Math.Rectangle{left + first, top, last - first, strong.height}, mark)
            }
        }

        painter.drawString(left, top, family, quiet, colors.faintText)
        painter.drawString(ownX, top, own, strong, ink)
        painter.drawString(givenX, top, Painter.elideString(given, quiet, Math.max(trailing - givenX, 0), .deviceScale()), quiet, ink)
        painter.popClippingRect()
        if not entry.signature.isEmpty()
        {
            let start = givenX + Painter.measureString(given, quiet).width + metrics.hintLine_KeyGap
            if start < trailing
            {
                let signature = Painter.elideString(entry.signature, quiet, trailing - start, .deviceScale())
                painter.drawString(start, top, signature, quiet, entry.disabled and (entry.declined or not section.page) ? colors.faintText : colors.arc)
            }
        }

        discard paintTextLine(painter, left, rect.vertCenter() + half, about, small, reason.isEmpty() ? colors.softText : colors.caution, right - left, .deviceScale())
    }

    mtd paintSectionRow(painter: *Painter, rect: Math.Rectangle, section: *Section)
    {
        let metrics = .themeMetrics()
        if section.table
        {
            let width = rect.width - 2 * metrics.lens_TextInset
            painter.fillRect(Math.Rectangle{rect.x + metrics.lens_TextInset, Math.round(rect.vertCenter()), width, metrics.separator_HairlineSize}, .themeColors().line)
            return
        }

        var label: String = section.label
        if section.count > 0
        {
            label.append(Format.toString(" · %", section.count))
        }

        // The label sits low in its band, closer to the rows it opens than to the group above.
        let band = Math.Rectangle{rect.x + metrics.lens_TextInset, rect.y + rect.height - metrics.lens_RowHeight * 0.6, rect.width - 2 * metrics.lens_TextInset, metrics.lens_RowHeight * 0.4}
        if .results.prefix == .Action
        {
            // The console sets its groups apart by color: its rows are all text of the same kind.
            let font = .theme().createDefaultFont(metrics.sectionLabel_FontSize + 1, .SemiBold)
            discard paintTextLine(painter, band.x, band.vertCenter(), label, font, .themeColors().arc, band.width, .deviceScale())
            return
        }

        SectionLabel.paint(me, painter, band, label)
    }

    // Paints the strip of pictures of `section`, then its link in the Arc ink.
    mtd paintPictureRow(painter: *Painter, rect: Math.Rectangle, section: *Section)
    {
        let strip   = .chosenStrip()
        let metrics = .themeMetrics()
        let colors  = .themeColors()
        let radius  = metrics.corner_Chip
        painter.setParams(.Antialiased)
        for ref picture, i in section.pictures
        {
            let cell = .pictureRect(rect, section, i)
            if cell.x > rect.right()
            {
                break
            }

            painter.pushClippingRect(cell)
            painter.fillRect(cell, colors.raised)
            if picture.paint
            {
                picture.paint(painter, cell)
            }

            painter.popClippingRect()

            // The picture the keys stand on is ringed in Arc, the one under the pointer too.
            let chosen = strip == section and .chosenPicture == i
            let hot    = .hotPicture.index == i and
                         .hotPicture.row < .rows.count and
                         .rows[.hotPicture.row].section == section
            if chosen
            {
                var ring = cell
                ring.inflate(PictureRingGap + PictureRingWidth * 0.5)
                painter.drawRoundRect(ring, radius + PictureRingGap, radius + PictureRingGap, colors.arc, PictureRingWidth)
            }

            painter.drawRoundRect(cell, radius, radius, hot ? colors.arc : colors.line, hot ? 1.5 : metrics.separator_HairlineSize)
        }

        if not section.link.isEmpty()
        {
            let cell = .pictureRect(rect, section, section.pictures.count)
            let font = .theme().createDefaultFont(metrics.defaultFontSize)
            if strip == section and .chosenPicture == section.pictures.count
            {
                var ground = cell
                ground.inflate(metrics.lens_PictureGap * 0.5, metrics.lens_PictureGap)
                painter.fillRoundRect(ground, metrics.corner_Control, metrics.corner_Control, colors.selection)
            }

            discard paintTextLine(painter, cell.x, cell.vertCenter(), section.link, font, colors.arc)
        }
    }

    mtd paintInlineTitle(painter: *Painter, rect: Math.Rectangle, rowIndex: u64)
    {
        let metrics = .themeMetrics()
        for choice in .inlineChoices where choice.row == rowIndex and choice.section.inlineGlyphs
        {
            let combo = choice.combo
            if not combo.isVisible() or
               combo.position.width < choice.width or
               combo.selectedIndex >= choice.section.order.count
            {
                return
            }

            let entry = ref choice.section.entries[choice.section.order[combo.selectedIndex]]
            if not entry.glyph.isValid() or entry.paint or (rowIndex != .chosen and not entry.checked)
            {
                return
            }

            let font   = .theme().createDefaultFont(metrics.defaultFontSize - 1)
            let x      = combo.position.right() + metrics.iconText_Margin
            let fitted = Painter.elideString(entry.title, font, rect.right() - metrics.lens_TextInset - x, .deviceScale())
            discard paintTextLine(painter, x, rect.vertCenter(), fitted, font, .themeColors().softText)
            return
        }
    }

    mtd entryTitleFont(entry: *Entry)->*Font
    {
        let size = .themeMetrics().lens_RowFontSize
        return entry.monoTitle ? .theme().createDefaultFontFs(size - 1) : .theme().createDefaultFont(size)
    }

    // Every visible description starts at this column, including on rows with no shortcut.
    mtd aboutColumn(rect: Math.Rectangle)->f32
    {
        let metrics = .themeMetrics()
        let left    = rect.x + metrics.lens_TextInset + metrics.lens_LeadWidth
        let width   = Math.max(rect.right() - metrics.lens_RowInset - metrics.lens_TextInset - left, 0)
        let offset  = Math.clamp(Math.ceil(.aboutTitleWidth) + 1 + metrics.hintLine_GroupGap, width * 0.4, width * 0.55)
        return Math.round(left + offset)
    }

    // Returns the command line a row stands for after `>`, where the lens is a console: the stable
    // name of its command, then its arguments. Returns an empty text everywhere else, and for a row
    // that names no command or already spells one.
    mtd consoleTitle(entry: *const Entry)->String
    {
        if .results.prefix != .Action or entry.monoTitle or entry.paint
        {
            return String{}
        }

        let id = entry.commandId() orelse entry.bindId.toString()
        return isStableName(id) ? commandLineText(id, entry.arguments.toSlice()) : String{}
    }

    // Returns what a row of the console says under its command: what it is for, or the title the
    // command has elsewhere when it says nothing more. A line with its arguments stands alone,
    // unless the query found it by that title, which then says why the row is there.
    //
    // A command that cannot run says why instead.
    internal mtd rowNote(entry: *const Entry)->String
    {
        let reason = refusal(entry)
        if not reason.isEmpty()
        {
            return reason
        }

        let command = .consoleTitle(entry)
        if not entry.about.isEmpty() or command.isEmpty()
        {
            return entry.about
        }

        if entry.arguments.isEmpty()
        {
            return entry.title
        }

        let title = match(.results.folded, entry.title)
        let named = match(.results.folded, command)
        let found = not .results.query.isEmpty() and
                    title.score >= ClearMatchScore and
                    named.score < ClearMatchScore
        return found ? entry.title : String{}
    }

    // Opens the help page of the command a search of the console found, when it found only one: its
    // page says everything its row would, and its arguments with it.
    mtd openSoleCommand()
    {
        if .results.prefix != .Action or
           .results.query.isEmpty() or
           .results.pending or
           .showsCommandLine()
        {
            return
        }

        var command: String
        var row:     Entry
        var count = 0_u64
        for section in .results.sections
        {
            count += section!.order.count
            if section.order.count == 1
            {
                let entry = ref section.entries[section.order[0]]

                // A row that already carries its values is a choice to make, not a command to learn.
                command = entry.arguments.isEmpty() ? .consoleTitle(entry) : String{}
                row     = deref entry
            }
        }

        let before = .results.sections.count
        if count != 1 or command.isEmpty() or not .addCommandLine(command)
        {
            return
        }

        .results.dropSections(before)
        .foundCommand = true

        // The page keeps the keys and the state its row showed: a command may name them only there.
        with ref .results.sections[0]!.entries[0]
        {
            .defaultKey = row.defaultKey
            .alternateDefaultKey = row.alternateDefaultKey
            if .shortcut.isEmpty()
            {
                .shortcut = row.shortcut
            }

            if row.checked
            {
                .checkable = true
                .checked   = true
            }
        }

        .rankResults()
    }

    // Spreads the choices drawn as one control over rows in the console, one command to a row.
    //
    // Only the choices the query clearly answers stay, or all of them when it names their section.
    mtd spreadConsoleChoices()
    {
        for section in .results.sections where section!.inline
        {
            var named = true
            for ref entry in section.entries where .consoleTitle(entry).isEmpty()
            {
                named = false
                break
            }

            if not named
            {
                continue
            }

            section.inline = false
            var answers: u64
            for ref entry in section.entries
            {
                entry.checkable = true
                if .results.query.isEmpty()
                {
                    continue
                }

                let title   = match(.results.folded, entry.title)
                let command = match(.results.folded, .consoleTitle(entry))
                entry.answered = true
                entry.score    = Math.max(title.matched ? title.score : 0, command.matched ? command.score : 0)
                if entry.score >= ClearMatchScore
                {
                    answers += 1
                }
            }

            if answers == 0
            {
                // Letters scattered in a title the console does not show would explain nothing.
                let label = match(.results.folded, section.label)
                if .results.query.isEmpty() or (label.matched and label.score >= ClearMatchScore)
                {
                    continue
                }
            }

            var index = section.entries.count
            while index > 0
            {
                index -= 1
                if section.entries[index].score < ClearMatchScore
                {
                    section.entries.removeAtOrdered(index)
                }
            }
        }
    }

    mtd paintEntryRow(painter: *Painter, rect: Math.Rectangle, entry: *Entry, chosen: bool, aboutLeft: f32)
    {
        let metrics = .themeMetrics()
        let colors  = .themeColors()
        let theme   = .theme()
        let centerY = rect.vertCenter()

        var ground = rect
        ground.x     += metrics.lens_RowInset
        ground.width -= 2 * metrics.lens_RowInset
        if chosen
        {
            painter.setParams(.Antialiased)
            painter.fillRoundRect(ground, metrics.corner_Control, metrics.corner_Control, colors.selection)
        }

        let inkText  = entry.disabled ? colors.disabled : (entry.critical ? colors.critical : colors.text)
        let leadLeft = rect.x + metrics.lens_TextInset
        let mono     = theme.createDefaultFontFs(metrics.lens_RowFontSize - 1)
        if not entry.lead.isEmpty()
        {
            let width = Painter.measureString(entry.lead, mono).width
            discard paintTextLine(painter, leadLeft + metrics.lens_LeadWidth - metrics.iconText_Margin - width, centerY, entry.lead, mono, colors.faintText)
        }
        else if entry.glyph.isValid()
        {
            let size = metrics.menuPopup_IconSize
            var icon = entry.glyph
            icon.sizeX, icon.sizeY = size
            icon.paint(painter, leadLeft + (metrics.lens_LeadWidth - metrics.iconText_Margin - size) * 0.5, Math.round(centerY - size * 0.5), entry.disabled ? colors.disabled : (entry.critical ? colors.critical : colors.softText))
        }

        // Selection changes only the ground; shortcuts keep the same trailing edge.
        let small     = theme.createDefaultFont(metrics.defaultFontSize - 1)
        let titleLeft = leadLeft + metrics.lens_LeadWidth
        var trailing  = ground.right() - metrics.lens_TextInset + metrics.lens_RowInset

        // A choice in force carries its check in Arc, at the end of the row.
        if entry.checked
        {
            let check = "✓"
            trailing -= Painter.measureString(check, small).width
            discard paintTextLine(painter, trailing, centerY, check, small, entry.disabled ? colors.disabled : colors.arc)
            trailing -= metrics.hintLine_GroupGap
        }

        if not entry.shortcut.isEmpty()
        {
            trailing -= keyCapsWidth(me, entry.shortcut)
            paintKeyCaps(me, painter, trailing, centerY, entry.shortcut, entry.disabled ? colors.disabled : Color{})
            trailing -= metrics.hintLine_GroupGap
        }

        if not entry.detail.isEmpty()
        {
            let font       = entry.monoDetail ? theme.createDefaultFontFs(metrics.defaultFontSize - 2) : small
            let column     = Math.round(titleLeft + (trailing - titleLeft) * 0.5)
            let detailLeft = trailing - Painter.measureString(entry.detail, font).width
            if not entry.pathDetail and detailLeft >= column
            {
                discard paintTextLine(painter, detailLeft, centerY, entry.detail, font, colors.faintText)
                trailing = detailLeft - metrics.hintLine_GroupGap
            }
            else if trailing > column
            {
                let width = trailing - column
                painter.pushClippingRect(Math.Rectangle{column, rect.y, width, rect.height})
                if entry.pathDetail
                {
                    let path = Painter.elideStringMiddle(entry.detail, font, width, .deviceScale())
                    discard paintTextLine(painter, column, centerY, path, font, colors.faintText)
                }
                else
                {
                    discard paintTextLine(painter, column, centerY, entry.detail, font, colors.faintText, width, .deviceScale())
                }

                painter.popClippingRect()
                trailing = column - metrics.hintLine_GroupGap
            }
        }

        // Keep the title clear of the shared description column wherever the description fits.
        let aboutRoom = trailing - metrics.hintLine_GroupGap - aboutLeft
        let showAbout = not entry.about.isEmpty() and not entry.paint and aboutRoom > small.height * 6
        let titleEnd  = showAbout ? aboutLeft - metrics.hintLine_GroupGap : trailing
        let titleRoom = Math.max(titleEnd - titleLeft, 0)
        let font      = .entryTitleFont(entry)
        let titleRect = Math.Rectangle{titleLeft, rect.y, titleRoom, rect.height}
        painter.pushClippingRect(titleRect)

        // A row that cannot be chosen keeps its matches, faded with its words.
        let top  = font.opticalLineTop(centerY)
        let mark = entry.disabled ? fadeColor(colors.highlight, 0.4) : colors.highlight
        if entry.paint
        {
            entry.paint(painter, titleRect, entry.disabled ? colors.disabled : colors.text)
        }
        else
        {
            let original      = entry.title.toString()
            var title         = original
            var spans         = entry.spans.toSlice()
            var matchedBytes  = original.count
            var spanTextBytes = original.count
            var fitted:  String
            var matches: Match

            // Measured as the words are drawn, each letter snapped to the pixels of the screen.
            let scale = .deviceScale()
            if entry.pathDetail and Painter.measureStringSnapped(original, font, deviceScale: scale) > titleRoom
            {
                fitted        = Painter.elideStringMiddle(original, font, titleRoom, scale)
                title         = fitted
                matches       = match(.results.folded, title)
                spans         = matches.spans.toSlice()
                matchedBytes  = title.count
                spanTextBytes = title.count
            }
            else
            {
                fitted = Painter.elideString(original, font, titleRoom, scale)
                title  = fitted.toString()
                if title != original
                {
                    matchedBytes = title.count ? title.count - "…".count : 0
                }
            }

            for span in spans where span.start < matchedBytes and span.count <= spanTextBytes - span.start
            {
                let before = Painter.measureStringSnapped(title[until span.start], font, deviceScale: scale)
                let after  = Painter.measureStringSnapped(title[until Math.min(span.start + span.count, matchedBytes)], font, deviceScale: scale)
                painter.fillRect(Math.Rectangle{titleLeft + before, top, after - before, font.height}, mark)
            }

            painter.drawString(titleLeft, top, title, font, inkText)
        }

        painter.popClippingRect()

        if showAbout
        {
            let fitted = Painter.elideString(entry.about, small, aboutRoom, .deviceScale())
            discard paintTextLine(painter, aboutLeft, centerY, fitted, small, colors.faintText)
        }
    }

    mtd paintFooter(painter: *Painter, body: Math.Rectangle)
    {
        let metrics = .themeMetrics()
        let colors  = .themeColors()
        let font    = .theme().createDefaultFont(metrics.hintLine_FontSize)
        let top     = body.bottom() - metrics.lens_FooterHeight
        let centerY = top + metrics.lens_FooterHeight * 0.5
        painter.fillRect(Math.Rectangle{body.x, top - metrics.separator_HairlineSize, body.width, metrics.separator_HairlineSize}, colors.line)

        // Source links remain usable in a narrow window or a longer translation. Secondary key
        // advice uses only the room they leave; it never paints over a link.
        var hintsRight = body.right() - metrics.lens_TextInset
        for prefix in FooterPrefixes where .showsSourceLink(prefix)
        {
            hintsRight = Math.min(hintsRight, .prefixRect(prefix).x - metrics.hintLine_GroupGap)
        }

        let chooseWidth = keyCapsWidth(me, "↑ ↓") + metrics.hintLine_KeyGap + Painter.measureString(strings().lens_Choose, font).width
        let goWidth     = keyCapsWidth(me, strings().key_Enter) + metrics.hintLine_KeyGap + Painter.measureString(strings().lens_Go, font).width
        var x           = body.x + metrics.lens_TextInset

        // The page of a command that cannot run now, and offers nothing else, has nothing to choose.
        let choosable = not .foundCommand or .chosenEntry() != null
        if choosable and x + chooseWidth + metrics.hintLine_GroupGap + goWidth <= hintsRight
        {
            x += paintKeyCaps(me, painter, x, centerY, "↑ ↓") + metrics.hintLine_KeyGap
            x += paintTextLine(painter, x, centerY, strings().lens_Choose, font, colors.faintText) + metrics.hintLine_GroupGap
        }

        if choosable and x + goWidth <= hintsRight
        {
            x += paintKeyCaps(me, painter, x, centerY, strings().key_Enter) + metrics.hintLine_KeyGap
            x += paintTextLine(painter, x, centerY, strings().lens_Go, font, colors.faintText) + metrics.hintLine_GroupGap
        }

        // A setting or a choice can be run without leaving the lens.
        let stayWidth = keyCapsWidth(me, strings().key_CtrlEnter) + metrics.hintLine_KeyGap + Painter.measureString(strings().lens_Stay, font).width
        if .chosenIsCheckable() and x + stayWidth <= hintsRight
        {
            x += paintKeyCaps(me, painter, x, centerY, strings().key_CtrlEnter) + metrics.hintLine_KeyGap
            x += paintTextLine(painter, x, centerY, strings().lens_Stay, font, colors.faintText) + metrics.hintLine_GroupGap
        }

        // A command chosen after `>` can be written into the input, to give it arguments. The keys
        // that run it come first: this hint takes only the room they leave.
        let completeWidth = keyCapsWidth(me, strings().key_Tab) + metrics.hintLine_KeyGap + Painter.measureString(strings().lens_Complete, font).width
        if (.foundCommand or .chosenIsCompletable()) and x + completeWidth <= hintsRight
        {
            x += paintKeyCaps(me, painter, x, centerY, strings().key_Tab) + metrics.hintLine_KeyGap
            discard paintTextLine(painter, x, centerY, strings().lens_Complete, font, colors.faintText)
        }

        // A source is a link as well as a keyboard hint.
        for prefix in FooterPrefixes where .showsSourceLink(prefix)
        {
            let rect  = .prefixRect(prefix)
            let words = prefixWords(prefix)
            let left  = rect.x + keyCapsWidth(me, prefixText(prefix)) + metrics.hintLine_KeyGap
            discard paintTextLine(painter, left, centerY, words, font, colors.link)
            discard paintKeyCaps(me, painter, rect.x, centerY, prefixText(prefix))
        }
    }

    // Shares the source link's measured bounds between painting and pointer navigation.
    mtd prefixRect(wanted: Prefix)->Math.Rectangle
    {
        let metrics = .themeMetrics()
        let body    = .body()
        let font    = .theme().createDefaultFont(metrics.hintLine_FontSize)
        var right   = body.right() - metrics.lens_TextInset
        for prefix in FooterPrefixes where .showsSourceLink(prefix)
        {
            let width = Painter.measureString(prefixWords(prefix), font).width +
                        metrics.hintLine_KeyGap + keyCapsWidth(me, prefixText(prefix))
            if prefix == wanted
            {
                return {right - width, body.bottom() - metrics.lens_FooterHeight, width, metrics.lens_FooterHeight}
            }

            right -= width + metrics.hintLine_GroupGap
        }

        return {}
    }

    mtd prefixAt(pos: Math.Point)->Prefix
    {
        for prefix in FooterPrefixes where .showsSourceLink(prefix)
        {
            if .prefixRect(prefix).contains(pos)
            {
                return prefix
            }
        }

        return .None
    }

    // Reports whether the chosen row is a setting or a choice: one marked checkable, or a segment
    // of a row of segments, which are the choices of one setting.
    mtd chosenIsCheckable()->bool
    {
        let entry = .chosenEntry()
        if not entry or entry.disabled
        {
            return false
        }

        return entry.checkable or .rows[.chosen].entry == InlineRow
    }

    // Reports whether a source or command catalog has a link in the footer.
    mtd showsSourceLink(prefix: Prefix)->bool
    {
        if prefix == .Action
        {
            if not .catalogSources.isEmpty()
            {
                return true
            }

            for command in .commands where command.inLens
            {
                return true
            }
        }

        for source in .sources where source.prefix == prefix and (not source.showLink or source.showLink())
        {
            return true
        }

        return false
    }
}

// `:` needs no link: it goes to a line, and the row of the line says so as the number is typed.
private const FooterPrefixes = [Prefix.Action, Prefix.File]

// Returns what the queries of `prefix` look for, as the foot of the lens words it.
private func prefixWords(prefix: Prefix)->string
{
    switch #complete prefix
    {
    case .None:   return ""
    case .Line:   return ""
    case .File:   return strings().lens_Files
    case .Action: return strings().lens_Console
    }
}

// Reports whether `wnd` still stands under `root`, without reading it.
private func holdsWindow(root: *Wnd, wnd: *Wnd)->bool
{
    for child in root.children
    {
        if child == wnd or holdsWindow(child, wnd)
        {
            return true
        }
    }

    return false
}

// Returns the lines of `text` set in `font` and wrapped at its spaces to `width`, borrowing `text`.
//
// A line feed ends a paragraph. A word wider than `width` stands alone on its line.
private func wrapText(text: string, font: *Font, width: f32)->Array!{string}
{
    var result: #returntype
    var first = 0_u64
    for stop in 0 to text.count where stop == text.count or text[stop] == '\n'
    {
        // One paragraph, from `first` to `stop`.
        var start = first
        var end   = first
        for i in first to stop where i == stop or text[i] == ' '
        {
            if end > start and Painter.measureString(text[start until i], font).width > width
            {
                result.add(text[start until end])
                start = end + 1
            }

            end = i
        }

        if end > start
        {
            result.add(text[start until end])
        }

        first = stop + 1
    }

    return result
}

private const LensCloseKey = "Esc"

// How many commands chosen last the lens offers at rest.
private const RecentCount = 5

// Adds the row of the command `id`, titled `title`, in the state `state` its owner computed.
private func addCommandEntry(section: *Section, id: WndId, title: string, state: *const CommandStateEvent, purpose: string)
{
    with let entry = section.addEntry(title)
    {
        .id         = id
        .about      = purpose
        .disabled   = state.updatedFields.has(.Disabled) and state.disabled
        .checked    = state.updatedFields.has(.Checked) and state.checked
        .checkable  = state.updatedFields.has(.Checked)
        .critical   = state.updatedFields.has(.RenderingHint) and state.renderingHint.has(.Critical)
        .monoDetail = true
        if let type = state.argumentType
        {
            .signature = ArgumentResolution.resolve([], type).hint
        }
        else if not state.argumentHelp.isEmpty()
        {
            .signature = "…"
        }

        if state.updatedFields.has(.Icon)
        {
            .glyph = state.icon
        }

        if state.updatedFields.has(.Shortcut)
        {
            .shortcut = state.shortcut
        }

        // A row that cannot run says why; its key stays at the end of the row.
        if .disabled and state.updatedFields.has(.Reason)
        {
            .detail     = state.reason
            .monoDetail = false
        }
    }
}

private impl View
{
    // Returns what the command `id` is for, as its owner or an application help resolver states it.
    // Words that only repeat the title say nothing more, and give an empty answer.
    mtd purposeOf(id, title: string, state: *const CommandStateEvent)->String
    {
        var result: String
        result = state.help

        for resolve in .helpers where result.isEmpty()
        {
            result = resolve(id)
        }

        if result.toString() == title
        {
            result.clear()
        }

        return result
    }

    // Keeps `id` first among the commands chosen last.
    mtd remember(id: WndId)
    {
        let text: string = id
        for i in .recent.count where .recent[i] == text
        {
            .recent.removeAtOrdered(i)
            break
        }

        .recent.insertAt(0, String.from(text))
        if .recent.count > RecentCount
        {
            .recent.removeBack()
        }
    }

    // Adds the commands chosen last, as their owner states them now.
    mtd addRecentSection()
    {
        let owner = .ownerOrParent()
        if not owner or .recent.isEmpty()
        {
            return
        }

        var section: maybe *Section
        for text in .recent
        {
            for command in .commands where command.inLens and deref text == command.commandId.toString()
            {
                let state = owner.sendComputeCommandStateEvent(command.commandId.toString())
                if state.updatedFields.has(.Hidden) and state.hidden
                {
                    break
                }

                var title: String
                if state.updatedFields.has(.LongName)
                {
                    title = state.longName
                }
                else if state.updatedFields.has(.Name)
                {
                    title = state.name
                }

                if title.isEmpty()
                {
                    break
                }

                if not section
                {
                    section = .results.addSection(strings().lens_Recent)
                }

                addCommandEntry(section, command.commandId.toString(), title, ref state, .purposeOf(command.commandId.toString(), title, ref state))
                break
            }
        }
    }

    // Rank sections by relevance, keeping source rows in their natural order and empty queries stable.
    mtd rankResults()
    {
        let query   = .results.query.toString()
        var bestAll = Swag.S32.Min
        for section in .results.sections
        {
            for ref entry in section!.entries
            {
                if query.count == 0
                {
                    entry.score = 0
                    continue
                }

                // A row is matched once. One its source added without its answer is matched here;
                // a source that marked nothing leaves the marking to the lens, and a row the query
                // does not answer, shown for its group, is not marked.
                if not entry.answered
                {
                    var found = match(.results.folded, entry.title, tolerateTypos: section.ranked)
                    entry.score = Math.max(entry.score, found.matched ? found.score : 0)
                    if entry.spans.isEmpty() and found.matched
                    {
                        entry.spans = #move found.spans
                    }
                }

                // The console names commands: one it cannot run now is still the one that was named.
                if section.ranked and (not entry.disabled or .results.prefix == .Action)
                {
                    bestAll = Math.max(bestAll, entry.score)
                }
            }
        }

        let leaveScattered = query.count >= 2 and bestAll >= ClearMatchScore
        var sectionKeys: Array!{u64}
        for section, index in .results.sections
        {
            let sec = unwrap section
            sec.order.clear()
            sec.best = Swag.S32.Min
            var keys: Array!{u64}
            let ranks = sec.ranked and query.count != 0
            for entry, i in sec.entries
            {
                if ranks and leaveScattered and entry.score < ClearMatchScore
                {
                    continue
                }

                sec.best = Math.max(sec.best, entry.score)
                keys.add(ranks ? rankKey(entry.score, i) : i)
            }

            keys.sort()
            for key in keys
            {
                sec.order.add(key & 0xFFFFFFFF)
            }

            if not sec.order.isEmpty()
            {
                sectionKeys.add(query.count != 0 ? rankKey(sec.best, index) : index)
            }
        }

        // Provider registration order only breaks equal scores; it cannot bury a precise command.
        sectionKeys.sort()
        .sectionOrder.clear()
        for key in sectionKeys
        {
            .sectionOrder.add(key & 0xFFFFFFFF)
        }
    }

    // Empties the query, or closes the lens when nothing is typed.
    mtd backOut()
    {
        if .input.text().count != 0
        {
            .setQuery("")
            return
        }

        .close()
    }
}

// Returns a key sorting a higher `score` first, and equal scores in the order of `index`.
private func rankKey(score: s32, index: u64)->u64
{
    let rank = cast(u64, (MaxRankScore - Math.clamp(score, 0, MaxRankScore)))
    return (rank << 32) | index
}

// Highest score a key distinguishes; every score of the matcher stays under it.
private const MaxRankScore = 1000000_s32

private impl Command
{
    mtd const find(query: Query, title: string, console: bool)->Match
    {
        var best = match(query, title, tolerateTypos: true)

        // The name a tool or the command line uses finds its command as well: any clear part of it
        // in the console, a dotted part in the search.
        if console
        {
            var named = match(query, .commandId)
            if named.matched and
               named.score >= ClearMatchScore and
               (not best.matched or named.score > best.score)
            {
                named.spans.clear()
                best = #move named
            }
        }
        else if not best.matched and namesCommand(query, .commandId)
        {
            best.matched = true
            best.score   = 8500
        }

        if query.runes.isEmpty() or not .aliases
        {
            return best
        }

        for phrase in Tokenize.split(.aliases(), ';'_rune) where phrase.count > 0
        {
            var found = match(query, phrase, tolerateTypos: true)
            if not found.matched
            {
                continue
            }

            found.score = Math.min(found.score, 8500)
            if best.matched and best.score >= found.score
            {
                continue
            }

            found.spans.clear()
            best = #move found
        }

        return best
    }
}

// Reports whether `query` holds a part of the command name `id`, such as `file.back`.
//
// The dot sets a name apart from ordinary words, which many names contain.
private func namesCommand(query: Query, id: string)->bool
{
    var text:   String
    var dotted: bool
    for one in query.runes
    {
        text.append(one.folded)
        dotted = dotted or one.folded == '.'
    }

    return dotted and text.length > 1 and Utf8.indexOf(id, text, 0, .Latin1NoCase) != Swag.U64.Max
}

// Lens rows can bind contextual operations directly, such as selecting a search result.
private func runCommandCallback(name: WndId, callback: *const maybe func||())
{
    if not name.count
    {
        let run = unwrap deref callback
        run()
        return
    }

    let operation = Commands.Binding{spec: {name: name}, invoke: func|callback|(_, _, _) fail
    {
        let run = unwrap deref callback
        run()
    }}
    expect operation.run()
}

// Returns why a row of the console cannot run its command, as a sentence, or nothing when it can.
private func refusal(entry: *const Entry)->String
{
    if not entry.disabled or entry.monoDetail or entry.detail.isEmpty() or entry.argument != .None
    {
        return {}
    }

    // The reason goes on a sentence: its first word loses its capital, unless it is an acronym.
    var reason = String.from(entry.detail)
    let bytes  = entry.detail.toString()
    if bytes.count > 1 and Latin1.isUpper(bytes[0]) and Latin1.isLower(bytes[1])
    {
        reason = String.toLower(bytes[until 1])
        reason.append(bytes[1 until bytes.count])
    }

    return Format.toString(strings().lens_Unavailable, reason)
}

// Returns the bytes of a command line that hold the command's own name: after its family, before
// its arguments.
private func commandWords(text: string)->struct {first: u64, last: u64}
{
    var first = 0_u64
    for c, index in text
    {
        if c == ' '
        {
            return {first, index}
        }

        if c == '.'
        {
            first = index + 1
        }
    }

    return {first, text.count}
}

// Returns how far the byte `index` of a command line is drawn from its left edge, its own name
// between `first` and `last` being set in `strong`.
private func consoleOffset(text: string, first, last, index: u64, quiet, strong: *Font, scale: f32)->f32
{
    var result = Painter.measureStringSnapped(text[until Math.min(index, first)], quiet, deviceScale: scale)
    if index > first
    {
        result += Painter.measureStringSnapped(text[first until Math.min(index, last)], strong, deviceScale: scale)
    }

    if index > last
    {
        result += Painter.measureStringSnapped(text[last until index], quiet, deviceScale: scale)
    }

    return result
}
