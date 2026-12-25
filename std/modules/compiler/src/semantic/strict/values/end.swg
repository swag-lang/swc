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
func readEnds(program: *Program, items: *Array!{StrictSignature})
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
        items[i].hidden = hiddenBy(program, cast(u32, i), ref quiet)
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

// Returns the type of an argument that a function takes over in an owner that says less about its end, or `Invalid`.
//
// `Own!{T}.create!{D}` does: the owner only knows `T`, and the end of `D` can write.
private func hiddenBy(program: *Program, function: u32, quiet: *HashTable!{TypeId, u8})->TypeId
{
    let info = deref program.function(function)
    if info.returnType == Native.Invalid or info.bindings == 0
    {
        return Native.Invalid
    }

    var held: Array!{TypeId}
    addHeld(program, info.returnType, ref held)
    if held.isEmpty()
    {
        return Native.Invalid
    }

    for i in info.paramCount
    {
        // What the function takes over is a value, or an owner of others.
        var given: Array!{TypeId}
        let type = program.types.plainOf(program.params[info.firstParam + i].type)
        given.add(type)
        addHeld(program, type, ref given)
        for item in given where program.types.kindOf(item) == .Struct and not endsQuietly(program, item, quiet)
        {
            for other in held where other != item and startsWith(program, item, other, 0) and endsQuietly(program, other, quiet)
            {
                return item
            }
        }
    }

    return Native.Invalid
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
