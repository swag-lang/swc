#global internal

using Core, Gui

private func thumbnailSettingsSchema()->Guid128 => expect Guid128.parse("f070a623-98aa-49b6-bf86-75ed73f0ab81")

enum ThumbnailPalette
{
    Neutral
    Encre
    Papier
}

func thumbnailPalette(colors: *const ThemeColors)->ThumbnailPalette
{
    return colors.view_Bk.relativeLuminance() > 0.5 ? .Papier : .Encre
}

// The preview cache distinguishes media artwork and the palette of reader-rendered previews.
struct ThumbnailSettings
{
    onlineMovies:        bool
    movieDetection:      Viewers.Film.MovieDetectionSettings
    localArtworkOnly:    bool
    onlineMusic:         bool
    movieLanguage:       String
    movieProviderStamp:  u64
    musicId:             String
    choiceSize:          u64
    choiceCreationStamp: u64
    choiceModifiedStamp: u64
    previewEpoch:        u64
    palette:             ThumbnailPalette
}

impl ThumbnailSettings
{
    func capture(window: *ViewerWindow,
                 entry: maybe *const ExplorerEntry = null,
                 localArtworkOnly = false,
                 previewEpoch: u64 = 0,
                 includeTheme = true)->String
    {
        var settings: ThumbnailSettings
        settings.onlineMovies     = window.onlineMovies
        settings.movieDetection   = Viewers.Film.g_MovieDetectionSettings
        settings.localArtworkOnly = localArtworkOnly
        settings.onlineMusic      = window.onlineMusic
        settings.previewEpoch     = previewEpoch
        settings.palette          = includeTheme ? thumbnailPalette(window.themeColors()) : .Neutral
        if window.onlineMovies
        {
            settings.movieLanguage      = window.app().language()
            settings.movieProviderStamp = tmdbCredentialStamp()
        }

        if entry
        {
            settings.musicId = window.privacy.selectedMusicId(entry)
            if not settings.musicId.isEmpty()
            {
                settings.choiceSize = entry.size
                settings.choiceCreationStamp = entry.creationStamp
                settings.choiceModifiedStamp = entry.modifiedStamp
            }
        }

        return settings.encode()
    }

    // Returns the part of `settings` that changes the preview of `media`, the file a preview is
    // drawn from. Only a sound or a video can take catalog artwork, so a document, a picture or a
    // model keeps its cached preview when online artwork, its language or its credentials change.
    func cacheIdentity(settings: string, media: string, themed = false)->String
    {
        var full = catch decode(settings) { return String.from(settings) }
        var kept: ThumbnailSettings
        kept.previewEpoch = full.previewEpoch
        kept.palette      = themed ? full.palette : .Neutral
        if albumAudio(media)
        {
            kept.onlineMusic         = full.onlineMusic
            kept.localArtworkOnly    = full.onlineMusic and full.localArtworkOnly
            kept.musicId             = #move full.musicId
            kept.choiceSize          = full.choiceSize
            kept.choiceCreationStamp = full.choiceCreationStamp
            kept.choiceModifiedStamp = full.choiceModifiedStamp
        }
        else if full.onlineMovies and full.movieDetection.nameMatches(media)
        {
            kept.onlineMovies       = true
            kept.localArtworkOnly   = full.localArtworkOnly
            kept.movieDetection     = #move full.movieDetection
            kept.movieLanguage      = #move full.movieLanguage
            kept.movieProviderStamp = full.movieProviderStamp
        }

        var identity = kept.encode()
        let neutral: ThumbnailSettings
        if identity == neutral.encode()
        {
            identity.clear()
        }

        // Model previews use studio lighting without the viewer's screen-space passes.
        if Prism.Scene.canLoad(media)
        {
            identity += "\nprism-studio-2"
        }
        else if Path.hasExtension(media, ".pdf")
        {
            identity += "\npdf-page-preview-2"
        }
        else if albumAudio(media)
        {
            identity += "\naudio-waveform-2"
        }

        return identity
    }

    mtd const encode()->String
    {
        let bytes = expect Serialization.TagBin.encodeNamed(me, ThumbnailSettings, thumbnailSettingsSchema())
        return String.from(cast(string, bytes.toSlice()))
    }

    func decode(bytes: string)->ThumbnailSettings fail
    {
        if not bytes.count
        {
            return {}
        }

        let payload = cast([..] const u8, bytes)
        var settings: ThumbnailSettings
        try Serialization.TagBin.decodeNamed(payload, ref settings, ThumbnailSettings, thumbnailSettingsSchema())
        return settings
    }

    // A file can be replaced after the listing was populated and before its job starts.
    mtd choiceMatches(file: *const File.FileInfo)->bool
    {
        return .choiceSize == file.size and
               .choiceCreationStamp == Hash.hash64(file.creationTime) and
               .choiceModifiedStamp == Hash.hash64(file.lastWriteTime)
    }
}
