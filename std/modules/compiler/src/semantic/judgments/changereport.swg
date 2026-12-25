#global internal
#global namespace Semantic

using Core

// Holds a view that is read after a call that received the address of what it shows, and released it.
struct EndedView
{
    function, position:   u32     // Where the call is
    takenAt, readAt:      u32     // Positions in the source
    changer, owner, name: string
}

// Reports the views of what a call released, except those whose use after this release is already an error.
func reportEndedViews(program: *Program)
{
    for ref view in program.endedViews
    {
        if not program.foundValues.contains(cast(u64, view.readAt) << 16 | cast(u16, DiagnosticId.SanityErrUseAfterFree))
        {
            reportView(program, view)
        }
    }

    program.endedViews.clear()
}

private func reportView(program: *Program, view: *const EndedView)
{
    if reportFirst(program, view.function, view.position, .SanityErrBorrowInvalidated, {"value", view.changer}, {"sym", view.owner}, {"what", view.name})
    {
        noteChange(program, .SemaNoteBorrowTakenHere, view.takenAt, view.name)
        noteChange(program, .SemaNoteBorrowReadHere, view.readAt, view.name)
    }
}

// Reports the views that a function reads after a change, and the collections that change while a loop visits them.
func reportChanges(program: *Program, function: u32, analyzer: *const BorrowAnalyzer)
{
    if isStrictCode(program, function)
    {
        return
    }

    let marks = ref program.marks[function]
    let code  = ref program.module.functions[function].code
    if analyzer.changes.hasMistakes()
    {
        retractUnused(program, function)
    }

    for ref view in analyzer.changes.views
    {
        let mark  = ref marks.places[view.mark]
        let ended = EndedView{
            function: function,
            position: code[view.at].position,
            takenAt: mark.position,
            readAt: code[view.readAt].position,
            changer: nameOfChange(program, function, view.at),
            owner: nameOfOwner(program, function, analyzer, view.region),
            name: program.names.get(mark.name)}
        if view.isEnd
        {
            let id = DiagnosticId.SanityErrBorrowScopeEscape
            if reportFirst(program, function, ended.readAt, id, {"value", ended.name}, {"sym", ended.owner})
            {
                noteChange(program, .SemaNoteBorrowTakenHere, ended.takenAt, ended.name)
            }
        }
        else if view.isNamed
        {
            program.endedViews.add(ended)
        }
        else
        {
            reportView(program, ref ended)
        }
    }

    for set in analyzer.changes.sets
    {
        discard reportFirst(program, function, code[set.at].position, .SanityErrBorrowOwningCast, {"type", program.typeName(set.type)})
    }

    for ref visit in analyzer.changes.visits
    {
        let change = ref marks.changes.changes[visit.change]
        let source = ref marks.changes.visits[visit.visit]
        let place  = analyzer.table.placesOf(analyzer.fixedFact(source.address))
        let name   = place.count == 1 ? nameOfOwner(program, function, analyzer, place[0].region) : ""
        if reportFirst(program, function, change.position, .SanityErrCollectionMutated, {"value", program.names.get(change.name)}, {"sym", name})
        {
            noteChange(program, .SemaNoteIterationSourceHere, source.position, name)
        }
    }
}

// Reports a message, unless another instance of the function gave it. Returns whether it did.
private func reportFirst(program: *Program, function, position: u32, id: DiagnosticId, args: Argument...)->bool
{
    let key   = cast(u64, position) << 16 | cast(u16, id)
    let place = program.foundValues.contains(key) ? StopPlace{} : stopPlace(program, position)
    if place.token == NoToken
    {
        return false
    }

    program.foundValues.add(key)
    let expansion = program.expansion
    defer program.expansion = expansion
    program.expansion = expansionOf(program, function, position)
    program.reportToken(place.unit, id, place.token, args)
    return true
}

private func noteChange(program: *Program, id: DiagnosticId, position: u32, name: string)
{
    let place = stopPlace(program, position)
    if place.token != NoToken
    {
        program.reportToken(place.unit, id, place.token, {"sym", name})
    }
}

// Returns what the source calls to change some storage, at an instruction.
private func nameOfChange(program: *Program, function, at: u32)->string
{
    let marks = ref program.marks[function].changes
    let index = marks.find(at)
    if index < marks.changes.count and
       marks.changes[index].at == at and
       marks.changes[index].kind != .Structure
    {
        return program.names.get(marks.changes[index].name)
    }

    let inst = ref program.module.functions[function].code[at]
    if inst.op == .Call and inst.a < program.owners.count
    {
        let symbol = program.function(program.owners[inst.a]).symbol
        if symbol != 0
        {
            return program.names.get(program.symbols[symbol].name)
        }
    }

    return "free"
}

// Returns the name of the variable that leads to a region.
private func nameOfOwner(program: *Program, function: u32, analyzer: *const BorrowAnalyzer, region: u32)->string
{
    let table = ref analyzer.table
    let root  = ref table.regions[table.regions[region].root]
    switch root.kind
    {
    case .Slot, .Parameter:
        let mark = analyzer.markOf(table.regions[region].root)
        if mark != NoValue and program.marks[function].places[mark].name != 0
        {
            return program.names.get(program.marks[function].places[mark].name)
        }

        return root.kind == .Slot ? "" : nameOfParam(program, function, root.index)

    case .Global:
        var item = ref table.regions[region]
        while item.kind == .Content and table.regions[item.parent].kind == .Content
        {
            item = ref table.regions[item.parent]
        }

        for ref symbol in program.symbols where symbol.kind == .Global and symbol.state == .Done and symbol.value.type != Native.Invalid
        {
            if item.offset - #wrap symbol.value.bits < program.types.sizeOf(symbol.type)
            {
                return program.names.get(symbol.name)
            }
        }

        return ""

    default:
        return ""
    }
}

// Returns the name of the parameter that a register receives.
private func nameOfParam(program: *Program, function, wanted: u32)->string
{
    let info  = program.function(program.owners[function])
    var index = program.module.functions[function].hasNewResult ? 1_u32 : 0
    for i in info.paramCount
    {
        let param = ref program.params[info.firstParam + i]
        if index == wanted
        {
            return program.names.get(param.name)
        }

        index += TypeTable.isPair(program.types.storageKind(param.type)) ? 2_u32 : 1
    }

    return ""
}
