#global if #command == Swag.CompilerCommand.Test
#global if #os == Swag.TargetOs.Linux
#global private

using Core, Pixel

func selectionPeerPath()->String => Path.combine(testSourceRoot(), "fixtures/py/clipboard.x11.peer.py")

func startSelectionPeer(mode: string)->Env.Process
{
    let path = selectionPeerPath()
    var peer = expect Env.startProcess(Env.StartInfo{fileName: "python3", arguments: [path.toString(), mode],
                                                     standardOutput: .Pipe, standardError: .Pipe})
    let deadline = Time.monotonicMilliseconds() + 3000
    for
    {
        peer.readAvailable()
        if peer.standardOutput() == "ready\n"
        {
            return #move peer
        }

        if not peer.isRunning() or Time.monotonicMilliseconds() >= deadline
        {
            discard catch peer.kill()
            discard catch peer.waitForExit()
            Swag.require(false, "independent X11 peer did not become ready")
        }

        discard expect peer.tryWaitForExit(5_ms)
    }
}

func stopSelectionPeer(peer: *Env.Process)
{
    discard catch peer.kill()
    discard catch peer.waitForExit()
}

func waitSelectionPeer(peer: *Env.Process, milliseconds: s32)
{
    let finished = expect peer.tryWaitForExit(Time.Duration.fromMilliseconds(milliseconds))
    Swag.require(finished, peer.standardError())
}

func readSelectionPeer(mode: string)
{
    let path = selectionPeerPath()
    var peer = expect Env.startProcess(Env.StartInfo{fileName: "python3", arguments: [path.toString(), mode],
                                                     standardOutput: .Pipe, standardError: .Pipe})
    defer stopSelectionPeer(ref peer)
    waitSelectionPeer(ref peer, 8000)
    Swag.require(peer.exitCode() == 0, peer.standardError())
    Swag.require(peer.standardOutput() == "ok\n")
}

// This opt-in test writes to the desktop selection. The runner must create an isolated
// Xvfb and set this marker; the ordinary sandbox clipboard suite remains process-local.
#[Swag.TestTag("integration.clipboard")]
#test
{
    Swag.require(Env.variable("SWAG_TEST_ISOLATED_X11") == "1", "clipboard integration requires an isolated X11 server")
    let wasFake = Clipboard.g_Fake.enabled
    Clipboard.g_Fake.enabled = false
    defer Clipboard.g_Fake.enabled = wasFake
    defer Clipboard.clear()
    Swag.require(not Clipboard.isFake())

    Clipboard.setString("native-é")
    Swag.require(Clipboard.getString() == "native-é")
    readSelectionPeer("read-text")

    var large: String
    for 262144
    {
        large += 'x'
    }

    Clipboard.setString(large.toString())
    readSelectionPeer("read-large")

    // Files travel as a text/uri-list another client reads, every byte outside the unreserved
    // set percent-encoded, and come back as the same paths.
    var paths: Array!{String}
    paths.add("/tmp/swag capture/demo réglages.gif")
    paths.add("/tmp/second.gif")
    Clipboard.setFiles(paths.toSlice())
    readSelectionPeer("read-files")
    let files = Clipboard.getFiles()
    Swag.require(files.count == 2 and files[0] == paths[0] and files[1] == paths[1])

    var image = Image.create(3, 2, .BGRA8)
    image.clear()
    Clipboard.addImage(image)
    Swag.require(Clipboard.hasImage() and not Clipboard.hasString())
    readSelectionPeer("read-png")
    let copied = Clipboard.getImage()
    Swag.require(copied.isValid() and copied.width == 3 and copied.height == 2)

    let format = expect Clipboard.registerFormat("Swag.Selection.Peer")
    scope
    {
        var peer = startSelectionPeer("offer")
        defer stopSelectionPeer(ref peer)
        Swag.require(Clipboard.getString() == "étranger")
        let externalImage = Clipboard.getImage()
        Swag.require(externalImage.isValid() and externalImage.width == 2 and externalImage.height == 1)
        let color = externalImage.pixelColor(0, 0)
        Swag.require(color.r == 0x10 and color.g == 0x20 and color.b == 0x30 and color.a == 0xFF)
        let bytes = Clipboard.getTypedData(format, null)
        Swag.require(cast(string, bytes.toSlice()) == "payload")

        // Claiming one format retains another owner's unrelated format.
        Clipboard.addString("native-é")
        waitSelectionPeer(ref peer, 3000)
        Swag.require(peer.exitCode() == 0)
        Swag.require(Clipboard.getString() == "native-é")
        let retained = Clipboard.getTypedData(format, null)
        Swag.require(cast(string, retained.toSlice()) == "payload")
        Swag.require(Clipboard.hasImage())
    }

    scope
    {
        var peer = startSelectionPeer("offer-large")
        defer stopSelectionPeer(ref peer)
        let copied = Clipboard.getString()
        Swag.require(copied.count == 262144)
        for byte in copied.toString()
        {
            Swag.require(byte == 'q')
        }

        Clipboard.clear()
        waitSelectionPeer(ref peer, 3000)
        Swag.require(peer.exitCode() == 0)
    }

    scope
    {
        var peer = startSelectionPeer("offer-silent")
        defer stopSelectionPeer(ref peer)
        let started = Time.monotonicMilliseconds()
        Swag.require(Clipboard.getString().isEmpty())
        let elapsed = Time.monotonicMilliseconds() - started
        Swag.require(elapsed >= 3000 and elapsed < 7500)
        Clipboard.clear()
        waitSelectionPeer(ref peer, 3000)
    }

    for mode in ["offer-oversize", "offer-invalid-utf8"]
    {
        var peer = startSelectionPeer(mode)
        defer stopSelectionPeer(ref peer)
        let started = Time.monotonicMilliseconds()
        Swag.require(Clipboard.getString().isEmpty())
        Swag.require(Time.monotonicMilliseconds() - started < 2000)
        Clipboard.clear()
        waitSelectionPeer(ref peer, 3000)
    }

    scope
    {
        var peer = startSelectionPeer("offer")
        defer stopSelectionPeer(ref peer)
        Swag.require(Clipboard.getString() == "étranger")

        // The server drops a dead owner's selection even when it never sent a clear request.
        stopSelectionPeer(ref peer)
        let deadline = Time.monotonicMilliseconds() + 2000
        while Clipboard.hasString() and Time.monotonicMilliseconds() < deadline
        {
            Threading.Thread.sleep(10_ms)
        }

        Swag.require(not Clipboard.hasString() and Clipboard.getString().isEmpty())
    }

    Clipboard.setString("native-é")
    readSelectionPeer("read-text")
    Clipboard.setString("")
    Swag.require(Clipboard.hasString() and Clipboard.getString().isEmpty())
    readSelectionPeer("read-empty")
    Clipboard.clear()
    Swag.require(not Clipboard.hasString() and not Clipboard.hasImage() and not Clipboard.hasFormat(format))
}
