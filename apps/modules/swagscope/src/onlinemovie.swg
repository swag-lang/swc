#global internal

using Core, Net, Pixel, Video

struct MovieQuery
{
    title: String
    year:  String
}

struct WikiImage
{
    source: String
    width:  u32
    height: u32
}

struct WikiPageProperties
{
    #[Serialization.Key("wikibase_item")]
    id: String
    disambiguation: String
}

struct WikiPage
{
    title:       String
    description: String
    extract:     String
    thumbnail:   WikiImage
    pageprops:   WikiPageProperties
}

struct WikiPageList
{
    pages: Array!{WikiPage}
}

struct MovieSearch
{
    query: WikiPageList
}

struct WikiValue
{
    value: String
}

struct WikiMovieRow
{
    directorLabel: WikiValue
    castLabel:     WikiValue
    genreLabel:    WikiValue
    score:         WikiValue
    scoreDate:     WikiValue
}

struct WikiRows
{
    bindings: Array!{WikiMovieRow}
}

struct WikiDetails
{
    results: WikiRows
}

// Catalogues vary in punctuation and spacing; retain every letter and digit when comparing titles.
func normalizedMovieTitle(value: string)->String
{
    let lower = String.from(value).toLower(.Unicode)
    var result: String
    for character in lower
    {
        if Unicode.isLetterOrDigit(character)
        {
            result.append(character)
        }
    }

    return result
}

// Uses edit distance only after punctuation and spacing have been removed from both titles.
func movieTitleDistance(left, right: string)->u64
{
    if left.count == 0
    {
        return right.count
    }

    if right.count == 0
    {
        return left.count
    }

    var costs: Array!{u64}
    costs.resize(right.count + 1)
    for index in right.count + 1
    {
        costs[index] = index
    }

    for leftIndex in left.count
    {
        var diagonal = costs[0]
        costs[0] = leftIndex + 1
        for rightIndex in right.count
        {
            let previous     = costs[rightIndex + 1]
            let substitution = diagonal + (left[leftIndex] == right[rightIndex] ? 0 : 1)
            costs[rightIndex + 1] = Math.min(Math.min(costs[rightIndex] + 1, previous + 1), substitution)
            diagonal = previous
        }
    }

    return costs[right.count]
}

// Films of one title and one year are told apart only when one of them is far better known, such
// as a feature beside a short of the same name: this many votes, and this many times the others'.
const MovieKnownVotes = 100_u32
const MovieVotesRatio = 10_u64

// Keep short titles exact; longer titles can tolerate one or two mistyped characters.
func movieTitleDistanceLimit(title: string)->u64
{
    if title.count < 6
    {
        return 0
    }

    return title.count < 16 ? 1 : 2
}

// One film of the Apple iTunes Search API, as much of it as Scope reads.
struct AppleMovie
{
    trackName:        String
    trackViewUrl:     String
    releaseDate:      String
    artworkUrl100:    String
    longDescription:  String
    primaryGenreName: String
}

struct AppleSearch
{
    results: Array!{AppleMovie}
}

struct TmdbMovie
{
    id:    u64
    title: String
    #[Serialization.Key("original_title")]
    originalTitle: String
    overview:      String
    #[Serialization.Key("release_date")]
    releaseDate: String
    #[Serialization.Key("poster_path")]
    posterPath: String
    #[Serialization.Key("vote_average")]
    voteAverage: f64
    #[Serialization.Key("vote_count")]
    voteCount: u32
}

struct TmdbSearch
{
    results: Array!{TmdbMovie}
}

struct TmdbGenre
{
    name: String
}

struct TmdbCastMember
{
    name: String
}

struct TmdbCrewMember
{
    name: String
    job:  String
}

struct TmdbCredits
{
    #[Serialization.Key("cast")]
    castMembers: Array!{TmdbCastMember}
    crew:        Array!{TmdbCrewMember}
}

struct TmdbMovieDetails
{
    genres:  Array!{TmdbGenre}
    credits: TmdbCredits
}

func tmdbSettingsDirectory()->String => Path.combine(Env.getSpecialDirectory(.UserAppData), "Swag", "scope")

func tmdbStoredCredential(name: string, directory: string = "")->String
{
    let root = directory.count ? String.from(directory) : tmdbSettingsDirectory()
    let path = Path.combine(root, name)
    if not File.exists(path)
    {
        return {}
    }

    let value = catch File.readAllText(path) { return {} }
    return Latin1.trim(value.toString())
}

func validTMDBToken(token: string)->bool
{
    if token.count < 20 or token.count > 1024
    {
        return false
    }

    for byte in token where not Latin1.isLetterOrDigit(byte) and byte != '-' and byte != '_' and byte != '.'
    {
        return false
    }

    return true
}

func validTMDBKey(key: string)->bool
{
    if key.count != 32
    {
        return false
    }

    for byte in key where not Latin1.isHexDigit(byte)
    {
        return false
    }

    return true
}

// The identity of the configured TMDB credentials, which thumbnail keys of films carry. It is read
// once and again only after credentials are saved, so asking for it costs no file access.
private var g_TMDBStampLock:  Swag.Mutex
private var g_TMDBStamp:      u64
private var g_TMDBStampKnown: bool

func tmdbCredentialStamp()->u64
{
    g_TMDBStampLock.lock()
    defer g_TMDBStampLock.unlock()
    if not g_TMDBStampKnown
    {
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

        g_TMDBStamp      = Hash.hash64(Format.toString("%:%", token, key))
        g_TMDBStampKnown = true
    }

    return g_TMDBStamp
}

private func forgetTMDBCredentialStamp()
{
    g_TMDBStampLock.lock()
    g_TMDBStampKnown = false
    g_TMDBStampLock.unlock()
}

func saveTMDBCredentials(directory, token, key: string, clear: bool) fail
{
    defer forgetTMDBCredentialStamp()
    let tokenPath = Path.combine(directory, "tmdb.token")
    let keyPath   = Path.combine(directory, "tmdb.key")
    if clear
    {
        if File.exists(tokenPath)
        {
            try File.delete(tokenPath)
        }

        if File.exists(keyPath)
        {
            try File.delete(keyPath)
        }

        return
    }

    if (token.count and not validTMDBToken(token)) or (key.count and not validTMDBKey(key))
    {
        fail Errors.InvalidFormatError{}
    }

    if not token.count and not key.count
    {
        return
    }

    try Directory.create(directory, recurse: true)
    if token.count
    {
        try File.writeAllTextAtomic(tokenPath, token)
    }

    if key.count
    {
        try File.writeAllTextAtomic(keyPath, key)
    }
}

private const AppleCatalogueHost = "itunes.apple.com"

struct MovieSource
{
    // Empty wikiHost selects the Wikipedia language; tests can supply a local service.
    wikiHost:  string         = ""
    tmdbHost:  string         = "api.themoviedb.org"
    tmdbToken: string         = ""
    tmdbKey:   string         = ""
    useLocalCredentials: bool = true
    appleHost: string         = AppleCatalogueHost
    dataHost:  string         = "query.wikidata.org"
    imageHost: string         = ""
    port:      u16            = 443
    secure:    bool           = true
}

struct OnlineMovie
{
    id:           String
    title:        String
    overview:     String
    releaseDate:  String
    director:     String
    actors:       String
    genre:        String
    imdbRating:   String
    ratingSource: String
    ratingDate:   String
    posterUrl:    String
    articleUrl:   String
    sources:      String     // Who said what is shown, for the attribution line: Apple, Wikipedia, Wikidata.
}

private var g_MovieLookupLock: Swag.Mutex

// Keep Apple catalogue requests within its approximate limit of twenty per minute.
private var g_AppleLastRequest: u64
const AppleRequestSpacing = 3000_u64     // Milliseconds between two questions to the Apple catalogue.

// Waiting workers can retire promptly when a navigation change cancels their task.
func lockMediaLookup(mutex: *Swag.Mutex)->bool
{
    while not mutex.tryLock()
    {
        if Swag.isCancelled()
        {
            return false
        }

        Threading.Thread.sleep(50_ms)
    }

    if Swag.isCancelled()
    {
        mutex.unlock()
        return false
    }

    return true
}

const MovieTitleTag        = "ScopeWikiTitle"
const MovieImdbRatingTag   = "ScopeWikiIMDbRating"
const MovieRatingSourceTag = "ScopeMovieRatingSource"
const MovieDirectorTag     = "ScopeWikiDirector"
const MovieCastTag         = "ScopeWikiCast"
const MovieGenreTag        = "ScopeMovieGenre"
const MovieDateTag         = "ScopeWikiDate"
const MovieOverviewTag     = "ScopeWikiOverview"
const MovieSourceTag       = "ScopeWikiSource"
const MovieCachedAtTag     = "ScopeWikiCachedAt"
const MovieSourcesTag      = "ScopeMovieSources"
const MoviePreviewTag      = "ScopeMoviePreview"

enum MoviePreviewKind { Unknown, Poster, Frame }

struct MovieSummary
{
    title:        String
    imdbRating:   String
    ratingSource: String
    director:     String
    actors:       String
    genre:        String
    date:         String
    overview:     String
    source:       String
    sources:      String
    preview:      MoviePreviewKind
}

// Provider text is data: it is shown literally, and brings no layout control of its own.
func safeMediaText(value: string)->String
{
    var result: #returntype
    for byte in value
    {
        if byte < ' ' or byte == 0x7F
        {
            result.append(' '_u8)
        }
        else
        {
            result.append(byte)
        }
    }

    return result
}

impl MovieSummary
{
    mtd const isEmpty()->bool =>
        .title.isEmpty() and
        .imdbRating.isEmpty() and
        .ratingSource.isEmpty() and
        .director.isEmpty() and
        .actors.isEmpty() and
        .genre.isEmpty() and
        .date.isEmpty() and
        .overview.isEmpty() and
        .source.isEmpty() and
        .sources.isEmpty() and
        .preview == .Unknown

    func fromImage(image: *const Image)->MovieSummary
    {
        var result: #returntype
        for ref record in image.metadata
        {
            let value = cast(string, record.toSlice())
            if record.isTag(cast([..] const u8, MovieTitleTag))
            {
                result.title = value
            }
            else if record.isTag(cast([..] const u8, MovieImdbRatingTag))
            {
                result.imdbRating = value
            }
            else if record.isTag(cast([..] const u8, MovieRatingSourceTag))
            {
                result.ratingSource = value
            }
            else if record.isTag(cast([..] const u8, MovieDirectorTag))
            {
                result.director = value
            }
            else if record.isTag(cast([..] const u8, MovieCastTag))
            {
                result.actors = value
            }
            else if record.isTag(cast([..] const u8, MovieGenreTag))
            {
                result.genre = value
            }
            else if record.isTag(cast([..] const u8, MovieDateTag))
            {
                result.date = value
            }
            else if record.isTag(cast([..] const u8, MovieOverviewTag))
            {
                result.overview = value
            }
            else if record.isTag(cast([..] const u8, MovieSourceTag))
            {
                result.source = value
            }
            else if record.isTag(cast([..] const u8, MovieSourcesTag))
            {
                result.sources = value
            }
            else if record.isTag(cast([..] const u8, MoviePreviewTag))
            {
                switch value
                {
                case "poster": result.preview = .Poster
                case "frame":  result.preview = .Frame
                default:       break
                }
            }
        }

        return result
    }

    mtd const usesPoster()->bool
    {
        // Older thumbnails only recorded the film's catalogue attribution.
        return .preview == .Poster or (.preview == .Unknown and (not .sources.isEmpty() or not .source.isEmpty()))
    }

    mtd text()->String
    {
        if .title.isEmpty()
        {
            return {}
        }

        var result  = safeMediaText(.title)
        let strings = appStrings()
        if not .imdbRating.isEmpty()
        {
            let label = .ratingSource == "TMDB" ? strings.explore_TmdbRating : strings.explore_ImdbRating
            result += Format.toString("  ·  %", Format.toString(label, safeMediaText(.imdbRating)))
        }

        if not .date.isEmpty()
        {
            result += Format.toString("  ·  %", Format.toString(strings.explore_MovieDate, safeMediaText(.date)))
        }

        if not .director.isEmpty()
        {
            result += Format.toString("\n%", Format.toString(strings.explore_MovieDirector, safeMediaText(.director)))
        }

        if not .actors.isEmpty()
        {
            result += Format.toString("\n%", Format.toString(strings.explore_MovieCast, safeMediaText(.actors)))
        }

        if not .genre.isEmpty()
        {
            result += Format.toString("\n%", Format.toString(strings.explore_MovieGenre, safeMediaText(.genre)))
        }

        if not .overview.isEmpty()
        {
            result += Format.toString("\n%", Format.toString(strings.explore_MovieOverview, safeMediaText(.overview)))
        }

        if not .source.isEmpty()
        {
            result += Format.toString("\n%: %", safeMediaText(.sources), safeMediaText(.source))
        }

        return result
    }
}

private func addMovieTag(image: *Image, tag, value: string)
{
    if not value.count
    {
        return
    }

    var record: ImageMetadata
    record.tag   = tag
    record.value = value
    image.metadata.add(#move record)
}

func stampMovieCache(image: *Image)
    where ends image
{
    addMovieTag(image, MovieCachedAtTag, Format.toString("%", Time.Timestamp.utcNow().ticks))
}

func validWikiId(id: string)->bool
{
    if id.count < 2 or id.count > 16 or id[0] != 'Q'
    {
        return false
    }

    for c in id[1 to] where not Latin1.isDigit(c)
    {
        return false
    }

    return id[1] != '0'
}

// Returns the year `word` writes when a film can have been released in it, or zero.
private func movieYear(word: string)->u32
{
    if word.count != 4
    {
        return 0
    }

    for c in word where not Latin1.isDigit(c)
    {
        return 0
    }

    let year = cast(u32, word[0] - '0') * 1000 + cast(u32, word[1] - '0') * 100 + cast(u32, word[2] - '0') * 10 + cast(u32, word[3] - '0')
    return year >= 1888 and year <= 2099 ? year : 0
}

// Reports whether `word` is a tag a release name adds after the title: a resolution, a source or
// a codec.
private func isReleaseTag(word: string)->bool
{
    const Tags = ["480p", "576p", "720p", "1080p", "1080i", "2160p", "4k", "uhd", "hdr", "bluray", "brrip", "bdrip",
                  "dvdrip", "webrip", "web-dl", "webdl", "hdtv", "remux", "x264", "x265", "h264", "h265", "hevc", "xvid"]
    let lower = String.toLower(word)
    for tag in Tags where lower == tag
    {
        return true
    }

    return false
}

impl MovieQuery
{
    // Reads the title and the year a film's file name gives, as release names write them:
    // `Blade Runner (1982)`, `Blade.Runner.1982.Final.Cut.1080p` or `Blade_Runner_1080p`.
    //
    // Dots, underscores, spaces and brackets separate the words. The title runs until the year:
    // the last one that stands in brackets, before more words, or at the end of the name when it
    // is already past, so `Blade Runner 2049` and `Blade Runner 2049 (2017)` keep their number.
    // Without a year the title runs until the first release tag, such as `1080p`.
    func fromFile(path: string)->MovieQuery
    {
        let stem  = Path.fileNameWithoutExtension(path) orelse ""
        var words:     Array!{String}
        var bracketed: Array!{bool}
        var word:      String
        var depth = 0
        for byte in stem
        {
            let opens  = byte == '(' or byte == '['
            let closes = byte == ')' or byte == ']'
            if opens or closes or byte == '.' or byte == '_' or byte == ' '
            {
                if word.length
                {
                    words.add(word)
                    bracketed.add(depth > 0)
                    word.clear()
                }

                if opens
                {
                    depth += 1
                }
                else if closes and depth > 0
                {
                    depth -= 1
                }

                continue
            }

            word.append(byte)
        }

        if word.length
        {
            words.add(word)
            bracketed.add(depth > 0)
        }

        var result: #returntype
        var end      = words.count
        let thisYear = cast(u32, Time.DateTime.now().year)
        for index in 1 until words.count
        {
            let year = movieYear(words[index])
            if not year or not (bracketed[index] or index + 1 < words.count or year <= thisYear)
            {
                continue
            }

            end         = index
            result.year = words[index]
        }

        if result.year.isEmpty()
        {
            for index in 1 until words.count where isReleaseTag(words[index])
            {
                end = index
                break
            }
        }

        for index in end
        {
            if result.title.length
            {
                result.title += " "
            }

            result.title += words[index]
        }

        return result
    }

    // Matches a catalogue title by its letters and digits, of its year when the name says one,
    // and all of one year; a title several films share without a year says which is ambiguous.
    mtd const chooseApple(search: *const AppleSearch)->u64
    {
        let wanted        = normalizedMovieTitle(.title)
        let wantedText    = wanted.toString()
        let distanceLimit = movieTitleDistanceLimit(wantedText)
        var chosen        = Swag.U64.Max
        var bestDistance  = Swag.U64.Max
        var ambiguous     = false
        for ref film, index in search.results
        {
            let candidate = normalizedMovieTitle(film.trackName.toString())
            let distance  = movieTitleDistance(wantedText, candidate.toString())
            if distance > distanceLimit
            {
                continue
            }

            let filmYear = film.releaseDate.length >= 4 ? String.from(film.releaseDate.toString()[0 until 4]) : String.from("")
            if not .year.isEmpty() and filmYear != .year
            {
                continue
            }

            if distance < bestDistance
            {
                chosen       = index
                bestDistance = distance
                ambiguous    = false
            }

            if distance == bestDistance and chosen != Swag.U64.Max and chosen != index
            {
                let previousUrl = search.results[chosen].trackViewUrl
                if previousUrl.isEmpty() or
                   film.trackViewUrl.isEmpty() or
                   previousUrl != film.trackViewUrl
                {
                    ambiguous = true
                }
            }
        }

        return ambiguous ? Swag.U64.Max : chosen
    }

    // Do not borrow a popular result when the filename identifies another edition or year.
    mtd const chooseTMDB(search: *const TmdbSearch)->u64
    {
        let wanted        = normalizedMovieTitle(.title)
        let wantedText    = wanted.toString()
        let distanceLimit = movieTitleDistanceLimit(wantedText)
        var chosen        = Swag.U64.Max
        var bestDistance  = Swag.U64.Max
        var rivalVotes    = 0_u64     // Most votes of another film matching as well as the chosen one.
        for ref film, index in search.results
        {
            let title    = normalizedMovieTitle(film.title.toString())
            let original = normalizedMovieTitle(film.originalTitle.toString())
            var distance = movieTitleDistance(wantedText, title.toString())
            distance = Math.min(distance, movieTitleDistance(wantedText, original.toString()))
            if distance > distanceLimit
            {
                continue
            }

            let filmYear = film.releaseDate.length >= 4 ? String.from(film.releaseDate.toString()[0 until 4]) : String.from("")
            if not .year.isEmpty() and filmYear != .year
            {
                continue
            }

            if distance < bestDistance
            {
                chosen       = index
                bestDistance = distance
                rivalVotes   = 0
            }
            else if distance == bestDistance and search.results[chosen].id != film.id
            {
                // A film nobody voted on still counts as one, so that two unknowns stay ambiguous.
                var votes = cast(u64, film.voteCount)
                if votes > search.results[chosen].voteCount
                {
                    votes  = search.results[chosen].voteCount
                    chosen = index
                }

                rivalVotes = Math.max(rivalVotes, Math.max(votes, 1))
            }
        }

        if rivalVotes
        {
            let votes = cast(u64, search.results[chosen].voteCount)
            if votes < MovieKnownVotes or votes < rivalVotes * MovieVotesRatio
            {
                return Swag.U64.Max
            }
        }

        return chosen
    }

    // Require one exact article title, optionally followed by a film disambiguator.
    mtd const choose(search: *const MovieSearch)->u64
    {
        let wanted = .title.toLower(.Unicode)
        let prefix = Format.toString("% (", wanted)
        var chosen = Swag.U64.Max
        for ref page, index in search.query.pages
        {
            if not validWikiId(page.pageprops.id)
            {
                continue
            }

            let description = page.description.toLower(.Unicode)
            if not Utf8.contains(description.toString(), "film")
            {
                continue
            }

            let title = page.title.toLower(.Unicode)
            if title != wanted and not Utf8.startsWith(title.toString(), prefix.toString())
            {
                continue
            }

            if not .year.isEmpty() and not Utf8.contains(description.toString(), .year.toString())
            {
                continue
            }

            if chosen != Swag.U64.Max and search.query.pages[chosen].pageprops.id != page.pageprops.id
            {
                return Swag.U64.Max
            }

            chosen = index
        }

        return chosen
    }
}

impl OnlineMovie
{
    mtd label(image: *Image, preview = MoviePreviewKind.Poster)
        where ends image
    {
        addMovieTag(image, MoviePreviewTag, preview == .Poster ? "poster" : "frame")
        addMovieTag(image, MovieTitleTag, .title)
        addMovieTag(image, MovieDateTag, .releaseDate)
        addMovieTag(image, MovieOverviewTag, .overview)
        addMovieTag(image, MovieImdbRatingTag, .imdbRating)
        addMovieTag(image, MovieRatingSourceTag, .ratingSource)
        addMovieTag(image, MovieDirectorTag, .director)
        addMovieTag(image, MovieCastTag, .actors)
        addMovieTag(image, MovieGenreTag, .genre)
        addMovieTag(image, MovieSourceTag, .articleUrl)
        addMovieTag(image, MovieSourcesTag, .sources)
        stampMovieCache(image)
    }

    // Reports whether anything was found for the film: an article, or a poster from the catalogue.
    mtd const found()->bool => not .id.isEmpty() or not .posterUrl.isEmpty()

    // TMDB supplies the preferred poster and synopsis; Apple and Wikipedia remain fallbacks.
    func lookup(path: string, source: MovieSource = {}, language: string = "en")->OnlineMovie fail
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let query = MovieQuery.fromFile(path)
        if query.title.isEmpty() or query.title.length > 256
        {
            return {}
        }

        var movie: OnlineMovie
        catch movie.lookupTMDB(query, source, language)
        if Swag.isCancelled()
        {
            return {}
        }

        if not movie.posterUrl.isEmpty()
        {
            return movie
        }

        var apple: OnlineMovie
        catch apple.lookupApple(query, source, language)
        if Swag.isCancelled()
        {
            return {}
        }

        if not apple.posterUrl.isEmpty()
        {
            if movie.id.isEmpty()
            {
                return apple
            }

            movie.posterUrl = #move apple.posterUrl
            movie.sources   += " · Apple"
            return movie
        }

        var article: OnlineMovie
        var articleErrorOutcome: Swag.Error
        catch { article = try lookupArticle(query, source, language) } into articleErrorOutcome
        if Swag.isCancelled()
        {
            return {}
        }

        if article.posterUrl.isEmpty()
        {
            var alternate: OnlineMovie
            let alternateLanguage = Utf8.startsWith(language, "fr") ? "en" : "fr"
            var alternateArticleErrorOutcome: Swag.Error
            catch { alternate = try lookupArticle(query, source, alternateLanguage) } into alternateArticleErrorOutcome
            if not alternate.posterUrl.isEmpty() or (article.id.isEmpty() and not alternate.id.isEmpty())
            {
                article = #move alternate
            }
        }

        if not article.id.isEmpty()
        {
            article.sources = "Wikipedia · Wikidata"
        }

        if not article.posterUrl.isEmpty()
        {
            if not movie.id.isEmpty()
            {
                movie.posterUrl = #move article.posterUrl
                movie.sources   += " · Wikipedia"
                return movie
            }

            if not apple.id.isEmpty()
            {
                apple.posterUrl = #move article.posterUrl
                apple.sources   += " · Wikipedia"
                return apple
            }
        }

        if movie.found()
        {
            return movie
        }

        if apple.found()
        {
            return apple
        }

        return article
    }

    private mtd lookupTMDB(query: MovieQuery, source: MovieSource, language: string) fail
    {
        if not source.tmdbHost.count
        {
            return
        }

        var token = String.from(source.tmdbToken)
        if token.isEmpty() and source.useLocalCredentials
        {
            token = tmdbStoredCredential("tmdb.token")
        }

        if token.isEmpty() and source.useLocalCredentials
        {
            token = Env.variable("SWAG_SCOPE_TMDB_TOKEN")
        }

        var key = String.from(source.tmdbKey)
        if key.isEmpty() and source.useLocalCredentials
        {
            key = tmdbStoredCredential("tmdb.key")
        }

        if key.isEmpty() and source.useLocalCredentials
        {
            key = Env.variable("SWAG_SCOPE_TMDB_KEY")
        }

        token = Latin1.trim(token.toString())
        key   = Latin1.trim(key.toString())
        if not token.isEmpty() and not validTMDBToken(token)
        {
            token.clear()
        }

        if not key.isEmpty() and not validTMDBKey(key)
        {
            key.clear()
        }

        if token.isEmpty() and key.isEmpty()
        {
            return
        }

        // Film filenames often use the other shipped language from the application's interface.
        let french = Utf8.startsWith(language, "fr")
        var movie: OnlineMovie
        var movieErrorOutcome: Swag.Error
        catch { movie = try .lookupTMDBAtLocale(query, source, french ? "fr-FR" : "en-US", token, key) } into movieErrorOutcome

        // Another locale or provider may have the artwork even when the first match does not.
        if movie.posterUrl.isEmpty()
        {
            var alternate: OnlineMovie
            var alternateMovieErrorOutcome: Swag.Error
            catch { alternate = try .lookupTMDBAtLocale(query, source, french ? "en-US" : "fr-FR", token, key) } into alternateMovieErrorOutcome
            if not alternate.posterUrl.isEmpty() or (not movie.found() and alternate.found())
            {
                movie = #move alternate
            }
        }

        deref me = #move movie
    }

    private mtd lookupTMDBAtLocale(query: MovieQuery, source: MovieSource, locale, token, key: string)->OnlineMovie fail
    {
        if Swag.isCancelled()
        {
            return {}
        }

        var path = Format.toString("/3/search/movie?query=%&language=%&include_adult=false", Url.encodeComponent(cast([..] const u8, query.title.toString())), locale)
        if not query.year.isEmpty()
        {
            path += Format.toString("&year=%", query.year)
        }

        var authorization: String
        var options:       Http.GetOptions
        options.userAgent = "SwagScope/1.0 (https://github.com/swag-lang/swc)"
        options.timeoutMs = 5_000
        if token.count != 0
        {
            authorization = Format.toString("Bearer %", token)
            options.headers.add({name: "Authorization", value: authorization})
        }
        else
        {
            path += Format.toString("&api_key=%", Url.encodeComponent(cast([..] const u8, key)))
        }

        let response = try Http.get(source.tmdbHost, source.port, path.toString(), source.secure, options)
        if response.status != 200
        {
            return {}
        }

        var decoder: Serialization.Decoder!{Serialization.Read.Json}
        let search = try decoder.readAll!{TmdbSearch}(response.body.toSlice())
        defer Memory.delete(search)
        let index = query.chooseTMDB(search)
        if index == Swag.U64.Max
        {
            return {}
        }

        var movie: OnlineMovie
        let film = ref search.results[index]
        movie.id       = Format.toString("tmdb:%", film.id)
        movie.title    = film.title
        movie.overview = film.overview
        if film.releaseDate.length >= 4
        {
            movie.releaseDate = film.releaseDate.toString()[0 until 4]
        }

        if film.posterPath.length > 1 and
           film.posterPath[0] == '/' and
           not Utf8.contains(film.posterPath.toString(), "..") and
           not Utf8.contains(film.posterPath.toString(), "?")
        {
            let scheme = source.secure ? "https" : "http"
            let host   = source.imageHost.count ? source.imageHost : "image.tmdb.org"
            movie.posterUrl = Format.toString("%://%", scheme, host)
            if source.port != 443
            {
                movie.posterUrl += Format.toString(":%", source.port)
            }

            movie.posterUrl += "/t/p/w500"
            movie.posterUrl += film.posterPath
        }

        if film.voteCount > 0
        {
            let tenths = cast(u32, Math.round(film.voteAverage * 10))
            movie.imdbRating   = Format.toString("%.%/10", tenths / 10, tenths % 10)
            movie.ratingSource = "TMDB"
        }

        catch movie.loadTMDBDetails(film.id, source, locale, token, key)
        movie.articleUrl = Format.toString("https://www.themoviedb.org/movie/%", film.id)
        movie.sources    = "TMDB"
        return movie
    }

    private mtd loadTMDBDetails(id: u64, source: MovieSource, locale, token, key: string) fail
    {
        if Swag.isCancelled()
        {
            return
        }

        var path = Format.toString("/3/movie/%?language=%&append_to_response=credits", id, locale)
        var authorization: String
        var options:       Http.GetOptions
        options.userAgent = "SwagScope/1.0 (https://github.com/swag-lang/swc)"
        options.timeoutMs = 5_000
        if token.count != 0
        {
            authorization = Format.toString("Bearer %", token)
            options.headers.add({name: "Authorization", value: authorization})
        }
        else
        {
            path += Format.toString("&api_key=%", Url.encodeComponent(cast([..] const u8, key)))
        }

        let response = try Http.get(source.tmdbHost, source.port, path.toString(), source.secure, options)
        if response.status != 200
        {
            return
        }

        var decoder: Serialization.Decoder!{Serialization.Read.Json}
        let details = try decoder.readAll!{TmdbMovieDetails}(response.body.toSlice())
        defer Memory.delete(details)
        for ref genre in details.genres where not genre.name.isEmpty() and
                                              not Utf8.contains(.genre.toString(), genre.name.toString())
        {
            if not .genre.isEmpty()
            {
                .genre += ", "
            }

            .genre += genre.name
        }

        for ref member in details.credits.crew where member.job == "Director" and not member.name.isEmpty()
        {
            if .director.isEmpty()
            {
                .director = member.name
            }
        }

        for ref member, index in details.credits.castMembers where index < 3 and not member.name.isEmpty()
        {
            if not .actors.isEmpty()
            {
                .actors += ", "
            }

            .actors += member.name
        }
    }

    // Asks the Apple catalogue for the film `query` names, and takes its poster, its synopsis and
    // its year when exactly one film answers to its title, and to its year when the name says it.
    private mtd lookupApple(query: MovieQuery, source: MovieSource, language: string) fail
    {
        if not source.appleHost.count
        {
            return
        }

        if source.appleHost == AppleCatalogueHost
        {
            if not lockMediaLookup(ref g_MovieLookupLock)
            {
                return
            }

            defer g_MovieLookupLock.unlock()

            // Reserve the next catalogue slot; the network request needs no shared state.
            for
            {
                let now     = Time.Timestamp.utcNow().ticks
                let elapsed = (now - g_AppleLastRequest) / Time.TicksPerMillisecond
                if g_AppleLastRequest == 0 or
                   now < g_AppleLastRequest or
                   elapsed >= AppleRequestSpacing
                {
                    break
                }

                if Swag.isCancelled()
                {
                    return
                }

                Threading.Thread.sleep(50_ms)
            }

            g_AppleLastRequest = Time.Timestamp.utcNow().ticks
        }

        if Swag.isCancelled()
        {
            return
        }

        let country = Utf8.startsWith(language, "fr") ? "FR" : "US"
        let path    = Format.toString("/search?term=%&entity=movie&limit=10&country=%", Url.encodeComponent(cast([..] const u8, query.title.toString())), country)
        var options: Http.GetOptions
        options.userAgent = "SwagScope/1.0 (https://github.com/swag-lang/swc)"
        options.timeoutMs = 5_000
        let response = try Http.get(source.appleHost, source.port, path.toString(), source.secure, options)
        if response.status != 200
        {
            return
        }

        var decoder: Serialization.Decoder!{Serialization.Read.Json}
        let search = try decoder.readAll!{AppleSearch}(response.body.toSlice())
        defer Memory.delete(search)
        let index = query.chooseApple(search)
        if index == Swag.U64.Max
        {
            return
        }

        let film = ref search.results[index]
        .id = "apple"
        if .title.isEmpty()
        {
            .title = query.title
        }

        .articleUrl = film.trackViewUrl
        if .releaseDate.isEmpty() and film.releaseDate.length >= 4
        {
            .releaseDate = film.releaseDate.toString()[0 until 4]
        }

        if not film.longDescription.isEmpty()
        {
            .overview = film.longDescription
        }

        .genre = film.primaryGenreName
        if not film.artworkUrl100.isEmpty()
        {
            // The artwork address names its size; a poster asks for a larger one.
            var url = film.artworkUrl100.toString()
            let at  = Utf8.indexOf(url, "100x100")
            if at != Swag.U64.Max
            {
                .posterUrl = Format.toString("%600x900%", url[0 until at], url[at + 7 to])
            }
            else
            {
                .posterUrl = film.artworkUrl100
            }
        }

        .sources = "Apple"
    }

    private func lookupArticle(query: MovieQuery, source: MovieSource, language: string)->OnlineMovie fail
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let french     = Utf8.startsWith(language, "fr")
        let wikiHost   = source.wikiHost.count ? source.wikiHost : (french ? "fr.wikipedia.org" : "en.wikipedia.org")
        let term       = Format.toString("% film", query.title)
        let searchPath = Format.toString("/w/api.php?action=query&generator=search&gsrsearch=%&gsrlimit=10&prop=pageimages%%7Cdescription%%7Cextracts%%7Cpageprops&piprop=thumbnail&pithumbsize=350&pilicense=any&exintro=1&explaintext=1&exchars=400&format=json&formatversion=2", Url.encodeComponent(cast([..] const u8, term.toString())))
        var options: Http.GetOptions
        options.userAgent = "SwagScope/1.0 (https://github.com/swag-lang/swc)"
        options.timeoutMs = 5_000
        let response = try Http.get(wikiHost, source.port, searchPath.toString(), source.secure, options)
        if response.status != 200
        {
            fail Errors.InvalidFormatError{}
        }

        var decoder: Serialization.Decoder!{Serialization.Read.Json}
        let search = try decoder.readAll!{MovieSearch}(response.body.toSlice())
        defer Memory.delete(search)
        let index = query.choose(search)
        if index == Swag.U64.Max
        {
            return {}
        }

        let page = ref search.query.pages[index]
        var movie: OnlineMovie
        movie.id          = page.pageprops.id
        movie.title       = query.title
        movie.releaseDate = query.year
        movie.overview    = page.extract
        movie.posterUrl   = page.thumbnail.source
        movie.articleUrl  = Format.toString("https://%/wiki/%", wikiHost, Url.encodeComponent(cast([..] const u8, page.title.toString())))

        // Missing structured data must not discard an otherwise useful article or illustration.
        catch movie.loadDetails(source, options, language)

        // The French article often has a landscape logo while the English one has the poster.
        if french and (page.thumbnail.height <= page.thumbnail.width or page.thumbnail.source.isEmpty())
        {
            catch movie.loadEnglishPoster(query, source, searchPath, options)
        }

        return movie
    }

    private mtd loadEnglishPoster(query: MovieQuery, source: MovieSource, path: string, options: Http.GetOptions) fail
    {
        if Swag.isCancelled()
        {
            return
        }

        let host     = source.wikiHost.count ? source.wikiHost : "en.wikipedia.org"
        let response = try Http.get(host, source.port, path, source.secure, options)
        if response.status != 200
        {
            return
        }

        var decoder: Serialization.Decoder!{Serialization.Read.Json}
        let search = try decoder.readAll!{MovieSearch}(response.body.toSlice())
        defer Memory.delete(search)
        let index = query.choose(search)
        if index == Swag.U64.Max
        {
            return
        }

        let page = ref search.query.pages[index]
        if page.pageprops.id == .id and page.thumbnail.height > page.thumbnail.width
        {
            .posterUrl = page.thumbnail.source
        }
    }

    private mtd loadDetails(source: MovieSource, options: Http.GetOptions, language: string) fail
    {
        if Swag.isCancelled() or not validWikiId(.id)
        {
            return
        }

        let lang     = Utf8.startsWith(language, "fr") ? "fr,en" : "en"
        let sparql   = Format.toString("""SELECT ?directorLabel ?castLabel ?genreLabel ?score ?scoreDate WHERE { OPTIONAL { wd:% wdt:P57 ?director } OPTIONAL { wd:% wdt:P161 ?cast } OPTIONAL { wd:% wdt:P136 ?genre } OPTIONAL { wd:% p:P444 ?s . ?s ps:P444 ?score; pq:P447 wd:Q37312 . OPTIONAL { ?s pq:P585 ?scoreDate } } SERVICE wikibase:label { bd:serviceParam wikibase:language "%" . } } LIMIT 20""", .id, .id, .id, .id, lang)
        let request  = Format.toString("/sparql?query=%&format=json", Url.encodeComponent(cast([..] const u8, sparql.toString())))
        let response = try Http.get(source.dataHost, source.port, request.toString(), source.secure, options)
        if response.status != 200
        {
            fail Errors.InvalidFormatError{}
        }

        var decoder: Serialization.Decoder!{Serialization.Read.Json}
        let details = try decoder.readAll!{WikiDetails}(response.body.toSlice())
        defer Memory.delete(details)
        for ref row in details.results.bindings
        {
            if .director.isEmpty()
            {
                .director = row.directorLabel.value
            }

            if .imdbRating.isEmpty() and not row.score.value.isEmpty()
            {
                .imdbRating = row.score.value
                if row.scoreDate.value.length >= 10
                {
                    .imdbRating += Format.toString(" (%)", row.scoreDate.value.toString()[0 until 10])
                }
            }

            if not row.castLabel.value.isEmpty() and not Utf8.contains(.actors.toString(), row.castLabel.value.toString())
            {
                if not .actors.isEmpty()
                {
                    .actors += ", "
                }

                .actors += row.castLabel.value
            }

            if not row.genreLabel.value.isEmpty() and not Utf8.contains(.genre.toString(), row.genreLabel.value.toString())
            {
                if not .genre.isEmpty()
                {
                    .genre += ", "
                }

                .genre += row.genreLabel.value
            }
        }
    }

    // Restrict redirects and the final request to the image hosts of TMDB, Wikimedia and Apple.
    mtd posterBytes(source: MovieSource = {})->Array!{u8} fail
    {
        if .posterUrl.isEmpty()
        {
            return {}
        }

        let target = try Url.parseHttp(.posterUrl)
        if source.imageHost.count
        {
            if target.host != source.imageHost or target.port != source.port
            {
                fail Errors.InvalidFormatError{}
            }
        }
        else if not target.secure or
                target.port != 443 or
                (target.host != "image.tmdb.org" and
                 target.host != "upload.wikimedia.org" and
                 target.host != "thumb.wikimedia.org" and
                 not Utf8.endsWith(target.host, ".mzstatic.com"))
        {
            fail Errors.InvalidFormatError{}
        }

        var options: Http.GetOptions
        options.userAgent = "SwagScope/1.0 (https://github.com/swag-lang/swc)"
        options.timeoutMs = 5_000
        var response = try Http.get(target.host, target.port, target.path, target.secure, options)
        if response.status != 200
        {
            fail Errors.InvalidFormatError{}
        }

        return #move response.body
    }
}
