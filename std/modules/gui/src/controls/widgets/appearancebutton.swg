#global public

using Core, Pixel

// Hosts the standard theme, language, and application-information options in a title bar.
//
// An empty [[Gui.AppearanceButton.language]] follows the user account. A non-empty value is a tag registered through
// [[Gui.registerLanguage]]. The control applies both choices before emitting their signals, so an
// application only has to persist them and refresh state derived from the palette. The About item
// is present when [[Gui.AppearanceButton.sigAboutRequested]] has a callback.
struct AppearanceButton
{
    public
    {
        using button: IconButton     // Embedded icon-button behavior and presentation.

        sigThemeChanged:    SigArray!{func||(*Wnd)}     // Emitted after the user changes the theme.
        sigLanguageChanged: SigArray!{func||(*Wnd)}     // Emitted after the user changes the language.
        sigAboutRequested:  SigArray!{func||(*Wnd)}     // Emitted after the user chooses the About item.

        readonly
        {
            appearanceTheme = AppearanceTheme.Dark     // Theme currently selected by the control.
            language: String     // Registered language tag, or empty to follow the system.
        }
    }

    #[Swag.View]
    updates:             maybe *UpdateNotice
    #[Swag.View]
    commandLens:         maybe *Lens.View     // Where the update commands go, once both are known.
    offersDocumentTheme: bool
    documentTheme:       AppearanceTheme = .System
}

private const AppearanceDarkCommand           = "gui.appearance.theme.dark"
private const AppearanceLightCommand          = "gui.appearance.theme.light"
private const AppearanceSystemCommand         = "gui.appearance.theme.system"
private const AppearanceDocumentCommand       = "gui.appearance.theme.document"
private const AppearanceSystemLanguageCommand = "gui.appearance.language.followSystem"
private const UpdateCheckCommand              = "gui.update.check"
private const UpdateAutomaticCommand          = "gui.update.automatic"
private const UpdateStartupDelay              = 3
private const DocumentThemeValues             = [AppearanceTheme.Dark, .Light, .System, .Document]

private struct AppearanceLanguageCommand
{
    id:  String
    tag: String
}

private var g_AppearanceLanguageCommands: Array!{AppearanceLanguageCommand}

// Routes registered theme and language choices through the same state and command events as
// every application action. The surface owns the AppearanceButton that applies each choice.
internal struct ActionAppearance {}

internal impl IActionUI for ActionAppearance
{
    mtd impl accept(cxt: ActionContext)->bool => appearanceThemeCommandIndex(cxt.id) != Swag.U32.Max or
                                                 cxt.id == UpdateCheckCommand or
                                                 cxt.id == UpdateAutomaticCommand or
                                                 cxt.id == AppearanceSystemLanguageCommand or
                                                 appearanceLanguageForCommand(cxt.id) != null

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let button = assume cast (*SurfaceWnd, cxt.wnd).appearanceButton
        if not button
        {
            return false
        }

        if cxt.id == UpdateCheckCommand or cxt.id == UpdateAutomaticCommand
        {
            evt.updatedFields |= .Name | .Checked
            evt.hidden        = not button.updates
            evt.name          = cxt.id == UpdateCheckCommand ? strings().update_Check : strings().update_Automatic
            evt.checked       = cxt.id == UpdateAutomaticCommand and button.app().checkForUpdates
            return true
        }

        evt.updatedFields |= .Name | .Checked | .RenderingHint
        evt.renderingHint = .ExclusiveGroup

        let themeIndex = appearanceThemeCommandIndex(cxt.id)
        if themeIndex != Swag.U32.Max
        {
            let theme = DocumentThemeValues[themeIndex]
            evt.name    = appearanceThemeName(theme)
            evt.checked = button.appearanceTheme == theme
            switch theme
            {
            case .Dark:     evt.help = strings().appearance_HelpDark
            case .Light:    evt.help = strings().appearance_HelpLight
            case .System:   evt.help = strings().appearance_HelpSystemTheme
            case .Document: evt.help = strings().appearance_HelpDocumentTheme
            }

            return true
        }

        if cxt.id == AppearanceSystemLanguageCommand
        {
            evt.name    = strings().appearance_SystemLanguage
            evt.help    = strings().appearance_HelpSystemLanguage
            evt.checked = button.language.isEmpty()
            return true
        }

        if let choice = appearanceLanguageForCommand(cxt.id)
        {
            evt.name    = findLanguage(choice.tag)?.nativeName.toString() orelse choice.tag.toString()
            evt.help    = Format.toString(strings().appearance_HelpLanguage, evt.name)
            evt.checked = button.language == choice.tag
            return true
        }

        return false
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let button = assume cast (*SurfaceWnd, cxt.wnd).appearanceButton
        if not button
        {
            return false
        }

        if cxt.id == UpdateCheckCommand
        {
            button.updates?.check(quiet: false)
            return true
        }

        if cxt.id == UpdateAutomaticCommand
        {
            button.toggleAutomaticUpdates()
            return true
        }

        let themeIndex = appearanceThemeCommandIndex(cxt.id)
        if themeIndex != Swag.U32.Max
        {
            button.setAppearanceTheme(DocumentThemeValues[themeIndex], notify: true)
            return true
        }

        if cxt.id == AppearanceSystemLanguageCommand
        {
            discard catch button.setAppearanceLanguage("", notify: true)
            return true
        }

        if let choice = appearanceLanguageForCommand(cxt.id)
        {
            discard catch button.setAppearanceLanguage(choice.tag, notify: true)
            return true
        }

        return false
    }
}

impl IWnd for AppearanceButton
{
    mtd impl onDestroyEvent(evt: *DestroyEvent)
    {
        let parent = assume cast (*SurfaceWnd, .parent)
        parent.unregisterCaptionButton(me)
        if parent.appearanceButton == me
        {
            parent.appearanceButton = null
        }

        .button.IWnd.onDestroyEvent(evt)
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        .removeTimer(evt.timer)
        if .app().checkForUpdates
        {
            .updates?.check()
        }
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .toolTip = strings().appearance_ToolTip
        }

        evt.accepted = false
    }
}

impl AppearanceButton
{
    // Creates the standard appearance button in the caption bar of `surface`, before its native caption buttons.
    //
    // Register every supported language before calling this function. With `documentTheme`,
    // the theme choices also include Match Document. The host supplies the document's
    // preference through [[Gui.AppearanceButton.setDocumentTheme]].
    #[Swag.Discardable]
    func create(surface: *Surface, id: maybe WndId = null, documentTheme = false)->*AppearanceButton
    {
        let parent      = assume cast (*SurfaceWnd, surface.wnd)
        with let result = Wnd.create!{AppearanceButton}(parent, null, {}, id)
        {
            .appearanceTheme     = surface.app.appearance
            .offersDocumentTheme = documentTheme
            .button.setIcon(surface.app.theme.icon(.Appearance, surface.app.theme.metrics.wnd_CaptionButtonGlyph))
            .setForm(.RoundedRectangle)
            .focusPolicy = .None
            .toolTip     = strings().appearance_ToolTip
            .sigPressed  += func(button)
            {
                assume cast (*AppearanceButton, button).showAppearanceOptions()
            }
        }

        parent.registerCaptionButton(result)
        if not parent.appearanceActionRegistered
        {
            parent.registerAction!{ActionAppearance}()
            parent.appearanceActionRegistered = true
        }

        parent.appearanceButton = result
        return result
    }

    // Applies `theme` to the application and, when `notify` is true, emits [[Gui.AppearanceButton.sigThemeChanged]].
    //
    // See [[Gui.Application.setAppearance]]: [[Gui.AppearanceTheme.System]] keeps following the
    // operating system while the application runs.
    mtd setAppearanceTheme(theme: AppearanceTheme, notify = false)
    {
        if theme == .Document and not .offersDocumentTheme
        {
            return
        }

        .appearanceTheme = theme
        .app().setAppearance(theme == .Document ? .documentTheme : theme)
        if notify
        {
            .sigThemeChanged.call(me)
        }
    }

    // Updates the theme used when Match Document is selected.
    //
    // Pass Dark or Light for an authored preference, or System when the document has no
    // preference. This leaves the selected appearance and its change signal alone.
    mtd setDocumentTheme(theme: AppearanceTheme)
    {
        Swag.assert(theme != .Document)
        if .documentTheme == theme
        {
            return
        }

        .documentTheme = theme
        if .appearanceTheme == .Document
        {
            .app().setAppearance(theme)
        }
    }

    // Applies the registered language `tag`, or the system language when `tag` is empty.
    //
    // When `notify` is true, emits [[Gui.AppearanceButton.sigLanguageChanged]]. The stored choice
    // changes only after the resources were applied, so a failure leaves it unchanged.
    mtd setAppearanceLanguage(tag: string, notify = false) fail
    {
        let resolved = tag.count ? tag : systemLanguage()
        try .app().setLanguage(resolved)
        .language = tag
        .toolTip  = strings().appearance_ToolTip
        if notify
        {
            .sigLanguageChanged.call(me)
        }
    }

    // Opens the theme, language and application information beside `anchor`.
    //
    // Changes apply as soon as they are chosen, so the open sheet redraws in the new theme or
    // language. A host that keeps this button hidden, and offers the choices from a menu of its
    // own, opens them beside that menu's button.
    mtd showOptions(anchor: *IconButton)
    {
        let sheet = OptionSheet.View.create(anchor, func|button = me|(page) { button.describeAppearance(page) }, owner: me)
        sheet.doModal(anchor, autoDestroy: true)
    }

    private mtd showAppearanceOptions() => .showOptions(me)

    // Gives the program its updates in one call, and returns the notice that carries them out, or
    // null where `steps` says that this build cannot update itself.
    //
    // The options and the lens then hold `Check for Updates` and the startup setting, kept with
    // [[Gui.Application.saveState]]. Unless the user turned it off, a quiet check runs shortly
    // after startup, and the button bears a dot while a version waits.
    //
    // ```swag
    // appearance.enableUpdates(Net.selfUpdate({source: source, application: "myapp", installed: "1.2.0"}))
    // ```
    #[Swag.Discardable]
    mtd enableUpdates(steps: Env.UpdateSteps)->maybe *UpdateNotice
    {
        if not steps.available
        {
            return null
        }

        let notice = UpdateNotice.create(unwrap .parent, steps)
        notice.setMarkTarget(ref me.button)
        .updates = notice
        if let lens = .commandLens
        {
            .addUpdateCommands(lens)
        }

        discard .addTimer(Time.Duration.fromSeconds(UpdateStartupDelay))
        return notice
    }

    private mtd addUpdateCommands(lens: *Lens.View)
        where ends lens.commands
    {
        lens.addCommands(func()->string => strings().lens_Application,
                         [UpdateCheckCommand, UpdateAutomaticCommand],
                         menuSection: 2,
                         inLens: false)
    }

    private mtd toggleAutomaticUpdates()
    {
        .app().checkForUpdates = not .app().checkForUpdates
        catch .app().saveState()
    }

    internal mtd describeAppearance(page: *OptionSheet.Page)
    {
        let texts    = strings()
        let iconSize = themeRowIconSize(.themeMetrics())
        page.addLink(texts.appearance_Theme,
                     appearanceThemeName(.appearanceTheme),
                     func|button = me|(themes)
                     {
                         for theme in DocumentThemeValues where theme != .Document or button.offersDocumentTheme
                         {
                             themes.addChoice(appearanceThemeName(theme), theme == button.appearanceTheme, func|button, theme|() { button.setAppearanceTheme(theme, notify: true) })
                         }
                     },
                     .theme().icon(.Appearance, iconSize))

        let language = .language.isEmpty() ? texts.appearance_SystemLanguage : (findLanguage(.language)?.nativeName.toString() orelse .language.toString())
        page.addLink(texts.appearance_Language,
                     language,
                     func|button = me|(choices)
                     {
                         choices.addChoice(strings().appearance_SystemLanguage, button.language.isEmpty(), func|button|()
                         {
                             discard catch button.setAppearanceLanguage("", notify: true)
                         })

                         for ref one in languages()
                         {
                             let tag = one.tag.toString()
                             choices.addChoice(one.nativeName.toString(), one.tag == button.language, func|button, tag|()
                             {
                                 discard catch button.setAppearanceLanguage(tag, notify: true)
                             })
                         }
                     },
                     .theme().icon(.Information, iconSize))

        if .updates
        {
            page.addAction(texts.update_Check, func|button = me|() { button.updates?.check(quiet: false) }, closesSheet: true)
            page.addChoice(texts.update_Automatic, .app().checkForUpdates, func|button = me|() { button.toggleAutomaticUpdates() })
        }

        if not .sigAboutRequested.isEmpty()
        {
            page.addAction(texts.appearance_About, func|button = me|() { button.sigAboutRequested.call(button) }, closesSheet: true)
        }
    }

    // Adds direct theme choices under a heading, followed by a submenu for the registered languages.
    //
    // The choices use the same commands as the application menu. The menu's owner must belong
    // to the same surface as this appearance button.
    mtd addMenuChoices(menu: *MenuCtrl)
    {
        let texts = strings()
        menu.addLabel(texts.appearance_Theme)
        menu.addItems([AppearanceDarkCommand, AppearanceLightCommand, AppearanceSystemCommand])
        if .offersDocumentTheme
        {
            menu.addItem(AppearanceDocumentCommand)
        }

        let choices = MenuCtrl.createPopup(menu, owner: me)
        choices.addItem(AppearanceSystemLanguageCommand)
        for ref language in languages()
        {
            choices.addItem(appearanceLanguageCommandId(language.tag))
        }

        menu.addPopup(texts.appearance_Language, choices, .theme().icon(.MatchCase, .themeMetrics().menuPopup_IconSize))
    }

    // Offers the theme, language and About box as rows of `lens` and registers menu choices.
    //
    // The lens shows themes and languages as exclusive segments; a query naming a group lists
    // all its choices. The same choices are registered as commands for an optional application
    // menu, where they appear under Theme and Language submenus. Each menu entry reports its
    // current selection and applies it through this button. About remains a lens row when
    // [[Gui.AppearanceButton.sigAboutRequested]] has a callback.
    mtd addToLens(lens: *Lens.View)
        where ends lens.commands
        where ends lens.sources
    {
        .commandLens = lens
        if .updates
        {
            .addUpdateCommands(lens)
        }

        lens.addSource(.None, func|button = me|(results) { button.describeLens(results) })
        lens.addCommands(func()->string => strings().lens_Application,
                         [AppearanceDarkCommand, AppearanceLightCommand, AppearanceSystemCommand],
                         menuGroup: func()->string => strings().appearance_Theme,
                         menuSection: 1,
                         inLens: false)
        if .offersDocumentTheme
        {
            lens.addCommand(func()->string => strings().lens_Application,
                            AppearanceDocumentCommand,
                            menuGroup: func()->string => strings().appearance_Theme,
                            menuSection: 1,
                            inLens: false)
        }

        lens.addCommand(func()->string => strings().lens_Application,
                        AppearanceSystemLanguageCommand,
                        menuGroup: func()->string => strings().appearance_Language,
                        menuSection: 1,
                        inLens: false)
        for ref one in languages()
        {
            lens.addCommand(func()->string => strings().lens_Application,
                            appearanceLanguageCommandId(one.tag),
                            menuGroup: func()->string => strings().appearance_Language,
                            menuSection: 1,
                            inLens: false)
        }
    }

    internal mtd describeLens(results: *Lens.Results)
        where ends me
        where ends results.sections
    {
        let texts = strings()

        var themes: maybe *Lens.Section
        for theme in DocumentThemeValues where theme != .Document or .offersDocumentTheme
        {
            let name = appearanceThemeName(theme)
            if not lensAnswers(results.folded, name, texts.appearance_Theme)
            {
                continue
            }

            if not themes
            {
                themes        = results.addSection(texts.appearance_Theme)
                themes.inline = true
            }

            with let entry = themes.addEntry(name)
            {
                .checked = theme == me.appearanceTheme
                .run     = func|button = me, theme|() { button.setAppearanceTheme(theme, notify: true) }
            }
        }

        var choices: maybe *Lens.Section
        if lensAnswers(results.folded, texts.appearance_SystemLanguage, texts.appearance_Language)
        {
            choices        = results.addSection(texts.appearance_Language)
            choices.inline = true
            with let entry = choices.addEntry(texts.appearance_SystemLanguage)
            {
                .checked = me.language.isEmpty()
                .run     = func|button = me|() { discard catch button.setAppearanceLanguage("", notify: true) }
            }
        }

        for ref one in languages()
        {
            let name = one.nativeName.toString()
            if not lensAnswers(results.folded, name, texts.appearance_Language)
            {
                continue
            }

            if not choices
            {
                choices        = results.addSection(texts.appearance_Language)
                choices.inline = true
            }

            let tag        = one.tag.toString()
            with let entry = choices.addEntry(name)
            {
                .checked = one.tag == me.language
                .run     = func|button = me, tag|() { discard catch button.setAppearanceLanguage(tag, notify: true) }
            }
        }

        if .updates and lensAnswers(results.folded, texts.update_Check, texts.lens_Application)
        {
            with let entry = results.addSection(texts.lens_Application).addEntry(texts.update_Check)
            {
                .run = func|button = me|() { button.updates?.check(quiet: false) }
            }
        }

        if .updates and lensAnswers(results.folded, texts.update_Automatic, texts.lens_Application)
        {
            with let entry = results.addSection(texts.lens_Application).addEntry(texts.update_Automatic)
            {
                .checked = me.app().checkForUpdates
                .run     = func|button = me|() { button.toggleAutomaticUpdates() }
            }
        }

        if not .sigAboutRequested.isEmpty() and lensAnswers(results.folded, texts.appearance_About, texts.lens_Application)
        {
            with let entry = results.addSection(texts.lens_Application).addEntry(texts.appearance_About)
            {
                .glyph = me.theme().icon(.About)
                .run   = func|button = me|() { button.sigAboutRequested.call(button) }
            }
        }
    }
}

// Reports whether `query` answers a row titled `title` or the group `group` it belongs to.
private func lensAnswers(query: Lens.Query, title, group: string)->bool => Lens.match(query, title).matched or Lens.match(query, group).matched

// Names one appearance in the language of the interface.
private func appearanceThemeName(theme: AppearanceTheme)->string
{
    switch #complete theme
    {
    case .Dark:     return strings().appearance_Dark
    case .Light:    return strings().appearance_Light
    case .System:   return strings().appearance_System
    case .Document: return strings().appearance_Document
    }
}

private func appearanceThemeCommandIndex(id: WndId)->u32
{
    switch id
    {
    case AppearanceDarkCommand:     return 0
    case AppearanceLightCommand:    return 1
    case AppearanceSystemCommand:   return 2
    case AppearanceDocumentCommand: return 3
    }

    return Swag.U32.Max
}

private func appearanceLanguageCommandId(tag: string)->WndId
{
    for ref choice in g_AppearanceLanguageCommands where choice.tag == tag
    {
        return choice.id
    }

    var id = Format.toString("gui.appearance.language.%", tag).toLower()
    id.replace('-'_rune, ".")
    g_AppearanceLanguageCommands.add(AppearanceLanguageCommand{#move id, String.from(tag)})
    return g_AppearanceLanguageCommands[g_AppearanceLanguageCommands.count - 1].id
}

private func appearanceLanguageForCommand(id: WndId)->maybe *const AppearanceLanguageCommand
{
    for ref choice in g_AppearanceLanguageCommands where choice.id == id
    {
        return choice
    }

    return null
}
