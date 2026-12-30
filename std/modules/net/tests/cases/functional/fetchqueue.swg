#global private

using Core

// A server that answers `count` requests in the order they arrive, then stops. Each answer names
// the path it was asked for.
struct ScriptedSite
{
    listener: TcpListener
    thread:   Threading.Thread
    count:    u32
    port:     u16
}

func serveSite(thread: *const Threading.Thread)
{
    let site = assume cast(*ScriptedSite, thread.userParam)
    for _ in site.count
    {
        var stream = catch site.listener.accept()
        {
            return
        }

        var request: [4096] u8
        let count = catch stream.read(request[0 until 4096])
        {
            return
        }

        let text  = cast(string, request[until count])
        let first = Utf8.indexOf(text, ' '_rune) + 1
        let path  = text[first until Utf8.indexOf(text, ' ', first)]
        let reply = Format.toString("HTTP/1.1 200 OK\r\nContent-Length: %\r\nConnection: close\r\n\r\n%", path.count, path)
        catch stream.writeAll(cast([..] const u8, reply.toString()))
        {
            return
        }
    }
}

func startSite(site: *ScriptedSite, count: u32) fail
{
    site.listener = try TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    site.port     = (try site.listener.localAddress()).port
    site.count    = count
    try site.thread.init(ref serveSite, site)
    try site.thread.start()
}

// Every address added gives one result, with its own body or the reason it failed.
#test
{
    var site: ScriptedSite
    expect startSite(ref site, 3)
    var client: Http.Client
    var queue:  Http.FetchQueue
    expect queue.open(ref client, {concurrency: 3})

    let paths: [3] string = ["/a", "/b", "/c"]
    var ids:   Array!{u64}
    for path in paths
    {
        var address = Format.toString("http://127.0.0.1:%", site.port)
        address += path
        ids.add(queue.add(address.toString()))
    }

    ids.add(queue.add("ftp://127.0.0.1/"))
    var seen:   u64
    var result: Http.FetchResult
    while queue.pendingCount() != 0
    {
        Swag.require(queue.take(ref result, 10_000))
        seen += 1
        for id, index in ids where id == result.id
        {
            if index == 3
            {
                Swag.require(result.error.count != 0)
            }
            else
            {
                Swag.require(result.error.isEmpty() and result.received.response.status == 200)
                Swag.require(cast(string, result.received.response.body.toSlice()) == paths[index])
            }
        }
    }

    Swag.require(seen == 4 and not queue.take(ref result))
    site.thread.wait()
}

// Cancelling forgets what was asked, and closing ends the workers even mid-request.
#test
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let port     = (expect listener.localAddress()).port
    var client: Http.Client
    var queue:  Http.FetchQueue
    Swag.require(queue.add("http://127.0.0.1/") == 0)
    expect queue.open(ref client, {concurrency: 1, timeoutMs: 3_000})

    // Nothing answers: the first request waits and the second is queued behind it.
    let address = Format.toString("http://127.0.0.1:%/", port)
    discard queue.add(address.toString())
    discard queue.add(address.toString())
    queue.cancelAll()
    var result: Http.FetchResult
    Swag.require(queue.pendingCount() == 0 and not queue.take(ref result, 100))
    queue.close()
    queue.close()
}
