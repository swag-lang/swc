#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Gui, Viewers

// Large addressable files keep only the overview and visible tiles until a full bitmap is requested.
#[Swag.TestTag("stress")]
#test
{
    const Width  = 3073
    const Height = 2049
    for extension in [".bmp", ".tiff"]
    {
        let file = Testing.tempFilePath("scope-regional-image-", extension)
        defer discard catch File.delete(file)
        let alpha = extension == ".tiff"
        let color = Color.fromArgb(alpha ? 0x9C2468AC_u32 : 0xFF2468AC_u32)
        scope
        {
            var source = Image.create(Width, Height, alpha ? .RGBA8 : .BGR8)
            source.fill(color)
            expect source.save(file)
        }

        var host: Testing.HeadlessHost
        host.setup(820, 520)
        var session = openTestViewer(Picture.viewerPlugin(), ref host.root, file, commandParent: ref host.root, actionParent: ref host.root)
        let view    = assume cast(*Picture.Panel, unwrap session.view)
        completeViewerBackgroundLoad(ref host, ref view.load)
        Swag.require(view.failureReason.isEmpty() and view.imageView.hasPicture() and not view.imageView.picture())
        Swag.require(view.imageView.pictureHasAlpha() == alpha)
        let overview = view.imageView.presentationTexture()
        Swag.require(overview.isValid() and overview.width < Width and overview.height < Height)
        view.imageView.actualSize()
        let size = view.imageView.contentRect()
        Swag.require(size.width == Width and size.height == Height)

        view.dockStyle = .Center
        view.resize(820, 520)
        view.applyLayout()
        view.imageView.setZoom(64)
        view.imageView.setPanOffset({49152, -32768})
        view.rotateClockwise()
        let rendered = host.render(view)
        Swag.require(rendered.isValid() and view.imageView.rotationQuarterTurns == 1)
        let pixel = view.imageView.pictureColor(Width - 1, Height - 1)
        Swag.require(pixel.found and pixel.color == color)
        let full = expect view.imageView.readPicture()
        Swag.require(full.width == Width and full.height == Height and full.pixelColor(0, 0) == color)
        let thumbnail = expect Picture.loadThumbnail(file, 64)
        Swag.require(thumbnail.width == 64 and thumbnail.pixelColor(0, 0).a == color.a)

        if alpha
        {
            let rows  = view.information.rows.count
            let sheet = InfoSheet.create(ref host.root)
            view.describeInformation(sheet)
            view.describeInformation(sheet)
            Swag.require(view.information.rows.count == rows + 1 and view.information.rows[rows].field == .Transparency)
        }
    }
}

// Load a photo much larger than the viewport and keep zoom and rotation renderable.
#[Swag.TestTag("stress")]
#test
{
    let file = Testing.tempFilePath("scope-large-image-", ".png")
    defer discard catch File.delete(file)
    var source = Image.create(3072, 2048, .RGBA8)
    expect source.save(file)

    var host: Testing.HeadlessHost
    host.setup(820, 520)
    var session = openTestViewer(Picture.viewerPlugin(), ref host.root, file, commandParent: ref host.root, actionParent: ref host.root)
    Swag.require(session.view != null)
    let view = assume cast(*Picture.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    let picture = unwrap view.imageView.picture()
    Swag.require(picture.width == 3072 and picture.height == 2048)
    let overview = view.imageView.presentationTexture()
    Swag.require(overview.isValid() and overview.width < picture.width and overview.height < picture.height)

    view.dockStyle = .Center
    view.resize(820, 520)
    view.applyLayout()
    view.imageView.setZoom(2)
    var rendered = host.render(view)
    Swag.require(rendered.isValid() and view.imageView.zoom == 2)

    view.rotateClockwise()
    rendered = host.render(view)
    Swag.require(rendered.isValid() and view.imageView.rotationQuarterTurns == 1)
    view.resetTransform()
    rendered = host.render(view)
    Swag.require(rendered.isValid() and view.imageView.rotationQuarterTurns == 0)
}
