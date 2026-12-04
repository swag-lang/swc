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
