#global if #os == Swag.TargetOs.Linux
#global private

using Core, Gui

// A link to a folder is found by its name and never entered, even when it closes a cycle. Another
// volume below the root is left alone and named.
#test
{
    let root = searchFixture()
    defer discard catch Directory.delete(root, recurse: true)
    let link   = Path.combine(root, "src/alpha-loop")
    Swag.require(Linux.symlinkat(root.storage(), Linux.AT_FDCWD, link.storage()) == 0)
    var host: Testing.HeadlessHost
    let window   = openSearchFolder(ref host, root)
    let explorer = unwrap window.explorer
    defer host.shutdown()
    explorer.setSearchBelow(true, "alpha")
    completeSearch(ref host, explorer)
    Swag.require(explorer.shown.count == 6)
    var links: u64
    for ref place in explorer.search.skipped where place.reason == .Link
    {
        links += 1
        Swag.require(Utf8.endsWith(place.path, "src/alpha-loop"))
    }

    Swag.require(links == 1)

    // The process always has volumes mounted below the device folder.
    var mount: String
    for ref drive in expect Directory.drives() where Utf8.startsWith(drive.toString(), "/dev/") and drive.count > 5
    {
        mount = drive.toString()[until drive.count - 1]
        break
    }

    if mount.isEmpty()
    {
        return
    }

    var found:     Array!{ExplorerEntry}
    var skipped:   Array!{ExplorerSkippedPlace}
    var traversal: ExplorerTraversal
    traversal.root  = "/dev"
    traversal.query = "alpha"
    traversal.start()
    traversal.wait()
    discard traversal.take(ref found, ref skipped)
    var named: bool
    for ref place in skipped where place.reason == .Mount and place.path == mount
    {
        named = true
    }

    Swag.require(named)
}
