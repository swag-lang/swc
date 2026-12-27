#global private

using Core

// While the variant of a scene compiles, a wider one draws, else the nearest narrower one.
#test
{
    var variants: TraceVariants
    Swag.require(not variants.find(.Cutout, true).isValid())

    deref variants.slot(.Plain, true) = {1}
    Swag.require(variants.find(.Panes, true) == {1} and variants.find(.Plain, true) == {1})
    Swag.require(not variants.find(.Plain, false).isValid(), "the walk of the hierarchy and the ray queries never replace each other")

    deref variants.slot(.Panes, true) = {3}
    Swag.require(variants.find(.Cutout, true) == {3} and variants.find(.Plain, true) == {1})

    deref variants.slot(.Panes, true)  = {}
    deref variants.slot(.Cutout, true) = {2}
    Swag.require(variants.find(.Panes, true) == {2} and variants.find(.Cutout, true) == {2})
}

// The text of a stage only differs by its arguments, so that a pipeline of each variant has its own code in the caches.
#test
{
    let widest = TracedReflections.traceShaders(true).compute.text
    let panes  = TracedReflections.traceStage(true, .Panes)
    let cutout = TracedReflections.traceStage(true, .Cutout)
    let plain  = TracedReflections.traceStage(true, .Plain)
    Swag.require(panes.text == widest)
    Swag.require(cutout.text != widest and plain.text != widest and cutout.text != plain.text)
    Swag.require(cutout.text[Utf8.indexOf(cutout.text, "\n") until] == widest[Utf8.indexOf(widest, "\n") until])
}
