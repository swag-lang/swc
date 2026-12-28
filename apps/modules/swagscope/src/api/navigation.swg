#global public
#global namespace Viewer

using Core, Gui, Pixel

// Width reserved for a page counter, independent of its current number of digits.
const PageReadoutWidth = 96.0

// Returns the width of the previous, current/total and next group.
func pageControlWidth(metrics: *const ThemeMetrics)->f32 => 2 * themeActionButtonSize(metrics) + PageReadoutWidth

// Returns the width of the previous and next arrows of a transport whose position reads on the reading line.
func pageArrowsWidth(metrics: *const ThemeMetrics)->f32 => 2 * themeActionButtonSize(metrics) + metrics.action_Gap

// Formats a zero-based page index and its total; an empty document reads 0 / 0.
func pageText(index, count: u64)->String => Format.toString("% / %", index < count ? index + 1 : count, count)

// Returns the page direction requested by Ctrl Page Up/Down, or zero for another key.
func pageKeyDirection(key: *const KeyEvent)->s32
{
    if key.kind != .Pressed or key.modifiers != .Control
    {
        return 0
    }

    switch key.key
    {
    case .PageUp:   return -1
    case .PageDown: return 1
    default:        return 0
    }
}

// Creates one page arrow; a negative direction means previous and a positive one means next.
func createPageStep(parent: *Wnd, direction: s32)->*IconButton
    where ends parent.children
{
    with let result = createActionButton(parent, direction < 0 ? .ChevronLeft : .ChevronRight)
    {
        .dockStyle = .Left
        .toolTip   = direction < 0 ? appStrings().ui_PreviousPage : appStrings().ui_NextPage
    }

    return result
}

// Kind of destination named by a paginated reader.
enum PageUnit { Page, Slide, Chapter, Sheet, Frame }

// Formats the position of zero-based `index` among `count` destinations as the reading line
// shows it, `p. 3 / 12` for a page; an empty document reads `p. 0 / 0`.
func pageReading(unit: PageUnit, index, count: u64)->String
{
    let number = index < count ? index + 1 : count
    switch unit
    {
    case .Slide:   return Format.toString(appStrings().ui_SlideReading, number, count)
    case .Chapter: return Format.toString(appStrings().ui_ChapterReading, number, count)
    case .Frame:   return Format.toString(appStrings().ui_FrameReading, number, count)
    default:       return Format.toString(appStrings().ui_PageReading, number, count)
    }
}

private func pageCommand(unit: PageUnit)->string
{
    switch unit
    {
    case .Slide:   return appStrings().ui_GoToSlide
    case .Chapter: return appStrings().ui_GoToChapter
    case .Sheet:   return appStrings().ui_GoToSheet
    case .Frame:   return appStrings().ui_GoToFrame
    default:       return appStrings().ui_GoToPage
    }
}

// Returns the zero-based destination of a one-based address, or U64.Max for an invalid address.
func numberedPage(text: string, count: u64)->u64
{
    let typed = Latin1.trim(text)
    for character in typed where not Latin1.isDigit(character)
    {
        return Swag.U64.Max
    }

    let number = catch StrConv.parseU64(typed) { return Swag.U64.Max }
    if number.eat != typed.count or number.ovf or not number.value or number.value > count
    {
        return Swag.U64.Max
    }

    return number.value - 1
}

// The same arrows and focusable position navigate every paginated reader.
//
// A paged document floats its arrows in the transport and reads its position on the reading
// line, `p. 3 / 12`, which opens the address sheet. A reader of other sequences keeps the counter
// between its arrows, and a workbook names its sheets on the reading line instead of counting them.
// PDF can also resolve authored labels, such as the Roman numerals in a preface.
struct PageSteps
{
    late
    {
        previousButton:     *IconButton
        nextButton:         *IconButton
        private turnPage:   func||(s32)
        private selectPage: func||(u64)
    }

    private commandTarget:     maybe *Wnd
    private previousCommand:   WndId = ""
    private nextCommand:       WndId = ""
    private pageCommandId:     WndId = ""
    private extraReadingWidth: f32

    counter:             maybe *IconButton     // The position, between the arrows or on the reading line; absent when the reader names its places itself.
    reading:             bool     // Whether the position is the reading line's, fitted to its words.
    unit:                PageUnit
    ordinal, totalSteps: u64
    labelAt:             maybe func||(u64)->string
    resolveLabel:        maybe func||(string)->u64
}

impl PageSteps
{
    internal mtd bindCommands(target: *Wnd, previous, next, page: WndId)
        where .commandTarget keeps target
        where .nextCommand keeps next
        where .pageCommandId keeps page
        where .previousCommand keeps previous
    {
        .commandTarget   = target
        .previousCommand = previous
        .nextCommand     = next
        .pageCommandId   = page
    }

    private mtd directionCommand(direction: s32)->WndId => direction < 0 ? .previousCommand : .nextCommand

    private mtd requestPage()
    {
        if let target = .commandTarget
        {
            target.sendCommandEvent(.pageCommandId)
        }
        else
        {
            .promptGoToPage()
        }
    }

    private mtd step(parent: *Wnd, direction: s32)->*IconButton
    {
        let button = createPageStep(parent, direction)
        button.sigPressed += func|steps = me, direction|(_) { steps.turn(direction) }
        return button
    }

    // Creates previous, the direct address, and next in reading and keyboard order.
    mtd create(parent: *Wnd, id: WndId, unit: PageUnit, turn: func||(s32), select: func||(u64))->*IconButton
        where .selectPage keeps select
        where .turnPage keeps turn
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends parent.children
    {
        .unit           = unit
        .turnPage       = turn
        .selectPage     = select
        .previousButton = .step(parent, -1)
        let height       = themeActionButtonSize(parent.themeMetrics())
        with let counter = IconButton.create(parent, {}, {0, 0, PageReadoutWidth, height}, id, .CenterContent)
        {
            .dockStyle = .Left
            .toolTip   = pageCommand(unit)
            .setForm(.Rectangle)
            .style.setFont(parent.theme().createDefaultFontFs(12), .Regular)
            .sigPressed += func|steps = me|(_) { steps.requestPage() }
        }

        .counter    = counter
        .nextButton = .step(parent, 1)
        return counter
    }

    // Creates previous and next in the transport, and the position on the reading line, where
    // `p. 3 / 12` reads faint beside the other readings and opens the address sheet.
    mtd createReading(transport, reading: *Wnd, id: WndId, unit: PageUnit, turn: func||(s32), select: func||(u64))->*IconButton
    {
        .createArrows(transport, unit, turn, select)
        with let counter = IconButton.createQuiet(reading, id, menu: false)
        {
            .dockStyle = .Left
            .toolTip   = pageCommand(unit)
            .style.setFont(reading.theme().createDefaultFontFs(12), .Regular)
            .style.addStyleSheetColors("btnIcon_Text $label_TextFaint")
            .sigPressed += func|steps = me|(_) { steps.requestPage() }
        }

        .counter = counter
        .reading = true
        return counter
    }

    // Creates previous and next alone, for a reader that names its places on the reading line itself.
    mtd createArrows(transport: *Wnd, unit: PageUnit, turn: func||(s32), select: func||(u64))
        where .selectPage keeps select
        where .turnPage keeps turn
        where ends transport.children
    {
        .unit           = unit
        .turnPage       = turn
        .selectPage     = select
        .previousButton = .step(transport, -1)
        .nextButton     = .step(transport, 1)
    }

    // Writes the position and returns whether its width changed, which the reading line then
    // lays out again.
    mtd setCounterText(text: string)->bool
        where ends any IconButton.name
    {
        if let counter = .counter
        {
            let width = counter.position.width
            if .reading
            {
                counter.setQuietText(text)

                // The reading group starts with PageReadoutWidth. Long numbers and translations
                // can need more space; let the line decide whether that whole reading fits.
                let extra = Math.max(0, counter.preferredSize.x - PageReadoutWidth)
                if extra > .extraReadingWidth and counter.parent
                {
                    counter.parent.preferredSize.x += extra - .extraReadingWidth
                    .extraReadingWidth = extra
                }
            }
            else
            {
                counter.setText(text)
            }

            return counter.position.width != width
        }

        return false
    }

    // Keeps the position and the address dialog on the same range. Readers may supply a labelled readout.
    mtd setPageRange(index, count: u64)
        where ends any IconButton.name
    {
        .ordinal    = index
        .totalSteps = count
        if let counter = .counter
        {
            counter.toolTip = pageCommand(.unit)
            var text: String
            if index < count
            {
                text = .reading ? pageReading(.unit, index, count) : pageText(index, count)
            }

            discard .setCounterText(text)
        }
    }

    // Reports whether the page can turn in `direction`, as its arrow says.
    mtd canTurn(direction: s32)->bool => direction < 0 ? .previousButton.isEnabled() : direction > 0 and .nextButton.isEnabled()

    // Turns the page in `direction` when its arrow allows it.
    mtd turn(direction: s32)
    {
        if not .canTurn(direction)
        {
            return
        }

        if let target = .commandTarget
        {
            target.sendCommandEvent(.directionCommand(direction))
        }
        else
        {
            .turnPage(direction)
        }
    }

    // Resolves a page number or a reader-specific label.
    mtd typedPageIndex(text: string)->u64
    {
        let index = numberedPage(text, .totalSteps)
        if index < .totalSteps or not .resolveLabel
        {
            return index
        }

        let typed = Latin1.trim(text)
        for character in typed where not Latin1.isDigit(character)
        {
            return .resolveLabel(typed)
        }

        return Swag.U64.Max
    }

    // Selects the typed destination if it is in range.
    mtd goToTypedPage(text: string)->bool
    {
        let index = .typedPageIndex(text)
        if index >= .totalSteps
        {
            return false
        }

        .selectPage(index)
        return true
    }

    // Creates the same validated address sheet for mouse, keyboard and lens activation.
    mtd createPageDialog()->*EditDlg
        where ends any Surface
    {
        var options: EditDlgOptions
        options.title = pageCommand(.unit)
        let label   = .labelAt and .ordinal < .totalSteps ? .labelAt(.ordinal) : ""
        let initial = label.count ? String.from(label) : Format.toString("%", .ordinal + 1)
        let help    = label.count ? Format.toString(appStrings().ui_PageNumberOrLabel, .totalSteps, label) :
                      Format.toString(appStrings().ui_PageNumberRange, .totalSteps)
        options.text    = initial
        options.message = help
        let dialog = EditDlg.createSingleLine(unwrap .previousButton.surface, options)
        dialog.edit!.setValidator(func|steps = me|(field)->EditBoxCheckResult
        {
            return steps.typedPageIndex(field.text()) < steps.totalSteps ? .Valid : .InvalidVisible
        })
        dialog.validateResult = func|steps = me, dialog|(_, result)->bool
        {
            if result != Dialog.BtnOk
            {
                return true
            }

            let text = dialog.text()
            if steps.typedPageIndex(text) >= steps.totalSteps
            {
                return false
            }

            if let target = steps.commandTarget
            {
                target.sendCommand!{PageArguments}(steps.pageCommandId, {page: text.toString()})
            }
            else
            {
                discard steps.goToTypedPage(text)
            }

            return true
        }

        return dialog
    }

    // Presents the address sheet only while the reader has a destination.
    mtd promptGoToPage()
    {
        if .previousButton.surface and .totalSteps
        {
            discard .createPageDialog().doModal()
        }
    }

    internal mtd addPageTurn(entries: *LensEntries, direction: s32, title: string, defaultKey: KeyShortcut = {}, shortcut: string = "")
    {
        entries.add(title, direction < 0 ? .ChevronLeft : .ChevronRight, func|steps = me, direction|() { steps.turnPage(direction) }, disabled: not .canTurn(direction), shortcut: shortcut, defaultKey: defaultKey, bindId: .directionCommand(direction))
    }

    internal mtd addPageJump(entries: *LensEntries)
        where entries.invoke keeps me
    {
        .addPageJump(entries, .pageCommandId)
    }

    // Publishes direct navigation with the same wording as the counter.
    mtd addPageJump(entries: *LensEntries, id: string)
        where entries.invoke keeps me
    {
        entries.addArgumentCommand(id,
                                   pageCommand(.unit),
                                   .GoTo,
                                   func|steps = me|(arguments)
                                   {
                                       if not arguments.count
                                       {
                                           steps.promptGoToPage()
                                           return
                                       }

                                       var options: PageArguments
                                       let result = catch Commands.parse(ref options, arguments)
                                       {
                                           return
                                       }
                                       if result.isSet(ref options.page)
                                       {
                                           discard steps.goToTypedPage(options.page)
                                       }
                                   },
                                   disabled: .totalSteps <= 1,
                                   argumentHelp: "Use page: with the number to go to. Without it the go to prompt opens.",
                                   argumentType: PageArguments)
    }

    // Shows or hides the arrows and the position together. Returns whether their layout changed.
    mtd showSteps(visible: bool)->bool
    {
        let counterShown = .counter == null or .counter.isLocallyVisible() == visible
        if counterShown and
           .previousButton.isLocallyVisible() == visible and
           .nextButton.isLocallyVisible() == visible
        {
            return false
        }

        .previousButton.show(visible)
        .counter?.show(visible)
        .nextButton.show(visible)
        return true
    }

    // Enables the available directions and removes the group when there is nowhere to go.
    // Returns whether the layout changed, a reading line position that grew or shrank included.
    mtd updateSteps(index, count: u64)->bool
    {
        let width = .counterWidth()
        .setPageRange(index, count)
        .previousButton.enable(index < count and index > 0)
        .nextButton.enable(index < count and index + 1 < count)
        let shown = .showSteps(count > 1)
        return shown or .counterWidth() != width
    }

    private mtd counterWidth()->f32
    {
        if let counter = .counter
        {
            return counter.position.width
        }

        return 0
    }
}

private struct PageArguments
{
    #[CommandLine.ArgParams(help: "Page to go to. Without it, a prompt opens.")]
    page: String
}
