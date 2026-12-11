#global internal

using Core

// Polls metadata off the GUI thread and waits for two identical observations before reloading.
// Watching the path also detects editors that save by replacing the file atomically.
struct ViewerFileWatch
{
    enum Availability
    {
        Present, Missing, Unavailable
    }

    enum Change
    {
        None, Modified, Grew, Shrank, Replaced, Missing, Unavailable, Restored
    }

    struct Observation
    {
        availability = Availability.Present
        info:          File.FileInfo
    }

    load:          Viewer.BackgroundLoad!{Observation}
    current:       File.FileInfo
    availability = Availability.Present
    candidate:     Observation
    hasCandidate:  bool
    ignorePending: bool
}

impl ViewerFileWatch
{
    func sameFile(a, b: File.FileInfo)->bool =>
        a.size == b.size and
        a.lastWriteTime == b.lastWriteTime and
        a.creationTime == b.creationTime

    private func observe(fileName: string)->Observation
    {
        let info = catch File.info(fileName) as error
        {
            return {availability: error is Errors.FileNotFoundError ? .Missing : .Unavailable}
        }

        return {availability: info.isDirectory() ? .Missing : .Present, info}
    }

    func classify(previous, next: File.FileInfo)->Change
    {
        if sameFile(previous, next)
        {
            return .None
        }

        if previous.creationTime.year and next.creationTime.year and previous.creationTime != next.creationTime
        {
            return .Replaced
        }

        // A larger file may also have been rewritten. Its length alone cannot establish an append.
        if next.size > previous.size
        {
            return .Grew
        }

        return next.size < previous.size ? .Shrank : .Modified
    }

    mtd reset(info: #move File.FileInfo)
    {
        .current       = #move info
        .availability  = .Present
        .hasCandidate  = false
        .ignorePending = .load.started
    }

    // Reports a change once two consecutive asynchronous observations agree. Use the metadata
    // of the document actually opened as the baseline until the host publishes its replacement.
    mtd poll(fileName: string)->Change
    {
        if not .load.started
        {
            .load.start(fileName, ref observe)
            return .None
        }

        if not .load.isDone()
        {
            return .None
        }

        let matchesPath = .load.fileName == fileName and not .ignorePending
        .ignorePending = false
        var observed: Observation
        let error = .load.finish(ref observed)
        if not matchesPath or not error.isEmpty()
        {
            .hasCandidate = false
            return .None
        }

        if not .hasCandidate or observed.availability != .candidate.availability or
           (observed.availability == .Present and not sameFile(observed.info, .candidate.info))
        {
            .candidate    = #move observed
            .hasCandidate = true
            return .None
        }

        let previousAvailability = .availability
        .availability = observed.availability
        if .availability != .Present
        {
            if .availability == previousAvailability
            {
                return .None
            }

            return .availability == .Missing ? .Missing : .Unavailable
        }

        return previousAvailability == .Present ? classify(.current, observed.info) : .Restored
    }
}
