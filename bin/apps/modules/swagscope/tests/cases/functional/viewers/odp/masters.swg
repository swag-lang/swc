#global private

using Core, Viewers

func near(value, expected: f32, tolerance: f32 = 0.05)->bool => Math.abs(value - expected) <= tolerance

// Master decorations, presentation-style text and hidden master placeholders reach the slide.
#test
{
    let deck = expect Odp.load(scopeTestFixturePath("odp/master-inheritance.odp"))
    Swag.require(deck.slides.count == 6)
    let first = ref deck.slides[0]
    Swag.require(not first.simplified and first.usesFittedCanvas() and first.shapes.count == 5)
    Swag.require(first.shapes[0].fill == "1c3d6e" and first.shapes[2].ellipse)
    Swag.require(first.shapes[3].textColor == "1c3d6e" and first.shapes[4].textColor == "444444")
    Swag.require(Utf8.contains(first.shapes[3].html, "<p style=\"text-align:center\">") and Utf8.contains(first.shapes[3].html, "<b>"))
    Swag.require(not Utf8.contains(first.readingHtml(), "Click to edit"))
    Swag.require(Utf8.contains(first.readingHtml(), "First point"))
}

// Impress 24.2 collapses a frame that omits its geometry instead of inheriting the master's, so
// Scope reads its text rather than inventing a box.
#test
{
    let deck = expect Odp.load(scopeTestFixturePath("odp/master-inheritance.odp"))
    let page = ref deck.slides[1]
    Swag.require(page.simplified and not page.shapes[3].positioned and not page.shapes[4].positioned)
    Swag.require(Utf8.contains(page.readingHtml(), "Title without bounds") and Utf8.contains(page.readingHtml(), "Body without bounds"))
}

// Draw styles inherit through parents, and hatch and gradient fills draw as CSS backgrounds.
#test
{
    let deck   = expect Odp.load(scopeTestFixturePath("odp/master-inheritance.odp"))
    let page   = ref deck.slides[2]
    let canvas = page.canvasHtml(deck.width, deck.height)
    Swag.require(not page.simplified and page.usesFittedCanvas())
    Swag.require(page.shapes[3].fill == "2e8b57" and page.shapes[3].line == "5a1a12")

    // HtmlView has no repeating gradient, so the hatch is thin polygons over its backdrop color.
    Swag.require(page.shapes[4].fillGradient.isEmpty() and page.shapes[4].fill == "f8f4e0")
    Swag.require(Utf8.contains(page.shapes[4].fillLayers, "background-color:#556677;clip-path:polygon("))
    Swag.require(page.shapes[5].fillGradient == "linear-gradient(180.00deg,#1C3D6E 0%,#1C3D6E 0.00%,#5EA0D8 100%)")
    Swag.require(Utf8.contains(canvas, "background:linear-gradient(180.00deg,#1C3D6E"))
}

// Rotated shapes turn about their own box, whatever their kind, as Impress places them.
#test
{
    let deck = expect Odp.load(scopeTestFixturePath("odp/master-inheritance.odp"))
    let page = ref deck.slides[4]
    Swag.require(not page.simplified and page.usesFittedCanvas())

    // A rectangle written as `rotate (30 degrees) translate (4cm 5cm)` has its center near (6.8, 4.8) cm in Impress.
    Swag.require(near(page.shapes[3].rotation, -30, 0.01))
    Swag.require(near(page.shapes[3].bounds.horzCenter(), 256.6, 0.1) and near(page.shapes[3].bounds.vertCenter(), 182.6, 0.1))

    // Authored `x` and `y` swing with the turn about the page origin.
    Swag.require(near(page.shapes[4].rotation, 45, 0.01) and
                 near(page.shapes[4].bounds.x, 152.72, 0.1) and
                 near(page.shapes[4].bounds.y, 480.58, 0.1))
    Swag.require(near(page.shapes[5].rotation, -90, 0.01) and Utf8.contains(page.shapes[5].plainText, "Quarter"))
    let rotation = Format.toString("rotate(%{f4}deg)", page.shapes[3].rotation)
    Swag.require(Utf8.contains(page.canvasHtml(deck.width, deck.height), rotation.toString()))
}

// Linear, axial, radial and ellipsoid gradients and double hatches follow Impress's color order.
#test
{
    let deck   = expect Odp.load(scopeTestFixturePath("odp/master-inheritance.odp"))
    let page   = ref deck.slides[5]
    let canvas = page.canvasHtml(deck.width, deck.height)
    Swag.require(not page.simplified and page.usesFittedCanvas())

    // The page background is a tilted gradient that holds its start color for the first fifth.
    Swag.require(Utf8.contains(page.backgroundHtml, "linear-gradient(150.00deg,#2E8B57 0%,#2E8B57 20.00%,#F6E58D 100%)"))
    Swag.require(page.shapes[3].fillGradient == "linear-gradient(180.00deg,#F6E58D 0%,#F6E58D 0.00%,#C0392B 50%,#F6E58D 100.00%,#F6E58D 100%)")
    Swag.require(page.shapes[4].fillGradient == "radial-gradient(circle farthest-corner at 50.00% 50.00%,#FFFFFF 0%,#1C3D6E 100.00%,#1C3D6E 100%)")
    Swag.require(Utf8.contains(page.shapes[6].fillGradient, "ellipse farthest-corner at 30.00% 40.00%"))
    Swag.require(Utf8.contains(page.shapes[7].fillLayers, "background-color:#2e8b57;clip-path:polygon("))
    Swag.require(not Utf8.contains(page.shapes[7].fillGradient, ") #"))
    Swag.require(Utf8.contains(canvas, "background:radial-gradient("))
}
