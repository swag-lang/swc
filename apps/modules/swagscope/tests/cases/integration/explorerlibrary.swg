#global private

using Core, Gui, Pixel

// Opt-in, read-only source-library probe. The offline journey owns its fixtures; this
// probe exercises a reported library's names, codecs and share latency without copying it.
#[Swag.TestTag("integration.application.library")]
#test
{
    let folder = Env.variable("SWAG_SCOPE_TEST_LIBRARY")
    Swag.require(folder.count and Directory.exists(folder), "set SWAG_SCOPE_TEST_LIBRARY to an existing media folder")
    var app: Application
    app.setAppIcon(expect Image.decode(".png", AppIcon))
    registerAppStrings(ref app.resources)
    let surface = expect app.createSurface(40, 40, 1193, 823, surfaceId: "scope-library-probe")
    let window  = ViewerWindow.create(surface.wnd, createViewerPluginRegistry())
    surface.show()
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    for stage in 8
    {
        if stage > 0
        {
            explorer.setArtworkSource(stage % 2 ? ExplorerArtworkSource.Local : ExplorerArtworkSource.Online)
        }

        if stage % 4 == 3
        {
            explorer.forceRefresh()
        }

        var elapsed: Time.Stopwatch
        elapsed.start()
        var checked       = false
        let duration: u64 = stage == 7 ? 17_000 : 10_000

        // Each stage lasts its soak time, and longer until the machine has completed a frame.
        while elapsed.elapsedMilliseconds() < duration or (not checked and elapsed.elapsedMilliseconds() < 600_000)
        {
            app.runFrame()
            if not explorer.load.started and explorer.shown.count
            {
                if expect Testing.verifyNativePresentation(surface)
                {
                    checked = true
                }

                if stage == 0 and elapsed.elapsedMilliseconds() > 3000
                {
                    explorer.scroll.setScrollPos(0, explorer.grid.position.height * 0.8)
                }
            }

            Threading.Thread.sleep(10_ms)
        }

        Swag.require(checked, "the library produced no completed native frame")
        var visible = 0_u64
        var cached  = 0_u64
        let range   = explorer.grid.visibleRange()
        for row in range.first until Math.min(range.end, explorer.shown.count) where
            explorer.entries[explorer.shown[row]].texture.isValid()
        {
            visible += 1
            let entry = ref explorer.entries[explorer.shown[row]]

            // An online request may still display its local fallback. Generic icons and
            // previews of archive members need not have a cache entry under this file key.
            if not entry.onlinePending
            {
                let settings = ThumbnailSettings.capture(window, entry, localArtworkOnly: explorer.artworkSource == .Local, previewEpoch: explorer.previewEpoch)
                let key      = expect ThumbnailCache.key(entry.path, settings: ThumbnailSettings.cacheIdentity(settings, entry.path))
                let image    = ThumbnailCache.read(key)
                if image.isValid()
                {
                    let expected = image.convertedTo(.RGBA8)
                    let pixels   = app.renderer.readTexturePixels(entry.texture, .RGBA8)
                    Swag.require(Slice.equals(pixels.toSlice(), expected.pixels.toSlice()))
                    cached += 1
                }
            }
        }

        Console.println("Library stage ", stage, ": ", explorer.shown.count, " entries; ", visible, " visible previews; ", cached, " cache matches")
        if visible == 0
        {
            Console.println("Preview workers: ", explorer.previews.count)
            for preview in explorer.previews
            {
                Console.println("preview running=", preview.started, " path=", preview.path, " error=", preview.error)
            }

            for row in range.first until Math.min(range.end, explorer.shown.count)
            {
                let entry = ref explorer.entries[explorer.shown[row]]
                Console.println("tile=", entry.name, " attempted=", entry.attempted, " texture=", entry.texture.isValid())
            }
        }

        Swag.require(visible > 0, "the library produced no visible previews")
    }
}
