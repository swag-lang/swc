#global internal

using Core

// What only a film, a piece of music or a folder with a picture tells of itself.
struct ExplorerMediaFacts
{
    movie:  MovieSummary
    music:  MusicSummary
    mosaic: FolderMosaic     // What the picture of a folder shows of its first items.
}

impl ExplorerMediaFacts
{
    mtd const isEmpty()->bool => .movie.isEmpty() and .music.isEmpty() and .mosaic.isEmpty()
}

// What an entry without media facts reads, on any thread: nothing writes it.
private var g_NoMediaFacts: ExplorerMediaFacts

// Owns the media facts of one entry. Few entries of a listing have any, and the facts are larger
// than the rest of an entry: the others only hold this empty owner.
struct ExplorerMedia
{
    private facts: Array!{ExplorerMediaFacts}     // None, or one.
}

impl ExplorerMedia
{
    mtd const isEmpty()->bool => .facts.isEmpty()

    // Returns the facts, all empty when the entry has none.
    mtd const read()->*const ExplorerMediaFacts => .facts.isEmpty() ? ref g_NoMediaFacts : ref .facts[0]

    // Returns the facts to change, creating empty ones when the entry has none.
    mtd edit()->*ExplorerMediaFacts
        where ends .facts
    {
        if .facts.isEmpty()
        {
            .facts.reserve(1)
            .facts.add({})
        }

        return ref .facts[0]
    }

    mtd setMovie(movie: MovieSummary)
        where ends .facts
    {
        if not .isEmpty() or not movie.isEmpty()
        {
            .edit().movie = movie
            .releaseEmpty()
        }
    }

    mtd setMusic(music: MusicSummary)
        where ends .facts
    {
        if not .isEmpty() or not music.isEmpty()
        {
            .edit().music = music
            .releaseEmpty()
        }
    }

    mtd setMosaic(mosaic: FolderMosaic)
        where ends .facts
    {
        if not .isEmpty() or not mosaic.isEmpty()
        {
            .edit().mosaic = mosaic
            .releaseEmpty()
        }
    }

    private mtd releaseEmpty()
    {
        if .facts[0].isEmpty()
        {
            .facts = {}
        }
    }
}
