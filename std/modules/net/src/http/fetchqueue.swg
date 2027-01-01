#global public
#global namespace Http

using Core

// What one address added to a [[Net.Http.FetchQueue]] gave.
struct FetchResult
{
    public
    {
        id:       u64                // What [[Net.Http.FetchQueue.add]] returned.
        url:      String             // The address as it was added.
        received: ClientResponse     // The final response and its URL, whatever its status.
        error:    String             // Why there is no response; empty when `received` holds one.
    }
}

// How a [[Net.Http.FetchQueue]] fetches.
struct FetchOptions
{
    public
    {
        concurrency:  u32    = 6                   // Requests running at once, from 1 to 16.
        maxBodyBytes: u64    = 8 * 1024 * 1024     // Largest body, both as received and decompressed.
        timeoutMs:    u32    = 15_000              // Timeout of a request, as for [[Net.Http.get]].
        maxRedirects: u8     = 10                  // Redirects followed, as by [[Net.Http.Client.request]].
        userAgent:    string = "Swag Net"          // Borrowed until the queue is closed.
    }
}

private struct FetchJob
{
    id:           u64
    url:          String
    cancellation: Cancellation
    dropped:      bool     // Cancelled while running: its result is not wanted.
    received:     ClientResponse
    error:        String
}

// Fetches addresses with `GET` on threads of its own, a few at a time.
//
// This is what a page needs for its resources: add each address, then take the results as they
// come, from a loop or a timer. Bodies are decompressed. The queue borrows its client, so cookies
// and connections are shared with the other requests of that client.
//
// Open it once, keep it where it is, and close it before the client goes away. Its operations
// belong to one thread; the workers are internal. Results wait in memory until they are taken.
//
// ```swag
// #import("net")
// using Core, Net
//
// #main
// {
//     var client: Http.Client
//     var queue:  Http.FetchQueue
//     try queue.open(ref client)
//     discard queue.add("https://example.com/")
//     var result: Http.FetchResult
//     while queue.pendingCount() != 0
//     {
//         if queue.take(ref result, 100)
//         {
//             Console.println(result.url, " ", result.received.response.status)
//         }
//     }
// }
// ```
#[Swag.NoCopy]
struct FetchQueue
{
    client:  maybe *Client
    options: FetchOptions
    mutex:   Swag.Mutex
    work:    Swag.Condition     // A job waits, or the queue closes.
    ready:   Swag.Condition     // A result is there to take.
    waiting: Array!{*FetchJob}
    running: Array!{*FetchJob}
    done:    Array!{*FetchJob}
    workers: Array!{*Threading.Thread}
    lastId:  u64
    closing: bool
}

impl FetchQueue
{
    // Closes the queue and waits for its workers before releasing it.
    mtd opDrop()
    {
        .close()
    }

    // Starts the workers. Fails for an open queue, bad options, or a thread the system refuses.
    mtd open(client: *Client, options: FetchOptions = {}) fail
        where .client keeps client
        where .options keeps options.userAgent
        where ends .workers
        where ends any Threading.Thread
    {
        if .client or options.concurrency == 0 or options.concurrency > 16 or options.maxRedirects > 10
        {
            fail Errors.BadParameterError{}
        }

        .client  = client
        .options = options
        .closing = false
        var opened = false
        defer if not opened
        {
            .close()
        }

        for _ in options.concurrency
        {
            let worker  = Memory.new!{Threading.Thread}()
            var started = false
            defer if not started
            {
                if worker.isValid()
                {
                    worker.wait()
                }

                Memory.delete(worker)
            }

            try worker.init(func(thread) => (assume cast(*FetchQueue, thread.userParam)).runWorker(), me)
            try worker.start()
            .workers.add(worker)
            started = true
        }

        opened = true
    }

    // Cancels everything and waits for the workers to end.
    //
    // A request in progress notices cancellation as [[Net.Http.Cancellation]] says.
    // Closing a closed queue does nothing.
    mtd close()
        where ends .workers
        where drops Threading.Thread
        where ends any Threading.Thread
    {
        .cancelAll()
        .mutex.lock()
        .closing = true
        .mutex.unlock()
        .work.wakeAll()
        for worker in .workers
        {
            worker.wait()
            Memory.delete(worker)
        }

        .workers.clear()
        .client = null
    }

    // Queues an absolute HTTP or HTTPS URL, and returns the identifier of its result.
    //
    // Returns zero, queueing nothing, when the queue is not open. A URL that cannot be requested
    // gives a result with an error.
    mtd add(url: string)->u64
    {
        if not .client
        {
            return 0
        }

        let job = Memory.new!{FetchJob}()
        job.url = url
        .mutex.lock()
        .lastId += 1
        job.id  = .lastId
        .waiting.add(job)
        let id = job.id
        .mutex.unlock()
        .work.wake()
        return id
    }

    // Takes the oldest result, waiting up to `milliseconds` for one.
    //
    // Returns whether a result was available. It does not wait when nothing is pending.
    mtd take(result: *FetchResult, milliseconds: u32 = 0)->bool
        where ends result.url
        where ends result.received
        where ends result.error
    {
        var watch: Time.Stopwatch
        watch.start()
        .mutex.lock()
        defer .mutex.unlock()
        while .done.isEmpty()
        {
            let spent = cast(u64, watch.elapsedMilliseconds())
            if spent >= milliseconds or (.waiting.isEmpty() and .running.isEmpty())
            {
                return false
            }

            discard .ready.waitFor(ref .mutex, cast(u32, milliseconds - spent))
        }

        let job = .done[0]
        .done.removeAtOrdered(0)
        result.id       = job.id
        result.url      = #move job.url
        result.received = #move job.received
        result.error    = #move job.error
        Memory.delete(job)
        return true
    }

    // Returns the number of addresses added whose result has not been taken or cancelled.
    mtd pendingCount()->u64
    {
        .mutex.lock()
        defer .mutex.unlock()
        var result = .waiting.count + .done.count
        for job in .running where not job.dropped
        {
            result += 1
        }

        return result
    }

    // Forgets every address added so far, as when a page is left. None of their results is given.
    mtd cancelAll()
    {
        .mutex.lock()
        defer .mutex.unlock()
        for job in .waiting
        {
            Memory.delete(job)
        }

        for job in .done
        {
            Memory.delete(job)
        }

        .waiting.clear()
        .done.clear()
        for job in .running
        {
            job.dropped = true
            job.cancellation.cancel()
        }
    }

    private mtd runWorker()
    {
        for
        {
            .mutex.lock()
            while .waiting.isEmpty() and not .closing
            {
                .work.wait(ref .mutex)
            }

            if .closing
            {
                .mutex.unlock()
                return
            }

            let job = .waiting[0]
            .waiting.removeAtOrdered(0)
            .running.add(job)
            .mutex.unlock()

            .fetch(job)

            .mutex.lock()
            for running, index in .running where running == job
            {
                .running.removeAtOrdered(index)
                break
            }

            if job.dropped
            {
                Memory.delete(job)
            }
            else
            {
                .done.add(job)
            }

            .mutex.unlock()
            .ready.wakeAll()
        }
    }

    private mtd fetch(job: *FetchJob)
    {
        var options = RequestOptions{userAgent: .options.userAgent,
                                     timeoutMs: .options.timeoutMs,
                                     maxBodyBytes: .options.maxBodyBytes,
                                     maxRedirects: .options.maxRedirects,
                                     decompress: true,
                                     cancellation: ref job.cancellation}
        var outcome: Swag.Error
        catch { job.received = try .client!.request(job.url.toString(), options: options) } into outcome
        let error = outcome.value()
        if error != null
        {
            job.error = Errors.message(error)
        }
    }
}
