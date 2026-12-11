#global internal

using Core, Pixel, Gui, Video, Audio

func albumAudio(file: string)->bool => Path.hasExtension(file, ".mp3") or Path.hasExtension(file, ".flac")

func localAlbumArtwork(file: string)->String
{
    if not albumAudio(file)
    {
        return {}
    }

    let folder = Path.directoryName(file) orelse ""
    for name in ["cover.jpg", "folder.jpg", "front.jpg", "cover.png", "folder.png", "front.png"]
    {
        let image = Path.combine(folder, name)
        if File.exists(image)
        {
            return image
        }
    }

    return {}
}

func onlinePreviewWanted(file: string, settings: *const ThumbnailSettings, duration: u64 = 0)->bool =>
    not settings.localArtworkOnly and
    ((settings.onlineMovies and settings.movieDetection.matches(file, duration)) or
     (settings.onlineMusic and albumAudio(file)))

// Reads a sound file's duration without decoding its samples.
func localSoundDuration(file: string)->u64
{
    let sound = catch SoundFile.load(file, preloadData: false) { return 0 }
    return cast(u64, Math.ceil(sound.durationInSeconds()))
}

// Adds a duration to the image that carries the Explorer preview, unless it already has one.
private func labelPreviewDuration(image: *Image, seconds: u64)
{
    if not seconds or thumbnailDuration(image)
    {
        return
    }

    var duration: ImageMetadata
    duration.tag   = Viewer.ThumbnailDurationTag
    duration.value = Format.toString("%", seconds)
    image.metadata.add(#move duration)
}

func onlinePreviewStamped(image: *const Image)->bool
{
    for ref record in image.metadata where record.isTag(cast([..] const u8, MovieCachedAtTag)) or
                                           record.isTag(cast([..] const u8, MusicCachedAtTag))
    {
        return true
    }

    return false
}

// One scheduled operation produces a thumbnail or an extracted preview, never GUI resources.
struct ExplorerPreview
{
    using operation: Viewer.BackgroundOperation
    path:            String
    mediaFile:       String     // First track for a folder that represents an album.
    archivePath:     String
    archiveBudget:   Viewers.Archive.PreviewBudget
    archiveVersion:  File.Version
    archivePool:     maybe *Viewers.Archive.PreviewPool
    archiveRange:    Viewers.Archive.MemberRange
    linkTarget:      String
    entry:           Viewers.Archive.ZipEntry
    service:         ThumbnailService
    image:           Image
    temporary:       String
    error:           String
    index:           u64
    generation:      u64
    opening:         bool
    online:          bool     // Resolves final artwork before an eligible film is published.
    needsOnline:     bool
    durationHint:    u64     // Metadata-only movie classification, before any frame is decoded.
    settings:        String
    privacy:         File.MountPrivacy
}

impl ExplorerPreview
{
    mtd start(owner: *Wnd, durationHint: u64 = 0, executor: maybe *Swag.Executor = null)
    {
        .durationHint = durationHint
        .image        = {}
        .needsOnline  = false
        .archiveRange = {}
        .linkTarget.clear()
        .error.clear()
        .clearTemporary()
        .archivePool = null
        if let window = maybeViewerWindowFor(owner) where not .archivePath.isEmpty()
        {
            .archivePool = ref window.archivePreviews
        }

        let operation = me
        .submit(func|operation|()
        {
            catch operation.produce() as e
            {
                operation.error = Viewers.Archive.previewFailureText(e)
            }
        },
                owner,
                priority: .opening ? Swag.TaskPriority.Normal : Swag.TaskPriority.Background,
                executor: executor)
    }

    mtd clearTemporary()
    {
        if .temporary.isEmpty()
        {
            return
        }

        if .archivePool
        {
            .archivePool.remove(.temporary)
        }
        else
        {
            discard catch File.delete(.temporary)
        }

        .temporary.clear()
    }

    private mtd produce() fail
    {
        if Swag.isCancelled()
        {
            return
        }

        if not .archivePath.isEmpty() and .entry.isLink()
        {
            .linkTarget = try Viewers.Archive.Zip.loadLinkTarget(.archivePath, ref .entry, ref .archiveRange, .archiveVersion)
            return
        }

        // The listing probes only a bounded number of folders. A large library discovers the
        // remaining albums as their tiles enter the viewport.
        if .archivePath.isEmpty() and .mediaFile.isEmpty() and Directory.exists(.path)
        {
            let inside = try Directory.enumerate(.path, {})
            var tracks = 0_u64
            for ref entry in inside where not entry.isDirectory() and albumAudio(entry.fullName)
            {
                tracks += 1
                if .mediaFile.isEmpty()
                {
                    .mediaFile = entry.fullName
                }
            }

            if not tracks or tracks * 2 < inside.count
            {
                return
            }
        }

        let source       = .archivePath.isEmpty() ? .path.toString() : .archivePath.toString()
        let media        = .mediaFile.isEmpty() ? .path.toString() : .mediaFile.toString()
        var member       = String.from(.archivePath.isEmpty() ? "" : .path.toString())
        let localArtwork = .archivePath.isEmpty() ? localAlbumArtwork(media) : String.from("")
        if not localArtwork.isEmpty()
        {
            let info = catch File.info(localArtwork) orelse {}
            member += Format.toString("\n%\n%\n%", localArtwork, info.size, Hash.hash64(info.lastWriteTime))
        }

        var cache: String
        if not .opening
        {
            ThumbnailCache.pruneOnce()
            cache  = catch ThumbnailCache.key(source, member, settings: .settings, privacy: .privacy) orelse {}
            .image = ThumbnailCache.read(cache)
            if .image.isValid() and (.online and onlinePreviewStamped(ref .image))
            {
                return
            }

            if .image.isValid() and not .online
            {
                let settings = try ThumbnailSettings.decode(.settings)
                .needsOnline = .archivePath.isEmpty() and
                               onlinePreviewWanted(media, ref settings, thumbnailDuration(ref .image)) and
                               not onlinePreviewStamped(ref .image)
                return
            }
        }

        var file = String.from(media)
        if not .archivePath.isEmpty()
        {
            var extension = String.from(Path.extension(.path) orelse ".bin")
            if extension.length > 24
            {
                extension = ".bin"
            }

            var name = Format.toString("scope-preview-%", Guid64.random())
            name += extension
            if not Path.isValidFileName(name)
            {
                fail Errors.InvalidFormatError{}
            }

            let temporary = Path.combine(Env.getSpecialDirectory(.Temp), name)
            .archiveBudget = try .archiveBudget.extractEntry(.archivePath, ref .entry, temporary, ref .archiveRange, .archivePool, .archiveVersion)
            .temporary     = temporary
            file           = .temporary
        }

        defer
        {
            if not .opening
            {
                .clearTemporary()
            }
        }

        if not .opening
        {
            var settings = try ThumbnailSettings.decode(.settings)
            if .online
            {
                discard try File.info(file)
            }

            if not settings.musicId.isEmpty()
            {
                let info = try File.info(.mediaFile.isEmpty() ? file.toString() : source)
                if not settings.choiceMatches(ref info)
                {
                    settings.musicId.clear()
                }
            }

            .durationHint = Math.max(.durationHint, thumbnailDuration(ref .image))
            if .archivePath.isEmpty() and
               settings.onlineMovies and
               not settings.localArtworkOnly and
               settings.movieDetection.nameMatches(file) and
               not .durationHint
            {
                catch
                {
                    var reader = try Reader.open(file, pictureOnly: true)
                    .durationHint = cast(u64, Math.ceil(reader.durationInSeconds()))
                }
            }

            if not .online
            {
                // A named release goes straight to its final artwork. Decode a local frame
                // only if the catalog has no poster, so a successful lookup never pays for it.
                .needsOnline = .archivePath.isEmpty() and onlinePreviewWanted(file, ref settings, .durationHint)
                if .needsOnline and not albumAudio(file)
                {
                    return
                }

                if albumAudio(file)
                {
                    if not localArtwork.isEmpty()
                    {
                        .image = catch .service.render(localArtwork) orelse {}
                    }

                    if not .image.isValid()
                    {
                        .image = catch .service.render(file) orelse {}
                    }

                    if not .image.isValid()
                    {
                        .image = Image.create(1, 1, .RGBA8)
                    }

                    let tags = SoundTags.read(file)
                    labelLocalMusic(ref .image, ref tags)
                    labelPreviewDuration(ref .image, localSoundDuration(file))
                }
                else
                {
                    // Online artwork does not depend on the local codec succeeding.
                    var failure: Swag.Error
                    .image       = catch .service.render(file) into failure orelse {}
                    .error       = Viewer.failureText(failure.value())
                    .needsOnline = .archivePath.isEmpty() and
                                   onlinePreviewWanted(file, ref settings, thumbnailDuration(ref .image))
                }

                ThumbnailFraming.labelImage(ref .image)
                let current = catch ThumbnailCache.key(source, member, settings: .settings, privacy: .privacy) orelse {}
                if .image.isValid() and not Swag.isCancelled() and cache == current
                {
                    catch ThumbnailCache.write(cache, ref .image, source, .privacy)
                }

                return
            }

            var movie:     OnlineMovie
            var music:     OnlineMusic
            var musicTags: SoundTags
            var localDuration = Math.max(.durationHint, thumbnailDuration(ref .image))
            var posterLoaded  = false
            if not localDuration and albumAudio(file)
            {
                localDuration = localSoundDuration(file)
            }

            var providerFailed    = false
            var providerAttempted = false
            if settings.onlineMovies and
               not settings.localArtworkOnly and
               .archivePath.isEmpty() and
               settings.movieDetection.matches(file, localDuration)
            {
                providerAttempted = true
                catch
                {
                    movie = try OnlineMovie.lookup(file, language: settings.movieLanguage)
                    if movie.found() and not Swag.isCancelled()
                    {
                        let poster = try movie.posterBytes()
                        if not poster.isEmpty()
                        {
                            .image       = try .renderOnlineImage(poster.toSlice())
                            posterLoaded = .image.isValid()
                        }
                    }
                }
                {
                    providerFailed = true
                }
            }
            else if settings.onlineMusic and
                    not settings.localArtworkOnly and
                    .archivePath.isEmpty() and
                    albumAudio(file)
            {
                musicTags = SoundTags.read(file)
                if not settings.musicId.isEmpty() or (not musicTags.album.isEmpty() and musicSearchArtist(ref musicTags).count > 0)
                {
                    providerAttempted = true
                    catch
                    {
                        music = try OnlineMusic.lookup(ref musicTags, chosenId: settings.musicId)
                        if not music.id.isEmpty() and not Swag.isCancelled()
                        {
                            let cover = try music.coverBytes()
                            if not cover.isEmpty()
                            {
                                .image = try .renderOnlineImage(cover.toSlice())
                            }
                        }
                    }
                    {
                        providerFailed = true
                        if not settings.musicId.isEmpty()
                        {
                            .error = appStrings().explore_ChosenMusicFailed
                        }
                    }
                }
            }

            // Retired online work must not decode another frame before releasing its worker.
            if Swag.isCancelled()
            {
                return
            }

            if not .image.isValid()
            {
                if albumAudio(file)
                {
                    if not localArtwork.isEmpty()
                    {
                        .image = catch .service.render(localArtwork) orelse {}
                    }

                    if not .image.isValid()
                    {
                        .image = Image.create(1, 1, .RGBA8)
                    }
                }
                else
                {
                    .image = try .service.render(file)
                }
            }

            labelPreviewDuration(ref .image, localDuration)
            if posterLoaded
            {
                catch
                {
                    var reader = try Reader.open(file, pictureOnly: true)
                    labelPreviewDuration(ref .image, cast(u64, Math.ceil(reader.durationInSeconds())))
                    Viewers.Film.labelVideoInformation(ref .image, ref reader)
                }
            }

            if movie.found() and .image.isValid()
            {
                movie.label(ref .image)
            }
            else if not music.id.isEmpty() and .image.isValid()
            {
                music.label(ref .image, ref musicTags)
            }
            else if settings.onlineMusic and
                    not settings.localArtworkOnly and
                    albumAudio(file) and
                    not providerFailed and
                    .image.isValid()
            {
                stampMusicCache(ref .image)
            }
            else if providerAttempted and not providerFailed and .image.isValid()
            {
                stampMovieCache(ref .image)
            }

            ThumbnailFraming.labelImage(ref .image)

            // A file replaced during rendering must not publish an image under its old identity.
            let current = catch ThumbnailCache.key(source, member, settings: .settings, privacy: .privacy) orelse {}
            if not .needsOnline and not providerFailed and not Swag.isCancelled() and cache == current
            {
                catch ThumbnailCache.write(cache, ref .image, source, .privacy)
            }
        }
    }

    // Decode remote bytes in the same background task as local previews.
    private mtd renderOnlineImage(bytes: [..] const u8)->Image fail
    {
        var extension = ".jpg"
        if bytes.count >= 8 and
           bytes[0] == 0x89 and
           bytes[1] == 'P' and
           bytes[2] == 'N' and
           bytes[3] == 'G'
        {
            extension = ".png"
        }
        else if bytes.count >= 12 and
                cast(string, bytes[0 until 4]) == "RIFF" and
                cast(string, bytes[8 until 12]) == "WEBP"
        {
            extension = ".webp"
        }

        var name = Format.toString("scope-artwork-%", Guid64.random())
        name += extension
        let file = Path.combine(Env.getSpecialDirectory(.Temp), name)
        var ownsTemporary = false
        defer
        {
            if ownsTemporary
            {
                discard catch File.delete(file)
            }
        }

        var output = try File.open(file, .CreateNew, .Write, .Delete)
        ownsTemporary = true
        discard try output.writeAll(bytes)
        output.close()
        return try .service.render(file)
    }

    mtd opDrop()
    {
        .wait()
        if not .temporary.isEmpty()
        {
            catch File.delete(.temporary)
        }
    }
}
