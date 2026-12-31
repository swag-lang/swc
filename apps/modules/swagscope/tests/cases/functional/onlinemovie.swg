#global private

using Core, Net, Pixel

struct MovieServerFixture
{
    late listener: *TcpListener
    port:          u16
    poster:        Array!{u8}
    requests:      [8] String
    cancelTask:    maybe *Swag.Task
    appleMiss:     bool
    tmdbHit:       bool
    tmdbMiss:      bool
}

func writeMovieBytes(stream: *TcpStream, bytes: [..] const u8)
{
    var written = 0_u64
    while written < bytes.count
    {
        let count = expect stream.write(bytes[written to])
        if count == 0
        {
            return
        }

        written += count
    }
}

func serveMovies(thread: *const Threading.Thread)
{
    let fixture = cast(*MovieServerFixture, unwrap thread.userParam)
    for index in (fixture.cancelTask ? 8 : (fixture.tmdbMiss ? 4 : (fixture.appleMiss or fixture.tmdbHit ? 3 : 2)))
    {
        var stream = expect fixture.listener.accept()
        var bytes: [1024] u8
        while Utf8.indexOf(fixture.requests[index].toString(), "\r\n\r\n") == Swag.U64.Max
        {
            let count = expect stream.read(bytes)
            if count == 0
            {
                return
            }

            fixture.requests[index] += cast(string, bytes[0 until count])
        }

        var body: Array!{u8}
        if fixture.cancelTask
        {
            fixture.cancelTask.cancel()
            body.add(cast([..] const u8, """{"results":[],"resultCount":0,"query":{"pages":[]}}"""))
        }
        else if fixture.tmdbMiss and index < 2
        {
            body.add(cast([..] const u8, """{"results":[]}"""))
        }
        else if fixture.tmdbHit and index == 0
        {
            let json = """{"results":[{"id":78,"title":"Blade Runner","original_title":"Blade Runner","release_date":"1982-06-25","overview":"A detective hunts replicants.","poster_path":"/blade-runner.jpg","vote_average":8.1,"vote_count":1000},{"id":335984,"title":"Blade Runner 2049","release_date":"2017-10-06"}]}"""
            body.add(cast([..] const u8, json))
        }
        else if fixture.tmdbHit and index == 1
        {
            let json = """{"genres":[{"name":"Science Fiction"},{"name":"Drama"}],"credits":{"cast":[{"name":"Harrison Ford"},{"name":"Rutger Hauer"},{"name":"Sean Young"},{"name":"Extra Performer"}],"crew":[{"name":"Ridley Scott","job":"Director"}]}}"""
            body.add(cast([..] const u8, json))
        }
        else if fixture.appleMiss and index == 0
        {
            body.add(cast([..] const u8, """{"resultCount":0,"results":[]}"""))
        }
        else if fixture.appleMiss and index == 1
        {
            let json = Format.toString("""{"query":{"pages":[{"title":"Blade Runner (film)","description":"film de Ridley Scott sorti en 1982","extract":"A futuristic detective story.","pageprops":{"wikibase_item":"Q184843"},"thumbnail":{"source":"http://127.0.0.1:%/poster.png","width":100,"height":150}}]}}""", fixture.port)
            body.add(cast([..] const u8, json.toString()))
        }
        else if fixture.appleMiss and index == 2
        {
            let json = """{"results":{"bindings":[{"directorLabel":{"value":"Ridley Scott"},"castLabel":{"value":"Harrison Ford"},"genreLabel":{"value":"Science fiction"},"score":{"value":"8.1/10"},"scoreDate":{"value":"2026-02-25T00:00:00Z"}}]}}"""
            body.add(cast([..] const u8, json))
        }
        else if index == 0 or (fixture.tmdbMiss and index == 2)
        {
            // A trimmed catalogue response: one exact match and one different sequel.
            let json = Format.toString("""{"resultCount":2,"results":[{"trackName":"Blade Runner","trackViewUrl":"https://tv.apple.com/movie/blade-runner","releaseDate":"1982-06-25T07:00:00Z","artworkUrl100":"http://127.0.0.1:%/poster/100x100bb.jpg","longDescription":"In a dark future, a blade runner hunts replicants.","primaryGenreName":"Sci-Fi & Fantasy"},{"trackName":"Blade Runner 2049","releaseDate":"2017-10-06T07:00:00Z","artworkUrl100":"http://127.0.0.1:%/other/100x100bb.jpg"}]}""", fixture.port, fixture.port)
            body.add(cast([..] const u8, json.toString()))
        }
        else
        {
            body.add(fixture.poster.toSlice())
        }

        let header = Format.toString("HTTP/1.1 200 OK\r\nContent-Length: %\r\nConnection: close\r\n\r\n", body.count)
        writeMovieBytes(ref stream, cast([..] const u8, header.toString()))
        writeMovieBytes(ref stream, body.toSlice())
        if Utf8.contains(fixture.requests[index], "GET /stop ")
        {
            return
        }
    }
}

// Switching to local previews retires an online query before another locale or provider starts.
#test
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let endpoint = expect listener.localEndpoint()
    var task:   Swag.Task
    var fixture  = MovieServerFixture{listener: ref listener, port: endpoint.port, cancelTask: ref task}
    var thread: Threading.Thread
    expect thread.init(ref serveMovies, ref fixture)
    expect thread.start()
    task.submit(func|port = endpoint.port|()
    {
        let source = MovieSource{tmdbHost: "127.0.0.1", tmdbToken: "fixture-token-abcdefghijkl", appleHost: "127.0.0.1",
                                 wikiHost: "127.0.0.1", dataHost: "127.0.0.1", port: port, secure: false, useLocalCredentials: false}
        let movie = expect OnlineMovie.lookup("Blade Runner (1982).mkv", source)
        Swag.require(not movie.found())
    })
    task.wait()
    discard expect Http.get("127.0.0.1", endpoint.port, "/stop", false)
    thread.wait()
    Swag.require(Utf8.contains(fixture.requests[0], "/3/search/movie?"))
    Swag.require(Utf8.contains(fixture.requests[1], "GET /stop "))
}

// A TMDB miss still reaches the Apple catalogue before Wikipedia.
#test
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let endpoint = expect listener.localEndpoint()
    var fixture  = MovieServerFixture{listener: ref listener, port: endpoint.port, tmdbMiss: true}
    var image    = Image.create(8, 8, .RGB8)
    let encoded  = expect image.encode("poster.png")
    fixture.poster.add(unwrap encoded.toSlice())
    var thread: Threading.Thread
    expect thread.init(ref serveMovies, ref fixture)
    expect thread.start()
    let host = MovieSource{tmdbHost: "127.0.0.1", tmdbToken: "fixture-token-abcdefghijkl", appleHost: "127.0.0.1",
                           imageHost: "127.0.0.1", port: endpoint.port, secure: false, useLocalCredentials: false}
    let movie = expect OnlineMovie.lookup("Blade.Runner (1982).mkv", host, "fr")
    discard expect movie.posterBytes(host)
    thread.wait()
    Swag.require(movie.id == "apple" and movie.sources == "Apple",
                 Format.toString("Expected Apple fallback; received % from %", movie.id, movie.sources))
    Swag.require(Utf8.contains(fixture.requests[0].toString(), "/3/search/movie?"))
    Swag.require(Utf8.contains(fixture.requests[1].toString(), "/3/search/movie?"))
    Swag.require(Utf8.contains(fixture.requests[2].toString(), "/search?term=Blade%20Runner"))
    Swag.require(Utf8.contains(fixture.requests[3].toString(), "/poster/600x900bb.jpg"))
}

// A v3 key works when no token is configured; neither credential is embedded in the app.
#test
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let endpoint = expect listener.localEndpoint()
    var fixture  = MovieServerFixture{listener: ref listener, port: endpoint.port, tmdbHit: true}
    var image    = Image.create(8, 8, .RGB8)
    let encoded  = expect image.encode("poster.png")
    fixture.poster.add(unwrap encoded.toSlice())
    var thread: Threading.Thread
    expect thread.init(ref serveMovies, ref fixture)
    expect thread.start()
    let host = MovieSource{tmdbHost: "127.0.0.1", tmdbKey: "0123456789abcdef0123456789abcdef",
                           imageHost: "127.0.0.1", port: endpoint.port, secure: false, useLocalCredentials: false}
    let movie = expect OnlineMovie.lookup("Blade.Runner (1982).mkv", host)
    discard expect movie.posterBytes(host)
    thread.wait()
    Swag.require(movie.id == "tmdb:78")
    Swag.require(Utf8.contains(fixture.requests[0].toString(), "api_key=0123456789abcdef0123456789abcdef"))
    Swag.require(not Utf8.contains(fixture.requests[0].toString(), "Authorization: Bearer"))
}

#test
{
    let text = safeMediaText("Title <a>https://example.com</a>\r\nNext")
    Swag.require(text == "Title <a>https://example.com</a>  Next")
    Swag.require(validWikiId("Q184843") and not validWikiId("Q1/../other"))
    let query = MovieQuery.fromFile("D:/Films/Blade.Runner (1982).mkv")
    Swag.require(query.title == "Blade Runner" and query.year == "1982")

    // Release names: the title stops at the year, or at the first tag without one; a number that
    // ends the name and is still to come, or that starts it, belongs to the title.
    let release = MovieQuery.fromFile("Blade.Runner.1982.Final.Cut.1080p.mkv")
    Swag.require(release.title == "Blade Runner" and release.year == "1982")
    let sequel = MovieQuery.fromFile("Blade_Runner_2049_[2017]_2160p.mkv")
    Swag.require(sequel.title == "Blade Runner 2049" and sequel.year == "2017")
    let tagged = MovieQuery.fromFile("Heat.1080p.BluRay.x264.mkv")
    Swag.require(tagged.title == "Heat" and tagged.year.isEmpty())
    let numbered = MovieQuery.fromFile("Space Station 2099.mkv")
    Swag.require(numbered.title == "Space Station 2099" and numbered.year.isEmpty())
    let leading = MovieQuery.fromFile("2001.A.Space.Odyssey.1968.mkv")
    Swag.require(leading.title == "2001 A Space Odyssey" and leading.year == "1968")
    let json   = """{"query":{"pages":[{"title":"Blade Runner","description":"1982 film","pageprops":{"wikibase_item":"Q1"}},{"title":"Blade Runner (film)","description":"1982 film","pageprops":{"wikibase_item":"Q2"}}]}}"""
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let search = expect decoder.readAll!{MovieSearch}(cast([..] const u8, json))
    defer Memory.delete(search)
    Swag.require(query.choose(search) == Swag.U64.Max)
}

// Search, credits and artwork are exercised without credentials against a local service.
#test
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let endpoint = expect listener.localEndpoint()
    var fixture  = MovieServerFixture{listener: ref listener, port: endpoint.port}
    var image    = Image.create(8, 8, .RGB8)
    let encoded  = expect image.encode("poster.png")
    fixture.poster.add(unwrap encoded.toSlice())
    var thread: Threading.Thread
    expect thread.init(ref serveMovies, ref fixture)
    expect thread.start()
    let host = MovieSource{wikiHost: "127.0.0.1", dataHost: "127.0.0.1", appleHost: "127.0.0.1", tmdbHost: "",
                           imageHost: "127.0.0.1", port: endpoint.port, secure: false}
    var movie       = expect OnlineMovie.lookup("Blade.Runner (1982).mkv", host, "fr")
    let posterBytes = expect movie.posterBytes(host)
    var poster      = expect Image.decode("poster.png", posterBytes.toSlice())
    thread.wait()
    Swag.require(movie.id == "apple" and poster.isValid())
    Swag.require(Utf8.contains(fixture.requests[0].toString(), "/search?term=Blade%20Runner&entity=movie"))
    Swag.require(Utf8.contains(fixture.requests[1].toString(), "/poster/600x900bb.jpg"))
    Swag.require(movie.sources == "Apple" and movie.articleUrl == "https://tv.apple.com/movie/blade-runner")
    movie.label(ref poster)
    let summary = MovieSummary.fromImage(ref poster)
    Swag.require(summary.title == "Blade Runner" and summary.director.isEmpty())
    Swag.require(summary.overview == "In a dark future, a blade runner hunts replicants.")
    Swag.require(summary.sources == "Apple" and Utf8.contains(summary.text().toString(), "Apple: https://tv.apple.com"))

    // Only one film of the catalogue answers to a title and a year; a title alone that several
    // films share is not taken.
    let json   = """{"results":[{"trackName":"Dune","releaseDate":"1984-12-14T08:00:00Z"},{"trackName":"Dune","releaseDate":"2021-10-22T07:00:00Z"}]}"""
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let search = expect decoder.readAll!{AppleSearch}(cast([..] const u8, json))
    defer Memory.delete(search)
    let dated   = MovieQuery{title: "Dune", year: "2021"}
    let undated = MovieQuery{title: "Dune"}
    let other   = MovieQuery{title: "Arrival"}
    Swag.require(dated.chooseApple(search) == 1)
    Swag.require(undated.chooseApple(search) == Swag.U64.Max)
    Swag.require(other.chooseApple(search) == Swag.U64.Max)
}

#test
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let endpoint = expect listener.localEndpoint()
    var fixture  = MovieServerFixture{listener: ref listener, port: endpoint.port, appleMiss: true}
    var thread: Threading.Thread
    expect thread.init(ref serveMovies, ref fixture)
    expect thread.start()
    let host = MovieSource{wikiHost: "127.0.0.1", dataHost: "127.0.0.1", appleHost: "127.0.0.1", tmdbHost: "",
                           port: endpoint.port, secure: false}
    let movie = expect OnlineMovie.lookup("Blade.Runner (1982).mkv", host, "fr")
    thread.wait()
    Swag.require(movie.id == "Q184843" and movie.sources == "Wikipedia · Wikidata")
    Swag.require(Utf8.contains(fixture.requests[0].toString(), "/search?term=Blade%20Runner&entity=movie"))
    Swag.require(Utf8.contains(fixture.requests[1].toString(), "/w/api.php"))
    Swag.require(Utf8.contains(fixture.requests[2].toString(), "/sparql?"))
}

#test
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let endpoint = expect listener.localEndpoint()
    var fixture  = MovieServerFixture{listener: ref listener, port: endpoint.port, tmdbHit: true}
    var image    = Image.create(8, 8, .RGB8)
    let encoded  = expect image.encode("poster.png")
    fixture.poster.add(unwrap encoded.toSlice())
    var thread: Threading.Thread
    expect thread.init(ref serveMovies, ref fixture)
    expect thread.start()
    let host = MovieSource{tmdbHost: "127.0.0.1", tmdbToken: "fixture-token-abcdefghijkl", appleHost: "127.0.0.1",
                           imageHost: "127.0.0.1", port: endpoint.port, secure: false, useLocalCredentials: false}
    var movie = expect OnlineMovie.lookup("Blade.Runner (1982).mkv", host, "fr")
    let expectedPoster = Format.toString("http://127.0.0.1:%/t/p/w500/blade-runner.jpg", endpoint.port)
    Swag.require(movie.posterUrl == expectedPoster, movie.posterUrl)
    let posterBytes = expect movie.posterBytes(host)
    var poster      = expect Image.decode("poster.png", posterBytes.toSlice())
    thread.wait()
    Swag.require(movie.id == "tmdb:78" and movie.sources == "TMDB" and poster.isValid())
    Swag.require(movie.ratingSource == "TMDB" and movie.imdbRating == "8.1/10")
    Swag.require(movie.genre == "Science Fiction, Drama" and movie.director == "Ridley Scott")
    Swag.require(movie.actors == "Harrison Ford, Rutger Hauer, Sean Young")
    Swag.require(Utf8.contains(fixture.requests[0].toString(), "/3/search/movie?query=Blade%20Runner&language=fr-FR"))
    Swag.require(Utf8.contains(fixture.requests[0].toString(), "Authorization: Bearer fixture-token-abcdefghijkl"))
    Swag.require(Utf8.contains(fixture.requests[1].toString(), "/3/movie/78?language=fr-FR&append_to_response=credits"))
    Swag.require(Utf8.contains(fixture.requests[1].toString(), "Authorization: Bearer fixture-token-abcdefghijkl"))
    Swag.require(Utf8.contains(fixture.requests[2].toString(), "/t/p/w500/blade-runner.jpg"))
    movie.label(ref poster)
    let summary = MovieSummary.fromImage(ref poster)
    Swag.require(summary.ratingSource == "TMDB" and Utf8.contains(summary.text().toString(), "TMDB rating: 8.1/10"))
    Swag.require(summary.genre == "Science Fiction, Drama")

    let json   = """{"results":[{"id":10,"title":"Dune","release_date":"1984-12-14"},{"id":11,"title":"Dune","release_date":"2021-10-22"}]}"""
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let search = expect decoder.readAll!{TmdbSearch}(cast([..] const u8, json))
    defer Memory.delete(search)
    Swag.require(MovieQuery{title: "Dune", year: "2021"}.chooseTMDB(search) == 1)
    Swag.require(MovieQuery{title: "Dune"}.chooseTMDB(search) == Swag.U64.Max)
}

// A feature wins over a little known film of the same title and year; two known ones stay ambiguous.
#test
{
    let query = MovieQuery{title: "Arrival", year: "2016"}
    for json, position in [
        """{"results":[{"id":1,"title":"Arrival","release_date":"2016-05-25","vote_count":3},{"id":2,"title":"Arrival","release_date":"2016-11-10","vote_count":19000}]}""",
        """{"results":[{"id":2,"title":"Arrival","release_date":"2016-11-10","vote_count":19000},{"id":1,"title":"Arrival","release_date":"2016-05-25"}]}"""]
    {
        var decoder: Serialization.Decoder!{Serialization.Read.Json}
        let search = expect decoder.readAll!{TmdbSearch}(cast([..] const u8, json))
        defer Memory.delete(search)
        Swag.require(query.chooseTMDB(search) == (position == 0 ? 1 : 0))
    }

    let close = """{"results":[{"id":1,"title":"Arrival","release_date":"2016-05-25","vote_count":900},{"id":2,"title":"Arrival","release_date":"2016-11-10","vote_count":2000}]}"""
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let search = expect decoder.readAll!{TmdbSearch}(cast([..] const u8, close))
    defer Memory.delete(search)
    Swag.require(query.chooseTMDB(search) == Swag.U64.Max)
}
