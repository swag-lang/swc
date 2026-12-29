#global private

using Core, Gui, Net

const Page = """

    <body style='margin: 0'><link rel=stylesheet href=style.css>
    <div id=box></div><img id=picture src=picture.svg>

    """
const Sheet   = "#box { width: 60px; height: 10px; background: #ff0000 }"
const Picture = "<svg xmlns='http://www.w3.org/2000/svg' width='24' height='12'><rect width='24' height='12' fill='#0000ff'/></svg>"

// A site that answers `requests` requests. Its style sheet has moved.
struct Site
{
    listener: TcpListener
    thread:   Threading.Thread
    requests: u32
}

func serve(thread: *const Threading.Thread)
{
    let site = assume cast(*Site, thread.userParam)
    for _ in site.requests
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

        var head = "200 OK"
        var type = "text/html; charset=utf-8"
        var body = ""
        switch path
        {
        case "/": body = Page
        case "/style.css": head = "302 Found\r\nLocation: /css/style.css"
        case "/css/style.css":
            type = "text/css"
            body = Sheet
        case "/picture.svg":
            type = "image/svg+xml"
            body = Picture
        default: head = "404 Not Found"
        }

        let reply = Format.toString("HTTP/1.1 %\r\nContent-Type: %\r\nContent-Length: %\r\nConnection: close\r\n\r\n%",
                                    head,
                                    type,
                                    body.count,
                                    body)
        catch stream.writeAll(cast([..] const u8, reply.toString()))
        {
            return
        }
    }
}

// A page, its redirected sheet and its picture travel from a server to the view.
#test
{
    var site: Site
    site.listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    site.requests = 4
    let port = (expect site.listener.localAddress()).port
    expect site.thread.init(ref serve, ref site)
    expect site.thread.start()

    var host: Testing.HeadlessHost
    host.setup(200, 200)
    let view = HtmlView.createText(ref host.root, "")
    view.resize(200, 200)
    var client: Http.Client
    var loader: PageLoader
    expect loader.open(view, ref client)
    loader.load(Format.toString("http://127.0.0.1:%/", port).toString())

    // The timers of the loader and of the view carry the exchange, as in the application.
    var watch: Time.Stopwatch
    watch.start()
    while loader.page != 0 or loader.queue.pendingCount() != 0 or view.pendingResourceCount() != 0 or
          view.elementById("box") == HtmlNoNode
    {
        Swag.require(watch.elapsedMilliseconds() < 10_000)
        Threading.Thread.sleep(Time.Duration.fromMilliseconds(2))
        host.fireTimers()
        host.pump()
    }

    for _ in 5
    {
        host.fireTimers()
        host.pump()
    }

    // The box the sheet sizes and colors, then the picture under it.
    let image = host.render(view)
    let box   = image.pixelColor(50, 5)
    let under = image.pixelColor(12, 16)
    Swag.require(box.r > 200 and box.g < 60 and box.b < 60)
    Swag.require(under.b > 200 and under.r < 60 and under.g < 60)
    loader.queue.close()
    site.thread.wait()
}

// Only web addresses come out of a page.
#test
{
    Swag.require(resolveWebReference("http://a.test/x/y.html", "z z.png") == "http://a.test/x/z%20z.png")
    Swag.require(resolveWebReference("http://a.test/", "file:///etc/passwd").isEmpty())
    Swag.require(resolveWebReference("http://a.test/", "javascript:alert(1)").isEmpty())
}
