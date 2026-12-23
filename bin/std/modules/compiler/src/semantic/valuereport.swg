#global internal
#global namespace Semantic

using Core

// Reports the mistakes that the values of the whole program prove.
//
// Most functions have none. `workers` threads leave them out first, and the others are analyzed again in order, so
// that the messages do not depend on the threads.
func reportValues(program: *Program, workers: u32)
{
    if workers != 1 and program.quiet == 0
    {
        leaveOutSound(program, workers)
    }

    var analyzer: ValueAnalyzer
    for i in program.functions.count
    {
        discard reportFunctionValues(program, cast(u32, i), ref analyzer)
    }
}

// Marks the functions without mistake as analyzed.
private func leaveOutSound(program: *Program, workers: u32)
{
    let threads = cast(u64, workers != 0 ? workers : Hardware.processorCount())
    var next: Swag.AtomicValue!{u64}
    Driver.forEachIndex(threads, cast(u32, threads), func|ref next, program|(_: u64)
    {
        // Functions differ much in size, and most are small.
        const Step = 32_u64
        var analyzer: ValueAnalyzer
        for
        {
            let first = next.add(Step)
            if first >= program.functions.count
            {
                break
            }

            for i in first until Math.min(first + Step, program.functions.count) where awaitsAnalysis(program, cast(u32, i))
            {
                let target = program.function(cast(u32, i)).target
                let marks  = ref program.marks[target]
                analyzer.analyze(ref program.module.functions[target], marks)
                marks.isAnalyzed = analyzer.findings.isEmpty()
            }
        }
    })
}

// Returns whether a function is complete and not analyzed yet.
private func awaitsAnalysis(program: *Program, index: u32)->bool
{
    let info = program.function(index)
    return info.target != NoValue and
           info.target < program.marks.count and
           info.bodyState == .Done and
           not program.marks[info.target].isAnalyzed
}

// Shows where a variable takes part in the mistake just reported, unless what the source names has no name.
private func noteAt(program: *Program, id: DiagnosticId, position: u32, name: string)
{
    let place = stopPlace(program, position)
    if place.token != NoToken and name.count != 0
    {
        program.reportToken(place.unit, id, place.token, {"sym", name})
    }
}

// Reports the mistakes of one function, the first time that it is asked for. Returns whether it has some.
//
// The code of a function with an error is not complete, so nothing can be said of it.
func reportFunctionValues(program: *Program, index: u32, analyzer: *ValueAnalyzer)->bool
{
    if program.quiet != 0 or not awaitsAnalysis(program, index)
    {
        return false
    }

    let target = program.function(index).target
    let marks  = ref program.marks[target]
    marks.isAnalyzed = true
    analyzer.analyze(ref program.module.functions[target], marks)
    for ref finding in analyzer.findings
    {
        // Several instructions, and several instances of a generic function, come from one operation.
        let key = cast(u64, finding.position) << 16 | cast(u16, finding.id)
        if program.foundValues.contains(key)
        {
            continue
        }

        program.foundValues.add(key)
        let place = stopPlace(program, finding.position)
        if place.token != NoToken
        {
            program.reportToken(place.unit, finding.id, place.token, {"sym", finding.name}, {"what", finding.what})
            if finding.view != NoValue
            {
                noteAt(program, .SemaNoteBorrowTakenHere, marks.views[finding.view].position, marks.views[finding.view].name)
            }

            if finding.move != NoValue
            {
                noteAt(program, .SanityNoteMoveOrigin, marks.moves[finding.move].position, marks.moves[finding.move].name)
            }
        }
    }

    return not analyzer.findings.isEmpty()
}
