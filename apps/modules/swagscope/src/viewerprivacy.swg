using Core, Gui, Pixel

// Retains provenance in memory even when the mount disappears or an archive is extracted.
struct ViewerPrivacySource
{
    path:        String
    policy:      File.MountPrivacy
    forget:      bool
    checkFolder: bool
    directory:   bool
}

// Owns the retention policy and cleanup work for one Scope window.
struct ViewerPrivacy
{
    late window:  *ViewerWindow
    sources:      Array!{ViewerPrivacySource}
    scan:         ViewerPrivacyScan
    dirty:        bool
    cleanup:      Viewer.BackgroundOperation
    queue:        Array!{String}
    batch:        Array!{String}
    musicChoices: Array!{MusicChoice}
    folderViews:  Array!{ExplorerFolderState}
    savedPins:    Array!{String}     // The pins that the settings already held when they were read.
}

impl ViewerPrivacy
{
    // Returns the mark of private reading where the pane shows it: under its listing, or on the
    // line of readings of its file.
    mtd lockMark()->maybe *IconButton
    {
        if .window.isExploring() and .window.explorer
        {
            return .window.explorer.lockMark
        }

        return .window.readingLine.lock
    }

    mtd fileStoreMark()->maybe *IconButton
    {
        if .window.isExploring() and .window.explorer
        {
            return .window.explorer.storeMark
        }

        return .window.readingLine.store
    }

    mtd refreshIndicator()
    {
        let window = .window
        if window.readingLine == null or window.readingLine.lock == null
        {
            return
        }

        let listed        = window.isExploring() ? window.explorer : null
        let exploring     = listed != null
        let path          = listed ? listed.listing.path.toString() : window.currentFile.toString()
        let privateMode   = path.count and .policy(path).privateMode and not window.fullScreen
        let fileStoreMode = listed and listed.listing.isFileStore and not window.fullScreen
        let line          = window.readingLine
        let marked        = line.hasProvenanceMark()
        .showMark(unwrap line.lock, privateMode and not exploring, .Lock, appStrings().ui_PrivateVault, window.themeColors().critical)
        .showMark(unwrap line.store, false, .Information, appStrings().explore_FileStoreMode, Color{})
        if let explorer = window.explorer where explorer.lockMark != null
        {
            .showMark(unwrap explorer.lockMark, privateMode and exploring, .Lock, appStrings().ui_PrivateVault, window.themeColors().critical)
            .showMark(unwrap explorer.storeMark, fileStoreMode, .Information, appStrings().explore_FileStoreMode, Color{})
            explorer.layoutFoot()
        }

        if marked != line.hasProvenanceMark()
        {
            window.layoutFileInfo()
        }
    }

    private mtd showMark(mark: *IconButton, shown: bool, glyph: ThemeIcons, hint: string, ink: Color)
    {
        mark.toolTip = hint
        mark.setIcon(.window.theme().icon(glyph, themeRowIconSize(.window.themeMetrics())))
        mark.setIconColor(ink)
        mark.show(shown)
    }

    mtd track(path: string, policy: File.MountPrivacy)
        where ends .sources
    {
        if not path.count
        {
            return
        }

        for ref source in .sources where Path.equals(source.path, path)
        {
            // A vanished mount or an extracted temporary must not erase its provenance.
            if not policy.root.isEmpty() and
               (source.policy.root.isEmpty() or
                source.policy.instance != policy.instance or
                source.policy.channel != policy.channel)
            {
                source.forget = true
                source.policy = policy
            }

            return
        }

        .sources.add({path: path, policy: policy, forget: policy.privateMode})
    }

    mtd track(path: string)
        where ends .sources
    {
        if not path.count
        {
            return
        }

        for ref source in .sources where Path.equals(source.path, path)
        {
            return
        }

        .track(path, File.MountPrivacy.query(path))
    }

    // A worker receives its own copy, including the provenance of nested archive extractions.
    mtd policy(path: string)->File.MountPrivacy
        where ends .sources
    {
        .track(path)
        for ref source in .sources where Path.equals(source.path, path)
        {
            return source.policy
        }

        return {}
    }

    // A closing view can pass on known provenance without resolving an offline path again.
    mtd shareKnownPolicy(path: string, target: *ViewerPrivacy)
        where ends target.sources
    {
        for ref source in .sources where Path.equals(source.path, path)
        {
            target.track(path, source.policy)
            return
        }
    }

    mtd inherit(path, origin: string)
        where ends .sources
    {
        var inherited = .policy(origin)
        .track(path, #move inherited)
    }

    mtd hiddenRecentPath(path: string)->bool => .forgetPrivatePath(path)

    mtd visibleRecentPath(path: string)->bool => .mayPersist(path)

    private mtd forgetPrivatePath(path: string)->bool
    {
        for ref source in .sources where Path.equals(source.path, path)
        {
            return source.forget or source.policy.privateMode
        }

        return false
    }

    // Removes durable bookmarks and blocks the current panels from re-adding this activation.
    private mtd forgetTextBookmarks(path: string)
    {
        for index in reversed(.window.textBookmarkFiles.count) where
            Path.equals(.window.textBookmarkFiles[index].path, path)
        {
            .window.textBookmarkFiles.removeAtOrdered(index)
        }

        for instance in .window.instances
        {
            if instance.view is Viewers.PlainText.Panel as view where Path.equals(view.fileName, path)
            {
                view.bookmarksPersistable = false
            }
        }
    }

    // Reconcile before every persistence boundary as well as while the window is idle.
    // Polling existing publications never reopens the user's files or folders.
    mtd refresh()->bool
    {
        var changed = false
        var refreshed: Array!{File.MountPrivacy}
        for ref source in .sources where not source.policy.root.isEmpty()
        {
            var policy = source.policy
            var found  = false
            for ref current in refreshed where current.channel == policy.channel and current.instance == policy.instance
            {
                policy = deref current
                found  = true
                break
            }

            if not found
            {
                discard policy.refresh()
                refreshed.add(policy)
            }

            if policy.privateMode and not source.policy.privateMode or policy.activation != source.policy.activation or policy.instance != source.policy.instance
            {
                source.forget = true
                changed       = true
            }

            source.policy = policy
        }

        // Every alias and extracted member of the same mount belongs to the activation.
        for ref source in .sources where source.forget
        {
            .forgetTextBookmarks(source.path)
            for ref other in .sources where other.policy.channel == source.policy.channel
            {
                other.forget = true
            }

            .queueCacheClear(source.policy.channel)
        }

        for index in reversed(.window.viewerRecent.count) where .forgetPrivatePath(.window.viewerRecent[index].path)
        {
            .window.viewerRecent.removeAtOrdered(index)
            changed = true
        }

        .window.recentOpened.resize(.window.recent.count)
        for index in reversed(.window.recent.count) where .forgetPrivatePath(.window.recent[index])
        {
            .window.recent.removeAtOrdered(index)
            .window.recentOpened.removeAtOrdered(index)
            changed = true
        }

        for index in reversed(.window.folderHistory.count) where .forgetPrivatePath(.window.folderHistory[index].file)
        {
            .window.folderHistory.removeAtOrdered(index)
        }

        for index in reversed(.window.exploredFolders.count) where .forgetPrivatePath(.window.exploredFolders[index])
        {
            .window.exploredFolders.removeAtOrdered(index)
        }

        for index in reversed(.window.pinnedFolders.count) where .forgetPrivatePath(.window.pinnedFolders[index])
        {
            .window.pinnedFolders.removeAtOrdered(index)
            changed = true
        }

        for index in reversed(.window.folderViews.count) where .forgetPrivatePath(.window.folderViews[index].path)
        {
            var state = .window.folderViews[index]
            state.mode = cast(s32, ExplorerMode.Auto)
            .keepFolderView(ref .folderViews, state)
            .window.folderViews.removeAtOrdered(index)
        }

        for index in reversed(.window.resumePoints.count) where .forgetPrivatePath(.window.resumePoints[index].file)
        {
            .window.resumePoints.removeAtOrdered(index)
        }

        for index in reversed(.window.musicChoices.count) where .forgetPrivatePath(.window.musicChoices[index].path)
        {
            .keepMusicChoice(.window.musicChoices[index])
            .window.musicChoices.removeAtOrdered(index)
        }

        if .forgetPrivatePath(.window.fileDlgState.currentFolder)
        {
            .window.fileDlgState.currentFolder.clear()
        }

        for index in reversed(.window.fileDlgState.recentFolders.count) where .forgetPrivatePath(.window.fileDlgState.recentFolders[index])
        {
            .window.fileDlgState.recentFolders.removeAtOrdered(index)
        }

        for ref source in .sources where source.forget
        {
            if .window.explorer and Path.equals(.window.explorer.listing.path, source.path)
            {
                .window.explorer.privateView = true
            }

            changed       = true
            source.forget = false
        }

        .dirty = .dirty or changed
        return changed
    }

    // Complete all pending cleanup before the window and its worker state are released.
    mtd flush()
    {
        .scan.task.cancel()
        .scan.wait()
        while .cleanup.started or not .queue.isEmpty()
        {
            .cleanup.wait()
            .clearCaches()
        }
    }

    mtd opDrop() { .flush() }

    mtd mayRemember(path: string)->bool
        where ends .sources
    {
        .track(path)
        discard .refresh()
        return not .forgetPrivatePath(path)
    }

    // Private matches remain usable in this window, without becoming serialized preferences.
    mtd selectedMusicId(entry: *const ExplorerEntry)->string
    {
        let transient = musicChoiceId(.musicChoices.toSlice(), entry)
        if transient.count
        {
            return transient
        }

        return musicChoiceId(.window.musicChoices.toSlice(), entry)
    }

    mtd rememberMusicChoice(entry: *const ExplorerEntry, id, origin: string)
    {
        let retain = .mayRemember(origin)
        setMusicChoice(ref .musicChoices, entry, "")
        if retain
        {
            setMusicChoice(ref .window.musicChoices, entry, id)
        }
        else
        {
            setMusicChoice(ref .musicChoices, entry, id)
        }
    }

    // Private locations remain navigable in this window without entering serialized state.
    mtd rememberFolderView(state: ExplorerFolderState, transient = false)
    {
        let primary = .window.workspace?.primary
        if primary and primary != .window
        {
            primary.privacy.rememberFolderView(state, transient)
            return
        }

        let retain = .mayRemember(state.path) and not transient
        let views  = retain ? ref .window.folderViews : ref .folderViews
        let other  = retain ? ref .folderViews : ref .window.folderViews
        for index in reversed(other.count) where other[index].matches(state.path, state.folder)
        {
            other.removeAtOrdered(index)
        }

        var saved = state
        if not retain
        {
            saved.mode = cast(s32, ExplorerMode.Auto)
        }

        .keepFolderView(views, saved)
    }

    private mtd keepFolderView(views: *Array!{ExplorerFolderState}, state: ExplorerFolderState)
    {
        for ref existing in deref views where existing.matches(state.path, state.folder)
        {
            deref existing = state
            return
        }

        if views.count >= 256
        {
            views.removeAtOrdered(0)
        }

        views.add(state)
    }

    mtd folderView(path, folder: string)->maybe *const ExplorerFolderState
    {
        let primary = .window.workspace?.primary
        if primary and primary != .window
        {
            return primary.privacy.folderView(path, folder)
        }

        .track(path)
        discard .refresh()
        return .keptFolderView(path, folder)
    }

    // Returns what is kept in memory for a folder, without asking its drive anything: a drive that
    // does not answer cannot hold the caller.
    mtd const keptFolderView(path: string, folder: string = "")->maybe *const ExplorerFolderState
    {
        let primary = .window.workspace?.primary
        if primary and primary != .window
        {
            return primary.privacy.keptFolderView(path, folder)
        }

        for ref state in .folderViews where state.matches(path, folder)
        {
            return state
        }

        for ref state in .window.folderViews where state.matches(path, folder)
        {
            return state
        }

        return null
    }

    private mtd keepMusicChoice(choice: MusicChoice)
    {
        for ref existing in .musicChoices where existing.path == choice.path
        {
            return
        }

        if .musicChoices.count >= 1000
        {
            .musicChoices.removeAtOrdered(0)
        }

        .musicChoices.add(choice)
    }

    private mtd knows(path: string)->bool
    {
        for ref source in .sources where Path.equals(source.path, path)
        {
            return true
        }

        return not path.count
    }

    // Unresolved saved paths remain in memory, but cannot be persisted until their policy arrives.
    private mtd mayPersist(path: string)->bool => .knows(path) and not .forgetPrivatePath(path)

    // A pin that the settings already hold stays there while its location is checked: writing it
    // again records nothing new, and dropping it would lose the user's choice. A private location
    // leaves the pins as soon as the check ends.
    private mtd mayPersistPin(path: string)->bool
    {
        if .knows(path)
        {
            return not .forgetPrivatePath(path)
        }

        for ref saved in .savedPins where Path.equals(deref saved, path)
        {
            return true
        }

        return false
    }

    private mtd queueSource(path: string)
    {
        if not .knows(path)
        {
            .scan.addPath(path)
        }
    }

    // Loading or saving history never opens its paths, including aliases and disconnected drives.
    mtd sanitize()
    {
        discard .refresh()
        if .scan.started
        {
            return
        }

        .scan.sources.clear()
        for ref path in .window.recent
        {
            .queueSource(deref path)
        }

        for ref entry in .window.viewerRecent
        {
            .queueSource(entry.path)
        }

        for ref entry in .window.folderHistory
        {
            .queueSource(entry.file)
        }

        for ref path in .window.exploredFolders
        {
            .queueSource(deref path)
        }

        for ref path in .window.pinnedFolders
        {
            .queueSource(deref path)
        }

        for ref state in .window.folderViews
        {
            .queueSource(state.path)
        }

        for ref entry in .window.musicChoices
        {
            .queueSource(entry.path)
        }

        for ref point in .window.resumePoints
        {
            .queueSource(point.file)
        }

        .queueSource(.window.fileDlgState.currentFolder)
        for ref path in .window.fileDlgState.recentFolders
        {
            .queueSource(deref path)
        }

        .scan.start(.window)
    }

    mtd finishScan()
    {
        .scan.wait()
        for ref source in .scan.sources where not .knows(source.path)
        {
            .track(source.path, source.policy)
        }

        .scan.sources.clear()
        .dirty = true
        .sanitize()
        .window.captionDocument().refreshViewerRecent()
    }

    // Serialize verified copies; filtering must not erase unresolved entries from the live window.
    mtd serializeState(serializer: *Serialization.Serializer)
    {
        let window = .window
        var recents: Array!{ViewerRecentFile}
        catch serializer.serialize("ViewerWindow.keepViewerRecent", ref window.keepViewerRecent)
        let now = Time.Timestamp.now().ticks
        if not serializer.isReading() and window.keepViewerRecent
        {
            for ref entry in window.viewerRecent where entry.opened <= now and
                                                       now - entry.opened <= ViewerRecentLifetime and
                                                       .mayPersist(entry.path)
            {
                recents.add(entry)
            }
        }

        catch serializer.serialize("ViewerWindow.viewerRecent", ref recents)
        if serializer.isReading()
        {
            window.viewerRecent.clear()
        }

        if serializer.isReading() and window.keepViewerRecent
        {
            for ref entry in recents where entry.opened <= now and
                                           now - entry.opened <= ViewerRecentLifetime and
                                           not entry.path.isEmpty() and
                                           not entry.viewer.isEmpty()
            {
                window.viewerRecent.add(entry)
            }
        }

        var recent  = window.recent
        var opened  = window.recentOpened
        var folders = window.exploredFolders
        var pinned  = window.pinnedFolders
        var history = window.folderHistory
        var views   = window.folderViews
        var music   = window.musicChoices
        var resume  = window.resumePoints
        var textBookmarkFiles = window.textBookmarkFiles
        var dialog  = window.fileDlgState
        var skies   = Viewers.Model.g_ModelMemory.recentSkies
        if not serializer.isReading()
        {
            for index in reversed(skies.count) where not .mayPersist(skies[index])
            {
                skies.removeAtOrdered(index)
            }

            opened.resize(recent.count)
            for index in reversed(recent.count) where not .mayPersist(recent[index])
            {
                recent.removeAtOrdered(index)
                opened.removeAtOrdered(index)
            }

            for index in reversed(folders.count) where not .mayPersist(folders[index])
            {
                folders.removeAtOrdered(index)
            }

            for index in reversed(pinned.count) where not .mayPersistPin(pinned[index])
            {
                pinned.removeAtOrdered(index)
            }

            for index in reversed(history.count) where not .mayPersist(history[index].file)
            {
                history.removeAtOrdered(index)
            }

            for index in reversed(views.count) where not .mayPersist(views[index].path)
            {
                views.removeAtOrdered(index)
            }

            for index in reversed(music.count) where not .mayPersist(music[index].path)
            {
                music.removeAtOrdered(index)
            }

            for index in reversed(resume.count) where not .mayPersist(resume[index].file)
            {
                resume.removeAtOrdered(index)
            }

            while textBookmarkFiles.count > ViewerTextBookmarkFileLimit
            {
                textBookmarkFiles.removeAtOrdered(0)
            }

            for ref record in textBookmarkFiles
            {
                while record.bookmarks.count > ViewerTextBookmarkLimit
                {
                    record.bookmarks.removeAtOrdered(0)
                }

                .track(record.path)
            }

            for index in reversed(textBookmarkFiles.count) where not .mayPersist(textBookmarkFiles[index].path)
            {
                textBookmarkFiles.removeAtOrdered(index)
            }

            if not .mayPersist(dialog.currentFolder)
            {
                dialog.currentFolder.clear()
            }

            for index in reversed(dialog.recentFolders.count) where not .mayPersist(dialog.recentFolders[index])
            {
                dialog.recentFolders.removeAtOrdered(index)
            }
        }

        catch serializer.serialize("ViewerWindow.fileDlgState", ref dialog)
        catch serializer.serialize("ViewerWindow.recent", ref recent)
        catch serializer.serialize("ViewerWindow.recentOpened", ref opened)
        catch serializer.serialize("ViewerWindow.folderHistory", ref history)
        catch serializer.serialize("ViewerWindow.resumePoints", ref resume)
        catch serializer.serialize("ViewerWindow.exploredFolders", ref folders)
        catch serializer.serialize("ViewerWindow.pinnedFolders", ref pinned)
        catch serializer.serialize("ViewerWindow.folderViews", ref views)
        catch serializer.serialize("ViewerWindow.musicChoices", ref music)
        catch serializer.serialize("ViewerWindow.textBookmarkFiles", ref textBookmarkFiles)
        catch serializer.serialize("ViewerWindow.recentSkies", ref skies)
        if serializer.isReading()
        {
            for index in reversed(textBookmarkFiles.count) where
                textBookmarkFiles[index].path.isEmpty() or
                textBookmarkFiles[index].identity.isEmpty() or
                textBookmarkFiles[index].bookmarks.isEmpty()
            {
                textBookmarkFiles.removeAtOrdered(index)
            }

            while textBookmarkFiles.count > ViewerTextBookmarkFileLimit
            {
                textBookmarkFiles.removeAtOrdered(0)
            }

            for ref record in textBookmarkFiles
            {
                while record.bookmarks.count > ViewerTextBookmarkLimit
                {
                    record.bookmarks.removeAtOrdered(0)
                }
            }

            window.fileDlgState      = #move dialog
            window.recent            = #move recent
            window.recentOpened      = #move opened
            window.folderHistory     = #move history
            window.resumePoints      = #move resume
            window.textBookmarkFiles = #move textBookmarkFiles
            window.exploredFolders   = #move folders
            .savedPins               = pinned
            window.pinnedFolders     = #move pinned
            window.folderViews       = #move views
            window.musicChoices      = #move music
            Viewers.Model.g_ModelMemory.recentSkies = #move skies
        }
    }

    private mtd queueCacheClear(channel: string)
    {
        if channel.count and not .queue.contains(channel)
        {
            .queue.add(channel)
        }
    }

    mtd clearCaches()
    {
        if .cleanup.started
        {
            if not .cleanup.isDone()
            {
                return
            }

            .cleanup.wait()
        }

        if .queue.isEmpty()
        {
            return
        }

        .batch = #move .queue
        let privacy = me
        .cleanup.submit(func|privacy|()
        {
            for ref channel in privacy.batch
            {
                catch ThumbnailCache.clearMount(deref channel)
            }

            clearMusicCaches()
        })
    }
}
