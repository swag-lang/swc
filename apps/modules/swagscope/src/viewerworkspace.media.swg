#global internal

using Core, Gui, Pixel, Audio

enum SceneTimeMode { Absolute, Relative, Leader }
enum SceneEndMode { Shortest, Independent, LoopLeader }

enum ScenePlaybackKind { None, Film, Sound, Picture }

private func isTimedMedia(kind: ScenePlaybackKind)->bool => kind == .Film or kind == .Sound

struct SceneLinks
{
    time:     bool         = true
    playback: bool         = true
    framing:  bool         = true
    scroll:   bool
    explorer: bool
    mode:     SceneTimeMode
    end:      SceneEndMode = .Independent
    leader:   u64          = Swag.U64.Max
    solo:     u64          = Swag.U64.Max
}

struct ScenePlayer
{
    film:  maybe *Viewers.Film.Panel
    sound: maybe *Viewers.Sound.Panel
}

impl ScenePlayer
{
    func from(document: maybe *ViewerWindow)->ScenePlayer
    {
        switch document?.currentView
        {
        case Viewers.Film.Panel as film:   return film.retireRequested ? ScenePlayer{} : ScenePlayer{film: film}
        case Viewers.Sound.Panel as sound: return {sound: sound}
        default: return {}
        }
    }

    mtd ready()->bool
    {
        if .film
        {
            return .film.hasFrame
        }

        return .sound != null and .sound.duration > 0
    }

    mtd seconds()->f64
    {
        if .film
        {
            return .film.currentSeconds()
        }

        return .sound ? cast(f64, .sound.playbackPosition()) : 0
    }

    mtd duration()->f64
    {
        if .film
        {
            return .film.video.durationInSeconds()
        }

        return .sound ? cast(f64, .sound.duration) : 0
    }

    mtd rate()->f64
    {
        if .film
        {
            return .film.playbackRate
        }

        return .sound ? .sound.playbackRate : 1
    }

    mtd isPlaying()->bool => (.film?.playing orelse false) or (.sound?.playing orelse false)

    mtd setPlaying(playing: bool)
    {
        if not .ready() or .isPlaying() == playing
        {
            return
        }

        if .film
        {
            .film.togglePlayback()
        }
        else
        {
            .sound!.togglePlayback()
        }
    }

    mtd stop()
        where ends any Voice
    {
        if .film
        {
            .film.stopPlayback()
        }
        else
        {
            .sound?.stopPlayback()
        }
    }

    mtd seek(seconds: f64)
        where ends any Sound.Panel.backHistory
    {
        if .film
        {
            .film.seekSeconds(seconds)
        }
        else
        {
            .sound?.seekSeconds(cast(f32, seconds))
        }
    }

    mtd setRate(rate: f64)
    {
        if .film
        {
            .film.setPlaybackRate(rate)
        }
        else
        {
            .sound?.setPlaybackRate(rate)
        }
    }

    mtd setSilent(silent: bool)
        where ends any Sound.Panel.backHistory
    {
        if .film
        {
            .film.setSceneSilent(silent)
        }
        else
        {
            .sound?.setSceneSilent(silent)
        }
    }
}

impl ViewerWorkspace
{
    mtd isMediaScene()->bool
    {
        let scene = .scene()
        if not scene or scene.views.count < 2
        {
            return false
        }

        return .allMedia(scene)
    }

    mtd allMedia(scene: *const ViewerScene)->bool
    {
        for view in scene.views where not isTimedMedia(.scenePlaybackKind(view))
        {
            return false
        }

        return true
    }

    mtd hasSceneTransport()->bool
    {
        let scene = .scene()
        if not scene or scene.views.count < 2
        {
            return false
        }

        for view in scene.views where .isScenePlaybackView(view)
        {
            return true
        }

        return false
    }

    private mtd isScenePlaybackView(view: *const SceneView)->bool => .scenePlaybackKind(view) != .None

    private mtd scenePlaybackKind(view: *const SceneView)->ScenePlaybackKind
    {
        let document = view.document
        if document and
           document.pendingFile.isEmpty() and
           (document.isExploring() or document.home.isLocallyVisible())
        {
            return .None
        }

        if document and
           document.currentView and
           document.pendingFile.isEmpty() and
           not document.outgoingView
        {
            switch document.currentView
            {
            case Viewers.Film.Panel:    return .Film
            case Viewers.Sound.Panel:   return .Sound
            case Viewers.Picture.Panel: return .Picture
            default: return .None
            }
        }

        if view.readState and not document and not view.reading.viewer.isEmpty()
        {
            return playbackKindForPlugin(view.reading.viewer)
        }

        let name:  string = document and not document.pendingFile.isEmpty() ? document.pendingFile : view.path
        var index: u64
        if .primary.index.namePlugin(name, ref index)
        {
            return playbackKindForPlugin(.primary.index.plugins[index].key)
        }

        return .None
    }

    private func playbackKindForPlugin(key: string)->ScenePlaybackKind
    {
        switch key
        {
        case "video": return .Film
        case "sound": return .Sound
        case "image": return .Picture
        default:      return .None
        }
    }

    mtd usesLinkedTransport(scene: *const ViewerScene)->bool =>
        .usesSharedEnd(scene) or (.comparisonVisible() and scene.linked and scene.links.playback and .isMediaScene())

    private mtd usesSharedEnd(scene: *const ViewerScene)->bool =>
        .isMediaScene() and
        .effectiveEndMode(scene) != .Independent

    mtd effectiveEndMode(scene: *const ViewerScene)->SceneEndMode =>
        scene.linked and scene.links.playback ? scene.links.end : .Independent

    mtd scenePlayer()->ScenePlayer => ScenePlayer.from(.activeDocument())

    mtd mediaLeader(scene: *const ViewerScene)->u64 =>
        scene.links.mode == .Leader and scene.links.leader < scene.views.count ? scene.links.leader : scene.active

    mtd audibleIndex(scene: *const ViewerScene)->u64
    {
        if scene.links.solo < scene.views.count
        {
            return scene.links.solo
        }

        if isTimedMedia(.scenePlaybackKind(ref scene.views[scene.active]))
        {
            return scene.active
        }

        for view, index in scene.views where isTimedMedia(.scenePlaybackKind(view))
        {
            return index
        }

        return scene.active
    }

    mtd updateMediaViewport(document: *ViewerWindow)
    {
        let scene = .scene()
        if not scene or scene.viewIndex(document) == Swag.U64.Max
        {
            return
        }

        let player = ScenePlayer.from(document)
        defer .resumeQueuedPlayback(document)
        let workspace = me
        if player.sound
        {
            player.sound.sceneManaged = .usesSharedEnd(scene)
            let audible = scene.views[.audibleIndex(scene)].document
            player.sound.setSceneSilent(scene.views.count > 1 and document != audible)
            if not .isMediaScene()
            {
                player.sound.waveform.setSceneAxis(0, 0)
            }

            player.sound.sceneToggle = func|workspace, document|()->bool
            {
                return workspace.toggleLinkedPlayback(document)
            }

            player.sound.sceneStop = func|workspace|()->bool
            {
                return workspace.stopLinkedPlayback()
            }

            player.sound.sceneSeek = func|workspace, document|(seconds)
            {
                workspace.linkSceneSeek(document, seconds)
            }

            player.sound.sceneTimeLinked = func|workspace|()->bool
            {
                let current = workspace.scene()
                return current and workspace.linksMediaTime(current)
            }
        }

        if not player.film
        {
            return
        }

        for view, index in scene.views where view.document == document
        {
            let area  = document.documentPanel.clientRect()
            let scale = .deviceScale()
            let size  = scene.views.count > 1 and not scene.maximized and scene.layout != .Single ?
                        Math.Point{area.width * scale, area.height * scale} : Math.Point{}
            player.film.sceneManaged = .isMediaScene()
            player.film.sceneOwnsEnd = .usesSharedEnd(scene)
            if not player.film.sceneManaged
            {
                player.film.clearSceneClock()
            }

            player.film.setSceneViewport(size)
            player.film.setSceneSilent(scene.views.count > 1 and index != .audibleIndex(scene))
            player.film.sceneToggle = func|workspace, document|()->bool => workspace.toggleLinkedPlayback(document)
            player.film.sceneStop   = func|workspace|()->bool => workspace.stopLinkedPlayback()
            player.film.sceneSeek   = func|workspace, document|(seconds) { workspace.linkSceneSeek(document, seconds) }
            return
        }
    }

    mtd createMediaControls()
    {
        let surface = unwrap .surface
        with .mediaPlayPause = CaptionButton.create(surface, .Play, "scope.scene.playPause")
        {
            .sigPressed += func|workspace = me|(_) { workspace.playScene(all: true) }
            .hide()
        }

        with .mediaTransport = CaptionButton.create(surface, .Grid, "scope.scene.controlsButton")
        {
            .sigPressed += func|workspace = me|(_) { workspace.showMediaTransport() }
            .hide()
        }

        with .mediaLinks = CaptionButton.create(surface, .Link, "scope.scene.linksButton")
        {
            .sigPressed += func|workspace = me|(_) { workspace.showMediaLinks() }
            .hide()
        }
    }

    mtd createMediaLinkSheet()->*OptionSheet.View
        where ends any CaptionButton
        where ends any SurfaceWnd
        where ends any ViewerWindow
    {
        let workspace = me
        let anchor    = .isMediaScene() ? .mediaLinks : .mediaTransport
        return OptionSheet.View.create(ref anchor.button,
                                       func|workspace|(page) { workspace.describeLinks(page) },
                                       owner: .activeDocument())
    }

    mtd showMediaLinks()
        where ends any CaptionButton
        where ends any SurfaceWnd
        where ends any ViewerWindow
    {
        let anchor = .isMediaScene() ? .mediaLinks : .mediaTransport
        .createMediaLinkSheet().doModal(ref anchor.button, autoDestroy: true)
    }

    mtd createMediaTransportSheet()->*OptionSheet.View
    {
        return OptionSheet.View.create(ref .mediaTransport.button,
                                       func|workspace = me|(page) { workspace.describeTransport(page) },
                                       owner: .activeDocument())
    }

    mtd showMediaTransport()
    {
        .createMediaTransportSheet().doModal(ref .mediaTransport.button, autoDestroy: true)
    }

    mtd canPlayScene()->bool
    {
        let scene = .scene()
        if not scene or scene.views.count < 2
        {
            return false
        }

        for view in scene.views where .canPlayView(view)
        {
            return true
        }

        return false
    }

    private mtd canPlayView(view: *const SceneView)->bool
    {
        let kind = .scenePlaybackKind(view)
        if isTimedMedia(kind)
        {
            return true
        }

        if view.document?.currentView is Viewers.Picture.Panel as picture where kind == .Picture
        {
            let mode = view.document!.playMode
            return picture.imageView.movie.isAnimated() or mode == .Folder or mode == .Shuffle
        }

        return false
    }

    mtd updateMediaTransport()
    {
        if .sceneCaptionPending
        {
            return
        }

        let canPlay = .canPlayScene()
        .mediaPlayPause.show(canPlay)
        if not canPlay
        {
            return
        }

        let playing = .anyMediaPlaying()
        let action  = playing ? appStrings().scene_Pause : appStrings().scene_Play
        let button  = .mediaPlayPause
        if button.toolTip == action
        {
            return
        }

        button.setToolTip(action, Input.formatKeyShortcut(.Shift, .Space))
        button.button.setIcon(.theme().icon(playing ? .Pause : .Play, .themeMetrics().wnd_CaptionButtonGlyph))
    }

    mtd updateMedia()
    {
        .mediaTransport.toolTip = appStrings().scene_Controls
        .mediaTransport.show(.canSetLayout())
        if not .sceneCaptionPending
        {
            .mediaLinks.toolTip = appStrings().scene_Links
            .mediaLinks.show(.isMediaScene())
            .updateMediaTransport()
        }

        let transport = .canPlayScene()
        if transport and not .mediaTimer
        {
            .mediaTimer = .addTimer(16_ms)
        }
        else if not transport
        {
            .stopTimer(ref .mediaTimer)
        }
    }

    mtd anyMediaPlaying()->bool
    {
        let scene = .scene()
        if scene
        {
            for view in scene.views where view.document and viewIsPlaying(view.document)
            {
                return true
            }
        }

        return false
    }

    private func viewIsPlaying(document: *ViewerWindow)->bool
    {
        if ScenePlayer.from(document).isPlaying() or document.sceneAutoPlay or document.slideTimer
        {
            return true
        }

        if document.currentView is Viewers.Picture.Panel as picture
        {
            return picture.imageView.movie.isAnimated() and not picture.imageView.movie.isPaused
        }

        return false
    }

    mtd canRunTransport(id: WndId)->bool
    {
        let scene = .scene()
        if not scene
        {
            return false
        }

        for view in scene.views where view.document and .canPlayView(view)
        {
            let playing = viewIsPlaying(view.document)
            if id == MediaCommands.Play ? not playing : playing
            {
                return true
            }

            if id != MediaCommands.Stop
            {
                continue
            }

            if ScenePlayer.from(view.document).seconds() > 0
            {
                return true
            }

            if view.document.currentView is Viewers.Picture.Panel as picture where picture.imageView.movie.frameIndex > 0
            {
                return true
            }
        }

        return false
    }

    mtd playScene(all = false)
    {
        let scene = .scene()
        if not scene
        {
            return
        }

        if all or scene.linked and scene.links.playback
        {
            .setScenePlaying(not .anyMediaPlaying())
        }
        else
        {
            let selected = .scenePlayer()
            selected.setPlaying(not selected.isPlaying())
        }
    }

    mtd setScenePlaying(playing: bool)
    {
        let scene = unwrap .scene()
        scene.playbackWasRunning = playing
        for view in scene.views where view.document and .isScenePlaybackView(view)
        {
            let document = view.document
            if .scenePlaybackKind(view) == .Picture
            {
                document.setPicturePlaying(playing)
                continue
            }

            let player = ScenePlayer.from(document)
            if not player.film and
               not player.sound and
               document.currentView and
               document.pendingFile.isEmpty() and
               not document.outgoingView
            {
                continue
            }

            let pending = not player.ready() or
                          not document.pendingFile.isEmpty() or
                          document.outgoingView != null
            document.sceneAutoPlay = playing and pending
            if not playing or not pending
            {
                player.setPlaying(playing)
            }
        }

        .updateMediaTransport()
    }

    mtd stopScene()
    {
        let scene = unwrap .scene()
        scene.playbackWasRunning = false
        for view in scene.views where view.document and .isScenePlaybackView(view)
        {
            view.document.sceneAutoPlay = false
            if .scenePlaybackKind(view) == .Picture
            {
                view.document.setPicturePlaying(false, restart: true)
                continue
            }

            ScenePlayer.from(view.document).stop()
        }

        .updateMediaTransport()
    }

    mtd scenePlayModeIs(mode: Viewer.PlayMode)->bool
    {
        let scene = unwrap .scene()
        if .effectiveEndMode(scene) != .Independent
        {
            return false
        }

        for view in scene.views where .isScenePlaybackView(view)
        {
            let current = view.document ? view.document.playMode : view.playMode
            if current != mode
            {
                return false
            }
        }

        return true
    }

    mtd setScenePlayMode(mode: Viewer.PlayMode)
    {
        let scene = unwrap .scene()
        scene.links.end = .Independent
        for ref view in scene.views where .isScenePlaybackView(view)
        {
            view.playMode = mode
            view.document?.setPlayMode(mode, save: false)
        }

        .updateMedia()
        .synchronizeMedia()
        catch .primary.saveState()
    }

    private mtd toggleLinkedPlayback(document: *ViewerWindow)->bool
    {
        let scene = .scene()
        if not scene or not .usesLinkedTransport(scene)
        {
            return false
        }

        for view in scene.views where view.document == document
        {
            .playScene()
            return true
        }

        return false
    }

    private mtd stopLinkedPlayback()->bool
    {
        let scene = .scene()
        if not scene or not .usesLinkedTransport(scene)
        {
            return false
        }

        .stopScene()
        return true
    }

    mtd describeTransport(page: *OptionSheet.Page)
    {
        let text      = appStrings()
        let workspace = me
        let size      = themeRowIconSize(.themeMetrics())
        let scene     = .scene()
        let selected  = scene?.visibleLayout() orelse SceneLayout.Single
        for choice in SceneCommands.LayoutValues where not scene or scene.supportsLayout(choice)
        {
            page.addChoice(sceneLayoutTitle(choice),
                           selected == choice,
                           func|workspace, choice|() { workspace.setLayout(choice) },
                           disabled: workspace.focusOnGrid and choice == .Single,
                           icon: workspace.activeDocument().sceneLayoutGlyph(choice))
        }

        page.addHeading(text.scene_ExplorerSetups)
        page.addCommand(SceneCommands.ExplorerFile, workspace.activeDocument())
        page.addCommand(SceneCommands.ExplorerExplorerFile, workspace.activeDocument())
        // The strip offers no other way in to a new pane.
        page.addAction(text.scene_PaneAdd,
                       func|workspace|() { workspace.activeDocument().showAddPaneMenu(ref workspace.mediaTransport.button) },
                       closesSheet: true,
                       icon: .theme().icon(.Plus, size))
        if scene and scene.views.count > 1
        {
            page.addAction(scene.maximized ? text.scene_RestoreLayout : text.scene_Maximize,
                           func|workspace|() { workspace.toggleMaximized() },
                           disabled: .focusOnGrid,
                           icon: .theme().icon(scene.maximized ? .ExitFullScreen : .FullScreen, size))
        }

        if not .isMediaScene() and .hasViewLinks()
        {
            page.addLink(text.scene_ViewLinks, "", func|workspace|(links) { workspace.describeLinks(links) }, icon: .theme().icon(.Link, size))
        }

        if not .hasSceneTransport()
        {
            return
        }

        if .canPlayScene()
        {
            page.addHeading(text.scene_Transport)
            for id in [MediaCommands.Play, MediaCommands.Pause, MediaCommands.Stop]
            {
                page.addCommand(id, .activeDocument())
            }
        }

        page.addHeading(text.scene_PlayModeAll)
        for mode in Viewer.PlayModeValues
        {
            page.addChoice(Viewer.playModeText(mode),
                           .scenePlayModeIs(mode),
                           func|workspace, mode|() { workspace.setScenePlayMode(mode) },
                           icon: .theme().icon(Viewer.playModeIcon(mode), size))
        }
    }

    mtd isOpenInAnotherView(document: *ViewerWindow, path: string)->bool
    {
        let scene = .scene()
        if scene
        {
            for view in scene.views where view.document != document
            {
                if view.path == path or
                   (view.document and (view.document.pendingFile == path or view.document.pendingMember == path))
                {
                    return true
                }
            }
        }

        return false
    }

    private mtd linksMediaTime(scene: *const ViewerScene)->bool =>
        .isMediaScene() and scene.linked and scene.links.time

    private mtd linkSceneSeek(document: *ViewerWindow, seconds: f64)
    {
        let scene = .scene()
        if not scene or not .linksMediaTime(scene)
        {
            return
        }

        for view, index in scene.views where view.document == document
        {
            if not ScenePlayer.from(document).isPlaying()
            {
                scene.playbackWasRunning = false
            }

            .seekLinkedViews(scene, seconds, index)
            return
        }
    }

    mtd seekScene(seconds: f64)
    {
        let scene = .scene()
        if not scene
        {
            return
        }

        .seekSceneFrom(seconds, scene.active)
    }

    mtd seekSceneFrom(seconds: f64, source: u64)
    {
        let scene  = unwrap .scene()
        let player = ScenePlayer.from(scene.views[source].document)
        if not player.isPlaying()
        {
            scene.playbackWasRunning = false
        }

        player.seek(seconds)
        .seekLinkedViews(scene, seconds, source)
    }

    private mtd seekLinkedViews(scene: *const ViewerScene, seconds: f64, source: u64)
    {
        if not .linksMediaTime(scene)
        {
            return
        }

        let relative = scene.links.mode == .Relative
        let origin   = relative ? scene.views[source].offset : 0
        for view, index in scene.views where index != source
        {
            let target = seconds + (relative ? view.offset : 0) - origin
            ScenePlayer.from(view.document).seek(target)
        }
    }

    mtd mediaCaption(document: *ViewerWindow, name: string)->String
    {
        let scene = .scene()
        var label = String.from(name)
        if scene and scene.linked and .isMediaScene()
        {
            for view in scene.views where view.document == document
            {
                if scene.links.mode == .Relative and view.offset != 0
                {
                    label += Format.toString(" · %{+f2} s", view.offset)
                }

                if view.behind
                {
                    label += Format.toString(" · %", appStrings().scene_Behind)
                }

                break
            }
        }

        return label
    }

    mtd refreshMediaCaptions()
    {
        let scene = .scene()
        if scene
        {
            if .comparisonVisible()
            {
                .comparison!.refresh()
            }
            else
            {
                for view in scene.views where view.document
                {
                    view.document.refreshPaneBar()
                }
            }
        }
    }

    mtd alignSceneHere()
    {
        let scene = .scene()
        if not scene or not .isMediaScene()
        {
            return
        }

        let origin = .scenePlayer().seconds()
        for ref view in scene.views
        {
            view.offset = ScenePlayer.from(view.document).seconds() - origin
        }

        scene.links.mode = .Relative
        scene.linked     = true
        scene.links.time = true
        .refreshMediaCaptions()
        .invalidate()
        catch .primary.saveState()
    }

    private mtd refreshSoundAxes(scene: *ViewerScene, relative: bool)
    {
        let shared = scene.layout == .Stacked and scene.linked and scene.links.time
        var beginning, end: f64
        if shared
        {
            for ref view in scene.views
            {
                let sound = ScenePlayer.from(view.document).sound
                if sound
                {
                    let offset = relative ? view.offset : 0
                    beginning = Math.min(beginning, -offset)
                    end       = Math.max(end, sound.duration - offset)
                }
            }
        }

        for ref view in scene.views
        {
            let sound = ScenePlayer.from(view.document).sound
            if sound
            {
                sound.waveform.setSceneAxis(cast(f32, beginning + (relative ? view.offset : 0)), cast(f32, end - beginning))
            }
        }
    }

    // A queued group play follows the file even if its view has since become the only one.
    private mtd resumeQueuedPlayback(document: *ViewerWindow)
    {
        if not document.sceneAutoPlay or not document.pendingFile.isEmpty() or document.outgoingView
        {
            return
        }

        let player = ScenePlayer.from(document)
        if player.ready()
        {
            document.sceneAutoPlay = false
            player.setPlaying(true)
        }
    }

    mtd synchronizeMedia()
    {
        let scene = .scene()
        if not scene
        {
            return
        }

        for view in scene.views where view.document
        {
            .resumeQueuedPlayback(view.document)
        }

        if not .isMediaScene()
        {
            return
        }

        let audible     = .audibleIndex(scene)
        let leaderIndex = .mediaLeader(scene)
        let leader      = ScenePlayer.from(scene.views[leaderIndex].document)
        let sharedEnd   = .usesSharedEnd(scene)
        for view, index in scene.views
        {
            let player = ScenePlayer.from(view.document)
            player.setSilent(index != audible)
            if player.sound
            {
                player.sound.sceneManaged = sharedEnd
            }

            if player.film
            {
                player.film.sceneOwnsEnd = sharedEnd
            }
        }

        leader.film?.clearSceneClock()
        leader.film?.updatePlayback()
        let relative = scene.links.mode == .Relative
        .refreshSoundAxes(scene, relative)
        let origin         = relative ? scene.views[leaderIndex].offset : 0
        let clock          = leader.seconds() - origin
        let play           = leader.isPlaying()
        let wasPlaying     = scene.playbackWasRunning
        let linkedPlayback = scene.linked and scene.links.playback
        defer
        {
            scene!.playbackWasRunning = linkedPlayback and leader.isPlaying()
        }

        let rate        = leader.rate()
        let leaderEnded = leader.duration() > 0 and leader.seconds() >= leader.duration()
        var shortest    = leader.duration() - origin
        var statusChanged: bool
        defer
        {
            if statusChanged
            {
                .refreshMediaCaptions()
            }
        }

        for ref view, index in scene.views
        {
            let wasBehind = view.behind
            defer statusChanged = statusChanged or view.behind != wasBehind
            if index == leaderIndex
            {
                view.behind = false
                continue
            }

            let player = ScenePlayer.from(view.document)
            if not player.ready()
            {
                player.film?.updatePlayback()
                continue
            }

            let offset = relative ? view.offset : 0
            shortest = Math.min(shortest, player.duration() - offset)

            // Independent endings let a cell keep its own clock when another file ends or changes.
            if not sharedEnd
            {
                if scene.linked and scene.links.playback and play and player.isPlaying()
                {
                    player.setRate(rate)
                }

                player.film?.clearSceneClock()
                player.film?.updatePlayback()
                view.behind = false
                continue
            }

            if scene.links.playback
            {
                player.setRate(rate)
                player.setPlaying(play and clock + offset < player.duration())
            }

            if not scene.links.time
            {
                player.film?.clearSceneClock()
                player.film?.updatePlayback()
                view.behind = false
                continue
            }

            let target = Math.clamp(clock + offset, 0, player.duration())
            if player.film
            {
                player.film.followSceneClock(target)
                player.film.updatePlayback()
                let frame = player.film.video.frameAtTime(target)
                let count = player.film.video.frameCount()
                view.behind = player.film.frameIndex < (count ? Math.min(frame, count - 1) : frame)
            }
            else if Math.abs(player.seconds() - target) > 0.035
            {
                player.sound?.seekSeconds(cast(f32, target), remember: false)
            }
        }

        if not sharedEnd
        {
            return
        }

        if scene.links.end == .Shortest and shortest > 0 and clock >= shortest
        {
            for view in scene.views
            {
                ScenePlayer.from(view.document).setPlaying(false)
            }
        }
        else if scene.links.end == .LoopLeader and leaderEnded and (play or wasPlaying)
        {
            .seekSceneFrom(0, leaderIndex)
            for view in scene.views
            {
                ScenePlayer.from(view.document).setPlaying(true)
            }
        }
    }

    mtd describeLinks(page: *OptionSheet.Page)
    {
        let scene = .scene()
        if not scene
        {
            return
        }

        let text      = appStrings()
        let workspace = me
        let media     = .isMediaScene()
        let size      = themeRowIconSize(.themeMetrics())
        page.addToggle(text.scene_Linked, scene.linked, func|workspace|(value) { workspace.setSceneLink(MediaCommands.Linked, value) })
        if media
        {
            page.addToggle(text.scene_LinkTime, scene.links.time, func|workspace|(value) { workspace.setSceneLink(MediaCommands.Time, value) })
            page.addToggle(text.scene_LinkPlayback, scene.links.playback, func|workspace|(value) { workspace.setSceneLink(MediaCommands.Playback, value) })
        }

        if .canLinkFraming()
        {
            page.addToggle(text.scene_LinkFraming, scene.links.framing, func|workspace|(value) { workspace.setSceneLink(MediaCommands.Framing, value) })
        }

        if .canLinkScroll()
        {
            page.addToggle(text.scene_LinkScroll, scene.links.scroll, func|workspace|(value) { workspace.setSceneLink(MediaCommands.Scroll, value) })
        }

        if .canLinkExplorer()
        {
            page.addToggle(text.scene_LinkExplorer, scene.links.explorer, func|workspace|(value) { workspace.setSceneLink(MediaCommands.Explorer, value) })
        }

        if not media
        {
            return
        }

        page.addHeading(text.scene_LinkTime)
        if .focusOnGrid
        {
            for mode in MediaCommands.TimeValues
            {
                page.addChoice(sceneTimeTitle(mode), scene.links.mode == mode, func|workspace, mode|() { workspace.setTimeMode(mode) }, disabled: mode == .Leader)
            }
        }
        else
        {
            page.addSegments(text.scene_LinkTime,
                             [text.scene_Absolute, text.scene_Relative, text.scene_Leader],
                             cast(u32, scene.links.mode),
                             func|workspace|(index) { workspace.setTimeMode(MediaCommands.TimeValues[index]) })
        }

        page.addAction(text.scene_AlignHere, func|workspace|() { workspace.alignSceneHere() }, disabled: .focusOnGrid, icon: .theme().icon(.GoTo, size))
        page.addAction(text.scene_AlignSound, func|workspace|() { workspace.alignSceneSound() }, icon: .theme().icon(.AudioTracks, size))
        page.addHeading(text.scene_AtEnd)
        for mode in [SceneEndMode.Independent, .Shortest, .LoopLeader]
        {
            page.addChoice(sceneEndTitle(mode),
                           mode == .effectiveEndMode(scene),
                           func|workspace, mode|() { workspace.setEndMode(mode) },
                           icon: .theme().icon(sceneEndIcon(mode), themeRowIconSize(.themeMetrics())))
        }

        page.addToggle(text.scene_Solo, scene.links.solo == scene.active, func|workspace|(_) { workspace.toggleSolo() }, disabled: .focusOnGrid)
    }
}
