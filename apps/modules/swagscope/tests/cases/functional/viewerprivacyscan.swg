#global #[Swag.StrictSafety]
#global private

using Core, Gui

// A path asked for twice is resolved once, and keeps the strongest request made for it.
#test
{
    var scan: ViewerPrivacyScan
    scan.addPath("")
    scan.addPath("folder/file.txt")
    scan.addPath("folder", true)
    scan.addPath("folder/file.txt", true)
    scan.addPath("folder")
    Swag.require(scan.sources.count == 2)
    Swag.require(scan.sources[0].path.toString() == "folder/file.txt" and scan.sources[0].checkFolder)
    Swag.require(scan.sources[1].path.toString() == "folder" and scan.sources[1].checkFolder)
}

// Only the paths that asked for it are looked up as folders, away from the GUI thread.
#test
{
    let root = Testing.tempFilePath("scope-privacy-scan-", "")
    let file = Path.combine(root, "file.txt")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    discard expect File.writeAllText(file, "text")

    var host: Testing.HeadlessHost
    host.setup(320, 200)
    defer host.shutdown()

    var scan: ViewerPrivacyScan
    scan.addPath(root, true)
    scan.addPath(file, true)
    scan.addPath(Path.combine(root, "missing"), true)
    scan.addPath(Path.directoryName(root) orelse "")
    Swag.require(not scan.isDirectory(root))

    scan.start(ref host.surfaceWnd)
    scan.task.wait()
    Swag.require(scan.isDirectory(root))
    Swag.require(not scan.isDirectory(file) and
                 not scan.isDirectory(Path.combine(root, "missing")) and
                 not scan.isDirectory(Path.directoryName(root) orelse "") and
                 not scan.isDirectory(Path.combine(root, "never-added")))
}
