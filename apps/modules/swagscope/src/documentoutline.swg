#global internal

using Core, Gui, Pixel

// Visible strings of the document outline.
struct DocumentOutlineStrings
{
    title:   string = "Outline"                          // Title of the panel and tooltip of its toggle.
    empty:   string = "No outline in this document."     // Status of a document without headings.
    loading: string = "Reading outline"                  // Status while the headings are read.
    filter:  string = "Filter headings by name"          // Placeholder of the heading filter.
    noMatch: string = "No headings match."               // Status when the heading filter has no result.
}

private const FrenchOutlineStringsName = "lang/fr/scope.outline.tweak"
private const FrenchOutlineStrings     = #include("../datas/lang/fr/scope.outline.tweak")

private var g_DocumentOutlineStrings: DocumentOutlineStrings

// Distinguishes a document outline from the other viewer-owned side panels.
const OutlineToggleId       = "scope.outline.toggle"
const OutlineHeadingCommand = "scope.outline.goToHeading"

struct OutlineHeadingOptions
{
    #[CommandLine.ArgParams(help: "Target of the heading, as the outline lists it.")]
    target: u64
}

// Rows created in one step. A document with more headings receives the others in later steps.
private const RowStep = 4_096_u64

func outlineTitle()->string => g_DocumentOutlineStrings.title

#run
{
    expect Gui.validateStrings!{DocumentOutlineStrings}(cast(string, FrenchOutlineStrings), requireComplete: true)
}

private func loadMarkdownHeadings(fileName: string)->Array!{DocumentHeading} fail
{
    let source = try File.readAllBytes(fileName)
    return Markdown.parseHeadings(cast(string, source.toSlice()))
}

private func applyOutlineThemeColors(wnd: *Wnd, colors: string)
{
    wnd.style.setStyleSheetColors(colors)
    wnd.computeStyle()
    for child in wnd.children
    {
        applyOutlineThemeColors(child, colors)
    }
}

// One heading hierarchy shared by every document viewer, hosted beside its document.
struct DocumentOutline
{
    using wnd: Wnd

    late
    {
        status:    *Label
        filterBox: *EditBox
        toggle:    *IconButton
        list:      *ListCtrl
        section:   *SectionLabel
    }

    canvasOwner:  maybe *Wnd
    canvasGround: Color
    rows:         Array!{*ListLine}
    rowTitles:    Array!{String}
    levels:       Array!{u32}
    listed:       u64     // Headings that went through the filter so far.
    rowTimer:     maybe *Timer     // Lists the headings the last step left, or null when none remain.
    load:         Viewer.BackgroundLoad!{Array!{DocumentHeading}}
    failure:      String
    markdownFile: String
    filter:       String
    loaded:       bool
    preparing:    bool                   // Whether the viewer that publishes the headings is still reading them.
    marking:      bool                   // Whether the selection is being moved to follow the reading, not by the reader.
    reading:      u64 = Swag.U64.Max     // Target last given to `markReading`, marked again when the rows change.
    follow:       maybe func||()         // Marks the heading of what the document shows now; set by the reader of that document.
    headings:     Array!{DocumentHeading}
    sigSelected:  SigArray!{func||(*Wnd, u64)}
    sigPublished: SigArray!{func||(*DocumentOutline)}     // Emitted after the headings listed changed.
    sigRead:      SigArray!{func||(*DocumentOutline)}     // Emitted once the headings of a file were read, even when it has none.
}

impl DocumentOutline
{
    // Creates the outline panel and its toggle in the side lane of the viewer `host` is building.
    func create(host: Viewer.Host)->*DocumentOutline
    {
        host.application().resources.addEmbedded(FrenchOutlineStringsName, FrenchOutlineStrings)
        Gui.registerStrings!{DocumentOutlineStrings}(ref g_DocumentOutlineStrings, "scope.outline")
        let theme = host.contentParent().theme()
        let side  = host.createSidePanel(276,
                                         theme.icon(.Outline, themeActionIconSize(ref theme.metrics)),
                                         g_DocumentOutlineStrings.title,
                                         ground: false,
                                         placement: .Left)
        side.toggle.id = OutlineToggleId

        with let result = Wnd.create!{DocumentOutline}(side.content, "scope.outline")
        {
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
            .padding         = {0, 8, 0, 8}
            .toggle          = side.toggle
        }

        // An outline opened over a document marks the heading in view at once, not at the first scroll.
        result.toggle.sigCheckedChanged += func|panel = result|(button)
        {
            panel.updateCanvasMargin()
            if button.isChecked
            {
                panel.followReading()
            }
        }

        let size = themeCompactButtonSize(result.themeMetrics())

        with result.section = SectionLabel.create(result, g_DocumentOutlineStrings.title, {0, 0, 0, size})
        {
            .dockStyle = .Top
        }

        with result.status = Label.create(result, "", {}, null, .WordWrap | .AutoHeight | .SecondaryText)
        {
            .dockStyle = .Top
            .margin.y  = 8
        }

        with result.filterBox = EditBox.create(result, "", Math.Rectangle{0, 0, 0, size})
        {
            .dockStyle = .Top
            .margin    = {0, 8, 0, 0}
            .setIcon(theme.icon(.Search, themeRowIconSize(ref theme.metrics)))
            .setPlaceholder(g_DocumentOutlineStrings.filter)
            .updateFlags(.ClearButton)
            .sigTextChanged += func|panel = result|(edit) { panel.setFilter(edit.text()) }
        }

        with result.list = ListCtrl.createSimple(result, {}, "scope.outline.list")
        {
            .dockStyle       = .Center
            .margin.y        = 8
            .backgroundStyle = .Transparent
            .listView.backgroundStyle = .Transparent
            .setFirstColumnIconMargin(false)
            .setIndentWidth(16)
            .updateFlags(.HotTrack | .Ellipsis)
            .sigSelectionChanged += func|panel = result|(list)
            {
                if panel.marking
                {
                    return
                }

                if let line = list.selectedLine()
                {
                    panel.sendCommand!{OutlineHeadingOptions}(OutlineHeadingCommand, {target: targetOf(line)})
                }
            }
        }

        result.hookOnChildEvent = func|panel = result|(_, evt)
        {
            if evt is MouseEvent as mouse
            {
                if mouse.kind == .Move or mouse.kind == .Enter
                {
                    panel.updateHeadingTooltip(mouse.surfacePos)
                }
                else if mouse.kind == .Leave
                {
                    panel.list.listView.toolTip = ""
                }
            }

            return false
        }

        result.refresh()
        return result
    }

    mtd goToHeading(arguments: [..] const string)
    {
        var options: OutlineHeadingOptions
        let parsed = catch Commands.parse(ref options, arguments) { return; }
        if parsed.isSet(ref options.target)
        {
            for heading in .headings where heading.sourceOffset == options.target
            {
                .sigSelected.call(me, options.target)
                return
            }
        }
    }

    mtd describeHeadingCommands(results: *Lens.Results, target: *Wnd)
    {
        if results.prefix == .Line or (results.prefix == .None and results.query.isEmpty())
        {
            return
        }

        var section: maybe *Lens.Section
        for heading in .headings
        {
            let title = heading.title.toString()
            var match = Lens.match(results.folded, title)
            if not match.matched
            {
                continue
            }

            if not section
            {
                section = results.addSection(outlineTitle())
            }

            with let row = section.addEntry(title, #move match)
            {
                .id      = OutlineHeadingCommand
                .target  = target
                .glyph   = me.theme().icon(.GoTo, me.themeMetrics().menuPopup_IconSize)
                .checked = me.reading == heading.sourceOffset
                .arguments.add(Format.toString("target: %", heading.sourceOffset))
            }
        }
    }

    mtd clear()
        where ends .rowTitles
        where ends any Application
        where ends any Timer
    {
        .stopTimer(ref .rowTimer)
        .listed = 0
        .rows.clear()
        .rowTitles.clear()
        .levels.clear()
        .list.clear()
    }

    // The outline belongs to the page. Resolve its interactive states from the same reading inks.
    mtd setDocumentThemeColors(colors: string)
    {
        var sheet: String = colors
        if colors.count
        {
            sheet += """

                       faintText                  $label_TextFaint
                       edit_Text                  $label_Text
                       edit_Note                  $label_TextLight
                       edit_Caret                 $label_Text
                       edit_HotBk                 $edit_Bk
                       edit_FocusBk               $edit_Bk
                       edit_FocusBorder           $url_Text
                       listItem_Text              $label_Text
                       listItem_SelectedBk        $edit_SelectedBk
                       listItem_FocusSelectedBk   $edit_SelectedBk
                       listItem_HotBk             $edit_Bk"""
        }

        applyOutlineThemeColors(me, sheet)
        if colors.count
        {
            let ink = .themeColors().label_Text.ensuredContrast(.themeColors().listItem_SelectedBk)
            sheet += Format.toString("\nlistItem_SelectedText 0x%{X08}\nlistItem_FocusSelectedText 0x%{X08}", ink.argb, ink.argb)
            applyOutlineThemeColors(.list, sheet)
        }

        .invalidate()
    }

    // Returns the row under a surface point, or `U64.Max` outside the listed headings.
    private mtd rowAt(surfacePos: Math.Point)->u64
    {
        let view  = .list.listView
        let local = view.surfaceToLocal(surfacePos)
        if local.x < 0 or
           local.x >= view.clientRect().width or
           local.y < 0 or
           local.y >= view.clientRect().height
        {
            return Swag.U64.Max
        }

        let row = cast(u64, (local.y + .list.scrollWnd.scrollPosition().y) / .list.lineHeight())
        return row < .rows.count ? row : Swag.U64.Max
    }

    // Uses the full heading as a tooltip when its row is shortened to fit the panel.
    private mtd updateHeadingTooltip(surfacePos: Math.Point)
    {
        let row = .rowAt(surfacePos)
        .list.listView.toolTip = row < .rowTitles.count ? .rowTitles[row].toString() : ""
    }

    // Appends a heading with its whitespace collapsed, indented one level per enclosing heading of
    // a lower `level`. `target` is stored plus one so that target zero is not a null user pointer.
    mtd add(title: string, level: u32, target: u64)
    {
        while .levels.count and .levels.back() >= level
        {
            discard .levels.popBack()
        }

        var label: String
        var space: bool

        // A continuation byte can match Latin-1 whitespace inside a valid UTF-8 character.
        Utf8.visitRunes(title)
        {
            if Unicode.isSpace(c)
            {
                space = not label.isEmpty()
            }
            else
            {
                if space
                {
                    label += ' '
                }

                label.append(c)
                space = false
            }
        }

        // The heading is document text, set literally; a first-level one is a bold run.
        let line = .list.createLine(label)
        if level == 1
        {
            line.items[0]!.name.set(label, {bold: true})
        }

        line.level     = Math.min(level ? level - 1 : 0, 5)
        line.userData0 = cast(*void, target + 1)
        .rows.add(line)
        .rowTitles.add(label)
        .levels.add(level)
    }

    // Shows `headings`, rebuilding the rows only when a title, level or offset differs from what is
    // listed, so republishing the same outline does not reset the list.
    mtd publish(headings: [..] const DocumentHeading)
    {
        var changed = .headings.count != headings.count
        if not changed
        {
            for heading, index in headings
            {
                let previous = ref .headings[index]
                if heading.title != previous.title or
                   heading.level != previous.level or
                   heading.sourceOffset != previous.sourceOffset
                {
                    changed = true
                    break
                }
            }
        }

        if not changed
        {
            .refresh()
            return
        }

        .headings.clear()
        .headings.add(headings)
        .rebuildRows()
        .refresh()

        // Headings and the first layout arrive in no fixed order: the later of the two marks.
        .followReading()
        .sigPublished.call(me)
    }

    // Recreates only headings whose titles contain the local outline filter.
    mtd setFilter(filter: string)
        where ends .rowTitles
        where ends any Application
        where ends any Timer
    {
        if .filter == filter
        {
            return
        }

        .filter = filter
        .rebuildRows()
        .refresh()
    }

    private mtd rebuildRows()
    {
        .clear()
        .listHeadings()
    }

    // Creates the rows of the next headings, and leaves the others to the next step.
    private mtd listHeadings()
    {
        let filter = assume Text.NameFilter.create(.filter)
        let end    = .rows.count + RowStep
        while .listed < .headings.count and .rows.count < end
        {
            let heading = ref .headings[.listed]
            .listed += 1
            if filter.isMatch(heading.title.toString())
            {
                .add(heading.title, heading.level, heading.sourceOffset)
            }
        }

        if .listed < .headings.count
        {
            .rowTimer = .addTimer(1_ms)
            return
        }

        // The rows are new: the heading being read is found among them again.
        .markReading(.reading)
    }

    mtd refresh()
    {
        .section.setText(g_DocumentOutlineStrings.title)
        .filterBox.setPlaceholder(g_DocumentOutlineStrings.filter)
        .filterBox.show(not .headings.isEmpty() or .load.isPending() or .preparing)
        .toggle.toolTip = g_DocumentOutlineStrings.title
        var statusText: String
        if not .failure.isEmpty()
        {
            statusText = .failure.toString()
        }
        else if .load.isPending() or .preparing or (.rowTimer and .rows.isEmpty())
        {
            statusText = g_DocumentOutlineStrings.loading
        }
        else if not .headings.isEmpty() and not .filter.isEmpty() and .rows.isEmpty()
        {
            statusText = g_DocumentOutlineStrings.noMatch
        }
        else
        {
            statusText = g_DocumentOutlineStrings.empty
        }

        .status.setText(statusText)
        .status.show(.levels.isEmpty() or
                     not .failure.isEmpty() or
                     (not .headings.isEmpty() and not .filter.isEmpty() and .rows.isEmpty()))
        .list.computeLayout()
        .applyLayout()
    }

    // Returns the target a row was added with; it is stored plus one, see `add`.
    private func targetOf(line: *ListLine)->u64 => cast(u64, line.userData0) - 1

    // Returns the target of the heading selected in the list, or `U64.Max` without one.
    mtd markedTarget()->u64
    {
        let line = .list.selectedLine()
        return line ? targetOf(line) : Swag.U64.Max
    }

    // Marks the heading being read: the last one listed at or before `target`, or none when the
    // reader is above the first. Nothing is emitted, since the document is already there.
    //
    // At the end of a document, `atEnd`, every later heading is on screen with no room to rise to
    // the top, so a later heading the reader chose there stays marked.
    mtd markReading(target: u64, atEnd = false)
        where ends any ListCtrl
    {
        if target == Swag.U64.Max
        {
            return
        }

        .reading = target
        let marked = .markedTarget()
        if atEnd and marked != Swag.U64.Max and marked >= target
        {
            return
        }

        var row       = Swag.U64.Max
        var rowTarget = Swag.U64.Max
        for line, index in .rows where targetOf(line) <= target
        {
            row       = index
            rowTarget = targetOf(line)
        }

        if rowTarget == marked
        {
            return
        }

        .marking = true
        defer .marking = false
        if row == Swag.U64.Max
        {
            .list.unselectAll()
            return
        }

        .list.selectLine(cast(u32, row))
        .list.ensureVisibleLine(cast(u32, row))
    }

    // Marks the heading of what the document shows now, through the reader that bound it. Does
    // nothing before a document is bound or laid out.
    mtd followReading()
    {
        if .follow
        {
            .follow()
        }
    }

    // Marks the heading of what the document shows now, as `followReading`, only while the
    // outline is open. Finding the text being read walks the document's layout, too much to do
    // on every scroll for a closed outline, which marks the heading again as it opens.
    mtd followOpenReading()
    {
        if .toggle.isChecked
        {
            .followReading()
        }
    }

    mtd bindHtml(view: *HtmlView)
    {
        .setCanvasGround(unwrap view.parent, view.authoredCanvasBackground())
        .follow = func|panel = me, view|()
        {
            panel.markReading(view.readingOffset(), atEnd: view.readingProgress() >= 1)
        }

        let headings = view.headings()
        .publish(headings.toSlice())
        view.sigDocumentChanged += func|panel = me|(html)
        {
            panel.setCanvasGround(unwrap html.parent, html.authoredCanvasBackground())
            let headings = html.headings()
            panel.publish(headings.toSlice())
        }

        .sigSelected += func|view|(_, offset)
        {
            discard view.revealFileOffset(offset, "")
        }

        // The heading being read follows the page as it moves.
        view.sigScrolled += func|panel = me|(_)
        {
            panel.followOpenReading()
        }
    }

    // Extend an authored page through its host margins while its outline is open.
    mtd setCanvasGround(owner: *Wnd, ground: Color)
        where .canvasOwner keeps owner
        where ends any Application
        where ends any Theme
    {
        if .canvasGround == ground and (.canvasOwner == owner or ground.a == 0)
        {
            return
        }

        .canvasOwner  = owner
        .canvasGround = ground
        .updateCanvasMargin()
        if ground.a != 255
        {
            .setDocumentThemeColors("")
            return
        }

        let palette   = ground.relativeLuminance() > 0.18 ? ThemeColors.papierPalette() : ThemeColors.encrePalette()
        let text      = palette.text.ensuredContrast(ground)
        let muted     = palette.softText.ensuredContrast(ground)
        let field     = Color.lerpRgb(ground, text, 0.05)
        let selection = Color.lerpRgb(ground, text, 0.15)
        let sheet     = Format.toString("""view_Bk         0x%{X08}
                                       label_Text      0x%{X08}
                                       label_TextLight 0x%{X08}
                                       label_TextFaint $label_TextLight
                                       edit_Bk         0x%{X08}
                                       edit_SelectedBk 0x%{X08}
                                       edit_Border     $edit_SelectedBk
                                       url_Text        $label_Text""",
                                        ground.argb,
                                        text.argb,
                                        muted.argb,
                                        field.argb,
                                        selection.argb)
        .setDocumentThemeColors(sheet)
    }

    private mtd updateCanvasMargin()
    {
        if not .canvasOwner
        {
            return
        }

        if .toggle.isChecked and .canvasGround.a == 255
        {
            .canvasOwner.style.setStyleSheetColors(Format.toString("view_Bk 0x%{X08}", .canvasGround.argb))
        }
        else
        {
            .canvasOwner.style.clearStyleSheetColors()
        }

        .canvasOwner.computeStyle()
        .canvasOwner.invalidate()
    }

    mtd bindMarkdown(view: *Markdown.View, fileName: string)
        where .follow keeps view
        where ends .sigSelected
        where ends any IconButton.sigCheckedChanged
        where ends view.sigScrolled
    {
        .markdownFile = fileName
        .trackMarkdown(view)

        .toggle.sigCheckedChanged += func|panel = me, view|(button)
        {
            if button.isChecked
            {
                panel.startMarkdown()
                if panel.filterBox.isLocallyVisible()
                {
                    panel.filterBox.setFocus()
                }
            }
            else
            {
                view.setFocus()
            }
        }
    }

    // Follows headings in a Markdown view, including notebooks rendered from an in-memory document.
    mtd trackMarkdown(view: *Markdown.View)
        where .follow keeps view
        where ends .sigSelected
        where ends view.sigScrolled
    {
        .follow      = func|panel = me, view|() { panel.markReading(view.readingOffset(), atEnd: view.readingProgress() >= 1) }
        .sigSelected += func|view|(_, offset) { discard view.revealHeading(offset) }

        // The heading being read follows the document as it moves.
        view.sigScrolled += func|panel = me|(_) { panel.followOpenReading() }
    }

    mtd startMarkdown() => .startReading(.markdownFile, ref loadMarkdownHeadings)

    mtd startReading(fileName: string, read: func(string)->Array!{DocumentHeading} fail)
    {
        if .loaded or .load.started
        {
            return
        }

        .load.start(fileName, read, me)
        .refresh()
    }

    mtd retire()->bool
    {
        return .load.retire()
    }
}

impl IWnd for DocumentOutline
{
    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        evt.accepted = evt.timer == .rowTimer
        if evt.accepted
        {
            .stopTimer(ref .rowTimer)
            .listHeadings()
            .refresh()
        }
    }

    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = evt.id == OutlineHeadingCommand
        if evt.accepted
        {
            let arguments = CommandLine.argumentViews(evt.arguments.toSlice())
            .goToHeading(arguments.toSlice())
        }
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if not .load.claim(evt)
        {
            return
        }

        var headings: Array!{DocumentHeading}
        .failure = .load.finish(ref headings)
        .loaded  = true
        .publish(headings.toSlice())
        .sigRead.call(me)
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .refresh()
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }
}

// Opens the ancestors of a named structure entry before selecting its visible row.
func revealStructureRow(list: *ListCtrl, line: *ListLine)
    where ends list
{
    if list.selectedLine() == line
    {
        return
    }

    var ancestors: Array!{*ListLine}
    var parent = line.parent
    while parent
    {
        ancestors.add(parent)
        parent = parent.parent
    }

    for ancestor in ancestors.reversed() where not ancestor.expanded
    {
        list.expand(ancestor)
    }

    for index in list.lineCount() where list.lineAt(index) == line
    {
        list.setFocusedIndex(index)
        list.selectLine(index)
        list.ensureVisibleLine(index)
        return
    }
}
