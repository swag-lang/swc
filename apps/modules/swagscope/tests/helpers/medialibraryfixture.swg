#global internal

using Core, Gui, Pixel, Video, Viewers

// Owns an offline library and the deadline shared by its user journey.
struct MediaLibraryFixture
{
    root:       String
    entryCount: u64 = 12
}

impl MediaLibraryFixture
{
    #[Swag.Propagate]
    mtd create(loc: Swag.SourceCodeLocation = #callerlocation) fail
    {
        .root = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("scope-library-%", Guid64.random()))
        Path.normalize(ref .root)
        let films    = Path.combine(.root, "Films")
        let pictures = Path.combine(.root, "Pictures")
        Directory.create(.root, recurse: true)
        Directory.create(films)
        Directory.create(pictures)
        let mjpeg  = File.readAllBytes(scopeTestFixturePath("mp4/glint-aac-mjpeg.mp4", loc))
        let h264   = File.readAllBytes(scopeTestFixturePath("mp4/ffmpeg-h264-baseline.mp4", loc))
        let multi  = File.readAllBytes(scopeTestFixturePath("mkv/ffmpeg-h264-two-aac.mkv", loc))
        let legacy = File.readAllBytes(scopeTestFixturePath("mkv/rv40-legacy-clock.mkv", loc))
        let png    = File.readAllBytes(scopeTestFixturePath("png/appicon.png", loc))
        let webp   = File.readAllBytes(scopeTestFixturePath("webp/synthetic-review.webp", loc))
        let gif    = File.readAllBytes(scopeTestFixturePath("gif/imageset-animation.gif", loc))
        let tiff   = File.readAllBytes(scopeTestFixturePath("tiff/imageset-pages-raw.tiff", loc))
        for index in .entryCount
        {
            switch index % 4
            {
            case 0: discard File.writeAllBytes(Path.combine(films, Format.toString("Film %{03} (2024).mp4", index)), mjpeg.toSlice())
            case 1: discard File.writeAllBytes(Path.combine(films, Format.toString("Film %{03} (2024).mp4", index)), h264.toSlice())
            case 2: discard File.writeAllBytes(Path.combine(films, Format.toString("Film %{03} (2024).mkv", index)), multi.toSlice())
            case 3: discard File.writeAllBytes(Path.combine(films, Format.toString("Film %{03} (2024).mkv", index)), legacy.toSlice())
            }

            switch index % 4
            {
            case 0: discard File.writeAllBytes(Path.combine(pictures, Format.toString("Picture %{03}.png", index)), png.toSlice())
            case 1: discard File.writeAllBytes(Path.combine(pictures, Format.toString("Picture %{03}.webp", index)), webp.toSlice())
            case 2: discard File.writeAllBytes(Path.combine(pictures, Format.toString("Picture %{03}.gif", index)), gif.toSlice())
            case 3: discard File.writeAllBytes(Path.combine(pictures, Format.toString("Picture %{03}.tiff", index)), tiff.toSlice())
            }
        }
    }

    // Existing online artwork is deterministic and needs no network credentials in this journey.
    #[Swag.Propagate]
    mtd seedPosters(window: *ViewerWindow, films: string) fail
    {
        let settings = ThumbnailSettings.capture(window)
        let entries  = expect Directory.enumerateFiles(films)
        for ref entry, index in entries
        {
            // Odd RGB widths expose upload alignment mistakes, with a different color per entry.
            var image = Image.create(37, 53, .RGB8)
            image.fill(Color.fromRgb(cast(u8, index), 127, 241))
            let movie = OnlineMovie{title: Format.toString("Offline film %", index)}
            movie.label(ref image)
            let key = expect ThumbnailCache.key(entry.fullName, settings: ThumbnailSettings.cacheIdentity(settings, entry.fullName))
            expect ThumbnailCache.write(key, ref image)
        }
    }

    // Compare uploaded pixels too: presentation parity alone cannot expose a damaged texture.
    #[Swag.Propagate]
    mtd verifyPosters(window: *ViewerWindow) fail
    {
        let explorer = unwrap window.explorer
        let settings = ThumbnailSettings.capture(window)
        for ref entry in explorer.entries where entry.texture.isValid()
        {
            let key      = ThumbnailCache.key(entry.path, settings: ThumbnailSettings.cacheIdentity(settings, entry.path))
            let expected = ThumbnailCache.read(key).convertedTo(.RGBA8)
            let pixels   = window.app().renderer.readTexturePixels(entry.texture, .RGBA8)
            Swag.require(entry.texture.width == 37 and entry.texture.height == 53)
            Swag.require(Slice.equals(pixels.toSlice(), expected.pixels.toSlice()))
        }
    }

    // Pump normal events until the stage has both its expected state and completed native pixels.
    #[Swag.Propagate]
    mtd waitFor(window: *ViewerWindow, stage: string, ready: func||()->bool) fail
    {
        Console.println("Swag Scope integration journey: ", stage)
        var stageWatch: Time.Stopwatch
        stageWatch.start()
        var dumped = false
        while true
        {
            window.app().runFrame()
            if ready() and Testing.verifyNativePresentation(unwrap window.surface)
            {
                return
            }

            // The state is printed once when a stage is slow; only a hang of ten minutes fails.
            if not dumped and stageWatch.elapsedMilliseconds() > 30_000
            {
                dumped = true
                if window.explorer
                {
                    let explorer = window.explorer
                    Console.println("exploring=",
                                    window.isExploring(),
                                    " listing=",
                                    explorer.load.started,
                                    " entries=",
                                    explorer.entries.count,
                                    " shown=",
                                    explorer.shown.count,
                                    " workers=",
                                    explorer.previews.count,
                                    " path=",
                                    explorer.listing.path)
                    for preview in explorer.previews
                    {
                        Console.println("preview running=", preview.started, " path=", preview.path, " error=", preview.error)
                    }

                    let range = explorer.grid.visibleRange()
                    Console.println("visible=", range.first, "..", range.end)
                    for row in range.first until Math.min(range.end, explorer.shown.count)
                    {
                        let entry = ref explorer.entries[explorer.shown[row]]
                        Console.println("tile=", entry.name, " attempted=", entry.attempted, " texture=", entry.texture.isValid())
                    }
                }

                Console.println("file=", window.currentFile, " pending=", window.pendingFile, " render failure=", window.surface!.renderFailure)
                if window.currentView and
                   window.activeChoiceIndex < window.instances.count and
                   window.choices[window.activeChoiceIndex].key == "video"
                {
                    let video = assume cast(*Film.Panel, window.currentView)
                    Console.println("opened=", video.openFinished, " frame=", video.frameIndex, " has frame=", video.hasFrame, " awaiting=", video.awaitingFrame, " playing=", video.playing, " failure=", video.failureText)
                }
            }

            if stageWatch.elapsedMilliseconds() > 600_000
            {
                fail Errors.InvalidFormatError{Errors.mkString(Format.toString("Viewer stage '%' never completed", stage))}
            }
        }
    }

    mtd waitForLibrary(window: *ViewerWindow, stage, folder: string) fail
    {
        let ready = func|window, folder, count = me.entryCount|()->bool
        {
            let explorer = window.explorer
            if not window.isExploring() or
               not explorer or
               explorer.load.started or
               explorer.listing.path != folder or
               explorer.shown.count != count
            {
                return false
            }

            if explorer.isThumbnailView()
            {
                let range = explorer.grid.visibleRange()
                if range.end <= range.first
                {
                    return false
                }

                for row in range.first until range.end where
                    not explorer.entries[explorer.shown[row]].texture.isValid()
                {
                    return false
                }
            }

            return true
        }

        try .waitFor(window, stage, ready)
    }

    mtd opDrop()
    {
        if not .root.isEmpty()
        {
            catch Directory.delete(.root, recurse: true)
        }
    }
}
