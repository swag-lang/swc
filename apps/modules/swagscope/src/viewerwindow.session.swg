using Core, Gui, Pixel

impl ViewerWindow
{
    // Copies bookmarks from every text session before the host discards or persists them.
    internal mtd rememberTextBookmarkSessions()
        where ends .privacy
    {
        for instance in .instances
        {
            if instance.view is Viewers.PlainText.Panel as view
            {
                .rememberTextBookmarks(view)
            }
        }
    }

    private mtd rememberTextBookmarks(view: *Viewers.PlainText.Panel)
    {
        if not view.bookmarksPersistable
        {
            return
        }

        var path = catch Path.absolute(view.fileName)
        {
            return
        }
        Path.normalize(ref path)

        .privacy.track(path)
        .storeTextBookmarkFile(path, view.bookmarkIdentity, view.bookmarks.toSlice())
    }

    internal mtd storeTextBookmarkFile(path: string, identity: string, bookmarks: [..] const Viewers.PlainText.Bookmark)
    {
        if not path.count or not identity.count
        {
            return
        }

        var found = Swag.U64.Max
        for record, index in .textBookmarkFiles where Path.equals(record.path, path)
        {
            found = index
        }

        if not bookmarks.count
        {
            if found != Swag.U64.Max
            {
                .textBookmarkFiles.removeAtOrdered(found)
            }

            return
        }

        var record: ViewerTextBookmarkFile
        record.path     = String.from(path)
        record.identity = String.from(identity)
        let first = bookmarks.count > ViewerTextBookmarkLimit ? bookmarks.count - ViewerTextBookmarkLimit : 0
        for index in first until bookmarks.count
        {
            record.bookmarks.add(bookmarks[index])
        }

        if found != Swag.U64.Max
        {
            .textBookmarkFiles.removeAtOrdered(found)
        }
        else if .textBookmarkFiles.count >= ViewerTextBookmarkFileLimit
        {
            .textBookmarkFiles.removeAtOrdered(0)
        }

        .textBookmarkFiles.add(#move record)
    }

    // Restores by path so changed metadata remains visible as a stale bookmark for the user.
    private mtd restoreTextBookmarks(view: *Viewers.PlainText.Panel)
    {
        var path = catch Path.absolute(view.fileName)
        {
            return
        }
        Path.normalize(ref path)
        if not .privacy.mayRemember(path)
        {
            view.bookmarksPersistable = false
            return
        }

        for record in .textBookmarkFiles where Path.equals(record.path, path)
        {
            view.restoreBookmarks(record.bookmarks.toSlice(), record.identity)
            return
        }
    }

    // Reloads the current path while retaining the active reading session.
    mtd reloadCurrentFile()
    {
        if .currentFile.isEmpty() or
           .hasFileRequest() or
           .activeChoiceIndex >= .instances.count
        {
            return
        }

        let session = ref .instances[.activeChoiceIndex]
        if session.waitingForReading
        {
            // A second save can arrive while the first replacement is still establishing its scroll range.
            .readingState.query = .searchBox.text()
        }
        else
        {
            .readingState.capture(session, .choices[.activeChoiceIndex].key, .searchBox.text())
            .readingState.liveReload = true
        }

        .readingState.captureSearchSettings(me)
        .queueFile(.currentFile, remember: false, preserveReading: true)
    }

    mtd finishReadingRestore(afterPaint = false)
    {
        if not .readingState.restoring or
           .reloading or
           .applyingReadingRestore or
           .activeChoiceIndex >= .instances.count or
           not .pendingFile.isEmpty()
        {
            return
        }

        let session = ref .instances[.activeChoiceIndex]
        if session.view != .currentView or (session.waitingForReading and not afterPaint)
        {
            return
        }

        .applyingReadingRestore = true
        defer .applyingReadingRestore = false
        if .readingState.restore(session, .currentFile)
        {
            .readingState.restoring = false
            session.releaseReadingPresentation()
            .readingCover.hide()
        }
    }

    // Queues `fileName`, giving the window a chance to paint its first frame on startup.
    mtd queueFile(fileName: string,
                  remember = true,
                  preserveReading = false,
                  offerForgetMissing = false,
                  autoplayScene = false,
                  preserveViewerBar = false,
                  keepSequence = false,
                  fileStep = false,
                  restoreResume = false,
                  archiveMember: string = "",
                  recentViewer: string = "",
                  viewerVisit = false,
                  archiveRecord = Swag.U64.Max)
    {
        .hideViewerRecent()
        .hideFolderCard()
        if .nextPicture.path != fileName
        {
            .nextPicture.discardPicture()
        }

        .pendingRecentViewer = recentViewer
        .pendingViewerVisit  = viewerVisit or remember or fileStep or preserveViewerBar
        .pendingLocation     = {}
        .fileRequest         += 1
        .fileRequestedAt     = Time.monotonicTicks()
        if .choiceLoad.started
        {
            .choiceLoad.task.cancel()
        }

        if not keepSequence and not preserveReading
        {
            .explorerFiles.clear()
            .linkedFileSource = null
        }

        .pendingReuseFolder = keepSequence and
                              fileName.count != 0 and
                              not .folderFilesPath.isEmpty() and
                              Path.equals(.folderFilesPath, Path.directoryName(fileName) orelse "")

        .sceneAutoPlay = autoplayScene
        .workspace?.fillVacancy(me, fileName)
        .rememberTextBookmarkSessions()
        .captureResume()
        if .isExploring() and (keepSequence or not preserveReading)
        {
            .explorerTransition = true
        }

        .reloading = preserveReading
        if not preserveReading
        {
            .linkHistory.clear()
            .readingState = {}
        }

        if restoreResume
        {
            let point = archiveMember.count ? .memberResumePoint(archiveMember) :
                        .resumePoint(fileName)
            if point
            {
                .readingState = point.reading
                .reloading    = true
            }
        }

        // A query belongs to the document it was started against. Stop its file stream as soon as
        // another document is requested instead of letting it scan the old file while the new one
        // is being classified.
        .forgetSearch()
        .information.forgetDigest()
        .searchBox.setText("", notify: false)
        .refreshSearchReadout()
        .stopSlide()
        .stillView = null

        if .workspace and me == .workspace.primary and not .smokeRunning
        {
            .workspace.adoptPrimary(fileName.count ? fileName : archiveMember)
        }

        .pendingFile         = fileName
        .pendingMember       = archiveMember
        .pendingMemberRecord = archiveRecord
        .pendingDocumentItem = false
        .pendingFailure.clear()
        .pendingFileStep = fileStep
        .pendingEmpty.clear()
        .pendingViewerChoice     = Swag.U32.Max
        .pendingRemember         = remember
        .pendingForgetMissing    = offerForgetMissing
        .preserveViewerBarOnOpen = preserveViewerBar

        // Normal opens hide the home before the first frame. A recent-row open keeps it in place
        // while the file is checked, so a missing file can prompt without revealing it mid-open.
        if not offerForgetMissing
        {
            .leavePage(.home, .home.painted)
        }

        if .explorer
        {
            .explorer.leave()
            if not .explorerTransition
            {
                .explorer.setShown(false, animated: true)
            }
        }

        .layoutFileInfo()
        .updateLoadingIndicator()
        if .startupTimer or archiveMember.count
        {
            return
        }

        // Start the JPEG classification while the outgoing view is still on screen.
        if .currentView and
           not .choiceLoad.started and
           not .awaitingRetirement and
           not .openingRequest and
           Jpg.matchesFileName(.pendingFile)
        {
            .startFileClassification()
        }
        else
        {
            .startupTimer = .addTimer(1_ms)
        }
    }

    // A member that a play mode brings up starts from its beginning and leaves the bar as it is,
    // like the next file of a folder.
    mtd queueArchiveMember(path: string, record: u64, fileStep: bool, playback = false, autoplayScene = false)
    {
        .queueFile("",
                   remember: false,
                   autoplayScene: autoplayScene,
                   preserveViewerBar: playback,
                   keepSequence: true,
                   fileStep: fileStep,
                   restoreResume: not playback,
                   archiveMember: path,
                   archiveRecord: record)
    }

    mtd finishArchiveMember(fileName: string, reason: string = "")
    {
        if .pendingMember.isEmpty()
        {
            return
        }

        if not fileName.count and not .pendingFileStep and .isExploring()
        {
            .pendingMember.clear()
            .explorerTransition = false
            .explorer?.setStatus(reason)
            .updateLoadingIndicator()
            return
        }

        .pendingFile = fileName.count ? fileName : .pendingMember.toString()
        if not fileName.count
        {
            .pendingFailure = reason.count ? reason : appStrings().ui_OpenStopped
        }

        if not .startupTimer
        {
            .startupTimer = .addTimer(1_ms)
        }
    }

    // An item a document holds without saying its type has nothing to report but its bytes. When no
    // viewer recognizes it, the bytes come before the report on the unknown format.
    private func preferBytes(choices: *Array!{ViewerPluginChoice})
    {
        if choices.isEmpty() or choices[0].source != .Fallback
        {
            return
        }

        for choice, index in deref choices where choice.key == "hex"
        {
            // Removing the element ends the storage `choice` reads.
            var bytes: ViewerPluginChoice = choice
            choices.removeAtOrdered(index)
            choices.insertAt(0, #move bytes)
            return
        }
    }

    private mtd startFileClassification()
    {
        .choiceLoad.start(ref .index,
                          .pendingFile,
                          me,
                          includeNeighbors: not .thumbnailMode and .pendingMember.isEmpty(),
                          reuseFolder: .pendingReuseFolder,
                          request: .fileRequest,
                          iconSize: themeActionIconSize(.themeMetrics()),
                          iconScale: .theme().res.atlasScale)
    }

    // Takes the queued file, empty state, or viewer selection one step further once what it waited for
    // has happened: the first frame, the classification, or the retirement of the viewer before it.
    mtd continueStartup()
    {
        defer .workspace?.finishSceneCaption()
        .stopTimer(ref .startupTimer)
        if not .pendingFile.isEmpty()
        {
            .processQueuedFile()
        }
        else if not .pendingEmpty.isEmpty()
        {
            let message = #move .pendingEmpty
            .showEmpty(message, forExplorer: not .pendingLocation.key.isEmpty())
        }
        else if .pendingViewerChoice != Swag.U32.Max
        {
            .selectViewer(.pendingViewerChoice)
        }
    }

    // Asks a retiring viewer again, now that a task below the window has ended.
    //
    // The event that says so is still on its way to its window, which the answer may destroy, so
    // the question waits for the next turn of the event loop.
    mtd retryRetirement()
        where ends any Application
    {
        if not .awaitingRetirement
        {
            return
        }

        .awaitingRetirement = false
        if not .startupTimer
        {
            .startupTimer = .addTimer(1_ms)
        }
    }

    // Advances one asynchronous file classification and publishes it only after the preceding
    // viewer has retired. Every filesystem probe stays on the worker side of this boundary.
    //
    // Nothing here polls: the classification ends with a task event to this window, and a viewer
    // that is still retiring ends its work with a task event below it.
    private mtd processQueuedFile()
    {
        // The visible outgoing session is already retired. Retire a superseded staged
        // session separately so it cannot replace that presentation or publish its result.
        if .openingRequest
        {
            if not .destroyInstances(preserveVisible: .outgoingView != null)
            {
                .awaitingRetirement = true
                return
            }

            .openingRequest = 0
            .openingFile    = {}
        }

        if .choiceLoad.started
        {
            if not .choiceLoad.isDone()
            {
                return
            }

            if .choiceLoad.request != .fileRequest
            {
                discard .choiceLoad.finish()
                .startFileClassification()
                return
            }

            // A save can temporarily remove the path. Keep the current document and retry.
            if .readingState.liveReload and (not .choiceLoad.result.exists or .choiceLoad.result.isDirectory)
            {
                discard .choiceLoad.finish()
                .pendingFile.clear()
                .reloading = false
                .fileWatch.availability = .Missing
                .fileWatch.hasCandidate = false
                .updateLoadingIndicator()
                return
            }

            .stopSearch()
            .searchMatch = Swag.U64.Max
            .searchQuery.clear()
            if not .destroyInstances(preserveVisible: true)
            {
                .awaitingRetirement = true
                return
            }

            let offerForgetMissing = .pendingForgetMissing
            let requested          = String.from(.pendingFile)
            var classified         = .choiceLoad.finish()
            if .pendingDocumentItem and Path.hasExtension(classified.absoluteFileName, ".bin")
            {
                preferBytes(ref classified.choices)
            }

            .pendingFile.clear()
            if .pendingMember.isEmpty()
            {
                .privacy.track(classified.absoluteFileName, classified.privacy)
            }

            if not classified.exists or .pendingFileStep and classified.isDirectory
            {
                if .pendingFileStep or not .explorerFiles.isEmpty()
                {
                    .showFailedFile(#move classified, appStrings().ui_FailureNotFound)
                    return
                }

                .showEmpty(appStrings().ui_DropTitle)
                if offerForgetMissing
                {
                    .confirmForgetMissingRecent(requested)
                }

                return
            }

            var archive      = not classified.choices.isEmpty() and classified.choices[0].key == "archive"
            let chosenViewer = .preferredFileViewer(classified.absoluteFileName)
            for choice in classified.choices where choice.key == chosenViewer
            {
                archive = chosenViewer == "archive"
            }

            if not .thumbnailMode and (classified.isDirectory or archive)
            {
                .leavePage(.home, .home.painted)
                if archive and .pendingRemember
                {
                    .rememberRecent(classified.absoluteFileName)
                    .rememberFolder(classified.absoluteFileName)
                    if .historyWindow() != me and .privacy.mayRemember(classified.absoluteFileName)
                    {
                        .historyWindow().rememberRecent(classified.absoluteFileName)
                    }
                }

                .pendingRecentViewer.clear()
                .openExplorer(classified.absoluteFileName)
                return
            }

            .openClassifiedFile(#move classified)
            return
        }

        if not .pendingFailure.isEmpty()
        {
            if not .destroyInstances(preserveVisible: true)
            {
                .awaitingRetirement = true
                return
            }

            let failed = ViewerClassifiedFile{absoluteFileName: #move .pendingFile}
            .showFailedFile(failed, .pendingFailure)
            return
        }

        .startFileClassification()
    }

    mtd chooseFile(newTab = false)
    {
        with var options: FileDlgOptions
        {
            .state = ref me.fileDlgState
            .mode  = .SelectFile
            .title = newTab ? appStrings().tab_OpenFile : appStrings().dlg_TitleOpen
            .confirmButtonText = appStrings().dlg_ButtonOpen
            .filters.add({name: appStrings().dlg_AllFiles, extensions: ""})
        }

        let dialog = FileDlg.create(unwrap .surface, options)
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        let path = dialog.selectedPath()
        if newTab and .workspace
        {
            .workspace.openDocument(path, newTab: true)
        }
        else if not (.workspace?.replaceGridDocument(me, path) orelse false)
        {
            .openFile(path)
        }
    }

    // Closes the current file and forgets its reading state, stops the slide show and the change
    // watch, and returns to the empty window or its explorer without choosing a control.
    mtd closeFile(forExplorer = false, rememberExplorer = true)
    {
        .hideViewerRecent()
        .hideFolderCard()
        .sceneAutoPlay = false
        .captureResume()
        .showPointer()
        if .isWorkspaceActive() or .isAncestorOf(.focusedWindow())
        {
            .surface?.clearFocus()
        }

        .explorerTransition = false

        // A second close can arrive while the viewer is retiring, before the folder is visible.
        if .explorer and (.explorer.isLocallyVisible() or (.explorerActive and not .pendingEmpty.isEmpty()))
        {
            if not forExplorer
            {
                .explorerActive = false
            }

            .explorer.leave()
            .explorer.setShown(false, rememberFolder: rememberExplorer and not forExplorer, animated: not forExplorer)
        }

        .pendingLocation = {}
        .fileRequest     += 1
        if .choiceLoad.started
        {
            .choiceLoad.task.cancel()
        }

        .pendingFile.clear()
        .pendingMember.clear()
        .pendingFailure.clear()
        .pendingEmpty.clear()
        .reloading    = false
        .readingState = {}
        .resetFolderReading()
        .stopSlide()
        .stillView = null
        .stopTimer(ref .fileWatchTimer)

        .searchBox.setText("", notify: false)
        .showEmpty(appStrings().ui_DropTitle, forExplorer: forExplorer)
        if not forExplorer and .workspace and .isWorkspacePrimary() and not .workspace.scene()
        {
            .workspace.updateMedia()
        }
    }

    // Returns the window to its empty state with `message`. While a viewer is still retiring or a
    // classification is running, the request is kept in `pendingEmpty` until that work ends.
    mtd showEmpty(message: string, forExplorer = false)
    {
        .sceneAutoPlay           = false
        .explorerTransition      = false
        .pendingViewerChoice     = Swag.U32.Max
        .preserveViewerBarOnOpen = false
        .forgetSearch()
        .information.forgetDigest()
        let retired = .destroyInstances()
        if not retired or (.choiceLoad.started and not .choiceLoad.isDone())
        {
            .pendingEmpty = message
            if not retired
            {
                .awaitingRetirement = true
            }

            return
        }

        if .choiceLoad.started
        {
            discard .choiceLoad.finish()
        }

        .stopLoadingIndicator()

        .home.setMessage(message == appStrings().ui_DropTitle ? "" : message)
        if .explorerActive or .home.retiring or not .cardFolder.isEmpty()
        {
            .leavePage(.home, .home.painted)
        }
        else
        {
            if not .home.isLocallyVisible()
            {
                .enterPage(.home, back: true)
            }

            .home.refresh()
        }

        .currentFile.clear()
        .committedMember.clear()
        .openingRequest = 0
        .openingFile    = {}
        .explorerFiles.clear()
        if not forExplorer
        {
            .linkedFileSource = null
        }

        .folderFilesPath.clear()

        // When navigating into a nested archive the next listing still needs its preview.
        // Explorer releases unused files after it takes ownership of the new path.
        if not forExplorer
        {
            .explorer?.releasePreviews()
        }

        .currentFileSize.clear()
        .choices.clear()
        .activeChoiceIndex = Swag.U32.Max
        .nextPicture.discardPicture()
        .folderFiles.clear()
        .siblings.clear()
        .siblingsDirty = true
        .resetFolderReading()
        .showFileInfo("", "")
        .layoutFileInfo()
        if not .explorerActive
        {
            .closeInformation()
        }

        .updateViewerBar()
        if .explorerActive
        {
            let explorer = unwrap .explorer
            .searchBox.setText(explorer.filter.text(), notify: false)
            explorer.setShown(true, animated: not forExplorer)
            if not explorer.requested.isEmpty()
            {
                .workspace?.updateDocumentPath(me, explorer.sourceArchivePath(explorer.requested))
            }

            if .infoSheet.isLocallyVisible()
            {
                .refreshInformation()
            }
        }

        .refreshTitle()

        .updateSearchAvailability()

        .applyLayout()
        .presentPendingLocation()
    }

    // Cooperatively retires every viewer without waiting on the GUI thread.
    mtd destroyInstances(preserveVisible = false)->bool
        where ends .instances
    {
        if not .retireLocationViewer()
        {
            return false
        }

        if not preserveVisible
        {
            .discardOutgoingViewer()
        }

        for ref instance in .instances
        {
            if not instance.retireView()
            {
                return false
            }
        }

        let keepCurrent = preserveVisible and .currentView != null
        for ref instance in .instances
        {
            if keepCurrent and instance.view == .currentView
            {
                .outgoingView            = instance.view
                .outgoingActions         = instance.actions
                .outgoingInfo            = instance.info
                .outgoingCommands        = instance.commands
                .outgoingSidePanelHost   = instance.sidePanelHost
                .outgoingSidePanelButton = instance.sidePanelButton
                instance.view            = null
                instance.actions         = null
                instance.info            = null
                instance.commands        = null
                instance.sidePanelHost   = null
                instance.sidePanel       = null
                instance.sidePanelButton = null
            }
            else
            {
                instance.destroyWindows()
            }
        }

        .instances.clear()
        if not keepCurrent
        {
            .resetCurrentViewer()
        }

        return true
    }

    // Hides the windows of the viewer the window presents.
    private mtd hideCurrentSession()
    {
        .currentActions?.hide()
        .currentInfo?.hide()
        .currentCommands?.hide()
        .currentView?.hide()
    }

    // Shows what the viewer adds to the line of readings. Lay the line out after it: a tool shown
    // later would stand at its left edge until the next change.
    private mtd showLineTools(shown: bool)
    {
        .currentActions?.show(shown)
        .currentInfo?.show(shown)
    }

    // Makes the windows of `session` the presentation of the window.
    //
    // Showing them is left to the caller: a staged transition keeps them behind the outgoing
    // viewer until it has something to show.
    private mtd adoptSession(session: *ViewerSession)
    {
        .currentView     = session.view
        .currentActions  = session.actions
        .currentInfo     = session.info
        .currentCommands = session.commands
        .setCurrentSidePanel(session.sidePanelHost, session.sidePanelButton)
        .readingCover.show(session.waitingForReading)
        if session.waitingForReading
        {
            .readingCover.bringToFront()
        }
    }

    // Presents `view` alone, without the actions, information, commands, or side panel of a
    // viewer.
    private mtd resetCurrentViewer(view: maybe *Wnd = null)
    {
        .currentView     = view
        .currentActions  = null
        .currentInfo     = null
        .currentCommands = null
        .readingCover.hide()
        .setCurrentSidePanel(null, null)
        .updateViewerBar()
    }

    // Moves the host-owned panel toggle with the viewer it belongs to. The lens names it after
    // its panel and turns it on; the outline uses the left lane while other viewer panels use the
    // right lane.
    private mtd setCurrentSidePanel(panel: maybe *Wnd, button: maybe *IconButton)
    {
        if .currentSidePanelButton
        {
            let left    = .currentSidePanelButton.id == OutlineToggleId
            let oldItem = unwrap .mainSplitter.items[left ? LeftPanelIndex : RightPanelIndex]
            if oldItem.view == .currentSidePanelHost
            {
                oldItem.view.hide()
                oldItem.view = left ? .outlinePanelPlaceholder : .sidePanelPlaceholder
                .mainSplitter.setPaneVisible(left ? LeftPanelIndex : RightPanelIndex, false)
            }
        }

        .currentSidePanelHost?.hide()
        .currentSidePanelButton?.hide()
        .currentSidePanelHost   = panel
        .currentSidePanelButton = button
        .refreshExplorerCaption()
        .updateDocumentInsets()

        if button and button.id == OutlineToggleId
        {
            let visible = button.isChecked and not .fullScreen
            let item    = unwrap .mainSplitter.items[LeftPanelIndex]
            item.view = panel orelse .outlinePanelPlaceholder
            item.view.show(visible)
            .mainSplitter.setPaneVisible(LeftPanelIndex, visible)
            if visible
            {
                .mainSplitter.setPaneSize(LeftPanelIndex, item.size)
            }
        }

        .placeInformation()
        .mainSplitter.applyLayout()
        .layoutFileInfo()
    }

    // A new document starts with no selected action when the previous one owned the keyboard.
    private mtd clearFocusIn(roots: [..] const maybe *Wnd)
    {
        let focus = .focusedWindow()
        if not focus
        {
            return
        }

        for root in roots where root and (root == focus or root.isOwnerOf(focus))
        {
            .surface?.clearFocus()
            return
        }
    }

    // Releases the retired presentation once its replacement is ready to cover it.
    private mtd discardOutgoingViewer()
    {
        if not .outgoingView
        {
            return
        }

        let oldView            = .outgoingView
        let oldActions         = .outgoingActions
        let oldInfo            = .outgoingInfo
        let oldCommands        = .outgoingCommands
        let oldSidePanelHost   = .outgoingSidePanelHost
        let oldSidePanelButton = .outgoingSidePanelButton
        .outgoingView            = null
        .outgoingActions         = null
        .outgoingInfo            = null
        .outgoingCommands        = null
        .outgoingSidePanelHost   = null
        .outgoingSidePanelButton = null
        if .currentView == oldView
        {
            .currentView = null
        }

        if oldCommands and .currentCommands == oldCommands
        {
            .currentCommands = null
        }

        if oldActions and .currentActions == oldActions
        {
            .currentActions = null
        }

        if oldInfo and .currentInfo == oldInfo
        {
            .currentInfo = null
        }

        .clearFocusIn([oldView, oldActions, oldInfo, oldCommands, oldSidePanelHost, oldSidePanelButton])
        if oldSidePanelHost and .currentSidePanelHost == oldSidePanelHost
        {
            .setCurrentSidePanel(null, null)
        }

        oldActions?.destroy()
        oldInfo?.destroy()
        oldCommands?.destroy()
        oldSidePanelButton?.destroy()
        oldSidePanelHost?.destroy()
        oldView.destroy()
    }

    // Swaps presentations only after the incoming progressive viewer has something to show.
    mtd commitViewerTransition(expected: maybe *Wnd = null)
    {
        if not .pendingFile.isEmpty() or
           not .pendingEmpty.isEmpty() or
           (.openingRequest and .openingRequest != .fileRequest) or
           (not .openingRequest and not .outgoingView and not .explorerTransition) or
           .activeChoiceIndex >= .instances.count
        {
            return
        }

        let instance = ref .instances[.activeChoiceIndex]
        if not instance.view or (expected and instance.view != expected)
        {
            return
        }

        if instance.needsLoadingOverlay and instance.needsLoadingOverlay()
        {
            return
        }

        let moveFocus = .openingRequest and .pendingFileStep and .isWorkspaceActive()
        if .openingRequest
        {
            .publishOpenedFile()
        }

        if .outgoingView
        {
            if .outgoingView is Viewers.Picture.Panel as previous
            {
                if instance.view is Viewers.Picture.Panel as incoming
                {
                    incoming.imageView.fadeFromRetiringPicture(previous.imageView)
                }
            }

            .discardOutgoingViewer()
        }

        if .explorerTransition
        {
            let explorer: maybe *Wnd = .explorer
            .clearFocusIn([explorer])
            .explorer?.setShown(false, animated: true)
            .explorerTransition = false
            .refreshExplorerCaption()
        }

        .adoptSession(ref .instances[.activeChoiceIndex])
        .nextPicture.discardPicture()
        if .currentView is Viewers.Picture.Panel and not .thumbnailMode and .committedMember.isEmpty()
        {
            .nextPicture.armedAt = Time.monotonicMicroseconds()
        }
        .restoreOpenedReading()
        .armSlide()
        .currentView!.dockStyle = .Center
        if .currentCommands
        {
            .currentCommands.dockStyle = .None
        }

        // The view of a file that could not be opened has no choice.
        .enterFile(.currentView, .activeChoiceIndex < .choices.count ? .choices[.activeChoiceIndex].key : "")
        if moveFocus and not .focusedWindow()
        {
            .viewerFocusTarget()?.setFocus()
        }

        .showLineTools(true)
        .currentCommands?.show()
        .workspace?.updateMediaViewport(me)
        .updateViewerBar()
        .updateFileInfo(.instances[.activeChoiceIndex].details)
        .updateSearchAvailability()
        .applyLayout()
        .restoreInformation()
        .invalidate()
        .workspace?.refreshComparison()
        .workspace?.registerReadingLinks(me)
        .workspace?.finishSceneCaption()
    }

    // Replaces a viewer that stopped after creation with the application's standard error surface.
    mtd replaceFailedViewer(view: *Wnd, reason: string, diagnostic: maybe *const Viewer.FailureDiagnostic = null)
    {
        if not .acceptsViewerReport(view)
        {
            return
        }

        var message = String.from(reason)
        if message.isEmpty()
        {
            message = appStrings().ui_OpenStopped
        }

        for ref instance, index in .instances where instance.view == view
        {
            var owned: Viewer.FailureDiagnostic = diagnostic ? deref diagnostic : {}
            if not instance.retireView()
            {
                return
            }

            instance.destroyWindows()
            deref instance = {}

            let errorView = ViewerErrorView.fromDiagnostic(.documentPanel, message, ref owned)
            errorView.dockStyle        = .Center
            instance.view              = errorView
            instance.failureReason     = #move message
            instance.failureDiagnostic = #move owned
            errorView.offer(me, cast(u32, index))

            if index != .activeChoiceIndex
            {
                errorView.hide()
                return
            }

            .sceneAutoPlay = false
            if .openingRequest or .outgoingView or .explorerTransition
            {
                .commitViewerTransition(errorView)
                .updateLoadingIndicator()
                return
            }

            .stopLoadingIndicator()
            .resetCurrentViewer(errorView)
            .updateFileInfo("")
            .updateSearchAvailability()
            .applyLayout()
            .invalidate()
            return
        }
    }

    // Retires an active progressive view before creating its replacement. Once retirement was
    // requested, let it finish even if the viewer no longer reports ordinary loading.
    private mtd retireActiveLoadingChoice(alreadyRetiring: bool)->bool
    {
        if .activeChoiceIndex >= .instances.count
        {
            return true
        }

        let instance = ref .instances[.activeChoiceIndex]
        if not instance.view or (not alreadyRetiring and (not instance.isLoading or not instance.isLoading()))
        {
            return true
        }

        if not instance.retireView()
        {
            return false
        }

        instance.destroyWindows()
        deref instance = {}
        .resetCurrentViewer()
        return true
    }

    // Ends the wait presentation at once, whatever its clocks say: the document it announced is gone.
    mtd stopLoadingIndicator()
        where ends any Application
    {
        .stopTimer(ref .loadingTimer)

        .loadingWantedSince = 0
        .hideLoadingOverlay()
    }

    mtd hideLoadingOverlay()
    {
        .loadingShownSince = 0
        .loadingOverlay.conceal()
    }

    // Decides whether the wait deserves its mark right now, and keeps looking while it lasts.
    //
    // The mark appears only once the viewer has kept the window waiting for
    // [[LoadingShowDelayMicroseconds]], and once shown it stays for
    // [[LoadingMinVisibleMicroseconds]] even when the wait ends before that. The poll
    // timer runs for as long as either clock has something left to decide.
    mtd updateLoadingIndicator()
    {
        .commitViewerTransition()
        .finishReadingRestore()
        let waiting = not .pendingFile.isEmpty() or
                      not .pendingEmpty.isEmpty() or
                      (not .pendingMember.isEmpty() and .openingRequest != .fileRequest)
        var loading     = waiting
        var wantOverlay = waiting and (.hasFileRequest() or .currentView != null)
        var progress: Viewer.LoadingProgress
        if not loading and .activeChoiceIndex < .instances.count
        {
            let instance = ref .instances[.activeChoiceIndex]
            loading     = instance.view and instance.isLoading and instance.isLoading()
            wantOverlay = loading and
                          ((instance.needsLoadingOverlay and instance.needsLoadingOverlay()) or
                           (instance.waitingForReading and instance.view == .currentView))
            if wantOverlay and instance.readLoadingProgress
            {
                progress = instance.readLoadingProgress()
            }
        }

        let now = Time.monotonicMicroseconds()
        var lingering: bool
        if wantOverlay
        {
            if not .loadingWantedSince
            {
                .loadingWantedSince = now
            }

            if .loadingShownSince or now - .loadingWantedSince >= LoadingShowDelayMicroseconds
            {
                let arriving = not .loadingShownSince
                if arriving
                {
                    .loadingShownSince = now
                    .loadingOverlay.reveal()
                }

                // One wait keeps one title: publishing the file ends its request before the wait.
                let file = .desiredFile()
                if arriving or file.count or not .pendingEmpty.isEmpty()
                {
                    .loadingOverlay.setFile(file)
                }

                .loadingOverlay.setProgress(progress)

                // The floating parts may give the pane its bar: cover what is left once they are placed.
                .layoutFloatingParts()
                .loadingOverlay.cover(.currentView ? .currentView.position : .documentPanel.clientRect())
                .loadingOverlay.bringToFront()
            }
        }
        else
        {
            .loadingWantedSince = 0
            lingering = .loadingShownSince != 0 and
                        now - .loadingShownSince < LoadingMinVisibleMicroseconds
            if lingering
            {
                // The card stays as it was: other words would read as a second wait.
                .loadingOverlay.cover(.currentView ? .currentView.position : .documentPanel.clientRect())
            }
            else
            {
                .hideLoadingOverlay()
            }
        }

        let watching = loading or lingering or .readingCover.isLocallyVisible()
        if .readingCover.isLocallyVisible()
        {
            .readingCover.invalidate()
        }

        if watching and not .loadingTimer
        {
            .loadingTimer = .addTimer(LoadingPollInterval)
        }
        else if not watching and .loadingTimer
        {
            .stopTimer(ref .loadingTimer)
        }
    }

    // Brings back the session of `index`, created by an earlier visit, without loading it again.
    private mtd showCreatedChoice(index: u32)->bool
    {
        .hideCurrentSession()
        let session = ref .instances[index]
        session.releaseReadingPresentation()
        .adoptSession(session)
        .currentView!.show()
        .showLineTools(true)
        .currentCommands?.show()
        .updateViewerBar()
        .activeChoiceIndex = index
        .updateFileInfo(.instances[index].details)
        .updateSearchAvailability()
        .applyLayout()
        .updateLoadingIndicator()
        .invalidate()
        return true
    }

    // Lays the incoming session under the outgoing one, at its place, so the transition reveals it
    // without a frame where neither shows.
    mtd stageIncoming(next: *ViewerSession)
    {
        let view = unwrap next.view
        view.dockStyle = .None
        if .outgoingView
        {
            view.setPosition(.outgoingView.position, computeLayout: false)
        }
        else if .explorerTransition
        {
            view.setPosition(.explorer!.position, computeLayout: false)
        }

        next.actions?.hide()
        next.info?.hide()
        if next.commands
        {
            next.commands.dockStyle = .None
            if .outgoingCommands
            {
                next.commands.setPosition(.outgoingCommands.position, computeLayout: false)
            }
        }

        if .outgoingView
        {
            .outgoingView.bringToFront()
            .outgoingActions?.bringToFront()
            .outgoingInfo?.bringToFront()
            .outgoingCommands?.bringToFront()
            .outgoingSidePanelHost?.bringToFront()
            .outgoingSidePanelButton?.bringToFront()
        }
        else if .explorerTransition
        {
            .explorer!.bringToFront()
        }
    }

    // Shows the viewer of `choices[index]`, creating its session on first use; a viewer that fails
    // becomes the standard failure surface. Returns false when no view could be shown or the
    // loading viewer could not be retired yet.
    mtd activateChoice(index: u32)->bool
    {
        if index >= .choices.count
        {
            return false
        }

        let pluginIndex = .choices[index].pluginIndex
        if pluginIndex >= .index.plugins.count
        {
            return false
        }

        let alreadyRetiring = .pendingViewerChoice != Swag.U32.Max
        if (index != .activeChoiceIndex or alreadyRetiring) and not .retireActiveLoadingChoice(alreadyRetiring)
        {
            .pendingViewerChoice = index
            .awaitingRetirement  = true
            return false
        }

        if alreadyRetiring
        {
            .pendingViewerChoice = Swag.U32.Max
            .awaitingRetirement  = false
        }

        if .instances[index].view
        {
            return .showCreatedChoice(index)
        }

        var next: ViewerSession
        let plugin   = ref .index.plugins[pluginIndex]
        let splitter = me.mainSplitter
        var services = viewerHostServices()
        services.openRequestedAt = .openingRequest ? .fileRequestedAt : 0
        with var pluginHost: ViewerPluginHost
        {
            .thumbnail       = me.thumbnailMode
            .embedded        = false
            .session         = ref next
            .documentParent  = me.documentPanel
            .sidePanelParent = splitter
            .sideSplitter    = splitter
            .sidePaneIndex   = 2
            .actionParent    = me.readingLine
            .infoParent      = me.readingLine
            .commandParent   = me.viewerBar
            .sourceFileName  = me.openingRequest ? me.openingFile.absoluteFileName.toString() : me.currentFile.toString()
            .pluginIcon      = me.pluginIcon(plugin, themeActionIconSize(me.themeMetrics()))
            .window          = me
            .hostServices    = services
        }

        let host: Viewer.Host = ref pluginHost
        catch next.create(plugin, host) as e
        {
            next.failureReason = Viewer.failureText(e)
            if next.failureReason.isEmpty()
            {
                next.failureReason = appStrings().ui_OpenStopped
            }
        }

        // A rejected or failed viewer keeps its explanation and nothing else: the session becomes
        // the standard error surface.
        if not next.failureReason.isEmpty()
        {
            .sceneAutoPlay = false
            if next.view and next.retire
            {
                discard next.retire()
            }

            next.replaceWithFailure(.documentPanel)
            assume cast(*ViewerErrorView, next.view).offer(me, index)
        }

        if not next.view
        {
            next.destroyWindows()
            return false
        }

        if next.view is Viewers.PlainText.Panel as textView
        {
            .restoreTextBookmarks(textView)
        }

        if next.view is Viewers.Html.Panel as htmlView
        {
            htmlView.fileVersion = .openingRequest ? .openingFile.observed.version : .fileWatch.current.version
        }

        if .reloading and
           .choices[index].key == .readingState.viewer and
           next.failureReason.isEmpty() and
           (.readingState.hasSavedScroll() or (next.view is Viewers.PdfDocument.Panel and .readingState.page != 0))
        {
            next.holdReadingPresentation()
        }

        let stage = .outgoingView != null or .explorerTransition
        if stage
        {
            .stageIncoming(ref next)
        }
        else
        {
            next.view.dockStyle = .Center
            if next.commands
            {
                next.commands.dockStyle = .None
            }

            .hideCurrentSession()
            .adoptSession(ref next)

            // While the file loads, its tools have no place on the line yet.
            .showLineTools(not .openingRequest)
            .updateViewerBar()
        }

        .activeChoiceIndex = index
        .instances[index]  = #move next
        if stage or .openingRequest
        {
            .commitViewerTransition(.instances[index].view)
        }
        else
        {
            .updateFileInfo(.instances[index].details)
            .updateSearchAvailability()
            .applyLayout()
        }

        .updateLoadingIndicator()
        .invalidate()
        return true
    }

    mtd selectViewer(index: u32)
    {
        if index >= .choices.count or .hasFileRequest() or not .pendingEmpty.isEmpty()
        {
            return
        }

        .hideViewerRecent()
        if not .thumbnailMode and .choices[index].key == "archive"
        {
            .rememberFileViewer(index)
            .openExplorer(.currentFile)
            return
        }

        if index == .activeChoiceIndex and .pendingViewerChoice == Swag.U32.Max
        {
            .rememberFileViewer(index)
            return
        }

        .readingState.restoring = false
        .readingCover.hide()
        if .activeChoiceIndex < .instances.count
        {
            .instances[.activeChoiceIndex].releaseReadingPresentation()
        }

        let newSession = index < .instances.count and not .instances[index].view
        if not .activateChoice(index)
        {
            return
        }

        .rememberFileViewer(index)
        if .committedMember.isEmpty() and .instances[index].failureReason.isEmpty()
        {
            .rememberViewerRecent(.currentFile, .choices[index].key)
        }

        if newSession
        {
            .workspace?.registerReadingLinks(me)
        }

        .workspace?.updateMediaViewport(me)
        .workspace?.refreshComparison()
        .workspace?.comparisonSheet?.refresh()
    }

    // Only explicit selector choices belong to this file's session; automatic fallbacks do not.
    private mtd rememberFileViewer(index: u32)
    {
        if index < .choices.count
        {
            .setFileViewer(.currentFile, .choices[0].key, .choices[index].key)
        }
    }

    // Choosing the default removes the exception. No viewer association reaches saved state.
    mtd setFileViewer(file, defaultViewer, viewer: string)
        where ends .fileViewerChoices
    {
        var path = String.from(file)
        Path.normalize(ref path)
        for ref one, entry in .fileViewerChoices where Path.equals(one.file, path)
        {
            if viewer == defaultViewer
            {
                .fileViewerChoices.removeAtOrdered(entry)
            }
            else
            {
                one.viewer = viewer
            }

            return
        }

        if viewer != defaultViewer
        {
            .fileViewerChoices.add(ViewerFileChoice{#move path, viewer})
        }
    }

    mtd const fileViewer(file: string)->string
    {
        var path = String.from(file)
        Path.normalize(ref path)
        for ref one in .fileViewerChoices where Path.equals(one.file, path)
        {
            return one.viewer.toString()
        }

        return ""
    }

    private mtd const preferredFileViewer(file: string)->string
    {
        if not .pendingRecentViewer.isEmpty()
        {
            return .pendingRecentViewer
        }

        if .reloading and .readingState.useSavedViewer and not .readingState.viewer.isEmpty()
        {
            return .readingState.viewer
        }

        let chosen   = .fileViewer(file)
        let observed = .openingRequest ? .openingFile.observed : .fileWatch.current
        if not chosen.count and
           .reloading and
           observed.hasVersion and
           .readingState.matchesHexVersion(observed.version)
        {
            return "hex"
        }

        return chosen
    }

    // A missing or no-longer-applicable session choice leaves the classified default in charge.
    private mtd preferredChoiceIndex()->u32
    {
        let path   = .openingRequest ? .openingFile.absoluteFileName : .currentFile
        let viewer = .preferredFileViewer(path)
        for choice, index in .choices where choice.key == viewer
        {
            return cast(u32, index)
        }

        return 0
    }

    mtd openFile(fileName: string, remember = true, viewerVisit = false)
    {
        if .workspace and .workspace.vacancy != me
        {
            .workspace.openDocument(fileName, remember, viewerVisit: viewerVisit)
        }
        else
        {
            .queueFile(fileName, remember, viewerVisit: viewerVisit)
        }
    }

    // A classified request can still be superseded while its viewer prepares its first frame.
    private mtd openClassifiedFile(classified: #move ViewerClassifiedFile)
    {
        .leavePage(.home, .home.painted)
        .openingRequest = .fileRequest
        .choices        = #move classified.choices
        .openingFile    = #move classified
        .instances.resize(.choices.count)

        let selected = .preferredChoiceIndex()
        if not .pendingRecentViewer.isEmpty() and
           (selected >= .choices.count or .choices[selected].key != .pendingRecentViewer)
        {
            .showFailedFile(#move .openingFile, appStrings().ui_Unsupported)
            return
        }

        if .activateChoice(selected)
        {
            return
        }

        for choice, index in .choices where choice.key == Viewers.PlainText.ViewerKey
        {
            if .activateChoice(cast(u32, index))
            {
                return
            }
        }

        .showFailedFile(#move .openingFile, appStrings().ui_Unsupported)
    }

    private mtd showFailedFile(classified: #move ViewerClassifiedFile, reason: string)
    {
        .openingRequest  = .fileRequest
        .openingFile     = #move classified
        .pendingRemember = false
        .choices.clear()
        .instances.resize(1)
        let session = ref .instances[0]
        session.failureReason = reason
        session.replaceWithFailure(.documentPanel)
        .activeChoiceIndex = 0
        .stageIncoming(session)
        .commitViewerTransition(session.view)
        .updateLoadingIndicator()
    }

    // The path, reading state and history change only when the winning view can be presented.
    private mtd publishOpenedFile()
    {
        var classified = #move .openingFile
        .openingRequest        = 0
        .currentFile           = #move classified.absoluteFileName
        .committedMember       = .pendingMember.toString()
        .committedMemberRecord = .pendingMemberRecord
        .pendingMember.clear()
        .workspace?.updateDocumentPath(me, .currentFile)
        .currentFileSize = #move classified.fileSize
        if not .thumbnailMode
        {
            .contentsProbe.request(.currentFile, me)
        }

        .fileWatch.reset(#move classified.observed)
        if not .fileWatchTimer and .committedMember.isEmpty()
        {
            .fileWatchTimer = .addTimer(250_ms)
        }

        if not .pendingReuseFolder
        {
            .folderFiles     = #move classified.folderFiles
            .folderFilesPath = Path.directoryName(.currentFile) orelse ""
        }

        .forgetLensFile()
        .siblingsDirty = true
        .rebuildSiblings()
        .trackFolderReading(.playMode)
        if .pendingViewerVisit and
           .committedMember.isEmpty() and
           .activeChoiceIndex < .choices.count and
           .instances[.activeChoiceIndex].failureReason.isEmpty()
        {
            .rememberViewerRecent(.currentFile, .choices[.activeChoiceIndex].key)
        }

        .pendingRecentViewer.clear()
        if .pendingRemember
        {
            .rememberRecent(.currentFile)
            .rememberFolder(.currentFile)
            if .workspace and not .isWorkspacePrimary() and .privacy.mayRemember(.currentFile)
            {
                .workspace.primary.rememberRecent(.currentFile)
                .workspace.primary.rememberFolder(.currentFile)
            }
        }

        .revealCommittedFile()
        .pendingFailure.clear()
    }

    private mtd restoreOpenedReading()
    {
        if not .reloading
        {
            return
        }

        if .activeChoiceIndex < .choices.count and .choices[.activeChoiceIndex].key == .readingState.viewer
        {
            .readingState.applySettings(ref .instances[.activeChoiceIndex], .currentFile)
            .readingState.restoreSearch(me)
        }

        .reloading = false
    }

    mtd acceptsViewerReport(view: *Wnd)->bool
    {
        if not .pendingEmpty.isEmpty() or (.hasFileRequest() and .openingRequest != .fileRequest)
        {
            return false
        }

        for instance in .instances where instance.view == view
        {
            return true
        }

        return false
    }
}
