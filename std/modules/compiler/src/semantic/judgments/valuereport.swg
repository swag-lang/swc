#global internal
#global namespace Semantic

using Core

// Functions that a thread takes at once.
private const JudgedTogether = 32_u64

// Reports the mistakes that the values of the whole program prove.
//
// At most `workers` threads take part, or one per processor when it is zero. The result does not depend on
// their number.
func reportValues(program: *Program, workers = 0_u32)
{
    var list:  Array!{u32}
    var found: Array!{Array!{ValueFinding}}
    analyzeValues(program, workers, ref list, ref found)
    for ref findings, i in found
    {
        reportFindings(program, findings, list[i])
    }
}

// Judges the values of the functions, so that [[reportValues]] has nothing left to do with those without a mistake.
func judgeValues(program: *Program, workers: u32)
{
    var list:  Array!{u32}
    var found: Array!{Array!{ValueFinding}}
    program.marks.resize(program.module.functions.count)
    analyzeValues(program, workers, ref list, ref found)
    for ref findings, i in found where not findings.isEmpty()
    {
        program.marks[list[i]].isAnalyzed = false
    }

    // Another program writes these again.
    for ref info in program.functions where info.kind == .View and info.target < program.marks.count
    {
        program.marks[info.target].isAnalyzed = false
    }
}

// Lists in `waiting` the functions that nothing judged, and finds the mistakes of each one.
private func analyzeValues(program: *Program, workers: u32, waiting: *Array!{u32}, found: *Array!{Array!{ValueFinding}})
{
    // Threads take longer to start than a small program to judge.
    const MinParallelSize = 20_000_u64
    var size = 0_u64
    for i in program.functions.count where startJudging(program, cast(u32, i))
    {
        let target = program.function(cast(u32, i)).target
        waiting.add(target)
        size += program.module.functions[target].code.count
    }

    let list = waiting.toSlice()
    var next: Swag.AtomicValue!{u64}
    found.resize(list.count)
    let guards = writeGuards(program)
    let count  = size < MinParallelSize ? 1_u32 : workers ? workers : Hardware.processorCount()
    forEachIndex(count, count, func|program, list, guards, found, ref next|(_: u64)
    {
        var analyzer: ValueAnalyzer
        analyzer.guards = guards
        for
        {
            let first = next.add(JudgedTogether)
            if first >= list.count
            {
                break
            }

            for i in first until Math.min(first + JudgedTogether, list.count)
            {
                let marks = program.marksOf(list[i])
                analyzer.analyze(ref program.module.functions[list[i]], ref marks)
                if not analyzer.findings.isEmpty()
                {
                    found[i] = analyzer.findings
                }
            }
        }
    })
}

// Returns the parameter whose value is the parameter `wanted` of a function of the module, or its first half, or null.
func paramAt(program: *Program, function, wanted: u32)->maybe *const Parameter
{
    let info  = program.function(program.owners[function])
    var index = program.module.functions[function].hasNewResult ? 1_u32 : 0
    for i in info.paramCount
    {
        let param = ref program.params[info.firstParam + i]
        if index == wanted
        {
            return param
        }

        index += TypeTable.isPair(program.types.storageKind(param.type)) ? 2_u32 : 1
    }

    return null
}

// Shows where a variable takes part in the mistake just reported.
func noteAt(program: *Program, id: DiagnosticId, position: u32, name = "")
{
    let place = stopPlace(program, position)
    if place.token != NoToken
    {
        program.reportToken(place.unit, id, place.token, {"sym", name})
    }
}

// Does the same, unless what the source names has no name.
private func noteNamed(program: *Program, id: DiagnosticId, position: u32, name: string)
{
    if name.count != 0
    {
        noteAt(program, id, position, name)
    }
}

// Reports the mistakes of one function, the first time that it is asked for. Returns whether it has some.
func reportFunctionValues(program: *Program, index: u32, analyzer: *ValueAnalyzer)->bool
{
    if not startJudging(program, index)
    {
        return false
    }

    let target = program.function(index).target
    let marks  = program.marksOf(target)
    analyzer.analyze(ref program.module.functions[target], ref marks)
    reportFindings(program, ref analyzer.findings, target)
    return not analyzer.findings.isEmpty()
}

// Returns whether a function must be judged, only once.
//
// The code of a function with an error is not complete, so nothing can be said of it.
private func startJudging(program: *Program, index: u32)->bool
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

    program.marks[target].isAnalyzed = true
    return true
}

// Returns the place of a mistake that is found for the first time, or one without a token.
func placeOfNew(program: *Program, position: u32, id: DiagnosticId)->StopPlace
{
    let key = cast(u64, position) << 16 | cast(u16, id)
    if program.foundValues.contains(key)
    {
        return {}
    }

    program.foundValues.add(key)
    return stopPlace(program, position)
}

// Reports the mistakes found in the function that has these marks.
private func reportFindings(program: *Program, findings: *const Array!{ValueFinding}, target: u32)
{
    let marks = program.marksOf(target)
    for ref finding in deref findings
    {
        // Several instructions, and several instances of a generic function, come from one operation.
        let place = placeOfNew(program, finding.position, finding.id)
        if place.token != NoToken
        {
            program.reportToken(place.unit, finding.id, place.token, {"sym", finding.name}, {"what", finding.what})
            if finding.view != NoValue
            {
                noteNamed(program, .SemaNoteBorrowTakenHere, marks.views[finding.view].position, program.names.get(marks.views[finding.view].name))
            }

            if finding.move != NoValue
            {
                noteNamed(program, .SanityNoteMoveOrigin, marks.moves[finding.move].position, program.names.get(marks.moves[finding.move].name))
            }
        }
    }
}
