#global private
#global #[Swag.StrictSafety]

using Core

// The release `app-1.1.0`, which holds `files.txt` and `prog`, as each system publishes it.
#static if #os == Swag.TargetOs.Windows
{
    const Package: [?] u8 = [
        0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x21, 0x5C, 0xAA, 0x42,
        0x30, 0x5D, 0x11, 0x00, 0x00, 0x00, 0x0F, 0x00, 0x00, 0x00, 0x13, 0x00, 0x00, 0x00, 0x61, 0x70,
        0x70, 0x2D, 0x31, 0x2E, 0x31, 0x2E, 0x30, 0x2F, 0x66, 0x69, 0x6C, 0x65, 0x73, 0x2E, 0x74, 0x78,
        0x74, 0x4B, 0xCB, 0xCC, 0x49, 0x2D, 0xD6, 0x2B, 0xA9, 0x28, 0xE1, 0x2A, 0x28, 0xCA, 0x4F, 0xE7,
        0x02, 0x00, 0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x21, 0x5C,
        0x45, 0x44, 0xE3, 0x6B, 0x05, 0x00, 0x00, 0x00, 0x03, 0x00, 0x00, 0x00, 0x0E, 0x00, 0x00, 0x00,
        0x61, 0x70, 0x70, 0x2D, 0x31, 0x2E, 0x31, 0x2E, 0x30, 0x2F, 0x70, 0x72, 0x6F, 0x67, 0xCB, 0x4B,
        0x2D, 0x07, 0x00, 0x50, 0x4B, 0x01, 0x02, 0x14, 0x03, 0x14, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00,
        0x00, 0x21, 0x5C, 0xAA, 0x42, 0x30, 0x5D, 0x11, 0x00, 0x00, 0x00, 0x0F, 0x00, 0x00, 0x00, 0x13,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x01, 0x00, 0x00, 0x00,
        0x00, 0x61, 0x70, 0x70, 0x2D, 0x31, 0x2E, 0x31, 0x2E, 0x30, 0x2F, 0x66, 0x69, 0x6C, 0x65, 0x73,
        0x2E, 0x74, 0x78, 0x74, 0x50, 0x4B, 0x01, 0x02, 0x14, 0x03, 0x14, 0x00, 0x00, 0x00, 0x08, 0x00,
        0x00, 0x00, 0x21, 0x5C, 0x45, 0x44, 0xE3, 0x6B, 0x05, 0x00, 0x00, 0x00, 0x03, 0x00, 0x00, 0x00,
        0x0E, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x01, 0x42, 0x00,
        0x00, 0x00, 0x61, 0x70, 0x70, 0x2D, 0x31, 0x2E, 0x31, 0x2E, 0x30, 0x2F, 0x70, 0x72, 0x6F, 0x67,
        0x50, 0x4B, 0x05, 0x06, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x02, 0x00, 0x7D, 0x00, 0x00, 0x00,
        0x73, 0x00, 0x00, 0x00, 0x00, 0x00]
    const PackageName   = "app-1.1.0-windows-x86_64"
    const PackageEnd    = ".zip"
    const PackageDigest = "28a0731d0fb1f9059f75870aceef2c543d54b28e2545a63c50bccad3bd7dcfa9"
}

#static if #os != Swag.TargetOs.Windows
{
    const Package: [?] u8 = [
        0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0xFF, 0xED, 0xD3, 0x41, 0x0A, 0xC2, 0x30,
        0x10, 0x40, 0xD1, 0x59, 0xF7, 0x14, 0x5E, 0xC0, 0x38, 0xA3, 0x69, 0x7B, 0x9E, 0x2C, 0xAA, 0x08,
        0xA2, 0xA1, 0x8D, 0xE8, 0xF1, 0x4D, 0xBA, 0xA8, 0x50, 0x70, 0xA7, 0x05, 0xE9, 0x7F, 0x9B, 0x09,
        0xD9, 0xCC, 0x62, 0xF8, 0x21, 0xC6, 0xAD, 0x39, 0x73, 0xBA, 0x3B, 0x9E, 0x2F, 0xDD, 0xE0, 0xD2,
        0x33, 0xC9, 0xB7, 0x69, 0xD6, 0x78, 0x3F, 0xCE, 0x6C, 0x3E, 0x55, 0xAD, 0x7D, 0xBF, 0xCB, 0xBF,
        0x99, 0xEE, 0x4D, 0x36, 0x2A, 0x0B, 0xB8, 0x0F, 0x29, 0xF4, 0x79, 0xBD, 0xAC, 0xD3, 0x74, 0xF5,
        0x2A, 0xF6, 0xB7, 0x53, 0x25, 0x58, 0x97, 0x30, 0xF5, 0x5F, 0xEE, 0xFF, 0x9B, 0x1D, 0x25, 0xEA,
        0xB6, 0xAE, 0x3F, 0xF7, 0xAF, 0x87, 0x59, 0xFF, 0xAA, 0xBE, 0xA1, 0xFF, 0x25, 0x5C, 0xBB, 0x07,
        0x11, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFC, 0xB1, 0x17,
        0xF6, 0xA4, 0x70, 0x0A, 0x00, 0x28, 0x00, 0x00]
    const PackageName   = "app-1.1.0-linux-x86_64"
    const PackageEnd    = ".tar.gz"
    const PackageDigest = "bafa1649c948c0fa688c9ce3619f40f9838cd51a8720cb4a28e2bf242c1d2c60"
}

// The loopback server that serves the package once.
struct PackageServer
{
    listener: TcpListener
    reply:    String
}

#[Swag.Trusted("The test starts this thread with the address of its 'PackageServer', which it declares first and does not write until the wait")]
private func packageServer(thread: *const Threading.Thread)->*PackageServer
{
    return cast(*PackageServer, unwrap thread.userParam)
}

func servePackage(thread: *const Threading.Thread)
{
    let server = packageServer(thread)
    var stream = expect server.listener.accept()
    var request: [4096] u8
    discard expect stream.read(request)
    expect stream.writeAll(cast([..] const u8, server.reply.toString()))
}

// An installation gets the new version, loses the files it no longer has, and keeps the others.
#test
{
    var server: PackageServer
    server.reply    = String.from(Format.toString("HTTP/1.1 200 OK\r\nContent-Length: %\r\nConnection: close\r\n\r\n", Package.count))
    server.reply    += cast(string, cast([..] const u8, Package))
    server.listener = expect TcpListener.listen({address: [127, 0, 0, 1], port: 0})
    let port = (expect server.listener.localEndpoint()).port
    var thread: Threading.Thread
    expect thread.init(ref servePackage, ref server)
    expect thread.start()

    let folder = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("swag-selfupdate-%", Guid128.random()))
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder.toString(), recurse: true)

    let source = func|port|()->Release fail
    {
        var release: Release
        release.version = "1.1.0"
        var asset: ReleaseAsset
        asset.name   = PackageName
        asset.name   += #cfg == "devmode" ? "-devmode" : ""
        asset.name   += PackageEnd
        asset.url    = Format.toString("http://127.0.0.1:%/package", port)
        asset.size   = Package.count
        asset.sha256 = PackageDigest
        release.assets.add(#move asset)
        return release
    }

    // A folder that lists no file is not an installation: nothing is offered.
    let options = SelfUpdateOptions{source: source, application: "app", installed: "1.0.0", directory: folder.toString()}
    Swag.require(not selfUpdate(options).available)

    expect File.writeAllText(Path.combine(folder, "files.txt"), "files.txt\nprog\nold\n")
    expect File.writeAllText(Path.combine(folder, "prog"), "previous")
    expect File.writeAllText(Path.combine(folder, "old"), "gone in the next version")
    expect File.writeAllText(Path.combine(folder, "mine"), "added by the user")

    let steps = selfUpdate(options)
    Swag.require(steps.available)
    let check   = unwrap steps.check
    let prepare = unwrap steps.prepare
    let install = unwrap steps.install
    Swag.require((expect check()) == "1.1.0")

    var progress: Env.UpdateProgress
    expect prepare(ref progress)
    Swag.require((expect File.readAllText(Path.combine(folder, "prog"))) == "previous")

    expect install()
    Swag.require((expect File.readAllText(Path.combine(folder, "prog"))) == "new")
    Swag.require(not File.exists(Path.combine(folder, "old")))
    Swag.require(File.exists(Path.combine(folder, "mine")))
    Swag.require(not Directory.exists(Path.combine(folder, ".update")))
    thread.wait()
}

// The steps can overlap, as when an interface looks for a version while a worker still does: each one works on its own copy of the state.
#test
{
    const ChecksPerThread = 2000

    #[Swag.Trusted("The test starts each thread with the address of 'steps', which lives until it waited for all of them")]
    func stepsOf(thread: *const Threading.Thread)->*const Env.UpdateSteps
    {
        return cast(*const Env.UpdateSteps, unwrap thread.userParam)
    }

    func checkAgain(thread: *const Threading.Thread)
    {
        let steps = stepsOf(thread)
        let check = unwrap steps.check
        for _ in ChecksPerThread
        {
            Swag.require((expect check()) == "1.1.0")
        }
    }

    let folder = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("swag-selfupdate-%", Guid128.random()))
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder.toString(), recurse: true)
    expect File.writeAllText(Path.combine(folder, "files.txt"), "files.txt\n")

    let source = func||()->Release fail
    {
        var release: Release
        release.version = "1.1.0"
        var asset: ReleaseAsset
        asset.name = PackageName
        asset.name += #cfg == "devmode" ? "-devmode" : ""
        asset.name += PackageEnd
        release.assets.add(#move asset)
        return release
    }

    var steps = selfUpdate({source: source, application: "app", installed: "1.0.0", directory: folder.toString()})
    Swag.require(steps.available)
    var threads: [4] Threading.Thread
    for ref thread in threads
    {
        expect thread.init(ref checkAgain, ref steps)
        expect thread.start()
    }

    for ref thread in threads
    {
        thread.wait()
    }
}
