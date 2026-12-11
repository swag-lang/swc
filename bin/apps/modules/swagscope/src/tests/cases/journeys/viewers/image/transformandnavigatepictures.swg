#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel, Viewers

// Rotate and mirror a vector picture, reset it, then move to a raster neighbor.
#[Swag.TestTag("integration.application.journey")]
#test
{
    var journey: ScopeJourney
    journey.setup()
    let vector = journey.copyData("svg/sample.svg", "A-drawing.svg")
    let raster = journey.copyData("png/appicon.png", "B-picture.png")
    let window = journey.window

    window.openFile(vector)
    journey.waitForFile(vector)
    Swag.require(window.choices[window.activeChoiceIndex].key == "image")
    let picture = assume cast(*Picture.Panel, window.currentView)
    Swag.require(picture.facts.vector)
    picture.rotateClockwise()
    picture.mirrorHorizontally()
    Swag.require(picture.imageView.isMirrored and picture.imageView.rotationQuarterTurns != 0)
    picture.imageView.zoomIn()
    Swag.require(picture.zoomLabel.text().count > 0)
    picture.resetTransform()
    Swag.require(not picture.imageView.isMirrored and picture.imageView.rotationQuarterTurns == 0)

    window.sendCommandEvent(ViewerCommands.NextFile)
    journey.waitForFile(raster)
    let next = assume cast(*Picture.Panel, window.currentView)
    Swag.require(not next.facts.vector and
                 next.imageView.rotationQuarterTurns == 0 and
                 not next.imageView.isMirrored)
    next.rotateCounterClockwise()
    Swag.require(next.imageView.rotationQuarterTurns == 3)
    next.resetTransform()
    next.imageView.zoomToFit()
    Swag.require(next.imageView.rotationQuarterTurns == 0)
}

// Pan a region-backed bitmap at high zoom, then fit and close it with a region job in flight.
#[Swag.TestTag("integration.application.journey")]
#test
{
    var journey: ScopeJourney
    journey.setup()
    let file = Path.combine(journey.root, "region.tiff")
    scope
    {
        // Keep the source at least twice as large as the physical viewport at any DPI.
        let surface = journey.surface.position
        let width   = Math.max(3073, cast(s32, Math.ceil(2 * surface.width)) + 1)
        let height  = Math.max(2049, cast(s32, Math.ceil(2 * surface.height)) + 1)
        var image   = Image.create(width, height, .RGB8)
        image.fillGradient(Color.fromArgb(0xFF2468AC), Color.fromArgb(0xFFD8B046))
        expect image.save(file)
    }

    let window = journey.window
    window.openFile(file)
    journey.waitForFile(file)
    let panel = assume cast(*Picture.Panel, window.currentView)
    let image = panel.imageView
    Swag.require(image.hasPicture() and not image.picture())
    image.setZoom(64)
    for offset in [{x: 16384.0_f32, y: -8192.0_f32}, {x: -32768.0_f32, y: 4096.0_f32}]
    {
        image.setPanOffset({offset.x, offset.y})
        journey.waitFor("region-backed picture panned", func||()->bool => true)
        Swag.require(image.panOffset.x == offset.x and image.panOffset.y == offset.y)
    }

    image.zoomToFit()
    journey.waitFor("region-backed picture fitted", func|image|()->bool => image.isFitted)
    image.setZoom(64)
    journey.app.runFrame()
    image.clear()
    Swag.require(not image.hasPicture())
}
