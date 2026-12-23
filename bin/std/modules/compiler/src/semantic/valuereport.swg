#global internal
#global namespace Semantic

using Core

// Reports the mistakes that the values of the whole program prove.
func reportValues(program: *Program)
{
    var analyzer: ValueAnalyzer
    for i in program.functions.count
    {
        discard reportFunctionValues(program, cast(u32, i), ref analyzer)
    }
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
    let target = program.function(index).target
    if target == NoValue or
       target >= program.marks.count or
       program.function(index).bodyState != .Done or
       program.marks[target].isAnalyzed or
       program.quiet != 0
    {
        return false
    }

    let marks = ref program.marks[target]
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
