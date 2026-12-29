#global internal
#global namespace Pdf

using Core

// Owns text extraction and the snapshot it reads after the view releases a document.
#[Swag.NoCopy]
struct DocumentTextWorker
{
    allocator: maybe Swag.IAllocator
    task:      Swag.Task
    source:    ReaderSource
    pages:     Array!{String}     // One entry per page, written once before publication.
    ready:     u32     // Pages published so far, read and written atomically.
    failed:    Array!{bool}       // Failed reads, written with `pages`.
}

// The current document's extraction. Every reader is single-threaded, so the worker opens an
// independent reader from the view's snapshot and publishes each page as it arrives.
#[Swag.NoCopy]
struct DocumentText
{
    #[Swag.View]
    worker: maybe *DocumentTextWorker
}

// Frees `worker` once its task has finished, and reports whether it did. With `join`, waits for the
// task: only a terminal shutdown can afford it.
func releaseWorker!{T}(worker: *T, join: bool)->bool
    where ends worker
{
    if not join and worker.task.isPending()
    {
        return false
    }

    worker.task.wait()
    Memory.delete(worker, #copy worker.allocator)
    return true
}

impl DocumentText
{
    mtd start(source: *const Reader)
    {
        Swag.assert(not .worker)
        let allocator = Swag.getContext().allocator
        let worker    = Memory.new!{DocumentTextWorker}(allocator)
        worker.allocator = allocator
        worker.source    = source.source()
        let pageCount = source.pageCount()
        worker.pages.resize(pageCount)
        worker.failed.resize(pageCount)
        .worker = worker
        worker.task.submit(func|worker|() { worker.extract() })
    }

    mtd const isStarted()->bool => .worker != null

    mtd const pageCount()->u64 => .worker ? .worker.pages.count : 0

    // Returns how many pages, from the first, have their text published.
    mtd readyCount()->u64
    {
        let worker = .worker
        return worker ? cast(u64, Atomic.get(ref worker.ready)) : 0
    }

    mtd isComplete()->bool => .isStarted() and .readyCount() == .pageCount()

    // Reports whether one published page's text could not be read, rather than holding none.
    mtd pageFailed(index: u64)->bool
    {
        Swag.assert(index < .readyCount())
        return .worker!.failed[index]
    }

    // Returns the text of one published page.
    mtd pageText(index: u64)->string
    {
        Swag.assert(index < .readyCount())
        return .worker!.pages[index].toString()
    }

    // Blocks until every page is published, for callers that ask for a synchronous search.
    mtd wait()
    {
        if let worker = .worker
        {
            worker.task.wait()
        }
    }

    // Retires this extraction immediately. Its snapshot is freed when the worker exits.
    mtd stop(app: *Application)
        where ends app
    {
        if .worker
        {
            let worker: *DocumentTextWorker = .worker
            .worker = null
            worker.task.cancel()
            app.retirePdfWorker(func|worker|(join) => releaseWorker(worker, join))
        }
    }

    mtd opDrop()
    {
        if let worker = .worker
        {
            worker.task.cancel()
            discard releaseWorker(worker, join: true)
        }
    }
}

impl DocumentTextWorker
{
    // Runs on the worker: opens the snapshot and publishes each page's text in order.
    //
    // A snapshot that cannot be read, or a page that cannot be decoded, publishes empty text
    // rather than leaving a search waiting for it.
    mtd extract()
    {
        var openErrorOutcome: Swag.Error
        var reader: Reader
        catch { reader = try .source.open() } into openErrorOutcome
        if Swag.isCancelled()
        {
            return
        }

        let openError = openErrorOutcome.value()
        if openError != null
        {
            for index in .failed.count
            {
                .failed[index] = true
            }
        }
        else
        {
            let count = Math.min(reader.pageCount(), .pages.count)
            for index in count
            {
                if Swag.isCancelled()
                {
                    return
                }

                var pageErrorOutcome: Swag.Error
                var text: #decltype(expect reader.loadPageText(index))
                catch { text = try reader.loadPageText(index, allowPartial: true) } into pageErrorOutcome
                if Swag.isCancelled()
                {
                    return
                }

                let pageError = pageErrorOutcome.value()
                if pageError == null
                {
                    .pages[index] = #move text
                }
                else
                {
                    .failed[index] = true
                }

                Atomic.exchange(ref .ready, cast(u32, (index + 1)))
            }
        }

        Atomic.exchange(ref .ready, cast(u32, .pages.count))
    }
}
