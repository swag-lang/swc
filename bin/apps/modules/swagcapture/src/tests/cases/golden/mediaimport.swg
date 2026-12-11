#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel

// A private picture stays on the canvas beneath the transparent drop target in Papier.
#[Swag.TestTag("golden")]
#test
{
    let root = Testing.tempFilePath("capture-private-drop-", "")
    expect Directory.create(root)
    defer discard catch Directory.delete(root, recurse: true)
    var publisher: File.MountPrivacyPublisher
    expect publisher.open(root, true)
    let path        = Path.combine(root, "picture.png")
    var picture     = Image.create(460, 270, .RGBA8)
    let blue: Color = 0xFFC8DCF0
    picture.fill(blue)
    expect picture.save(path)

    var host: Testing.HeadlessHost
    let main = testSetupSurfaceMain(ref host, caption: true)
    defer host.shutdown()
    host.theme.setLight()
    host.theme.metrics.surfaceWnd_ShadowSize   = 0
    host.theme.metrics.surfaceWnd_CornerRadius = 0
    host.notify(.ThemeChanged)
    main.loadExternalMedia(path)
    main.applyLayout()
    Swag.require(main.privacyIndicator!.isLocallyVisible())
    Swag.require(main.taskStrip.saveButton.isEnabled() and main.taskStrip.copyButton.isEnabled())

    var point = main.editWnd.surfaceRect().center()
    host.surface.surfaceToScreen(ref point)
    Swag.require(host.dragFilesOver(point, [path.toString()]) == .Copy)
    var image = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "media.drop.private.paper")
    host.cancelDrag()
}
