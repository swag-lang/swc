#global #[Swag.StrictSafety]
#global private

using Core, Gui

private func locked(window: *ViewerWindow)->bool
{
    let mark = window.privacy.lockMark()
    return mark and mark.isLocallyVisible()
}

// The live privacy mark follows folders, documents, public destinations and policy changes.
#test
{
    let root          = Testing.tempFilePath("scope-private-indicator-", "")
    let privateFolder = Path.combine(root, "Private")
    let publicFolder  = Path.combine(root, "Public")
    expect Directory.create(privateFolder, recurse: true)
    expect Directory.create(publicFolder)
    defer catch Directory.delete(root, recurse: true)
    let file = Path.combine(privateFolder, "note.txt")
    discard expect File.writeAllText(file, "A private note.")
    var publisher: File.MountPrivacyPublisher
    expect publisher.open(privateFolder, true)
    var host: Testing.HeadlessHost
    host.setup(880, 560)
    defer host.shutdown()
    host.surface.updateFlags(.StandardWindow | .NoShadow)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    Swag.require(not locked(window))
    window.openExplorer(privateFolder)
    completeExplorer(ref host, unwrap window.explorer)
    Swag.require(locked(window))
    let caption = unwrap window.privacy.lockMark()
    Swag.require(caption.icon == host.theme.icon(.Lock, themeRowIconSize(host.theme.metrics)))
    Swag.require(caption.iconColor == host.theme.colors.critical)
    let image       = host.renderSurface(unwrap window.surface)
    let rect        = caption.surfaceRect()
    let glyphHeight = themeRowIconSize(host.theme.metrics)
    var shackle, body: u32
    for x in cast(s32, rect.x) until cast(s32, rect.right())
    {
        let upper = image.pixelColor(x, cast(s32, rect.vertCenter() - glyphHeight * 0.3))
        let lower = image.pixelColor(x, cast(s32, rect.vertCenter() + glyphHeight * 0.25))
        if cast(u32, upper.r) > cast(u32, upper.g) + 20 and cast(u32, upper.r) > cast(u32, upper.b) + 20
        {
            shackle += 1
        }

        if cast(u32, lower.r) > cast(u32, lower.g) + 20 and cast(u32, lower.r) > cast(u32, lower.b) + 20
        {
            body += 1
        }
    }

    Swag.require(body > shackle, "the Vault shackle must stay above its body")
    window.queueFile(file)
    completeQueuedViewerFile(ref host, window)
    Swag.require(locked(window))

    publisher.setPrivateMode(false)
    host.fireTimer(window.privacyTimer)
    Swag.require(not locked(window))
    publisher.setPrivateMode(true)
    host.fireTimer(window.privacyTimer)
    Swag.require(locked(window) and window.currentView != null)
    window.openExplorer(publicFolder)
    completeExplorer(ref host, window.explorer)
    Swag.require(not locked(window))
}

// Every pane reading a private file carries its own mark, and no other one does.
#test
{
    let root = Testing.tempFilePath("scope-private-grid-", "")
    expect Directory.create(root)
    defer catch Directory.delete(root, recurse: true)
    let firstFile  = Path.combine(root, "first.txt")
    let secondFile = Path.combine(root, "second.txt")
    discard expect File.writeAllText(firstFile, "A private note.")
    discard expect File.writeAllText(secondFile, "Another private note.")
    var publisher: File.MountPrivacyPublisher
    expect publisher.open(root, true)

    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openScene([firstFile, secondFile, scopeTestFixturePath("srt/sample.srt")], .Grid2)
    openViews(ref host, workspace)
    let scene = unwrap workspace.scene()
    Swag.require(locked(unwrap scene.views[0].document) and locked(unwrap scene.views[1].document))
    Swag.require(not locked(unwrap scene.views[2].document))
    workspace.selectView(2)
    Swag.require(locked(unwrap scene.views[0].document) and locked(unwrap scene.views[1].document))
}
