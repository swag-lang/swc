#global internal

using Core

// Polls metadata off the GUI thread and waits for two identical observations before reloading.
// Watching the path also detects editors that save by replacing the file atomically.
struct ViewerFileWatch
{
    load:          Viewer.BackgroundLoad!{File.FileInfo}
    current:       File.FileInfo
    candidate:     File.FileInfo
    hasCandidate:  bool
    ignorePending: bool
}

impl ViewerFileWatch
{
    func sameFile(a, b: File.FileInfo)->bool =>
        a.size == b.size and
        a.lastWriteTime == b.lastWriteTime and
        a.creationTime == b.creationTime

    // Reports whether `fileName` has changed on disk; each call either starts an asynchronous
    // `File.info` or collects its result. A change counts only once two consecutive results agree
    // on it, so a file still being written is not reloaded halfway.
    mtd poll(fileName: string)->bool
    {
        if not .load.started
        {
            .load.start(fileName, ref File.info)
            return false
        }

        if not .load.isDone()
        {
            return false
        }

        let matchesPath = .load.fileName == fileName and not .ignorePending
        .ignorePending = false
        var info: File.FileInfo
        let error = .load.finish(ref info)
        if not matchesPath or not error.isEmpty()
        {
            .hasCandidate = false
            return false
        }

        if sameFile(info, .current)
        {
            .hasCandidate = false
            return false
        }

        if .hasCandidate and sameFile(info, .candidate)
        {
            return true
        }

        .candidate    = #move info
        .hasCandidate = true
        return false
    }
}
