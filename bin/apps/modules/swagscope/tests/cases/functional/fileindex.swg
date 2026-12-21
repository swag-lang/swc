#global private

using Core, Swag, Viewers.DiskUsage

// Indexing and searching use the same commands exposed to external tools.
#test
{
    let root = Testing.tempFilePath("scope-index-", "")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    let cache = expect FileIndexCache.path(root)
    defer if cache.count { discard catch File.delete(cache) }
    expect File.writeAllText(Path.combine(root, "first.txt"), "one")
    expect File.writeAllText(Path.combine(root, "second.txt"), "two")

    var catalog: Commands.Catalog
    expect registerFileIndexCommands(ref catalog)
    expect catalog.run("scope.files", "scope.files.index", ["--root", root, "--refresh"])

    var status: IndexStatus
    let deadline = Time.monotonicMicroseconds() + 10_000_000
    while Time.monotonicMicroseconds() < deadline
    {
        expect catalog.run("scope.files", "scope.files.indexStatus",
                           receive: func|result = ref status|(value) fail
                           {
                               deref result = try cast(IndexStatus, value)
                           })
        if not status.running
        {
            break
        }
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(not status.running and status.error.isEmpty())
    Swag.require(status.entries == 3 and status.failedDirectories == 0)
    var results: SearchResults
    expect catalog.run("scope.files", "scope.files.search", ["--text", ".txt", "--limit", "1"],
                       receive: func|result = ref results|(value) fail
                       {
                           deref result = try cast(SearchResults, value)
                       })
    Swag.require(results.count == 2 and results.paths.count == 1)

    // Disk Usage can reuse a names-only snapshot and collect allocations on demand.
    expect File.writeAllText(Path.combine(root, "later.bin"), "later")
    var worker: Viewers.DiskUsage.Worker
    worker.paths.add(root)
    var request = WorkRequest{reset: true, scan: true}
    var outcome = expect worker.run(ref request)
    request.reset = false
    while outcome.hasMore
    {
        outcome = expect worker.run(ref request)
    }
    Swag.require(outcome.cached and worker.model.entries[0].files == 2)

    request.reset = true
    outcome = expect worker.run(ref request)
    request.reset = false
    while outcome.hasMore
    {
        outcome = expect worker.run(ref request)
    }
    Swag.require(not outcome.cached and worker.model.entries[0].files == 3)

    // An unverifiable saved index is served while a fresh scan runs.
    expect File.writeAllText(Path.combine(root, "newest.dat"), "new")
    expect catalog.run("scope.files", "scope.files.index", ["--root", root])
    let reloadDeadline = Time.monotonicMicroseconds() + 10_000_000
    while Time.monotonicMicroseconds() < reloadDeadline
    {
        expect catalog.run("scope.files", "scope.files.indexStatus",
                           receive: func|result = ref status|(value) fail
                           {
                               deref result = try cast(IndexStatus, value)
                           })
        if not status.running
        {
            break
        }
        Threading.Thread.sleep(1_ms)
    }
    Swag.require(not status.running and status.error.isEmpty())
    results = {}
    expect catalog.run("scope.files", "scope.files.search", ["--text", "newest"],
                       receive: func|result = ref results|(value) fail
                       {
                           deref result = try cast(SearchResults, value)
                       })
    Swag.require(results.count == 1)
}
