#global internal

using Core, Pixel, Gui, Video, Audio, Swagscope.Viewers

func albumAudio(file: string)->bool => Path.hasExtension(file, ".mp3") or Path.hasExtension(file, ".flac")

func folderAlbumTrack(inside: [..] const File.FileInfo)->String
{
    var tracks = 0_u64
    var first: String
    for ref file in inside where not file.isDirectory() and albumAudio(file.fullName)
    {
        tracks += 1
        if first.isEmpty()
        {
            first = file.fullName
        }
    }

    return tracks and tracks * 2 >= inside.count ? #move first : String{}
}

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

// A file without an image is remembered as a one-pixel image carrying this tag, so a file
// without previewable content or a damaged document is not parsed again on every visit. The entry follows
// the file: once the file changes, its key changes and it is tried again.
const PreviewFailedTag = "PreviewFailed"

enum ThumbnailFailure
{
    None
    Unavailable
    TooLarge
    Limit
    Error
}

func thumbnailFailureLabel(reason: ThumbnailFailure)->string
{
    let strings = appStrings()
    switch #complete reason
    {
    case .None, .Unavailable: return ""
    case .TooLarge: return strings.explore_PreviewTooLarge
    case .Limit:    return strings.explore_PreviewLimit
    case .Error:    return strings.explore_PreviewError
    }
}

private func thumbnailFailure(error: maybe any)->ThumbnailFailure
{
    if not error
    {
        return .Unavailable
    }

    if error is Errors.OverflowError
    {
        return .TooLarge
    }

    return error is Viewers.Archive.PreviewLimit ? ThumbnailFailure.Limit : .Error
}

func cachedThumbnailFailure(image: *const Image)->ThumbnailFailure
{
    for ref record in image.metadata where record.isTag(cast([..] const u8, PreviewFailedTag))
    {
        switch cast(string, record.value.toSlice())
        {
        case "unavailable":
            return .Unavailable

        case "too-large":
            return .TooLarge

        case "limit":
            return .Limit

        default:
            return .Error     // Older markers had only a flag.
        }
    }

    return .None
}

private func failedPreview(reason: ThumbnailFailure)->Image
{
    var image = Image.create(1, 1, .RGBA8)
    var record: ImageMetadata
    record.tag = PreviewFailedTag
    switch #complete reason
    {
    case .Unavailable:  record.value = "unavailable"
    case .TooLarge:     record.value = "too-large"
    case .Limit:        record.value = "limit"
    case .None, .Error: record.value = "error"
    }

    image.metadata.add(#move record)
    return image
}

// A folder's mosaic carries one line per slot it shows: `image`, `folder` or `file:` and the
// item's name, after a first line with how many items the folder holds.
const FolderMosaicTag      = "Folder"
const FolderMosaicWholeTag = "FolderWholePicture"
const FolderMosaicSide     = 96_s32

// What a folder's mosaic says of the folder, read back from the image beside its pixels.
struct FolderMosaic
{
    held:         u64 = Swag.U64.Max
    count:        u64
    kinds:        [4] FolderMosaicKind
    names:        [4] String
    wholePicture: bool
}

impl FolderMosaic
{
    // Whether the image it was read from is no picture of a folder.
    mtd const isEmpty()->bool => .held == Swag.U64.Max and .count == 0 and not .wholePicture
}

enum FolderMosaicKind
{
    Image
    Folder
    File
}

// Reads the slots of a folder's mosaic; `held` stays `Swag.U64.Max` for any other image.
func folderMosaic(image: *const Image)->FolderMosaic
{
    var result: FolderMosaic
    for ref record in image.metadata
    {
        if record.isTag(cast([..] const u8, FolderMosaicWholeTag))
        {
            result.wholePicture = true
            continue
        }

        if not record.isTag(cast([..] const u8, FolderMosaicTag))
        {
            continue
        }

        var first = true
        for line in Tokenize.split(cast(string, record.value.toSlice()), '\n'_rune)
        {
            if first
            {
                result.held = catch StrConv.toU64(line) orelse 0
                first       = false
                continue
            }

            if result.count >= 4
            {
                break
            }

            if line == "image"
            {
                result.kinds[result.count] = .Image
            }
            else if line == "folder"
            {
                result.kinds[result.count] = .Folder
            }
            else
            {
                result.kinds[result.count] = .File
                result.names[result.count] = String.from(line[5 to])
            }

            result.count += 1
        }
    }

    return result
}

// An atlas row starts at the bottom of the image, so the first two slots go in the upper half.
private func addMosaicPicture(atlas, thumbnail: *Image, slot: u64)
{
    let side = FolderMosaicSide
    thumbnail.convertTo(.RGBA8)
    thumbnail.cover(side, side)
    atlas.mix(deref thumbnail, cast(s32, slot % 2) * side, cast(s32, 1 - slot / 2) * side)
}

// A lone picture among the visible slots keeps its whole thumbnail. Multiple pictures use square
// slots in name order. A folder holding more than four items shows three and counts the rest.
private func composeFolderMosaic(folder: string, inside: Array!{File.FileInfo}, service: *ThumbnailService, settings: string, privacy: File.MountPrivacy)->Image
{
    var items: Array!{u64}
    for ref info, index in inside
    {
        let name = Path.fileName(info.fullName) orelse ""
        if name.count and name[0] != '.'_u8 and not info.attributes.has(.Hidden)
        {
            items.add(index)
        }
    }

    items.sort(func|ref inside|(a, b)->s32
    {
        return Text.compareNames(Path.fileName(inside[a].fullName) orelse "", Path.fileName(inside[b].fullName) orelse "")
    })

    let shown = Math.min(items.count, items.count > 4 ? 3 : 4)
    var key   = Format.toString("folder-mosaic-2\n%", items.count)
    for index in shown
    {
        let info = ref inside[items[index]]
        key += Format.toString("\n%\n%\n%", info.fullName, info.size, Hash.hash64(info.lastWriteTime))
    }

    let cache = catch ThumbnailCache.key(folder, key, settings: settings, privacy: privacy) orelse {}
    var image = ThumbnailCache.read(cache)
    if image.isValid() and folderMosaic(ref image).held != Swag.U64.Max
    {
        return image
    }

    let side = FolderMosaicSide
    image = Image.create(side * 2, side * 2, .RGBA8)
    var slots    = Format.toString("%", items.count)
    var complete = true
    var firstPicture: Image
    var firstSlot, pictureCount: u64
    for index in shown
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let info = ref inside[items[index]]
        if info.isDirectory()
        {
            slots += "\nfolder"
            continue
        }

        // A folder reuses the previews its files already have. Only a picture is drawn here, and
        // its preview is kept for its own tile; a film, a scene or a document waits for its tile,
        // and the mosaic is composed again once it has one.
        let childKey  = catch ThumbnailCache.key(info.fullName, settings: ThumbnailSettings.cacheIdentity(settings, info.fullName), privacy: privacy) orelse {}
        var thumbnail = ThumbnailCache.read(childKey)
        if not thumbnail.isValid() and service.isPicture(info.fullName)
        {
            thumbnail = catch service.render(info.fullName) orelse {}
            if thumbnail.isValid() and not Swag.isCancelled()
            {
                ThumbnailFraming.labelImage(ref thumbnail)
                catch ThumbnailCache.write(childKey, ref thumbnail, info.fullName, privacy)
            }
        }
        else if not thumbnail.isValid() and not albumAudio(info.fullName)
        {
            complete = false
        }

        if not thumbnail.isValid() or thumbnail.width <= 1 or thumbnail.height <= 1
        {
            slots += Format.toString("\nfile:%", Path.fileName(info.fullName) orelse "")
            continue
        }

        if pictureCount == 0
        {
            firstPicture = #move thumbnail
            firstSlot    = index
        }
        else
        {
            if pictureCount == 1
            {
                addMosaicPicture(ref image, ref firstPicture, firstSlot)
            }

            addMosaicPicture(ref image, ref thumbnail, index)
        }

        pictureCount += 1
        slots        += "\nimage"
    }

    if pictureCount == 1
    {
        image = #move firstPicture
        image.metadata.clear()
        image.metadata.add(ImageMetadata{tag: FolderMosaicWholeTag, value: "1"})
    }

    var record: ImageMetadata
    record.tag   = FolderMosaicTag
    record.value = slots
    image.metadata.add(#move record)
    if complete and not Swag.isCancelled()
    {
        catch ThumbnailCache.write(cache, ref image, folder, privacy)
    }

    return image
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
    archiveRecord:   u64
    archivePool:     maybe *Viewers.Archive.PreviewPool
    archiveRange:    Viewers.Archive.MemberRange
    linkTarget:      String
    entry:           Viewers.Archive.ZipEntry
    service:         ThumbnailService
    image:           Image
    framing:         ThumbnailFraming
    temporary:       String
    error:           String
    failure:         ThumbnailFailure
    poolBusy:        bool     // Other previews hold the decode work this one needs; trying again later can succeed.
    index:           u64
    generation:      u64
    opening:         bool
    openAction:      maybe WndId     // External launch to perform on the Explorer's thread.
    recentFile:      bool            // Home already knows this path is a file.
    foundPoster:     bool            // Prefers the poster the Explorer already found, without asking the catalogs.
    cachedOnly:      bool            // Reads the last local preview without opening the source.
    online:          bool            // Resolves final artwork before an eligible film is published.
    needsOnline:     bool
    durationHint:    u64      // Metadata-only movie classification, before any frame is decoded.
    folderMosaic:    bool     // A folder that is not an album is pictured by its first items.
    musicArtwork:    bool     // Album and cover boards present artwork instead of the sound panel.
    settings:        String
    themeSensitive:  bool
    preferredReader: String
    readerKey:       String
    previewIndex:    maybe *const ViewerPluginRegistry
    privacy:         File.MountPrivacy
}

impl ExplorerPreview
{
    mtd start(owner: *Wnd, durationHint: u64 = 0, executor: maybe *Swag.Executor = null)
    {
        .durationHint   = durationHint
        .image          = {}
        .framing        = {}
        .needsOnline    = false
        .themeSensitive = false
        .preferredReader.clear()
        .readerKey.clear()
        .previewIndex = null
        .archiveRange = {}
        .linkTarget.clear()
        .error.clear()
        .failure  = .None
        .poolBusy = false
        .clearTemporary()
        .archivePool    = null
        .service.models = null
        var worker = executor
        if let window = maybeViewerWindowFor(owner)
        {
            .previewIndex = ref window.index
            if not .opening and
               not .cachedOnly and
               not .folderMosaic and
               .mediaFile.isEmpty() and
               .archivePath.isEmpty()
            {
                .preferredReader = window.fileViewer(.path)
            }

            .themeSensitive = not .opening and
                              not .folderMosaic and
                              not .musicArtwork and
                              .mediaFile.isEmpty() and
                              thumbnailUsesTheme(ref window.index, .path)
            if not .archivePath.isEmpty()
            {
                .archivePool = ref window.archivePreviews
            }

            // Each model preview imports a scene and opens a Vulkan device. Share one worker
            // across the workspace, leaving the ordinary thumbnail pool available.
            var plugin: u64
            let known = not .opening and
                        not .cachedOnly and
                        not .folderMosaic and
                        window.index.namePlugin(.path, ref plugin)
            if known and window.index.plugins[plugin].key == "model"
            {
                let modelWorker = window.workspace ? ref window.workspace.modelPreviews : ref window.modelPreviews
                if not modelWorker.executor.isStarted()
                {
                    modelWorker.executor.start(.Background)
                }

                .service.models = modelWorker
                worker = ref modelWorker.executor
            }
        }

        let operation = me
        .submit(func|operation|()
        {
            catch operation.produce() as e
            {
                operation.error    = Viewers.Archive.previewFailureText(e)
                operation.poolBusy = Viewers.Archive.isSharedWorkFailure(e)
                if not operation.opening and not operation.image.isValid()
                {
                    operation.failure = thumbnailFailure(e)
                }
            }

            if not operation.opening and not Swag.isCancelled() and operation.image.isValid()
            {
                operation.framing = ThumbnailFraming.fromImage(ref operation.image)
            }
        },
                owner,
                priority: .opening ? Swag.TaskPriority.Normal : Swag.TaskPriority.Background,
                executor: worker)
    }

    mtd clearTemporary()
        where ends any Archive.PreviewPool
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

        let snapshot = try ThumbnailSettings.decode(.settings)
        .service.palette = snapshot.palette
        if .cachedOnly
        {
            let palette = .themeSensitive ? .service.palette : .Neutral
            .image = ThumbnailCache.readRecentFile(.path, palette)
            if not .foundPoster and onlinePreviewStamped(ref .image)
            {
                .image = {}
            }

            return
        }

        if .recentFile and not recentPreviewSourceExists(.path)
        {
            return
        }

        // Old entries are swept once a session, after a preview is published rather than before.
        defer
        {
            if not .opening
            {
                ThumbnailCache.pruneOnce()
            }
        }

        if not .archivePath.isEmpty() and .entry.isLink()
        {
            .linkTarget = try Viewers.Archive.Zip.loadLinkTarget(.archivePath, ref .entry, ref .archiveRange, .archiveVersion)
            return
        }

        // A visible folder can discover its album before the listing details arrive.
        if not .recentFile and
           .archivePath.isEmpty() and
           .mediaFile.isEmpty() and
           Directory.exists(.path)
        {
            let inside = try Directory.enumerate(.path, {})
            .mediaFile = folderAlbumTrack(inside.toSlice())
            if .mediaFile.isEmpty()
            {
                if .folderMosaic and not .opening
                {
                    .image = composeFolderMosaic(.path, inside, ref .service, .settings, .privacy)
                }

                return
            }
        }

        let directFile = .archivePath.isEmpty() and .mediaFile.isEmpty()
        let source     = .archivePath.isEmpty() ? .path.toString() : .archivePath.toString()
        let media      = .mediaFile.isEmpty() ? .path.toString() : .mediaFile.toString()
        let album      = (.musicArtwork or not .mediaFile.isEmpty()) and albumAudio(media)
        var member     = String.from(.archivePath.isEmpty() ? "" : .path.toString())
        if not .opening and .archivePath.isEmpty() and .previewIndex
        {
            .readerKey      = .previewIndex.previewReader(media, media, .preferredReader)
            .themeSensitive = directFile and not album and thumbnailKindUsesTheme(.readerKey)
            if not .preferredReader.isEmpty()
            {
                member += Format.toString("\nreader=%", .readerKey)
            }
        }

        let localArtwork = .archivePath.isEmpty() ? localAlbumArtwork(media) : String.from("")
        if not localArtwork.isEmpty()
        {
            let info = catch File.info(localArtwork) orelse {}
            member += Format.toString("\n%\n%\n%", localArtwork, info.size, Hash.hash64(info.lastWriteTime))
        }

        if .foundPoster and not .opening and .readCatalogPreview(source, member)
        {
            return
        }

        var cache: String
        let identity = ThumbnailSettings.cacheIdentity(.settings, media, themed: .themeSensitive and .mediaFile.isEmpty())
        if not .opening
        {
            cache    = catch ThumbnailCache.key(source, member, settings: identity, privacy: .privacy) orelse {}
            .image   = ThumbnailCache.read(cache)
            .failure = cachedThumbnailFailure(ref .image)
            if .failure != .None
            {
                .image = {}
                return
            }

            if directFile and not album and .image.isValid()
            {
                let palette = .themeSensitive ? .service.palette : .Neutral
                catch ThumbnailCache.rememberFile(source, cache, palette)
            }

            if .image.isValid() and (.online and onlinePreviewStamped(ref .image))
            {
                return
            }

            if .image.isValid() and not .online
            {
                let settings = try ThumbnailSettings.decode(.settings)
                .needsOnline = (.readerKey != "sound" or album) and
                               .archivePath.isEmpty() and
                               onlinePreviewWanted(media, ref settings, thumbnailDuration(ref .image)) and
                               not onlinePreviewStamped(ref .image)
                return
            }
        }

        var file = String.from(media)
        if not .archivePath.isEmpty()
        {
            if .openAction == ViewerCommands.OpenDefault or .openAction == ViewerCommands.OpenWith
            {
                let extension = Path.extension(.path) orelse ".bin"
                var name      = Format.toString("scope-preview-%", Guid64.random())
                name += extension
                if extension.count > 24 or not Path.isValidFileName(name)
                {
                    name = Format.toString("scope-preview-%.bin", Guid64.random())
                }

                let temporary = Path.combine(Env.getSpecialDirectory(.Temp), name)
                .archiveBudget = try .archiveBudget.extractEntry(.archivePath, ref .entry, temporary, ref .archiveRange, .archivePool, .archiveVersion)
                .temporary     = temporary
            }
            else if let pool = .archivePool
            {
                .temporary = try .archiveBudget.openEntry(.archivePath, ref .entry, pool, ref .archiveRange, .archiveVersion)
            }
            else
            {
                fail Errors.BadParameterError{}
            }

            file = .temporary
            if not .opening and .previewIndex
            {
                .readerKey = .previewIndex.previewReader(file, .path, "")
            }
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
               .readerKey != "sound" and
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
                .needsOnline = .archivePath.isEmpty() and
                               (.readerKey != "sound" or album) and
                               onlinePreviewWanted(file, ref settings, .durationHint)
                if .needsOnline and not album
                {
                    return
                }

                if album
                {
                    if not localArtwork.isEmpty()
                    {
                        .image = catch .service.render(localArtwork) orelse {}
                    }

                    if not .image.isValid()
                    {
                        .image = Viewers.Sound.coverThumbnail(file, 320)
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
                    .image = catch .service.render(file, .readerKey) into failure orelse {}
                    .error = Viewer.failureText(failure.value())
                    if not .image.isValid()
                    {
                        .failure = thumbnailFailure(failure.value())
                    }

                    .needsOnline = .readerKey != "sound" and
                                   .archivePath.isEmpty() and
                                   onlinePreviewWanted(file, ref settings, thumbnailDuration(ref .image))
                }

                ThumbnailFraming.labelImage(ref .image)
                let current = catch ThumbnailCache.key(source, member, settings: identity, privacy: .privacy) orelse {}
                if .image.isValid() and not Swag.isCancelled() and cache == current
                {
                    .savePreview(source, cache, directFile and not album)
                }
                else if not .image.isValid() and
                        not .needsOnline and
                        not Swag.isCancelled() and
                        cache == current
                {
                    let failed = failedPreview(.failure)
                    catch ThumbnailCache.write(cache, ref failed, source, .privacy)
                }

                return
            }

            var movie:     OnlineMovie
            var music:     OnlineMusic
            var musicTags: SoundTags
            var localDuration = Math.max(.durationHint, thumbnailDuration(ref .image))
            var posterLoaded  = false
            if not localDuration and album
            {
                localDuration = localSoundDuration(file)
            }

            var providerFailed    = false
            var providerAttempted = false
            if .readerKey != "sound" and
               settings.onlineMovies and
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
                    album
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
                if album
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
                    .image = try .service.render(file, .readerKey)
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
                movie.label(ref .image, posterLoaded ? .Poster : .Frame)
            }
            else if not music.id.isEmpty() and .image.isValid()
            {
                music.label(ref .image, ref musicTags)
            }
            else if settings.onlineMusic and
                    not settings.localArtworkOnly and
                    album and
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
            let current = catch ThumbnailCache.key(source, member, settings: identity, privacy: .privacy) orelse {}
            if not .needsOnline and not providerFailed and not Swag.isCancelled() and cache == current
            {
                .savePreview(source, cache, directFile and not album)
            }
        }
    }

    // Home asks the catalogs nothing, but a poster that the Explorer already found is the picture of
    // the film: a frame must neither replace it nor be remembered in its place.
    private mtd readCatalogPreview(source, member: string)->bool
    {
        var settings = catch ThumbnailSettings.decode(.settings) { return false }
        if not settings.onlineMovies or albumAudio(source)
        {
            return false
        }

        settings.localArtworkOnly = false
        let identity = ThumbnailSettings.cacheIdentity(settings.encode(), source, themed: .themeSensitive)
        let cache    = catch ThumbnailCache.key(source, member, settings: identity, privacy: .privacy) orelse {}
        var image    = ThumbnailCache.read(cache)
        if not image.isValid() or not onlinePreviewStamped(ref image)
        {
            return false
        }

        .image = #move image
        let palette = .themeSensitive ? .service.palette : .Neutral
        catch ThumbnailCache.rememberFile(source, cache, palette)
        return true
    }

    private mtd savePreview(source, cache: string, directFile: bool)
    {
        catch
        {
            try ThumbnailCache.write(cache, ref .image, source, .privacy)
            if directFile and File.exists(cache)
            {
                let palette = .themeSensitive ? .service.palette : .Neutral
                try ThumbnailCache.rememberFile(source, cache, palette)
            }
        }
    }

    // Decode remote bytes in the same background task as local previews. The bytes are a poster or a
    // cover, so their own picture reader draws them, never the one of the film or of the song.
    mtd renderOnlineImage(bytes: [..] const u8)->Image fail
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

// The logical-drive list can rule out a missing drive letter without opening a path on it.
private func recentPreviewSourceExists(path: string)->bool
{
    #static if #os == Swag.TargetOs.Windows
    {
        if Path.rootLength(path) == 3 and path[1] == ':'
        {
            let drives = catch Directory.drives() { return File.exists(path) }
            for drive in drives where Path.equals(drive.toString()[until 2], path[until 2])
            {
                return File.exists(path)
            }

            return false
        }
    }

    return File.exists(path)
}
