#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Scope's pixel consumers keep the SVG's declared viewport and its transparent letterbox.
#test
{
    const Source = """
        <svg xmlns="http://www.w3.org/2000/svg" width="1in" height="36pt" viewBox="10 20 48 48">
          <path d="M10 20H22V32H10Z M40 52H52V64H40Z" fill="#2468ac"/>
        </svg>
        """
    let fileName = Testing.tempFilePath("scope-svg-viewport-", ".svg")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, Source)

    let drawing = expect Picture.loadViewerDrawing(fileName)
    let size    = drawing.naturalSize()
    Swag.require(drawing.width == 48 and drawing.height == 48)
    Swag.require(size.x == 96 and size.y == 48)
    let reference = drawing.rasterize(96, 48, 1)
    Swag.require(reference.pixelColor(4, 4).a == 0)
    Swag.require(reference.pixelColor(30, 4).argb == 0xFF2468AC)

    let image = expect Picture.loadViewerImage(fileName)
    let thumbnail = expect Picture.loadThumbnail(fileName, 48)
    Swag.require(image.width == 96 and image.height == 48)
    Swag.require(thumbnail.width == 48 and thumbnail.height == 24)
    Swag.require(image.pixelColor(4, 4).a == 0 and image.pixelColor(30, 4).argb == 0xFF2468AC)
    Swag.require(thumbnail.pixelColor(2, 2).a == 0 and thumbnail.pixelColor(15, 2).argb == 0xFF2468AC)
}

// The overview fits the available device pixels while the drawing keeps its view-box size.
#test
{
    const Source = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 5184 3456'><path d='M0 0H5184V3456H0Z' fill='#2468AC'/></svg>"
    let fileName = Testing.tempFilePath("scope-svg-display-cache-", ".svg")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, Source)
    var host: Testing.HeadlessHost
    host.setup(640, 420)
    var index  = createViewerPluginRegistry()
    let window = ViewerWindow.create(&host.surfaceWnd, #move index)
    window.resize(640, 420)
    window.openFile(fileName, remember: false)
    completeViewerWindowClassification(&host, window)

    Swag.require(window.activeChoiceIndex < window.instances.count and window.choices[window.activeChoiceIndex].key == "image")
    let view = assume cast(*Picture.Panel, window.instances[window.activeChoiceIndex].view)
    completeViewerBackgroundLoad(&host, &view.load)
    Swag.require(view.failureReason.isEmpty() and view.facts.vector)
    let texture = view.imageView.presentationTexture()
    Swag.require(texture.isValid() and texture.width <= 640 and texture.height <= 420)
    let cachePath = expect ViewerDisplayCache.key(fileName, "image", ".svg",
                                                  Format.toString("fit-%×%", texture.width, texture.height), "svg-overview-v3")
    defer discard catch File.delete(cachePath)
    Swag.require(ViewerDisplayCache.read(cachePath).isValid())
    view.imageView.actualSize()
    let content = view.imageView.contentRect()
    Swag.require(content.width == 5184 and content.height == 3456)
}
