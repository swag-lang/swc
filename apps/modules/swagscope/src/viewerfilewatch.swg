#global internal

using Core

// Checks file access and revision off the GUI thread and waits for two matching observations before reloading.
// Watching the path also detects editors that save by replacing the file atomically.
struct ViewerFileWatch
{
    enum Availability
    {
        Present
        Missing
        Unavailable
    }

    enum Change
    {
        None
        Modified
        Grew
        Appended
        Shrank
        Replaced
        Missing
        Unavailable
        Restored
    }

    struct Observation
    {
        availability      = Availability.Present
        version:      File.Version
        hasVersion:   bool
        info:         File.FileInfo
        prefixDigest: Hash.Sha256.Digest
        prefixSize:   u64 = Swag.U64.Max
    }

    struct AppendProbe
    {
        baseline:  File.Version
        hasDigest: bool
        enabled:   bool
    }

    load:          Viewer.BackgroundLoad!{Observation}
    current:       Observation
    availability = Availability.Present
    candidate:     Observation
    hasCandidate:  bool
    ignorePending: bool
    appendProbe:   AppendProbe     // Changes only between worker operations.
}

impl ViewerFileWatch
{
    const AppendVerificationLimit = 1024 * 1024_u64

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

        return {version: version, hasVersion: true}
    }

    // Samples access and the opened revision. An optional proof covers a bounded log prefix.
    private func observeReadable(fileName: string, probe: *const AppendProbe)->Observation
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

        var result   = Observation{version: version, hasVersion: true}
        let baseline = probe.baseline
        if probe.enabled and baseline.size() <= AppendVerificationLimit and baseline.sameFile(version)
        {
            let size = baseline.size()
            let baselineNeedsDigest = not probe.hasDigest and baseline.sameVersion(version)
            let grew = probe.hasDigest and version.size() > size
            if baselineNeedsDigest or grew
            {
                catch readPrefix(ref result, ref stream, fileName, size)
            }
        }

        return result
    }

    // A proof covers every old byte, through the same handle as the file version. Keep it only
    // when neither that object's metadata nor the path's target changed during the read.
    private func readPrefix(observed: *Observation, stream: *File.FileStream, fileName: string, size: u64) fail
    {
        var digest: Hash.Sha256
        var buffer: [64 * 1024] u8
        var offset = 0_u64
        while offset < size
        {
            let bytes = buffer[until Math.min(buffer.count, size - offset)]
            if Swag.isCancelled() or not (try stream.readExact(bytes))
            {
                return
            }

            digest.update(bytes)
            offset += bytes.count
        }

        let version = observed.version
        if not Swag.isCancelled() and
           version.sameVersion(try stream.version()) and
           version.sameVersion(try File.version(fileName))
        {
            observed.prefixDigest = digest.finalize()
            observed.prefixSize   = size
        }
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
        else if previous.info.creationTime.year and
                next.info.creationTime.year and
                previous.info.creationTime != next.info.creationTime
        {
            return .Replaced
        }

        // A larger file may also have been rewritten. Its length alone cannot establish an append.
        let previousSize = observedSize(ref previous)
        let nextSize     = observedSize(ref next)
        if nextSize > previousSize
        {
            let verified = previous.hasVersion and
                           next.hasVersion and
                           previous.prefixSize == previousSize and
                           next.prefixSize == previousSize and
                           Memory.compare(previous.prefixDigest.buffer, next.prefixDigest.buffer, #sizeof(Hash.Sha256.Digest)) == 0
            return verified ? .Appended : .Grew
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
    mtd poll(fileName: string, verifyAppend = false)->Change
    {
        if not .load.started
        {
            let watch = me
            .appendProbe   = {baseline: .current.version, hasDigest: .current.prefixSize == .current.version.size(), enabled: verifyAppend}
            .load.fileName = fileName
            .load.start(func|watch|()->Observation => observeReadable(watch.load.fileName, ref watch.appendProbe))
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

        if observed.hasVersion and
           observed.prefixSize == observed.version.size() and
           agrees(ref observed, ref .current)
        {
            .current.prefixDigest = observed.prefixDigest
            .current.prefixSize   = observed.prefixSize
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
