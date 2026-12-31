#global #[Swag.StrictSafety]
#global private

using Core

// Media facts belong to the entries that have them: an entry without any holds no storage for
// them, and reads empty facts.
#test
{
    var entry: ExplorerEntry
    Swag.require(entry.media.isEmpty())
    Swag.require(entry.movie().isEmpty() and entry.music().isEmpty() and entry.mosaic().isEmpty())
    Swag.require(entry.mosaic().held == Swag.U64.Max)

    // Nothing found is nothing to keep.
    entry.media.setMovie({})
    entry.media.setMusic({})
    entry.media.setMosaic({})
    Swag.require(entry.media.isEmpty())

    // The facts of one kind leave the others as they are, and the last ones cleared release all.
    entry.media.setMovie({title: "Alien"})
    entry.media.setMusic({artist: "Jerry Goldsmith"})
    entry.media.setMosaic({held: 0})
    Swag.require(entry.movie().title == "Alien" and
                 entry.music().artist == "Jerry Goldsmith" and
                 entry.mosaic().held == 0)
    entry.media.setMovie({})
    Swag.require(entry.movie().isEmpty() and entry.music().artist == "Jerry Goldsmith")
    entry.media.setMusic({})
    Swag.require(not entry.media.isEmpty() and entry.mosaic().held == 0)
    entry.media.setMosaic({})
    Swag.require(entry.media.isEmpty())
}

// Every field alone is a fact worth keeping.
#test
{
    let movies: [..] const MovieSummary = [{title: "a"}, {imdbRating: "a"}, {ratingSource: "a"}, {director: "a"}, {actors: "a"}, {genre: "a"},
                                           {date: "a"}, {overview: "a"}, {source: "a"}, {sources: "a"}, {preview: .Frame}]
    for ref movie in movies
    {
        Swag.require(not movie.isEmpty())
    }

    let pieces: [..] const MusicSummary = [{title: "a"}, {track: "a"}, {artist: "a"}, {albumArtist: "a"}, {date: "a"}, {source: "a"}]
    for ref music in pieces
    {
        Swag.require(not music.isEmpty())
    }
}

// A copied entry owns its own facts, as the sheet of the selection does; a moved one takes them.
#test
{
    var entry = ExplorerEntry{name: "Alien.mkv"}
    entry.media.setMovie({title: "Alien", overview: "A crew answers a call that should have been left alone."})
    var copy: ExplorerEntry = entry
    copy.media.edit().movie.title = "Aliens"
    Swag.require(entry.movie().title == "Alien" and copy.movie().title == "Aliens")
    Swag.require(copy.movie().overview == entry.movie().overview)

    let moved: ExplorerEntry = #move entry
    Swag.require(moved.movie().title == "Alien")

    // Sorting carries the facts with their entry.
    var entries: Array!{ExplorerEntry}
    entries.add(#move copy)
    entries.add({name: "Zodiac.mkv"})
    entries.add(moved)
    entries[1].media.setMovie({title: "Zodiac"})
    entries.add({name: "Notes.txt"})
    sortExplorerEntries(entries.toSlice(), 0, true)
    Swag.require(entries[0].movie().title == "Zodiac" and
                 entries[1].media.isEmpty() and
                 entries[1].name == "Notes.txt")
    Swag.require(entries[2].movie().title.toString().count + entries[3].movie().title.toString().count == 11)
}

// Listing a folder reads no media facts, whatever its files are.
#test
{
    let listing = expect ExplorerListing.load(Path.combine(testSourceRoot(), "fixtures/wav"))
    Swag.require(not listing.entries.isEmpty())
    for ref entry in listing.entries
    {
        Swag.require(entry.media.isEmpty())
    }
}
