#global private

using Core, Gui, Pixel

// Filtering during a completed decode discards its pending result. Clearing the filter can
// request that item again and publish the failure under the right row.
#test
{
    let picture = isolatedScopeFixture("svg/sample.svg", asName: "visible.svg")
    defer discardIsolatedScopeFixture(picture)
    let folder = unwrap Path.directoryName(picture)
    expect File.writeAllText(Path.combine(folder, "broken.gltf"), "{")
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = false
    window.onlineMusic  = false
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    explorer.setMode(.Details)
    completeExplorer(ref host, explorer)
    explorer.setMode(.Medium)
    window.applyLayout()
    explorer.requestPreview()
    let slot = explorer.previewSlot(0)
    Swag.require(slot != Swag.U64.Max)
    let hidden = explorer.previews[slot]
    hidden.task.wait()
    Swag.require(hidden.started and hidden.failure == .Error)

    explorer.filter.setText("visible")
    Swag.require(explorer.shown.count == 1 and explorer.shown[0] == 1)
    Swag.require(explorer.previewSlot(0) == Swag.U64.Max)
    host.pump()
    Swag.require(not explorer.entries[0].attempted and explorer.entries[0].previewFailure == .None)

    explorer.filter.setText("")
    Threading.waitUntil("the previews of the two rows", func|host = ref host, explorer|()->bool
    {
        for preview in explorer.previews where preview.started
        {
            preview.task.wait()
        }

        host.pump()
        return explorer.entries[0].previewFailure == .Error and explorer.entries[1].texture.isValid()
    })

    Swag.require(explorer.entries[0].previewFailure == .Error and not explorer.entries[0].texture.isValid())
    Swag.require(explorer.cached.count == 1 and explorer.cached[0] == 1)
}

// The shared model executor can finish work for one pane after the other pane goes to Places.
#test
{
    if Swag.jit()
    {
        return
    }

    let root  = Testing.tempFilePath("scope-two-model-folders-", "")
    let left  = Path.combine(root, "left")
    let right = Path.combine(root, "right")
    expect Directory.create(left, recurse: true)
    expect Directory.create(right)
    defer discard catch Directory.delete(root, recurse: true)
    expect File.writeAllText(Path.combine(left, "left.gltf"), "{")
    expect File.writeAllText(Path.combine(right, "right.gltf"), "{")

    var release: Sync.Event
    release.init(manual: true)
    var held: Swag.Task
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.modelPreviews.executor.start(.Background)
    held.submit(func|gate = ref release|() { gate.wait() }, executor: ref workspace.modelPreviews.executor)
    defer release.signal()

    workspace.openScene([left, right], .SideBySide, manual: true)
    openViews(ref host, workspace)
    let scene     = unwrap workspace.scene()
    let first     = unwrap scene.views[0].document
    let second    = unwrap scene.views[1].document
    let departed  = unwrap first.explorer
    let remaining = unwrap second.explorer
    for explorer in [departed, remaining]
    {
        explorer.setMode(.Medium)
        completeExplorer(ref host, explorer)
        explorer.window.applyLayout()
        explorer.requestPreview()
        Swag.require(explorer.entries.count == 1 and explorer.previewSlot(0) != Swag.U64.Max)
    }

    let outgoing = departed.previews[departed.previewSlot(0)]
    let incoming = remaining.previews[remaining.previewSlot(0)]
    first.sendCommandEvent(ViewerCommands.Places)
    Swag.require(departed.showingPlaces() and second.isExploring())
    Swag.require(outgoing.task.isCancelled() and not incoming.task.isCancelled())

    release.signal()
    held.wait()
    outgoing.task.wait()
    incoming.task.wait()
    host.pump()
    Swag.require(departed.entries[0].previewFailure == .None and not departed.entries[0].attempted)
    Swag.require(remaining.entries[0].name == "right.gltf" and remaining.entries[0].previewFailure == .Error)
}

// Changing thumbnail settings while an archive member is being extracted preserves the
// explicit open action and its logical path.
#test
{
    let archive = scopeTestFixturePath("zip/archive.zip")
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = false
    window.openExplorer(archive)
    let explorer = unwrap window.explorer
    explorer.setMode(.Details)
    explorer.navigate(archive, "docs/")
    completeExplorer(ref host, explorer)
    Swag.require(explorer.entries.count == 1 and explorer.entries[0].name == "readme.txt")

    explorer.refreshPreviewSettings()
    explorer.activate(0)
    let preview = explorer.previews[0]
    preview.task.wait()
    Swag.require(preview.started and preview.opening and not preview.temporary.isEmpty())
    let generation = explorer.generation
    window.sendCommandEvent(ViewerCommands.OnlineMovies)
    Swag.require(explorer.generation != generation and not preview.task.isCancelled())

    host.pump()
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView != null and window.isArchivePreview())
    Swag.require(Utf8.endsWith(explorer.logicalPath(window.currentFile), "/docs/readme.txt"))
}

// Scheduling sends identified releases straight to artwork and ordinary clips to local frames.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = true
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer = explorer
    explorer.entries.add({name: "Release (1982).mkv", path: Testing.tempFilePath("scope-release-", " (1982).mkv"), duration: 5400})
    explorer.entries.add({name: "Clip.mp4", path: Testing.tempFilePath("scope-clip-", ".mp4")})
    explorer.setMode(.Medium)
    explorer.requestPreview()
    var checked: u64
    for preview in explorer.previews where preview.started
    {
        Swag.require(preview.online == (preview.index == 0))
        checked += 1
    }

    Swag.require(checked == 2)
    explorer.hide()
    explorer.leave()
}

// An eligible film publishes only its final artwork; an ordinary clip needs no online pass.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    explorer.hide()
    explorer.refreshPreviewSettings()
    explorer.entries.add({name: "Blade Runner (1982).mkv", attempted: true})
    explorer.entries.add({name: "clip.mp4", attempted: true})
    let preview = explorer.previews[0]
    preview.generation  = explorer.generation
    preview.index       = 0
    preview.needsOnline = true
    preview.image       = Image.create(24, 18, .RGB8)
    preview.submit(func() {}, explorer)
    preview.task.wait()
    host.pump()
    Swag.require(explorer.entries[0].onlinePending and not explorer.entries[0].texture.isValid())

    preview.online      = true
    preview.needsOnline = false
    preview.submit(func() {}, explorer)
    preview.task.wait()
    host.pump()
    Swag.require(explorer.entries[0].texture.isValid())

    preview.index  = 1
    preview.online = false
    preview.submit(func() {}, explorer)
    preview.task.wait()
    host.pump()
    Swag.require(explorer.entries[1].texture.isValid() and not explorer.entries[1].onlinePending)
}

// A retired texture is requested again when the renderer announces recovery.
#test
{
    let file = isolatedScopeFixture("svg/sample.svg")
    defer discardIsolatedScopeFixture(file)
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer       = explorer
    window.explorerActive = true

    var previous:         RenderCpu
    let previousRenderer: IRenderer = ref previous
    let sample  = Image.create(12, 12, .RGBA8)
    let retired = previousRenderer.addImage(sample)
    let current = host.app.renderer.addImage(sample)
    explorer.entries.add({name: "sample.svg", path: file, attempted: true, texture: retired})
    explorer.entries.add({name: "existing.png", attempted: true, texture: current})
    explorer.entries.add({name: "unreadable.png", attempted: true})
    explorer.cached.add([0_u64, 1_u64])
    explorer.setMode(.Medium)
    explorer.selected = 0
    window.applyLayout()

    host.notify(.ThemeChanged)
    Swag.require(explorer.cached.count == 2 and explorer.previewSlot(0) == Swag.U64.Max)

    previous.reset()
    Swag.require(not explorer.entries[0].texture.isValid())
    host.notify(.ThemeChanged)
    Swag.require(explorer.cached.count == 1 and explorer.cached[0] == 1)
    Swag.require(explorer.previewSlot(0) != Swag.U64.Max)
    Swag.require(explorer.entries[2].attempted and explorer.previewSlot(2) == Swag.U64.Max)
    for preview in explorer.previews where preview.started
    {
        preview.task.wait()
    }

    host.pump()
    Swag.require(explorer.selected == 0)
    Swag.require(explorer.entries[0].texture.isValid() and explorer.cached.count == 2)
    Swag.require(explorer.entries[1].texture.handle == current.handle)
}

// The explorer submits previews independently of the runtime's worker count.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 240)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    Swag.require(explorer.previews.count == 1)
}

// Models queue behind the workspace's 3D worker while ordinary thumbnails still publish.
// Leaving for Places cancels the queued work before it can touch the departed listing.
#test
{
    if Swag.jit()
    {
        return
    }

    let picture = isolatedScopeFixture("svg/sample.svg")
    defer discardIsolatedScopeFixture(picture)
    let folder = unwrap Path.directoryName(picture)
    for name in ["first.gltf", "second.gltf"]
    {
        discard expect File.writeAllText(Path.combine(folder, name), "{")
    }

    var release: Sync.Event
    release.init(manual: true)
    var held: Swag.Task
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    defer host.shutdown()
    let workspace = ViewerWorkspace.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let window    = workspace.primary
    workspace.modelPreviews.executor.start(.Background)
    held.submit(func|gate = ref release|() { gate.wait() }, executor: ref workspace.modelPreviews.executor)
    defer release.signal()

    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    explorer.setMode(.Medium)
    completeExplorer(ref host, explorer)
    window.applyLayout()
    explorer.requestPreview()

    Threading.waitUntil("the cached preview to be published", func|host = ref host, explorer|()->bool
    {
        host.pump()
        return not explorer.cached.isEmpty()
    })

    Swag.require(explorer.entries.count == 3 and explorer.cached.count == 1)
    Swag.require(Path.equals(explorer.entries[explorer.cached[0]].path, picture))
    var queued = 0
    for preview in explorer.previews where preview.started
    {
        Swag.require(not preview.isDone() and Path.hasExtension(preview.path, ".gltf"))
        queued += 1
    }

    Swag.require(queued == 2)
    window.sendCommandEvent(ViewerCommands.Places)
    Swag.require(window.isExploring() and explorer.showingPlaces())
    for preview in explorer.previews where preview.started
    {
        Swag.require(preview.task.isCancelled())
    }

    release.signal()
    held.wait()
    for preview in explorer.previews where preview.started
    {
        preview.task.wait()
    }

    host.pump()
    for ref entry in explorer.entries where Path.hasExtension(entry.path, ".gltf")
    {
        Swag.require(not entry.attempted and not entry.texture.isValid())
    }
}

// Failure reasons reach their tiles, survive caching and are translated at paint time.
#test
{
    let folder = Testing.tempFilePath("scope-thumbnail-failures-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    discard expect File.writeAllText(Path.combine(folder, "broken.gltf"), "{")
    var large = String.from("{\"asset\":{\"version\":\"2.0\"},\"nodes\":[{}")
    for _ in 2048
    {
        large += ",{}"
    }

    large += "]}"
    discard expect File.writeAllText(Path.combine(folder, "large.gltf"), large)

    var host: Testing.HeadlessHost
    host.setup(800, 560)
    defer host.shutdown()
    registerAppStrings(ref host.app.resources)
    expect host.app.setLanguage(ReferenceLanguage)
    defer expect host.app.setLanguage(ReferenceLanguage)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMovies = false
    window.onlineMusic  = false
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    explorer.setMode(.Medium)
    completeExplorer(ref host, explorer)
    window.applyLayout()
    explorer.requestPreview()
    for preview in explorer.previews where preview.started
    {
        preview.task.wait()
    }

    host.pump()
    Swag.require(explorer.entries.count == 2)
    for ref entry in explorer.entries
    {
        let expected = entry.name == "large.gltf" ? ThumbnailFailure.TooLarge : .Error
        Swag.require(entry.previewFailure == expected and not entry.texture.isValid(), entry.name.toString())
        let key    = expect ThumbnailCache.key(entry.path, settings: ThumbnailSettings.cacheIdentity("", entry.path))
        let cached = ThumbnailCache.read(key)
        Swag.require(cachedThumbnailFailure(ref cached) == expected)

        Swag.require(thumbnailFailureLabel(entry.previewFailure) == (expected == .TooLarge ? "too large" : "error"))
    }

    expect host.app.setLanguage("fr")
    for ref entry in explorer.entries
    {
        let label = thumbnailFailureLabel(entry.previewFailure)
        Swag.require(label == (entry.previewFailure == .TooLarge ? "trop lourd" : "erreur"), label)
        let key = expect ThumbnailCache.key(entry.path, settings: ThumbnailSettings.cacheIdentity("", entry.path))
        discard expect File.delete(key)
    }
}

// A supported archive uses its own listing and keeps the rendered tile in the palette cache.
#test
{
    let file = isolatedScopeFixture("7z/field-kit.7z")
    defer discardIsolatedScopeFixture(file)
    let folder = unwrap Path.directoryName(file)
    var host: Testing.HeadlessHost
    let window = boardWindow(ref host, true, films: false, width: 800, height: 560)
    defer host.shutdown()

    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    explorer.forceBoard(true, .Grid)
    explorer.setMode(.Medium)
    completeExplorer(ref host, explorer)
    window.applyLayout()
    explorer.requestPreview()
    for preview in explorer.previews where preview.started
    {
        preview.task.wait()
    }

    host.pump()
    Swag.require(explorer.entries.count == 1)
    let entry = ref explorer.entries[0]
    Swag.require(entry.previewFailure == .None and entry.texture.isValid() and entry.previewReader == "archive")

    let settings = ThumbnailSettings.capture(window)
    let key      = expect ThumbnailCache.key(file, settings: ThumbnailSettings.cacheIdentity(settings, file, themed: true))
    let cached   = ThumbnailCache.read(key)
    Swag.require(cached.isValid() and cachedThumbnailFailure(ref cached) == .None)
    discard expect File.delete(key)
}

// Cache clearing waits for old previews and disables duplicate requests until cleanup finishes.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 240)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer       = explorer
    window.explorerActive = true
    let root = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("scope-explorer-clear-%", Guid64.random()))
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    let cached = Path.combine(root, "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB.png")
    discard expect File.writeAllText(cached, "cache")

    let state = window.sendComputeCommandStateEvent(ViewerCommands.ClearCaches)
    Swag.require(state.name == appStrings().cmd_ClearCaches and not state.hidden and not state.disabled)
    window.lens.open(">")
    Swag.require(lensHasEntry(window, appStrings().cmd_ClearCaches))
    window.lens.close()

    let preview = explorer.previews[0]
    preview.generation = Swag.U64.Max
    preview.submit(func() {}, explorer)
    explorer.clearCaches(root)
    Swag.require(explorer.clearingCaches and not explorer.cacheClear.started)
    Swag.require(explorer.status.text() == appStrings().explore_ClearingCaches)
    Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.ClearCaches).disabled)
    preview.task.wait()
    Threading.waitUntil("the caches to be cleared", func|host = ref host, explorer|()->bool
    {
        host.pump()
        if explorer.cacheClear.started
        {
            explorer.cacheClear.task.wait()
        }

        return not explorer.clearingCaches
    })

    Swag.require(not explorer.clearingCaches and not File.exists(cached))
    Swag.require(explorer.status.text().count == 0)
    Swag.require(not window.sendComputeCommandStateEvent(ViewerCommands.ClearCaches).disabled)
}

// Selecting a media file in a row view loads its cached provider details without a gallery.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.onlineMusic = true
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer       = explorer
    window.explorerActive = true
    let file = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("row-media-%.mp3", Guid64.random()))
    discard expect File.writeAllText(file, "fixture")

    // The Explorer keys a preview by the part of the settings that changes it.
    let key = expect ThumbnailCache.key(file, settings: ThumbnailSettings.cacheIdentity(ThumbnailSettings.capture(window), file))
    defer
    {
        catch File.delete(file)
        catch File.delete(key)
    }

    var image = Image.create(16, 16, .RGB8)
    var music = OnlineMusic{title: "Discovery", firstReleaseDate: "2001-03-12"}
    let tags  = Audio.SoundTags{artist: "Daft Punk"}
    music.label(ref image, ref tags)
    expect ThumbnailCache.write(key, ref image)
    explorer.entries.add({name: "Discovery.mp3", path: file})
    explorer.setMode(.Details)
    explorer.show()
    window.applyLayout()
    explorer.list.setFocusedIndex(0, ensureVisible: false)
    explorer.list.selectLine(0)
    for preview in explorer.previews where preview.started
    {
        preview.task.wait()
    }

    Threading.waitUntil("the cached music details", func|host = ref host, explorer|()->bool
    {
        host.pump()
        if explorer.entries[0].music().title == "Discovery"
        {
            return true
        }

        for preview in explorer.previews where preview.started
        {
            preview.task.wait()
        }

        return false
    })

    Swag.require(explorer.entries[0].music().title == "Discovery")
    explorer.showInformation()
    Swag.require(Utf8.contains(window.infoSheet.text(), "Daft Punk"))
}

// Busy slots schedule distinct visible tiles; cancelled generations never publish stale textures.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 640)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer       = explorer
    window.explorerActive = true
    explorer.setMode(.Details)
    let folder = Testing.tempFilePath("scope-parallel-thumbnails-", "")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    var keys: Array!{String}
    defer
    {
        for key in keys
        {
            catch File.delete(deref key)
        }
    }

    var image = Image.create(24, 18, .RGB8)
    image.fill(Color.fromRgb(56, 189, 248))
    let count = 3_u64
    for index in count
    {
        let file = Path.combine(folder, Format.toString("parallel-thumbnail-%.txt", index))
        discard expect File.writeAllText(file, "cached preview")
        let settings = ThumbnailSettings.capture(window)
        let key      = expect ThumbnailCache.key(file, settings: ThumbnailSettings.cacheIdentity(settings, file))
        keys.add(key)
        expect ThumbnailCache.write(key, ref image)
        explorer.entries.add({name: Path.fileName(file) orelse file.toString(), path: file})
    }

    explorer.setMode(.Medium)
    window.applyLayout()
    explorer.requestPreview()
    Swag.require(explorer.previews.count >= count)
    for preview, index in explorer.previews
    {
        Swag.require(preview.started == (index < count) and (not preview.started or preview.index == index))
    }

    for preview in explorer.previews where preview.started
    {
        Swag.require(preview.task.priority == .Background)
    }

    explorer.hide()
    explorer.leave()
    for preview in explorer.previews
    {
        preview.task.wait()
    }

    Threading.waitUntil("the preview slots to be freed", func|host = ref host, explorer|()->bool
    {
        host.pump()
        for preview in explorer.previews where preview.started
        {
            return false
        }

        return true
    })

    Swag.require(explorer.cached.isEmpty())

    explorer.show()
    explorer.requestPreview()
    for preview in explorer.previews
    {
        preview.task.wait()
    }

    Threading.waitUntil("the preview slots to be freed", func|host = ref host, explorer|()->bool
    {
        host.pump()
        for preview in explorer.previews where preview.started
        {
            return false
        }

        return true
    })

    Swag.require(explorer.cached.count == count)
    for ref entry in explorer.entries
    {
        Swag.require(entry.texture.isValid())
    }
}

// A pending tile keeps its generic picture under the spinner, including between local and online work.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer       = explorer
    window.explorerActive = true
    explorer.entries.add({name: "Loading.txt", attempted: true})
    explorer.fill()
    discard host.render(window)
    explorer.entries[0].path      = "queued.mkv"
    explorer.entries[0].attempted = false
    for worker in explorer.previews
    {
        worker.index      = Swag.U64.Max
        worker.generation = explorer.generation
        worker.submit(func() {})
    }

    explorer.grid.invalidate()
    discard host.render(window)
    Swag.require(explorer.grid.spinners[0].isLocallyVisible())
    for worker in explorer.previews
    {
        worker.wait()
    }

    explorer.entries[0].attempted = true
    let preview = explorer.previews[0]
    preview.index      = 0
    preview.generation = explorer.generation
    preview.submit(func() {})
    let first = host.render(window)
    Swag.require(explorer.grid.spinners[0].isLocallyVisible())
    let second = host.render(window)
    var changed: u32
    let rect   = explorer.grid.spinners[0].surfaceRect()
    let tile   = explorer.grid.tileRect(0)
    let origin = explorer.grid.localToSurface(Math.Point{tile.x, tile.y})
    for y in cast(s32, rect.height)
    {
        for x in cast(s32, rect.width)
        {
            let px = cast(s32, rect.x) + x
            let py = cast(s32, rect.y) + y
            if first.pixelColor(px, py) != second.pixelColor(px, py)
            {
                changed += 1
            }
        }
    }

    Swag.require(changed > 0)

    // Between these frames, only the worker mark changes; the new file glyph stays fixed below it.
    for y in cast(s32, tile.height)
    {
        for x in cast(s32, tile.width)
        {
            let px = cast(s32, origin.x) + x
            let py = cast(s32, origin.y) + y
            if not rect.contains(Math.Point{cast(f32, px), cast(f32, py)})
            {
                Swag.require(first.pixelColor(px, py) == second.pixelColor(px, py))
            }
        }
    }

    preview.wait()
    explorer.entries[0].onlinePending = true
    for worker in explorer.previews
    {
        worker.index      = Swag.U64.Max
        worker.generation = explorer.generation
        worker.submit(func() {})
    }

    explorer.grid.invalidate()
    discard host.render(window)
    Swag.require(explorer.grid.spinners[0].isLocallyVisible())
    for worker in explorer.previews
    {
        worker.wait()
    }

    var image = Image.create(24, 18, .RGB8)
    image.fill(Color.fromRgb(56, 189, 248))
    explorer.entries[0].texture       = host.app.renderer.addImage(ref image)
    explorer.entries[0].onlinePending = false
    explorer.grid.invalidate()
    discard host.render(window)
    Swag.require(not explorer.grid.spinners[0].isLocallyVisible())
}

// Visible films keep their waiting marks until their background results are collected.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 600)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    let explorer = Explorer.create(window.documentPanel, window)
    window.explorer       = explorer
    window.explorerActive = true
    defer
    {
        for worker in explorer.previews
        {
            worker.wait()
        }

        host.shutdown()
    }

    window.applyLayout()
    for index in 8
    {
        let name = Format.toString("Film-%.mkv", index)
        explorer.entries.add({name: name, path: name})
    }

    // Hold a publication for every entry, without relying on real decoding or network delays.
    explorer.refreshPreviewSettings()
    while explorer.previews.count < explorer.entries.count
    {
        explorer.previews.add(Memory.new!{ExplorerPreview}())
    }

    for worker, index in explorer.previews
    {
        worker.index      = index
        worker.generation = explorer.generation
        worker.submit(func() {})
    }

    explorer.fill()
    discard host.render(window)

    let range = explorer.grid.visibleRange()
    let count = range.end - range.first
    Swag.require(explorer.grid.spinners.count >= count)
    for index in count
    {
        Swag.require(explorer.grid.spinners[index].isLocallyVisible())
    }

    var image = Image.create(24, 18, .RGB8)
    image.fill(Color.fromRgb(56, 189, 248))
    explorer.entries[explorer.shown[range.first]].texture = host.app.renderer.addImage(ref image)
    explorer.grid.invalidate()
    discard host.render(window)
    var busy: u64
    for spinner in explorer.grid.spinners where spinner.isLocallyVisible()
    {
        busy += 1
    }

    Swag.require(busy == count - 1)
}

// A one-picture folder publishes the original proportions and reads quieter than a loose file.
#test
{
    let root   = Testing.tempFilePath("scope-single-picture-", "")
    let folder = Path.combine(root, "Inside")
    let mixed  = Path.combine(root, "Mixed")
    expect Directory.create(folder, recurse: true)
    expect Directory.create(mixed)
    defer discard catch Directory.delete(root, recurse: true)

    var picture = Image.create(144, 60, .RGB8)
    picture.fill(Color.fromRgb(232, 34, 24))
    picture.visitPixels()
    {
        if x < 20
        {
            pix[0] = 20
            pix[2] = 232
        }
        else if x >= 124
        {
            pix[0] = 20
            pix[1] = 232
        }
    }

    expect picture.save(Path.combine(folder, "Photo.png"))
    expect picture.save(Path.combine(mixed, "Photo.png"))
    expect File.writeAllText(Path.combine(mixed, "Notes.txt"), "A second item.")
    expect picture.save(Path.combine(root, "Photo.png"))

    var host: Testing.HeadlessHost
    let window = boardWindow(ref host, false, films: false, width: 840, height: 490)
    defer host.shutdown()
    window.openExplorer(root)
    let explorer = unwrap window.explorer
    explorer.forceBoard(true, .Grid)
    explorer.setMode(.Medium)
    completeExplorer(ref host, explorer)
    window.applyLayout()
    Threading.waitUntil("the three folder previews", func|host = ref host, explorer|()->bool
    {
        explorer.requestPreview()
        for preview in explorer.previews where preview.started
        {
            preview.task.wait()
        }

        host.pump()
        return explorer.cached.count == 3
    })

    Swag.require(explorer.shown.count == 3)
    for row in 2_u32
    {
        let entry = ref explorer.entries[explorer.shown[row]]
        Swag.require(entry.directory and entry.mosaic().held == row + 1 and entry.mosaic().wholePicture)
        Swag.require(entry.texture.width == picture.width and entry.texture.height == picture.height)
    }

    let grid    = explorer.grid
    let tile    = grid.tileRect(0)
    let metrics = grid.themeMetrics()
    let inset   = metrics.fileTile_FolderInset + metrics.fileTile_Inset + 4
    let middle  = tile.vertCenter() + metrics.fileTile_FolderTab * 0.5
    let screen  = host.renderSettled(ref host.surfaceWnd)
    let origin  = grid.localToSurface(Math.Point{})
    let left    = screen.pixelColor(cast(s32, origin.x + tile.x + inset), cast(s32, origin.y + middle))
    let right   = screen.pixelColor(cast(s32, origin.x + tile.right() - inset), cast(s32, origin.y + middle))
    let child   = screen.pixelColor(cast(s32, origin.x + tile.horzCenter()), cast(s32, origin.y + middle))
    let loose   = grid.localToSurface(grid.tileRect(2).center())
    let direct  = screen.pixelColor(cast(s32, loose.x), cast(s32, loose.y))
    Swag.require(left.b > left.r and right.g > right.r)
    Swag.require(child.r > 100 and child.r < direct.r and direct.r == 232)
}
