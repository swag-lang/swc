/*
Net provides blocking TCP and UDP, DNS resolution, bounded HTTP requests, client sessions and servers,
cookies, and URL helpers.

## Connect over TCP

```swag
#import("net")
using Net

#main
{
    var connection = try TcpStream.connect({address: [127, 0, 0, 1], port: 8080})
    let request = cast([..] const u8, "hello")
    var offset = 0_u64
    while offset < request.count
    {
        let sent = try connection.write(request[offset to])
        if sent == 0
        {
            fail NetworkError{"TCP stream stopped accepting bytes", code: 0}
        }

        offset += sent
    }
}
```

Streams own their connections and close them on drop. TCP and UDP support IPv4 and IPv6 on Linux
and Windows. TCP streams support no-delay mode, keepalive probes, read and write timeouts, and
shutting down the send side while keeping reads open. TCP and UDP blocking reads support
configurable timeouts. UDP supports broadcast and IPv4/IPv6 multicast membership. Operations can
fail or transfer fewer bytes than requested. DNS resolution preserves the platform resolver's
address order and resolves named services. DNS lookup is
synchronous and cannot be cancelled. HTTP and HTTPS clients and the HTTP/1.1 server are
available on Windows and Linux.
An HTTP server handles one request per connection by default. It can allow a bounded number of
requests when an idle read timeout is configured; closing the server stops its listener while
accepted connections remain independent. A blocked `accept` is not guaranteed to wake on close, so
coordinate shutdown with accept callers. `Http.post` streams a length-bounded request body from a
caller-provided reader.

## Request an HTTPS resource

```swag
#import("net")
using Core, Net

#main
{
    let target = try Url.parseHttp("https://example.com/?q=swag")
    let response = try Http.get(target.host, target.port, target.path, target.secure)
    if response.status == 200
    {
        Console.println(cast(string, response.body.toSlice()))
    }
}
```

HTTPS verifies certificates and host names against the platform trust roots. Linux loads
`libcurl.so.4` on the first HTTP request and needs thread-safe initialization and asynchronous DNS
support; TCP-only programs do not load it. Standard proxy settings remain effective, including
`NO_PROXY`. `SSL_CERT_FILE` and `SSL_CERT_DIR` override Linux CA roots for the server and HTTPS proxy.
Responses expose the final status, body, and ordered headers (including duplicate names). Requests
have bounded response bodies and return redirects without following them, so the caller
can decide which destinations are acceptable by default. GET can optionally follow at most ten
redirects; HTTPS requests cannot downgrade to HTTP, and redirect following rejects
origin-sensitive request headers. POST never follows redirects. [[Net.Http.get]] documents timeout
and header limits.

## Browse from one page to its resources

[[Net.Http.Client]] takes absolute URLs, reuses its connections, follows redirects and keeps cookies
in a [[Net.Http.CookieJar]]. [[Net.Url.resolve]] turns a reference found in a page into the URL to ask for.

```swag
#import("net")
using Core, Net

#main
{
    var jar: Http.CookieJar
    var client = Http.Client{cookies: ref jar}
    let options = Http.RequestOptions{maxRedirects: 10, decompress: true}
    let page = try client.request("https://example.com/", options: options)

    let style = try Url.resolve(page.url.toString(), "style.css")
    let sheet = try client.request(style.toString(), options: options)
    Console.println(sheet.response.body.count)
}
```

Raise a [[Net.Http.Cancellation]] from another thread to stop the requests that share it.

[[Net.Http.FetchQueue]] runs several `GET` requests at once on threads of its own and hands the
results back as they come, which suits a program that must not block while a page loads.

## Find a newer release

[[Net.checkForUpdate]] compares the installed version of a program with the latest release that a
[[Net.ReleaseSource]] returns. The source is any function; [[Net.latestGitHubRelease]] reads the
releases of a GitHub repository. Nothing is contacted until the program asks.

```swag
#import("net")
using Core, Net

#main
{
    let source = func||()->Release fail
    {
        return try latestGitHubRelease({owner: "someone", repository: "tool", tagPrefix: "v"})
    }

    let status = try checkForUpdate(source, "1.4.2")
    if status.isNewer do
        Console.println(status.release.pageUrl)
}
```

[[Net.downloadAsset]] then downloads one of the files of the release, and keeps it only when it has
the announced size and SHA-256 digest.

[[Net.selfUpdate]] chains all of it and replaces the running installation. A program using `gui`
only has to hand its steps to [[Gui.AppearanceButton.enableUpdates]]:

```swag
appearance.enableUpdates(Net.selfUpdate({source: source, application: "tool", installed: "1.4.2"}))
```

An installation is a folder holding `files.txt`, the list of its files. Without it, as beside a
program just built, nothing is offered, downloaded or replaced.

## Exchange WebSocket frames

```swag
#import("net")
using Core, Net

#main
{
    var peer = try WebSocket.connect("example.com", 80, "/events")
    try peer.sendFrame(.Text, "hello")
    let frame = try peer.receiveFrame()
    if frame.opcode == .Text
    {
        Console.println(cast(string, frame.payload.toSlice()))
    }
}
```

The client and server validate RFC 6455 upgrades and frame masking. Frames remain visible to the
caller, including fragments and control frames; `closeGracefully` performs the close handshake.
`WebSocket.connect` currently uses an unencrypted `ws://` transport. HTTPS requests verify TLS
certificates, but the module does not yet expose a reusable TLS stream.
*/
#global #[Swag.StrictSafety]

#import("core")
#static if #os == Swag.TargetOs.Linux
{
    #import("linux")
}

#static if #os == Swag.TargetOs.Windows
{
    #import("win32")
}

#run
{
    let cfg = unwrap Swag.compiler().getBuildCfg()
    cfg.moduleVersion     = #swcversion
    cfg.moduleRevision    = #swcrevision
    cfg.moduleBuildNum    = #swcbuildnum
    cfg.moduleNamespace   = "Net"
    cfg.backendKind       = .SharedLibrary
    cfg.repoPath          = "https://github.com/swag-lang/swc/blob/master/std/modules/net"
    cfg.genDoc.kind       = .Api
    cfg.genDoc.banner     = "Work in progress: Swag is pre-1.0. Syntax, libraries and these pages change often, and some claims are still being measured."
    cfg.genDoc.outputName = "std.net"
    cfg.genDoc.icon       = "favicon.svg"
    cfg.genDoc.css        = "css/style.css"
}
