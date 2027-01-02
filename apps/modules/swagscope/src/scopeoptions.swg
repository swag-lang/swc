#global internal

using Core, Gui

// The general section of Scope's one options page. Saved credentials stay out of the property grid;
// empty replacement fields leave the user's current credentials untouched.
struct ScopeMediaOptions
{
    #[Properties.Name("Online Movie Posters and Details"), Properties.Description("TMDB first, then Apple and Wikipedia.")]
    onlineMovies: bool

    using movieDetection: Viewers.Film.MovieDetectionSettings

    #[Properties.Name("Online Music Covers and Details"), Properties.Description("MusicBrainz and Cover Art Archive need no API key.")]
    onlineMusic: bool

    #[Properties.Name("Configured TMDB Credentials"), Properties.Description("Credential values are never shown. Enter a replacement below, or leave the fields empty to keep the current credentials."), Properties.ReadOnly(), Properties.EditSize(260)]
    tmdbCredentialStatus: String

    #[Properties.Name("Replace TMDB Read Access Token"), Properties.Description("Saved credentials are not shown. Enter a replacement, or leave empty to keep the current value."), Properties.EditSize(420)]
    tmdbToken: String

    #[Properties.Name("Replace TMDB API Key"), Properties.Description("Saved credentials are not shown. Enter a replacement, or leave empty to keep the current value."), Properties.EditSize(420)]
    tmdbKey: String

    #[Properties.Name("Remove Saved TMDB Credentials"), Properties.Description("Remove the local token and key when this page closes.")]
    clearTMDB: bool
}

impl ViewerWindow
{
    mtd applyOnlineMedia(movies, music: bool)
    {
        let owner = .workspace?.primary orelse me
        owner.onlineMovies = movies
        owner.onlineMusic  = music
        owner.explorer?.refreshMediaOptions()
        owner.home.refresh()
        if let scene = .workspace?.scene()
        {
            for view in scene.views where view.document and view.document != owner
            {
                view.document.onlineMovies = movies
                view.document.onlineMusic  = music
                view.document.explorer?.refreshMediaOptions()
                view.document.home.refresh()
            }
        }
    }

    // Lists hidden files and folders, or leaves them out, in every Explorer of the window.
    mtd applyHiddenItems(show: bool)
    {
        let owner = .workspace?.primary orelse me
        owner.showHiddenItems = show
        owner.explorer?.refreshHiddenItems()
        if let scene = .workspace?.scene()
        {
            for view in scene.views where view.document and view.document != owner
            {
                view.document.showHiddenItems = show
                view.document.explorer?.refreshHiddenItems()
            }
        }
    }

    // Returns the plugin of the viewer shown, when it has options of its own.
    mtd activeViewOptions()->struct {plugin: maybe *Viewer.Plugin, view: maybe *Wnd}
    {
        if .currentView == null or .activeChoiceIndex >= .choices.count
        {
            return {null, null}
        }

        let plugin = ref .index.plugins[.choices[.activeChoiceIndex].pluginIndex]
        if not plugin.viewOptions
        {
            return {null, null}
        }

        return {plugin, .currentView}
    }

    // Creates the searchable general and viewer-owned settings page for the supplied draft.
    //
    // The options of the viewer shown come first, so that a viewer which opens the page lands on them.
    mtd createGeneralOptionsDialog(media: *ScopeMediaOptions)->*Dialog
    {
        let dialog = Dialog.create(unwrap .surface, 900, 700, title: appStrings().ui_GeneralOptionsTitle, flags: .Resizable)
        dialog.addButton(Gui.strings().dlg_Cancel, Dialog.BtnCancel)
        dialog.addButton(appStrings().ui_SaveOptions, Dialog.BtnOk, true)
        let shortcuts = PushButton.create(dialog, Gui.strings().shortcuts_Open, form: .Flat)
        shortcuts.fitWidthToLabel(.themeMetrics().btnPush_Width)
        let lens = .lens
        shortcuts.sigPressed += func|dialog, lens|(_) { lens.showKeyboardShortcuts(dialog.surface) }
        dialog.setLeadingControl(shortcuts)

        with let grid = PropertiesCtrl.create(dialog.createContentView(), flags: .SectionNavigation | .SearchBar)
        {
            .dockStyle = .Center
        }

        // The page starts with its groups folded, then opens them as they were left: the window
        // that saves the settings remembers each one the reader opens or folds, whether the
        // options are then saved or not.
        let owner = .workspace?.primary orelse me
        grid.properties.groupsStartFolded = true
        grid.properties.setGroupStates(owner.optionGroups)
        grid.properties.sigExpandedChanged += func|owner|(prop) { owner.optionGroups = prop.groupStates() }

        // The rows are laid out once, after the last section and at their final width.
        grid.beginBuild()
        let active = .activeViewOptions()
        if active.plugin and active.plugin.viewOptions
        {
            let section = active.plugin.viewOptions(unwrap active.view, grid)
            if section.count
            {
                grid.setSectionIcon(section, .pluginIcon(active.plugin))
            }
        }

        grid.addStruct(deref media, appStrings().explore_MediaOptions)
        for ref plugin in .index.plugins where plugin.options
        {
            plugin.options(grid, plugin.displayName())
        }

        grid.setSectionIcon(appStrings().explore_MediaOptions, .theme().icon(.Settings, themeRowIconSize(.themeMetrics())))
        for ref plugin in .index.plugins where plugin.options
        {
            grid.setSectionIcon(plugin.displayName(), .pluginIcon(plugin))
        }

        // The sections of a viewer's settings are named by the structure it edits, the renderer's
        // for a 3D scene: Scope draws them, so that the structure stays free of any glyph.
        const Sections: [?] string      = ["Camera", "Environment", "Lighting", "Image", "Performance", "Overlay"]
        const Glyphs:   [?] ViewerIcons = [.SceneCamera, .SceneEnvironment, .SceneLighting, .Image, .ScenePerformance, .SceneOverlay]
        for name, index in Sections
        {
            grid.setSectionIcon(name, .scopeIcon(Glyphs[index], themeRowIconSize(.themeMetrics())))
        }

        // Leave the wider column to the settings and their descriptions.
        dialog.applyLayout()
        grid.splitter.setPaneSize(0, grid.splitter.clientRect().width / 3)
        grid.endBuild()
        return dialog
    }

    // The general section and every viewer-owned settings section share one searchable page.
    mtd showGeneralOptions()
    {
        let hasToken = not tmdbStoredCredential("tmdb.token").isEmpty() or
                       not Env.variable("SWAG_SCOPE_TMDB_TOKEN").isEmpty()
        let hasKey = not tmdbStoredCredential("tmdb.key").isEmpty() or
                     not Env.variable("SWAG_SCOPE_TMDB_KEY").isEmpty()
        var status = appStrings().ui_TMDBNoneConfigured
        if hasToken and hasKey
        {
            status = appStrings().ui_TMDBBothConfigured
        }
        else if hasToken
        {
            status = appStrings().ui_TMDBTokenConfigured
        }
        else if hasKey
        {
            status = appStrings().ui_TMDBKeyConfigured
        }

        var media = ScopeMediaOptions{onlineMovies: .onlineMovies, onlineMusic: .onlineMusic,
                                      movieDetection: Viewers.Film.g_MovieDetectionSettings,
                                      tmdbCredentialStatus: status}
        let oldMarkdown = Viewers.MarkdownText.g_ViewerSettings
        let oldMidi     = Viewers.Midi.g_ViewerSettings
        let oldSubtitle = Viewers.Film.g_SubtitleSettings
        let oldRenderer = Viewers.Model.g_RendererDefaults.options
        let active      = .activeViewOptions()
        var saved       = false
        defer
        {
            if not saved
            {
                Viewers.MarkdownText.g_ViewerSettings    = oldMarkdown
                Viewers.Midi.g_ViewerSettings            = oldMidi
                Viewers.Film.g_SubtitleSettings          = oldSubtitle
                Viewers.Model.g_RendererDefaults.options = oldRenderer
            }

            if active.plugin and active.plugin.endViewOptions
            {
                active.plugin.endViewOptions(unwrap active.view, saved)
            }
        }

        let dialog = .createGeneralOptionsDialog(ref media)

        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        catch media.movieDetection.validate()
        {
            MessageDlg.error(unwrap .surface, appStrings().ui_InvalidMoviePattern)
            return
        }

        let token = Latin1.trim(media.tmdbToken.toString())
        let key   = Latin1.trim(media.tmdbKey.toString())
        if not media.clearTMDB and token.count and not validTMDBToken(token)
        {
            MessageDlg.error(unwrap .surface, appStrings().ui_InvalidTMDBToken)
            return
        }

        if not media.clearTMDB and key.count and not validTMDBKey(key)
        {
            MessageDlg.error(unwrap .surface, appStrings().ui_InvalidTMDBKey)
            return
        }

        catch
        {
            try saveTMDBCredentials(tmdbSettingsDirectory(), token, key, media.clearTMDB)
        } as e
        {
            MessageDlg.error(unwrap .surface, appStrings().ui_SaveMediaOptionsFailed, e)
            return
        }

        Viewers.Film.g_MovieDetectionSettings = media.movieDetection
        Viewers.Film.g_MovieDetectionSettings.sanitize()
        Viewers.MarkdownText.g_ViewerSettings.sanitize()
        Viewers.Midi.g_ViewerSettings.sanitize()
        .applyOnlineMedia(media.onlineMovies, media.onlineMusic)
        catch .saveState()
        saved = true
    }
}
