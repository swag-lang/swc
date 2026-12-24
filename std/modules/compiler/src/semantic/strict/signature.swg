#global internal
#global namespace Semantic

using Core

// What the callers of each function know of it: its clauses, the defaults for the rest, and what was found in the body of a
// function that only its source can call.

// Holds what the callers of a function can expect.
struct StrictSignature
{
    result:      u64         // Parameters that the result can show, one bit for each
    clauses:     [..] const Clause = []     // The others say more: they are the ones of its declaration
    never:       Effects     // What it never does
    isKnown:     bool        // Something can call it, and this is what it says
    needsResult: bool        // It has several views, and does not say which ones its result shows
}

// Holds the signatures of a program. Nothing changes them once the checkers run.
struct StrictSignatures
{
    private
    {
        items:  Array!{StrictSignature}     // By the number of the function in the program
        owners: Array!{bool}     // Structs that end by themselves what they show, by their number
        hosts:   Array!{u32}     // Declaration of each function of the host, or [[Compiler.NoValue]]
        circles: CallCircles
    }
}

impl StrictSignatures
{
    // Returns the signature of a function.
    mtd const of(function: u32)->*const StrictSignature => .items.opIndexPtr(function)

    // Returns the number in the program of a function of the host, or [[Compiler.NoValue]].
    mtd const ofHost(host: u32)->u32 => host < .hosts.count ? .hosts[host] : NoValue

    // Tells whether a call from a function of the module to another one is a part of a circle of calls.
    mtd const isCircle(caller, target: u32)->bool => .circles.contains(caller, target)

    // Reads the signature of every function.
    mtd read(program: *Program)
        where .items keeps program
        where ends .items
        where ends .owners
        where ends program.names
    {
        for ref layout in program.types.structs
        {
            .owners.add(layout.symbol != 0 and
                        layout.state == .Done and
                        hookOf(program, layout.type, .Drop) != 0)
        }

        .hosts.clear()
        for program.module.hosts.count
        {
            .hosts.add(NoValue)
        }

        var needsCircles: bool
        .items.resize(program.functions.count)
        for i in .items.count
        {
            let info = ref program.functions[i]
            let item = .items.opIndexPtr(i)
            item.never   = info.never
            item.isKnown = true
            needsCircles = needsCircles or info.never & .Recurses != .Zero and program.units[info.unit].isStrict
            if info.kind == .Foreign and info.target < .hosts.count
            {
                .hosts[info.target] = cast(u32, i)
            }

            if info.clauseCount != 0
            {
                item.clauses = program.clauses[info.firstClause until info.firstClause + info.clauseCount]
            }

            readResult(me, program, info, item)
        }

        if needsCircles
        {
            .circles.build(ref program.module)
        }
    }

    // Returns whether a value of a type can show something that it does not own.
    mtd const isView(program: *const Program, type: TypeId, depth = 0_u32)->bool
    {
        const MaxDepth = 8
        let record = ref program.types.records[program.types.plainOf(type)]
        switch record.kind
        {
        case .Pointer, .BlockPointer, .CString, .Slice, .String, .Any, .Interface, .Closure:
            return true

        case .Array:
            return .isView(program, record.element, depth)

        case .Struct, .Record:
            let layout = ref program.types.structs[record.index]
            for i in layout.fieldCount
            {
                // A struct that ends its content owns it: its own code is trusted for that.
                let field = ref program.types.fields[layout.firstField + i]
                if depth >= MaxDepth or not .owners[record.index] and .isView(program, field.type, depth + 1)
                {
                    return true
                }
            }

            return false

        default:
            return false
        }
    }
}

private func readResult(signatures: *const StrictSignatures, program: *const Program, info: *const FunctionInfo, item: *StrictSignature)
{
    for ref clause in item.clauses where clause.kind == .Result
    {
        for ref place in program.clausePlaces[clause.firstPlace until clause.firstPlace + clause.placeCount] where place.root == .Param
        {
            item.result |= 1_u64 << Math.min(place.index, 63)
        }

        return
    }

    if info.returnType == Native.Invalid or not signatures.isView(program, info.returnType)
    {
        return
    }

    var views: u64
    for i in info.paramCount
    {
        let param = ref program.params[info.firstParam + i]
        if param.isMe
        {
            item.result = 1_u64 << i
            return
        }

        views |= signatures.isView(program, param.type) ? 1_u64 << Math.min(i, 63) : 0_u64
    }

    item.result      = views
    item.needsResult = views != 0 and views & (views - 1) != 0
}
