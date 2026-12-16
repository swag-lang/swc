#global private

using Core, Viewers

// Square and rectangular gradients are concentric polygons clipped to the shape, and a hatched page
// paints its lines inside the page container.
#test
{
    let deck = expect Odp.load(scopeTestFixturePath("odp/drawing-paint.odp"))
    Swag.require(deck.slides.count == 5)

    let gradients = ref deck.slides[0]
    Swag.require(not gradients.simplified)
    Swag.require(Utf8.contains(gradients.shapes[0].fillGradient, "linear-gradient("))
    for i in 1 to 5
    {
        Swag.require(gradients.shapes[i].fillGradient.isEmpty())
        Swag.require(Utf8.contains(gradients.shapes[i].fillLayers, "clip-path:polygon("))
    }

    let hatch = ref deck.slides[1]
    Swag.require(not hatch.simplified)
    Swag.require(Utf8.contains(hatch.backgroundHtml, "clip-path:polygon("))
    Swag.require(Utf8.contains(hatch.shapes[0].fillLayers, "background-color:#556677;clip-path:polygon("))
}

// Impress 24.2 ignores the translation written on a group, so its children keep their own coordinates.
#test
{
    let deck  = expect Odp.load(scopeTestFixturePath("odp/drawing-paint.odp"))
    let group = ref deck.slides[4]
    Swag.require(not group.simplified and group.shapes.count == 4)
    Swag.require(near(group.shapes[2].bounds.x, group.shapes[0].bounds.x, 0.01))
}

func near(value, expected: f32, tolerance: f32 = 0.05)->bool => Math.abs(value - expected) <= tolerance
