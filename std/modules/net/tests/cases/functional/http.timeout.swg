#global private

using Core

struct HttpTimeoutFixture
{
    late listener:        *TcpListener
    late requestFinished: *Sync.Event
    received:             bool
}

// Sends one request to a peer that accepts it and stays silent. Returns whether the request reached
// the peer, which a timeout as short as `timeoutMs` does not guarantee on a busy machine.
func requestSilentPeer(timeoutMs: u32, error: *Swag.Error)->bool
{
    var listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let endpoint = expect listener.localEndpoint()
    var requestFinished: Sync.Event
    requestFinished.init(manual: false)
    var fixture = HttpTimeoutFixture{listener: ref listener, requestFinished: ref requestFinished}

    func stallHttp(thread: *const Threading.Thread)
    {
        let peer   = cast(*HttpTimeoutFixture, unwrap thread.userParam)
        var stream = expect peer.listener.accept()
        var buffer: [1024] u8

        // A client that gave up before sending closes its connection.
        catch
        {
            peer.received = (try stream.read(buffer)) > 0
        }

        peer.requestFinished.wait()
    }

    var thread: Threading.Thread
    expect thread.init(ref stallHttp, ref fixture)
    expect thread.start()
    var caught: Swag.Error
    discard catch Http.get("127.0.0.1", endpoint.port, "/", false, {timeoutMs: timeoutMs}) into caught
    deref error = caught
    requestFinished.signal()

    // Releases the peer when the client gave up before connecting. It is queued behind a client that did.
    var release = expect TcpStream.connect(endpoint)
    release.close()
    thread.wait()
    return fixture.received
}

// A peer that accepts a connection but never sends a response reaches the receive timeout.
#test
{
    var error: Swag.Error
    var timeoutMs = 100_u32
    Threading.waitUntil("a request that times out reaches its silent peer", func|ref error, ref timeoutMs|()->bool
    {
        let received = requestSilentPeer(timeoutMs, ref error)
        timeoutMs *= 2
        return received
    })

    Swag.require(error.value() is NetworkError)
    if error.value() is NetworkError as networkError
    {
        #static if #os == Swag.TargetOs.Windows
        {
            Swag.require(networkError.code == 12002)
        }     // ERROR_WINHTTP_TIMEOUT
        else
        {
            Swag.require(networkError.code == Curl.CURLE_OPERATION_TIMEDOUT)
        }
    }
}
