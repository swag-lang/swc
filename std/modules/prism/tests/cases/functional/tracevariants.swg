#global #[Swag.StrictSafety]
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
    let factors = TracedReflections.traceStage(true, .Plain, factors: true)
    Swag.require(factors.text != plain.text)
    Swag.require(TracedReflections.traceStage(true, .Plain, virtualBaseColor: true, factors: true).text ==
                 TracedReflections.traceStage(true, .Plain, virtualBaseColor: true).text)
    let emitters = TracedReflections.traceStage(true, .Plain, emitterFactors: true)
    Swag.require(emitters.text != plain.text and emitters.text != factors.text)
    Swag.require(emitters.name == "tracedreflections.emitters.factors.hardware.comp")
    Swag.require(TracedReflections.traceStage(true, .Plain, virtualBaseColor: true, emitterFactors: true).text ==
                 TracedReflections.traceStage(true, .Plain, virtualBaseColor: true).text)
    let unlit = TracedReflections.traceStage(true, .Plain, unlit: true)
    Swag.require(unlit.text != plain.text and unlit.text != factors.text and unlit.text != emitters.text)
    Swag.require(TracedReflections.traceStage(true, .Plain, unlit: true, emitterFactors: true).text == unlit.text)
    Swag.require(TracedReflections.traceStage(true, .Plain, virtualBaseColor: true, unlit: true).text ==
                 TracedReflections.traceStage(true, .Plain, virtualBaseColor: true).text)
    Swag.require(cutout.files == TracedReflections.traceShaders(true).compute.files)
}

// A stage that refers to its files has the same text as one that copies them, and each device reads all of it.
#test
{
    const Files: [2] ShaderFiles = [#run swagFile("first.swg", "let first = 1  // One\n"), #run swagFile("second.swg", "let second = 2\n")]
    let shared = #run stageOf("trace", Files, [3, 4])
    Swag.require(shared.files.count == 2 and shared.text == "//@swag trace 3 4\n")
    Swag.require(shared.wholeText() == swagStage("trace", Files, [3, 4]))
    Swag.require(shared.wholeText() == "//@swag trace 3 4\n//@file first.swg\nlet first = 1\n\n//@file second.swg\nlet second = 2\n\n")

    let copied: StageSource = "whole"
    Swag.require(not copied.files.count and copied.wholeText() == "whole")
}

// A general ray-query trace stands in for constant materials before falling back to software.
#test
{
    var reflections = TracedReflections{materials: .Plain}
    for kind, i in [ReflectionTraceKind.MaterialFactors, .EmitterFactors, .Unlit]
    {
        reflections.traceKind = kind
        let variants = ref reflections.specializedTraces[cast(u32, kind) - 1]
        deref reflections.traces.slot(.Plain, true) = {}
        deref variants.slot(.Plain, false) = {cast(u32, 1 + i * 2)}
        Swag.require(reflections.traceFor(true) == {cast(u32, 1 + i * 2)})
        deref reflections.traces.slot(.Plain, true) = {2}
        Swag.require(reflections.traceFor(true) == {2} and reflections.traceFor(false) == {cast(u32, 1 + i * 2)})
        deref variants.slot(.Plain, true) = {cast(u32, 3 + i * 2)}
        Swag.require(reflections.traceFor(true) == {cast(u32, 3 + i * 2)})
    }

    reflections.traceKind = .General
    Swag.require(reflections.traceFor(true) == {2})
    reflections.traceKind = .VirtualBaseColor
    Swag.require(not reflections.traceFor(true).isValid())
}
