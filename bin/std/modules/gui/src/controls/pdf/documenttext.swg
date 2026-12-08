#global #[Swag.Proven(.BoundCheck)]
#global internal
#global namespace Pdf

using Core

// The text of every page of a document, extracted on a worker so a search never waits for a
// page to decode on the GUI thread.
//
// The worker opens its own reader on the file: a reader is single-threaded, and the one a view
// turns pages with stays on the GUI thread. Pages are extracted in order through
// [[Gui.Pdf.Reader.loadPageText]], and a page's text is readable as soon as `readyCount` passes
// its index. The task borrows the value until `stop` or `wait` returns, so its owner stops it
// before releasing it.
#[Swag.NoCopy]
struct DocumentText
{
    task:     Swag.Task
    fileName: String
    pages:    Array!{String}     // One entry per page, written once by the worker before it is published.
    ready:    u32                // Pages published so far, from the first; read and written atomically.
    cancel:   u32                // Asks the worker to stop after the page it is on; read and written atomically.
    failed:   Array!{bool}       // Whether each page's text could not be read, written with `pages`.
    started:  bool
}

impl DocumentText
{
    // Starts extracting the `pageCount` pages of `fileName` on a worker; `owner`, when given,
    // receives a [[Gui.TaskEvent]] naming `task` once every page is published.
    mtd start(fileName: string, pageCount: u64, owner: maybe *Wnd = null)
    {
        Swag.assert(not .started)
        .fileName = fileName
        .pages.resize(pageCount)
        .failed.resize(pageCount)
        .ready   = 0
        .cancel  = 0
        .started = true

        let text = me
        .task.submit(func|text|() { text.extract() }, owner ? owner.taskNotifier(ref .task) : null)
    }

    // Returns how many pages, from the first, have their text published.
    mtd readyCount()->u64 => cast(u64, Atomic.get(ref .ready))

    // Reports whether every page has its text published.
    mtd isComplete()->bool => .started and .readyCount() == .pages.count

    // Reports whether one published page's text could not be read, rather than holding none.
    mtd pageFailed(index: u64)->bool
    {
        Swag.assert(index < .readyCount())
        return .failed[index]
    }

    // Returns the text of one published page.
    mtd pageText(index: u64)->string
    {
        Swag.assert(index < .readyCount())
        return .pages[index].toString()
    }

    // Blocks until every page is published.
    mtd wait()
    {
        if .started
        {
            .task.wait()
        }
    }

    // Stops the worker after the page it is on and releases everything extracted.
    mtd stop()
    {
        if not .started
        {
            return
        }

        Atomic.exchange(ref .cancel, 1)
        .task.wait()
        .started = false
        .pages.clear()
        .failed.clear()
        .ready  = 0
        .cancel = 0
    }

    mtd opDrop()
    {
        .stop()
    }

    // Runs on the worker: opens the file and publishes each page's text in order.
    //
    // A file that cannot be reopened, or a page that cannot be decoded, publishes empty text
    // rather than leaving a search waiting for it.
    private mtd extract()
    {
        var openErrorOutcome: Swag.Error
        var reader: #decltype(expect Reader.open(.fileName.toString()))
        catch { reader = try Reader.open(.fileName.toString()) } into openErrorOutcome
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
                if Atomic.get(ref .cancel) != 0
                {
                    return
                }

                var pageErrorOutcome: Swag.Error
                var text: #decltype(expect reader.loadPageText(index))
                catch { text = try reader.loadPageText(index) } into pageErrorOutcome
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
