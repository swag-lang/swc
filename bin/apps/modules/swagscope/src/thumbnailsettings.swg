#global internal

using Core, Gui

private func thumbnailSettingsSchema()->Guid128 => expect Guid128.parse("f070a623-98aa-49b6-bf86-75ed73f0ab81")

// The preview cache distinguishes the source of media artwork.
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
}

impl ThumbnailSettings
{
    func capture(window: *ViewerWindow,
                 entry: maybe *const ExplorerEntry = null,
                 localArtworkOnly = false,
                 previewEpoch: u64 = 0)->String
    {
        var settings: ThumbnailSettings
        settings.onlineMovies     = window.onlineMovies
        settings.movieDetection   = Viewers.Film.g_MovieDetectionSettings
        settings.localArtworkOnly = localArtworkOnly
        settings.onlineMusic      = window.onlineMusic
        settings.previewEpoch     = previewEpoch
        if window.onlineMovies
        {
            settings.movieLanguage = window.app().language()
            var token = tmdbStoredCredential("tmdb.token")
            var key   = tmdbStoredCredential("tmdb.key")
            if token.isEmpty()
            {
                token = Env.variable("SWAG_SCOPE_TMDB_TOKEN")
            }

            if key.isEmpty()
            {
                key = Env.variable("SWAG_SCOPE_TMDB_KEY")
            }

            settings.movieProviderStamp = Hash.hash64(Format.toString("%:%", token, key))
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
