using Core, Gui, Pixel

// One option of the privacy page: a title, a paragraph saying what it costs, and its switch.
//
// The switch stands at the end of the title's line, so the row reads as a sentence and its answer.
// What the option needs besides — the delay of the inactivity option — is a quiet word inside its
// paragraph, standing where the `%` of the sentence puts it.
struct OptionRow
{
    using wnd: Wnd

    late
    {
        title:  *Label
        help:   *Label
        toggle: *ToggleButton
    }
}

impl OptionRow
{
    const TitleHeight = 24_f32     // Height of the title's line, which the switch is centred on.
    const HelpGap     = 4_f32      // Air between the title and its paragraph.
    const ToggleGap   = 32_f32     // Least air between the words and the switch.

    // Creates the row of the option `title` in `parent`.
    func create(parent: *Wnd, title, help: string)->*OptionRow
    {
        with let result = Wnd.create!{OptionRow}(parent)
        {
            .backgroundStyle = .Transparent
        }

        with result.title = Label.create(result, title, Math.Rectangle{0, 0, 0, TitleHeight})
        {
            .setTextAlignment(.Left, .OpticalCenter)
            .style.setFont(result.theme().createDefaultFont(15, .Bold), .Regular)
        }

        with result.help = Label.create(result, help, {}, null, .WordWrap | .SecondaryText)
        {
            .preferredSize.y = 0     // The paragraph is as tall as its words at the width it is given.
            .setTextAlignment(.Left, .Top)
        }

        result.toggle = ToggleButton.create(result)
        return result
    }

    // Says the option again in the active language; RichString owns all inline layout.
    mtd setTexts(title, help: string)
    {
        .title.setText(title)
        .help.setText(help)
    }

    // Returns the width the words have beside the switch, in a row `width` wide.
    mtd wordsWidth(width: f32)->f32 => Math.max(0, width - .toggle.position.width - ToggleGap)

    // Stands the switch at the end of the title's line, and the words and the control under them
    // at the width left beside it. A new wording needs this even when the row keeps its size.
    mtd arrange()
    {
        // A window is laid out as soon as it is made, before its parts exist.
        if .toggle == null
        {
            return
        }

        let room   = .clientRect()
        let words  = .wordsWidth(room.width)
        let toggle = .toggle.position
        .toggle.arrange(Math.Rectangle{room.right() - toggle.width, room.y + Math.round((TitleHeight - toggle.height) * 0.5), toggle.width, toggle.height})
        .title.arrange(Math.Rectangle{room.x, room.y, words, TitleHeight})

        let helpHeight = Math.ceil(.help.measure(Math.Point{words, 0}).preferred.y)
        .help.arrange(Math.Rectangle{room.x, room.y + TitleHeight + HelpGap, words, helpHeight})
    }
}

impl IWnd for OptionRow
{
    mtd impl measureContent(available: Math.Point)->Math.Point
    {
        if .toggle == null
        {
            return {}
        }

        let words = .wordsWidth(available.x)
        let help  = .help.measure(Math.Point{words, 0}).preferred.y
        return Math.Point{0, Math.ceil(TitleHeight + HelpGap + help)}
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .arrange()
    }
}

// The page of privacy and automatic unmounting: one row per option, each with its own switch.
//
// The rows are parted by space and one hairline, never by a box. The delay of the inactivity
// option is a quiet word inside its paragraph, and is only live while the option is on.
struct OptionsPage
{
    using wnd: Wnd

    late
    {
        window:     *MainWindow
        column:     *StackLayoutCtrl
        headColumn: *StackLayoutCtrl
        title:      *Label
        help:       *Label
        close:      *IconButton
        privacy:    *OptionRow
        lock:       *OptionRow
        suspend:    *OptionRow
        idle:       *OptionRow
        timeout:    *Label
        resident:   *OptionRow
        startup:    *OptionRow
        shortcuts:  *PushButton
        scroll:     *ScrollWnd
    }

    timeoutIndex: u32 = MainWindow.IdleDefaultIndex     // Entry of `MainWindow.IdleChoices` the delay says.
    arranging:    bool
    driverAction: maybe *Label
}

impl OptionsPage
{
    const RowPadding = 16_f32     // Air above and below the words of a row, on each side of its hairline.

    // Creates the page in `window`, hidden.
    func create(window: *MainWindow)->*OptionsPage
    {
        with let result = Wnd.create!{OptionsPage}(window, "vault.options")
        {
            .window          = window
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
            .hide()
        }

        let texts = appStrings()
        result.headColumn = createPageColumn(result)
        result.title      = createPageTitle(result.headColumn, texts.ui_PrivacyTitle)
        result.help       = createPageHelp(result.headColumn, texts.ui_OptionsHelp)
        with result.close = IconButton.create(result, {}, id: "vault.options.close", flags: .CenterContent | .IconOnly)
        {
            .setForm(.RoundedRectangle)
            .preferredSize = {}
            .toolTip       = Gui.strings().dlg_Close
            .sigPressed    += func|window|(_) { window.sendCommandEvent(VaultCommands.Vaults) }
        }

        result.refreshCloseIcon()
        with result.scroll = Wnd.create!{ScrollWnd}(result)
        {
            .dockStyle  = .None
            .frameFlags = .None
            .updateFlags(.DisableHorizontal | .TransparentBars)
            .createView!{Wnd}()
        }

        result.column = createPageColumn(result.scroll.view)
        result.scroll.view.hookOnEvent = func|page = result|(_, event)->bool
        {
            if event is ResizeEvent
            {
                page.arrange()
            }

            return false
        }

        result.privacy                    = result.addRow(texts.ui_PrivacyMode, texts.ui_PrivacyModeHelp, first: true)
        result.lock                       = result.addRow(texts.ui_UnmountOnLock, texts.ui_UnmountOnLockHelp)
        result.suspend                    = result.addRow(texts.ui_UnmountOnSuspend, texts.ui_UnmountOnSuspendHelp)
        result.idle                       = result.addRow(texts.ui_UnmountOnIdle, texts.ui_UnmountOnIdleHelp)
        result.resident                   = result.addRow(texts.ui_Resident, texts.ui_ResidentHelp)
        result.startup                    = result.addRow(texts.ui_SessionStartup, texts.ui_SessionStartupHelp)
        result.resident.toggle.sigChanged += func|window|(_) { window.sendCommandEvent(VaultCommands.Resident) }
        result.startup.toggle.sigChanged  += func|window|(_) { window.sendCommandEvent(VaultCommands.SessionStartup) }

        with result.shortcuts = PushButton.create(result.column, Gui.strings().shortcuts_Open, form: .Flat)
        {
            .margin.y = RowPadding * 2
            .fitWidthToLabel(result.themeMetrics().btnPush_Width)
            .sigPressed += func|window|(_) { window.sendCommandEvent(VaultCommands.Shortcuts) }
        }

        #static if SupportsWinFspInstall
        {
            with let action = Label.create(result.column, "", {}, null, .WordWrap | .SecondaryText | .LinkActions)
            {
                .preferredSize.y = 0
                .margin.y        = RowPadding * 2
                .setTextAlignment(.Left, .Top)
                .sigLinkActivated += func|window|(_, _) { window.sendCommandEvent(VaultCommands.InstallWinFsp) }
            }

            result.driverAction = action
        }

        // The delay is a rich-text action: the same layout, state and keyboard handling
        // used by every inline action label in GUI.
        result.timeout = result.idle.help
        result.timeout.updateFlags(.LinkActions)
        result.timeout.sigLinkActivated += func|window|(_, _) { window.sendCommandEvent(VaultCommands.IdleTimeout) }

        let switches = [result.privacy.toggle, result.lock.toggle, result.suspend.toggle, result.idle.toggle]
        let commands = [VaultCommands.PrivacyMode, VaultCommands.UnmountOnLock, VaultCommands.UnmountOnSuspend, VaultCommands.UnmountOnIdle]
        for control, index in switches
        {
            control.sigChanged += func|window, id = commands[index], control|(_)
            {
                window.sendCommand!{VaultSwitchOptions}(id, {enabled: control.isChecked()})
            }
        }

        return result
    }

    // Adds the row of one option, under a hairline unless it is the first.
    private mtd addRow(title, help: string, first = false)->*OptionRow
    {
        if not first
        {
            // The column stacks the rule like any row, so it is taken out of the docking flow.
            with let rule = Separator.create(.column, .Top)
            {
                .dockStyle = .None
                .margin.y  = RowPadding
            }
        }

        with let result = OptionRow.create(.column, title, help)
        {
            .margin.y = first ? 0 : RowPadding
        }

        return result
    }

    // Says everything the page wrote at construction again, in the language now active.
    mtd retranslate()
    {
        let texts = appStrings()
        .title.setText(texts.ui_PrivacyTitle)
        .help.setText(texts.ui_OptionsHelp)
        .close.toolTip = Gui.strings().dlg_Close
        .privacy.setTexts(texts.ui_PrivacyMode, texts.ui_PrivacyModeHelp)
        .lock.setTexts(texts.ui_UnmountOnLock, texts.ui_UnmountOnLockHelp)
        .suspend.setTexts(texts.ui_UnmountOnSuspend, texts.ui_UnmountOnSuspendHelp)
        .idle.setTexts(texts.ui_UnmountOnIdle, texts.ui_UnmountOnIdleHelp)
        .resident.setTexts(texts.ui_Resident, texts.ui_ResidentHelp)
        .startup.setTexts(texts.ui_SessionStartup, texts.ui_SessionStartupHelp)
        .shortcuts.setText(Gui.strings().shortcuts_Open)
        .shortcuts.fitWidthToLabel(.themeMetrics().btnPush_Width)
        .setTimeout(.timeoutIndex)
        .refreshDriverAction()
    }

    mtd refreshCloseIcon()
    {
        .close.setIcon(.theme().icon(.WndClose, .themeMetrics().embInfo_CloseGlyph))
    }

    mtd refreshDriverAction()
        where ends any Label.name
    {
        let action = .driverAction
        if not action
        {
            return
        }

        let texts = appStrings()
        if .window.operation.kind == .InstallDriver
        {
            action.setText(texts.msg_InstallingDriver)
        }
        else if hasInstalledWinFsp()
        {
            action.setText(texts.msg_DriverInstalled)
        }
        else if not .window.mountedDrives.drives.isEmpty()
        {
            action.setText(texts.ui_WinFspUnmountFirst)
        }
        else
        {
            action.setMarkup(Format.toString("<a>%</a>", RichString.escape(texts.cmd_InstallWinFsp)))
            action.setLinksEnabled(.window.operation.kind == .None and not .window.resident.batch)
        }

        .arrange()
    }

    // Says the delay of entry `index` of `MainWindow.IdleChoices` in its sentence.
    mtd setTimeout(index: u32)
        where ends any Label.name
    {
        .timeoutIndex = index
        var words = Format.toString(appStrings().ui_Minutes, MainWindow.IdleChoices[index])
        words.replace(' ', "\u00A0")
        let action = Format.toString("<a>%</a>", RichString.escape(words))
        .timeout.setMarkup(Format.toString(appStrings().ui_UnmountOnIdleHelp, action))
        .timeout.setLinksEnabled(.window.autoUnmount.onIdle)
        .arrange()
    }

    // Offers the delays under the word, the one in force checked, and keeps the one chosen.
    mtd chooseTimeout()
    {
        let menu = MenuCtrl.createPopup(me, owner: .window)
        let icon = .theme().icon(.HourGlass, .themeMetrics().menuPopup_IconSize)
        for minutes in MainWindow.IdleChoices
        {
            let option = Format.toString("minutes: %", minutes)
            let item   = menu.addRadioItem(Format.toString(appStrings().ui_Minutes, minutes),
                                           VaultCommands.IdleTimeout,
                                           checked: minutes == .window.autoUnmount.idleMinutes)
            item.icon = icon
            item.setArguments([option.toString()])
        }

        let link   = .timeout.firstLinkRect()
        let bounds = .timeout.surfaceRect()
        discard menu.doModal(Math.Point{bounds.x + link.x, bounds.y + link.bottom()}, .TopLeft, autoDestroy: true)
    }

    // The title and close button stay visible while the option rows scroll.
    mtd arrange()
    {
        if .timeout == null or .arranging
        {
            return
        }

        .arranging = true
        defer .arranging = false
        placePageColumn(me, .headColumn)
        let closeSize = .close.measure({}).preferred
        let closeY    = Math.round(.headColumn.position.y + .title.position.vertCenter() - closeSize.y * 0.5)
        .close.arrange({.headColumn.position.right() - closeSize.x, closeY, closeSize.x, closeSize.y})

        let viewport = .clientRect()
        let top      = .headColumn.position.bottom() + PageHeadGap
        .scroll.arrange({0, top, viewport.width, Math.max(0, viewport.height - PageFoot - top)})
        let width  = .headColumn.position.width
        let height = Math.ceil(.column.measure({width, 0}).preferred.y)
        .column.arrange({.headColumn.position.x, 0, width, height})
        .column.applyLayout()
        .scroll.setScrollSize(.scroll.view.position.width, .column.position.bottom() + PageGutter)
        for row in [.privacy, .lock, .suspend, .idle, .resident, .startup]
        {
            row.arrange()
        }
    }
}

impl IWnd for OptionsPage
{
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .arrange()
    }
}
