#global internal
#global namespace Semantic

using Core

// What the end of the values that a signature names can write.
//
// `never writes` beside `drops T` leaves out what the end of `T` does, since generic code cannot know it. The callers of an instance
// know the real type, and take the function for one that writes when the end of this type does not promise more.

// Reads the signature of what the end of each type runs, which nothing may have called yet.
//
// This can add functions and clauses to the program, so that it comes before anything that refers to them.
func resolveEnds(program: *Program)
    where ends program.names
{
    var next = 0_u64
    while next < program.types.structs.count
    {
        let layout = deref ref program.types.structs[next]
        next += 1
        let symbol = layout.symbol != 0 and layout.state == .Done ? hookOf(program, layout.type, .Drop) : 0_u32
        if symbol != 0
        {
            resolveSignature(program, program.symbols[symbol].index)
        }
    }
}

// Reads what the clauses `drops` add to the signatures of the functions that never write, once the clauses are known.
func readEnds(program: *Program, items: *Array!{StrictSignature}, starts: *Array!{HeldStart})
    where ends program.names
{
    var quiet: HashTable!{TypeId, u8}     // Whether the end of each type is known to write nothing
    for i in items.count
    {
        let item = items.opIndexPtr(i)
        for ref clause in item.clauses where clause.kind == .Drops and item.never & .Writes != .Zero
        {
            let type = program.clausePlaces[clause.firstPlace].type
            if not endsQuietly(program, type, ref quiet)
            {
                item.never &= ~Effects.Writes
            }
        }
    }

    for i in items.count
    {
        let first = starts.count
        addStarts(program, cast(u32, i), starts)
        for ref start in starts.toSlice()[first until starts.count] where not endsQuietly(program, start.given, ref quiet) and endsQuietly(program, start.known, ref quiet)
        {
            items[i].hidden = start.given
            break
        }
    }
}

// Returns whether the end of a value of a type is known to write nothing that others see.
private func endsQuietly(program: *Program, type: TypeId, quiet: *HashTable!{TypeId, u8})->bool
{
    let known = quiet.tryFind(type)
    if known
    {
        return known.value != 0
    }

    let result = endOf(program, type).never & .Writes != .Zero
    quiet[type] = cast(u8, result)
    return result
}

// Tells that a function takes over a value in an owner that only knows its start.
struct HeldStart
{
    function: u32
    given:    TypeId     // Type of the value
    known:    TypeId     // Type that the owner knows
}

// Adds to `result` the values that a function takes over in an owner that says less about their end.
//
// `Own!{T}.create!{D}` does: the owner only knows `T`, and the end of `D` can do more.
private func addStarts(program: *Program, function: u32, result: *Array!{HeldStart})
{
    let info = deref program.function(function)
    if info.returnType == Native.Invalid or info.bindings == 0
    {
        return
    }

    var held: Array!{TypeId}
    addHeld(program, info.returnType, ref held)
    if held.isEmpty()
    {
        return
    }

    for i in info.paramCount
    {
        // What the function takes over is a value, or an owner of others.
        var given: Array!{TypeId}
        let type = program.types.plainOf(program.params[info.firstParam + i].type)
        given.add(type)
        addHeld(program, type, ref given)
        for item in given where program.types.kindOf(item) == .Struct
        {
            for other in held where other != item and startsWith(program, item, other, 0)
            {
                result.add({function, item, other})
            }
        }
    }
}

// Adds to `result` the types that the end of an owner says to drop.
private func addHeld(program: *Program, type: TypeId, result: *Array!{TypeId})
{
    let plain = program.types.plainOf(type)
    if program.types.kindOf(plain) != .Struct
    {
        return
    }

    let symbol = hookOf(program, plain, .Drop)
    if symbol == 0
    {
        return
    }

    let info = deref program.function(program.symbols[symbol].index)
    for i in info.firstClause until info.firstClause + info.clauseCount where program.clauses[i].kind == .Drops
    {
        result.add(program.types.plainOf(program.clausePlaces[program.clauses[i].firstPlace].type))
    }
}

// Returns whether a struct holds another one that its address can be converted to.
private func startsWith(program: *const Program, type, other: TypeId, depth: u32)->bool
{
    const MaxDepth = 16
    let layout = program.types.structOf(type)
    for i in layout.fieldCount
    {
        let field = program.types.plainOf(program.types.fields[layout.firstField + i].type)
        if program.types.kindOf(field) == .Struct and (field == other or depth >= MaxDepth or startsWith(program, field, other, depth + 1))
        {
            return true
        }
    }

    return false
}

// Adds a finding for each call that puts a value in an owner that does not tell what its end writes.
func checkHiddenEnds(function: *const StrictFunction, findings: *Array!{StrictFinding})
    where ends findings
{
    let program = function.program
    for ref inst, at in function.code.code where inst.op == .Call
    {
        let callee = function.signatures.calledBy(inst)
        let hidden = callee == NoValue ? Native.Invalid : function.signatures.of(callee).hidden
        if hidden == Native.Invalid
        {
            continue
        }

        let place  = strictPlace(function, cast(u32, at))
        let symbol = program.functions[callee].symbol
        findings.add(StrictFinding{
            unit: place.unit,
            start: place.start,
            length: place.length,
            id: .StrictErrEffect,
            args: [{"sym", String.from(symbol == 0 ? "" : program.names.get(program.symbols[symbol].name))},
                   {"value", String.from(program.names.get(program.symbols[program.types.structOf(hidden).symbol].name))},
                   {}]})
    }
}
