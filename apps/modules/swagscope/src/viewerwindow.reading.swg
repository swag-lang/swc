impl ViewerWindow
{
    // Returns the progress rendering and shuffle choice to their neutral state.
    private mtd resetFolderReading()
    {
        .folderReadingMode = .Once
        .folderReadingFolder.clear()
        .folderReadingFiles.clear()
    }

    // Starts or advances one folder round, resetting it when its mode or folder changes.
    private mtd trackFolderReading(mode: Viewer.PlayMode)
    {
        if (mode != .Folder and mode != .Shuffle) or .currentFile.isEmpty()
        {
            return
        }

        // A member of a container is known by its own name, not by its temporary file.
        let file   = .logicalFile()
        let folder = Path.directoryName(file) orelse ""
        if .folderReadingMode != mode or Utf8.compare(.folderReadingFolder.toSlice(), folder, .Latin1NoCase) != 0
        {
            .folderReadingMode   = mode
            .folderReadingFolder = folder
            .folderReadingFiles.clear()
        }

        if not .folderReadingFiles.contains(file)
        {
            .folderReadingFiles.add(file)
        }
    }

    // Queues the file that follows the current one in `mode` among those its viewer opens, and
    // reports whether there was one to queue.
    //
    // A file that a play mode brings up is not one the reader chose, so it joins neither the
    // recent list nor the folder history.
    mtd continueFile(mode: Viewer.PlayMode, autoplayScene = false)->bool
    {
        if .currentFile.isEmpty()
        {
            return false
        }

        .trackFolderReading(mode)
        let member = not .committedMember.isEmpty()
        var sequence: FileSequence
        var ordinals: Array!{u64}     // Where each file stands in the container that lists it.
        var files:    Array!{String}
        if member
        {
            sequence = .memberSequence()
            if sequence.displayed == Swag.U64.Max or .activeChoiceIndex >= .choices.count
            {
                return false
            }

            let pluginIndex = .choices[.activeChoiceIndex].pluginIndex
            for file, index in sequence.files where index == sequence.displayed or
                                                    .index.offersViewer(deref file, pluginIndex, probe: false)
            {
                files.add(deref file)
                ordinals.add(index)
            }
        }
        else
        {
            files = .kindSiblings()
        }

        if autoplayScene and .workspace
        {
            for index in reversed(files.count) where .workspace.isOpenInAnotherView(me, files[index])
            {
                files.removeAtOrdered(index)
                if member
                {
                    ordinals.removeAtOrdered(index)
                }
            }
        }

        if files.count <= 1
        {
            return false
        }

        var current = Swag.U64.Max
        for index in files.count where member ? ordinals[index] == sequence.displayed : files[index] == .currentFile
        {
            current = index
            break
        }

        var next: u64
        switch #complete mode
        {
        case .Once, .Repeat:
            return false

        case .Folder:
            next = ((current == Swag.U64.Max ? 0 : current) + 1) % files.count
            if next == 0
            {
                .folderReadingFiles.clear()
            }

        case .Shuffle:
            next = .pickShuffled(files.toSlice(), current)
        }

        if member
        {
            .openStep(sequence, ordinals[next], playback: true, autoplayScene: autoplayScene)
            return true
        }

        .queueFile(files[next], remember: false, autoplayScene: autoplayScene, preserveViewerBar: true)
        return true
    }

    // Picks the index of a file the shuffle has not yet read in this folder, starting a new round
    // once every file has had its turn.
    //
    // The file that has just ended is the one that must not come straight back, so a new round
    // starts with it already taken. The round is not persisted: a shuffle is a walk through a
    // folder, not a property of it.
    mtd pickShuffled(files: [..] const String, current: u64)->u64
        where ends .folderReadingFiles
    {
        .trackFolderReading(.Shuffle)

        var candidates: Array!{u64}
        for one, index in files where not .folderReadingFiles.contains(deref one)
        {
            candidates.add(index)
        }

        if candidates.isEmpty()
        {
            .folderReadingFiles.clear()
            .folderReadingFiles.add(.logicalFile())
            for index in files.count where index != current
            {
                candidates.add(index)
            }
        }

        return candidates[Random.shared().nextU64(0, candidates.count)]
    }

    // Answers a viewer that has finished presenting its file with what the play mode calls for.
    //
    // Only the current view has a say: one on its way out reports the end of a file the window
    // has already left. A folder mode brings up the file that follows and tells the viewer to
    // stay as it is; a file alone of its kind in its folder is the whole playlist, so those modes
    // have it presented again.
    mtd continueAfter(view: *Wnd)->Viewer.Continuation
    {
        if view != .currentView
        {
            return .Stop
        }

        // A window that is being closed still holds its viewer until the retirement ends. The
        // end of that viewer must not bring up another file in a window the workspace is
        // discarding: the queued file would load into a document that is about to be destroyed.
        if .awaitingRetirement or
           .hasFileRequest() or
           not .pendingEmpty.isEmpty() or
           (.workspace?.isRetiring(me) orelse false)
        {
            return .Stop
        }

        switch #complete .playMode
        {
        case .Once:
            return .Stop

        case .Repeat:
            return .Replay

        case .Folder, .Shuffle:
            let autoplay = (view is Viewers.Film.Panel or view is Viewers.Sound.Panel) and
                           (.workspace?.hasSceneTransport() orelse false)
            return .continueFile(.playMode, autoplayScene: autoplay) ? .Next : .Replay
        }
    }

    // Starts the slideshow pace for a view showing content with no end of its own.
    //
    // A progressive viewer may report before the window has committed to it; the commit then
    // starts the count, so the order of the two does not matter.
    mtd showStill(view: *Wnd)
        where .stillView keeps view
    {
        if .acceptsViewerReport(view)
        {
            .stillView = view
            .armSlide()
        }
    }

    // Counts the slideshow pace down for a still picture while a folder mode is on, and stops
    // counting otherwise.
    mtd armSlide()
    {
        .stopSlide()
        if .sceneSlidesPaused or not .stillView or .stillView != .currentView
        {
            return
        }

        if let scene = .workspace?.sceneForDocument(me) where scene != .workspace!.scene()
        {
            return
        }

        if .playMode != .Folder and .playMode != .Shuffle
        {
            return
        }

        .slideTimer = .addTimer(Time.Duration.fromSeconds(.slideSeconds))
    }

    mtd stopSlide()
        where ends any Application
        where ends any Timer
    {
        if not .slideTimer
        {
            return
        }

        .stopTimer(ref .slideTimer)
    }

    // Moves the slideshow on once its pace has elapsed on the picture that started it.
    mtd continueSlide()
    {
        if not .stillView or .stillView != .currentView
        {
            return
        }

        discard .continueFile(.playMode)
    }

    mtd setPlayMode(mode: Viewer.PlayMode, save = true)
    {
        if .playMode == mode
        {
            if save and .sceneSlidesPaused
            {
                .sceneSlidesPaused = false
                .armSlide()
            }

            return
        }

        .resetFolderReading()
        .playMode = mode
        if save
        {
            .sceneSlidesPaused = false
        }

        .trackFolderReading(mode)
        .layoutViewerBar()
        .armSlide()
        if save
        {
            .workspace?.updateMedia()
            catch .saveState()
        }
    }

    mtd setPicturePlaying(playing: bool, restart = false)
        where ends any Application
        where ends any Timer
    {
        .sceneSlidesPaused = not playing
        if .currentView is Viewers.Picture.Panel as picture where picture.imageView.movie.isAnimated()
        {
            if restart
            {
                picture.imageView.setFrameIndex(0)
            }

            picture.imageView.setPaused(not playing)
        }

        if playing
        {
            if not .slideTimer
            {
                .armSlide()
            }
        }
        else
        {
            .stopSlide()
        }
    }

    mtd setSlideSeconds(seconds: f32)
    {
        .slideSeconds = Math.clamp(seconds, Viewer.SlideMinSeconds, Viewer.SlideMaxSeconds)
        .armSlide()
        catch .saveState()
    }
}
