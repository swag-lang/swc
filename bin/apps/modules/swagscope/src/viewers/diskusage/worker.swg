#global internal
#global namespace Viewers.DiskUsage

using Core

struct WorkRequest
{
    query:           Query
    reset:           bool
    scan:            bool
    project:         bool
    duplicates:      bool
    exportPath:      String
    revealPath:      String
    revealDirectory: bool
    toggles:         Array!{u32}
}

struct WorkResult
{
    projection: Projection
    hasMore:    bool
    exported:   bool
    revealed:   bool
    path:       String
    failure:    Viewer.FailureDiagnostic
}

struct Worker
{
    model:           Model
    paths:           Array!{String}
    expanded:        HashSet!{u32}
    duplicates:      DuplicateReport
    duplicatesReady: bool
    nextProjection:  u64
    breakdown:       BreakdownCache
    directory:       FolderListing
    cursor:          u64
}

impl Worker
{
    mtd run(request: *const WorkRequest)->WorkResult fail
    {
        var result: #returntype
        if request.reset
        {
            .reset()
        }

        if request.scan
        {
            .advance()
        }

        result.hasMore = .cursor < .directory.entries.count or not .model.pending.isEmpty()
        if Swag.isCancelled()
        {
            return result
        }

        if request.duplicates
        {
            .findDuplicateFiles()
        }

        if not request.exportPath.isEmpty() and not Swag.isCancelled()
        {
            var report = createReport(ref .model, .paths.toSlice(), result.hasMore)
            var error: Swag.Error
            catch { try saveReport(ref report, request.exportPath) } into error
            result.failure  = Viewer.FailureDiagnostic.fromError(error.value())
            result.exported = result.failure.kind == .None and not Swag.isCancelled()
        }

        if not request.revealPath.isEmpty() and not Swag.isCancelled()
        {
            result.revealed = request.revealDirectory ? Env.openFile(request.revealPath) : Env.showInFileExplorer(request.revealPath)
        }

        for id in request.toggles
        {
            if .expanded.contains(id)
            {
                .expanded.remove(id)
            }
            else
            {
                .expanded.add(id)
            }
        }

        if request.query.reveal and request.query.selected < .model.entries.count
        {
            var id = .model.entries[request.query.selected].parent
            while id != NoEntry
            {
                .expanded.add(id)
                id = .model.entries[id].parent
            }
        }

        if result.hasMore
        {
            result.path = .cursor < .directory.entries.count ? .directory.request.path : .model.pending.back().path
        }

        let now = Time.monotonicMicroseconds()
        let scanningUpdate = request.scan and (not result.hasMore or now >= .nextProjection)
        if not Swag.isCancelled() and (request.project or request.duplicates or scanningUpdate)
        {
            var builder = ProjectionBuilder{ref .model, ref request.query, ref result.projection, ref .expanded}
            builder.build(ref .duplicates, .duplicatesReady, ref .breakdown)
            let finish = Time.monotonicMicroseconds()
            .nextProjection = finish + Math.max(280_000, (finish - now) * 2)
        }

        return result
    }

    private mtd advance()
    {
        const EntriesPerTurn = 512_u64
        let untilTime = Time.monotonicMicroseconds() + 40_000
        for EntriesPerTurn
        {
            if Swag.isCancelled() or Time.monotonicMicroseconds() >= untilTime
            {
                break
            }

            if .cursor == .directory.entries.count
            {
                if .model.pending.isEmpty()
                {
                    break
                }

                let folder = .model.pending.popBack()
                .directory = readFolder(ref folder)
                .cursor    = 0
                .model.publishFolder(folder.entry, folder.readCapacity, .directory.space, .directory.error)
                if .directory.entries.isEmpty()
                {
                    continue
                }
            }

            var entry = observeEntry(ref .directory.entries[.cursor])
            .model.publishEntry(.directory.request.entry, ref entry)
            .cursor += 1
        }
    }

    private mtd reset()
    {
        .directory      = {}
        .cursor         = 0
        .nextProjection = 0
        .breakdown      = {}
        .model.reset(.paths.toSlice())
        .expanded.clear()
        if .model.entries[0].children.count == 1
        {
            .expanded.add(.model.entries[0].children[0])
        }

        .duplicates      = {}
        .duplicatesReady = false
    }

    private mtd findDuplicateFiles()
    {
        var candidates: Array!{DuplicateCandidate}
        for item, index in .model.entries where not item.directory and not item.link
        {
            if Swag.isCancelled()
            {
                return
            }

            if item.version.sameFile(item.version)
            {
                candidates.add({cast(u32, index), item.path, item.version})
            }
        }

        .duplicates      = catch findDuplicates(candidates.toSlice()) orelse {}
        .duplicatesReady = not Swag.isCancelled()
    }
}
