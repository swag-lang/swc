#global internal

using Core

// Checks file access and revision off the GUI thread and waits for two matching observations before reloading.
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
        version:       File.Version
        hasVersion:    bool
        info:          File.FileInfo
    }

    load:          Viewer.BackgroundLoad!{Observation}
    current:       Observation
    availability = Availability.Present
    candidate:     Observation
    hasCandidate:  bool
    ignorePending: bool
}

impl ViewerFileWatch
{
    func observedSize(observed: *const Observation)->u64 =>
        observed.hasVersion ? observed.version.size() : observed.info.size

    private func agrees(a, b: *const Observation)->bool
    {
        if a.availability != b.availability or a.hasVersion != b.hasVersion
        {
            return false
        }

        if a.availability != .Present
        {
            return true
        }

        return a.hasVersion ? a.version.sameVersion(b.version) : sameMetadata(a.info, b.info)
    }

    func sameMetadata(a, b: File.FileInfo)->bool =>
        a.size == b.size and
        a.lastWriteTime == b.lastWriteTime and
        a.creationTime == b.creationTime

    func observe(fileName: string)->Observation
    {
        let version = catch File.version(fileName) as error
        {
            if error is Errors.FileNotFoundError or error is Errors.BadParameterError
            {
                return {availability: .Missing}
            }

            // Some filesystems can supply basic metadata without exposing a file identity.
            let info = catch File.info(fileName) as metadataError
            {
                return {availability: metadataError is Errors.FileNotFoundError ? .Missing : .Unavailable}
            }

            return {availability: info.isDirectory() ? .Missing : .Present, info}
        }

        return {version, hasVersion: true}
    }

    // Check access without consuming bytes, then sample the revision of the object we opened.
    private func observeReadable(fileName: string)->Observation
    {
        var stream = catch File.openReadRegular(fileName) as error
        {
            if error is File.RegularFileAccessUnavailableError
            {
                return observe(fileName)
            }

            let missing = error is Errors.FileNotFoundError or error is Errors.BadParameterError
            return {availability: missing ? .Missing : .Unavailable}
        }

        let version = catch stream.version()
        {
            // Some filesystems allow reading without supplying the object identity.
            stream.close()
            return observe(fileName)
        }

        return {version, hasVersion: true}
    }

    func classify(previous, next: Observation)->Change
    {
        if agrees(ref previous, ref next)
        {
            return .None
        }

        if previous.hasVersion and next.hasVersion
        {
            if not previous.version.sameFile(next.version)
            {
                return .Replaced
            }
        }
        else if previous.info.creationTime.year and next.info.creationTime.year and previous.info.creationTime != next.info.creationTime
        {
            return .Replaced
        }

        // A larger file may also have been rewritten. Its length alone cannot establish an append.
        let previousSize = observedSize(ref previous)
        let nextSize     = observedSize(ref next)
        if nextSize > previousSize
        {
            return .Grew
        }

        return nextSize < previousSize ? .Shrank : .Modified
    }

    mtd reset(observed: #move Observation)
    {
        .availability  = observed.availability
        .current       = #move observed
        .hasCandidate  = false
        .ignorePending = .load.started
    }

    // Reports a change once two consecutive asynchronous observations agree. Use the metadata
    // of the document actually opened as the baseline until the host publishes its replacement.
    mtd poll(fileName: string)->Change
    {
        if not .load.started
        {
            .load.start(fileName, ref observeReadable)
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

        if not .hasCandidate or not agrees(ref observed, ref .candidate)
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

        return previousAvailability == .Present ? classify(.current, observed) : .Restored
    }
}
