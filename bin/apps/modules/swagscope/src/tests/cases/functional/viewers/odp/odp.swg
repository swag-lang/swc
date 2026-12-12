#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Real Impress pages preserve their aspect, positioned text, solid shape and raster image.
#test
{
    let presentation = expect Odp.load(scopeTestFixturePath("odp/sample.odp"))
    Swag.require(presentation.slides.count == 2)
    Swag.require(Math.abs(presentation.width - 960) < 1 and Math.abs(presentation.height - 540) < 1)
    let first = ref presentation.slides[0]
    Swag.require(not first.simplified and first.shapes.count == 3)
    Swag.require(Utf8.contains(first.readingHtml(), "A little room to share"))
    Swag.require(first.shapes[2].fill == "216a56")
    let second = ref presentation.slides[1]
    Swag.require(not second.simplified and second.shapes[1].picture)
    Swag.require(Utf8.contains(second.shapes[1].html, "data:image/jpeg;base64,"))
    Swag.require(not Utf8.contains(second.readingHtml(), "Speaker-only"))
}

// The thumbnail keeps Impress page proportions and the placement of its authored fill.
#test
{
    let file         = scopeTestFixturePath("odp/sample.odp")
    let presentation = expect Odp.load(file)
    let bounds       = presentation.slides[0].shapes[2].bounds
    var service: ThumbnailService
    let image        = expect service.render(file)
    Swag.require(image.width == 320 and image.height == 180)
    let x    = cast(s32, bounds.horzCenter() / presentation.width * cast(f32, image.width))
    let y    = cast(s32, bounds.vertCenter() / presentation.height * cast(f32, image.height))
    let fill = image.pixelColor(x, y)
    Swag.require(fill.r == 0x21 and fill.g == 0x6A and fill.b == 0x56)
}

// Converted producer placeholder styles still expose authored slide text, excluding speaker notes.
#test
{
    let presentation = expect Odp.load(scopeTestFixturePath("odp/poi-sample.odp"))
    Swag.require(presentation.slides.count == 2)
    Swag.require(Utf8.contains(presentation.slides[1].readingHtml(), "bullet points"))
    Swag.require(not Utf8.contains(presentation.slides[1].readingHtml(), "These are the notes"))
}

// The shared presentation lifecycle provides slide turns, an outline and readable text mode.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odp/sample.odp"), false)
    Swag.require(window.choices[window.activeChoiceIndex].key == "odp")
    let panel = assume cast(*Pptx.Panel, window.currentView)
    Swag.require(panel.view != null and panel.outline.headings.count == 2)
    panel.turn(1)
    Swag.require(panel.slide == 1)
    panel.setTextMode(true)
    Swag.require(panel.textMode and panel.view != null)
}
