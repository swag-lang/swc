#global internal
#global namespace Semantic

using Core

// What the callers of each function know of it: its clauses, the defaults for the rest, and what was found in the body of a
// function that only its source can call.

// Largest number of addresses that the fields of a place go through.
const MaxSteps = 6_u32

// Holds a part of what an address shows.
struct StrictStep
{
    first: u64
    size:  u64
}

// Holds a place of a signature by its offsets: each part after the first one is behind the address that the part before is.
struct StrictPlace
{
    root:   PlaceRoot
    index:  u32        // Number of the parameter, or symbol of the global
    type:   TypeId     // Type of the objects of a class, else type of the place
    count:  u32        // Number of steps, or none for the whole
    steps:  [4] StrictStep
    isDeep: bool       // All that the place leads to, when no type tells which part
    bytes:  TypeId     // Type of what the function gives as bytes, or `Invalid`: the caller looks for it in the place
}

// Tells which part of a parameter a function found something from.
struct StrictOrigin
{
    param: u32            // Number of the parameter plus one, or zero when nothing tells it
    part:  StrictStep     // Part of the object that it shows, or all of it
}

func isSameOrigin(left, right: *const StrictOrigin)->bool =>
    left.param == right.param and left.part.first == right.part.first and left.part.size == right.part.size

// Holds something that a function does to its callers.
struct StrictFact
{
    kind:   ClauseKind
    place:  StrictPlace
    source: StrictPlace     // What `Keeps` keeps
    isView: bool            // The result only shows what the place does, and not the place
    isMade: bool            // It is behind an object that the function made
    isNew:  bool            // The result is an object that the function made, which the place can have now, for the check of the clauses
    isBehind: bool          // `Keeps` is about the objects that the place shows, and not about the place
    isFar: bool             // No clause can say what `Keeps` keeps: it is further than what a name leads to
    origin: StrictOrigin    // The only parameter that leads to the class that `Ends` ends, for the check of the clauses
}

// Tells where a variable of the module is in its data.
struct StrictGlobal
{
    first:  u64
    size:   u64
    type:   TypeId
    symbol: SymbolId
}

// Names what a function of the runtime does with the context of the thread.
enum ContextRole: u8
{
    Zero
    Gives        // Returns the context of the thread
    Installs     // Makes its last argument the context of the thread
}

private func contextRoleOf(name: string)->ContextRole
{
    switch name
    {
    case "__contextOf", "__getContext":
        return .Gives

    case "__useContext", "__setContext":
        return .Installs

    default:
        return .Zero
    }
}

// Holds what the callers of a function can expect.
struct StrictSignature
{
    result:      u64                         // Parameters that the result can show, one bit for each
    clauses:     [..] const Clause = []      // The others say more: they are the ones of its declaration
    never:       Effects                     // What it never does, with the ends that `drops` names
    hidden:      TypeId = Native.Invalid     // Type of an argument that it keeps, whose end writes when the one of its result does not tell
    isKnown:     bool                        // Something can call it, and this is what it says
    isRuntime:   bool                        // The compiler writes its calls, which use nothing of the program
    context:     ContextRole                 // What it does with the context of the thread
    needsResult: bool                        // It has several views, and does not say which ones its result shows
    hasResult:   bool                        // A clause says what its result shows
    makesResult: bool                        // A clause says that this can be a new object
    isInferred:  bool                        // Only its source calls it, and it has no clause: `found` is what its body does
    isFound:     bool                        // Its body was read, and `found` holds what it does
    isAsked:     bool                        // Strict code of its module calls it by its name, or takes its address
    isValue:     bool                        // Code takes its address: a call can run it without naming it
    leaves:      u64                         // The same for the parameters whose objects can keep a view of a part that ended, one bit for each
    blockViews:    u64                         // The same for those where it can give an element a view of a block that the object owns
    runsModule:  bool                        // It has a call that can end storage that no signature shows
    isExchange:  bool                        // It only exchanges what its two parameters point to
    found:       Array!{StrictFact}
}

// Returns whether two judgments of the same function tell its callers the same.
func tellsSame(left, right: *const StrictSignature)->bool
{
    if left.isFound != right.isFound or
       left.leaves != right.leaves or
       left.blockViews != right.blockViews or
       left.runsModule != right.runsModule or
       left.found.count != right.found.count
    {
        return false
    }

    for ref fact, i in left.found
    {
        let other = ref right.found[i]
        if fact.kind != other.kind or
           fact.isView != other.isView or
           fact.isMade != other.isMade or
           fact.isNew != other.isNew or
           fact.isBehind != other.isBehind or
           fact.isFar != other.isFar or
           not isSameOrigin(ref fact.origin, ref other.origin) or
           not samePlace(ref fact.place, ref other.place) or
           not samePlace(ref fact.source, ref other.source)
        {
            return false
        }
    }

    return true
}

// Holds the signatures of a program. Nothing changes them once the checkers run.
struct StrictSignatures
{
    private
    {
        items:   Array!{StrictSignature}     // By the number of the function in the program
        clauses: Array!{Clause}              // The ones of the program, which adds others when it resolves a signature later
        owners:  Array!{bool}                // Structs that end by themselves what they show, by their number
        viewing: Array!{bool}                // Structs whose values can show something that they do not own
        borrowing: Array!{bool}              // Structs whose fields, by their marks, show something that they do not own
        targets: Array!{u32}                 // Function of the program of each one of the code, or `NoValue`
        hosts:   Array!{u32}                 // The same for those of a library
        globals: Array!{StrictGlobal}        // In the order of their places
        closed:  HashTable!{u64, u32}        // By place of a constant closure without captures: its function of the program
        methods: HashTable!{u32, u32}        // By function that implements a method of an interface: this method
        ending:  Array!{u32}                 // Functions `opDrop` that end what their type only shows
        through: Array!{u32}                 // Methods that do the same
        starts:  Array!{HeldStart}           // Values that a function takes over in an owner that only knows their start
        circles: CallCircles                 // Circles of calls of the module
    }

    ownerOf: u32 = NoValue     // The function of the runtime that finds a whole struct from one of its parts
    structs: StructFacts
    selves:  SelfViews
    hidden:  HiddenViews
}

// Returns whether a call by the convention of C has one register for each parameter, and gives the result in another one, so that its arguments
// are the parameters in the same order.
private func hasOneWordEach(program: *const Program, info: *const FunctionInfo)->bool
{
    let types = ref program.types
    let given = info.returnType != Native.Invalid ? types.storageKind(info.returnType) : TypeKind.Invalid
    if TypeTable.isPair(given) or TypeTable.isAggregate(given)
    {
        return false
    }

    for i in info.paramCount
    {
        let kind = types.storageKind(program.params[info.firstParam + i].type)
        if TypeTable.isPair(kind) or TypeTable.isAggregate(kind)
        {
            return false
        }
    }

    return true
}

impl StrictSignatures
{
    // Returns the signature of a function.
    mtd const of(function: u32)->*const StrictSignature => .items.opIndexPtr(function)

    // Returns the signature of a function that has no clause, to add what its body does.
    mtd change(function: u32)->*StrictSignature => .items.opIndexPtr(function)

    // Returns the method of an interface that a function implements, or `NoValue`.
    mtd const prototypeOf(function: u32)->u32
    {
        let found = .methods.tryFind(function)
        return found != null ? found.value : NoValue
    }

    // Lists the values that the functions take over in an owner that only knows their start.
    mtd const heldStarts()->[..] const HeldStart => .starts.toSlice()

    // Lists the functions `opDrop` with clauses that end more than what their type owns.
    mtd const enders()->[..] const u32 => .ending.toSlice()

    // Asks a private function for its clauses when another source calls it: a private method is one of its type, whose methods can be in
    // several sources, and inline code calls the ones of its own source from everywhere.
    //
    // A source is checked alone, so that what it does is not known by the others.
    mtd leaveCalled(program: *const Program, list: *const Array!{u32})
    {
        for index in list
        {
            let info = ref program.functions[index]
            for ref inst in program.module.functions[info.target].code
            {
                let callee = .namedBy(inst)
                if callee != NoValue and program.functions[callee].unit != info.unit
                {
                    .items[callee].isInferred = false
                }
            }
        }
    }

    // Finds the functions that strict code of their own module names: it can also name the fields that other modules do not see.
    mtd noteAsked(program: *const Program)
    {
        // A call through an interface names none of the functions that it can run.
        for _, function in .methods where program.units[program.functions[function].unit].asksStrict
        {
            .items[function].isAsked = true
        }

        for ref info in program.functions where info.bodyState == .Done and
                                                info.target < program.module.functions.count and
                                                program.units[info.unit].asksStrict
        {
            for ref inst in program.module.functions[info.target].code
            {
                let callee = .namedBy(inst)
                if callee != NoValue and program.units[program.functions[callee].unit].module == program.units[info.unit].module
                {
                    .items[callee].isAsked = true
                }
            }
        }
    }

    // Lists the methods whose clauses end what a field of their object only shows.
    mtd const viewEnders()->[..] const u32 => .through.toSlice()

    // Returns whether a struct runs code of the source at its end.
    mtd const endsItself(index: u32)->bool => index < .owners.count and .owners[index]

    // Returns the function of the program that a call of the code names, or `NoValue`.
    mtd const calledBy(inst: *const IrInst)->u32
    {
        switch inst.op
        {
        case .Call:     return .targets[inst.a]
        case .CallHost: return .hosts[inst.a]
        default:        return NoValue
        }
    }

    // Returns the function of the program that an instruction calls or gives, or `NoValue`.
    mtd const namedBy(inst: *const IrInst)->u32
    {
        if inst.op == .GlobalAddress
        {
            return .closedAt(inst.imm)
        }

        return inst.op == .FuncAddress ? .targets[inst.a] : .calledBy(inst)
    }

    // Returns the variable of the module at an offset of its data, or null for a constant.
    mtd const globalAt(offset: u64)->maybe *const StrictGlobal
    {
        var low, high = 0_u64
        high = .globals.count
        while low < high
        {
            let middle = (low + high) / 2
            if .globals[middle].first + .globals[middle].size <= offset
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low < .globals.count and .globals[low].first <= offset ? .globals.opIndexPtr(low) : null
    }

    // Returns the number in the program of a function of the host, or [[Compiler.NoValue]].
    mtd const ofHost(host: u32)->u32 => host < .hosts.count ? .hosts[host] : NoValue

    // Tells whether a call from a function of the module to another one is a part of a circle of calls.
    mtd const isCircle(caller, target: u32)->bool => .circles.contains(caller, target)

    // Reads the signature of every function.
    mtd read(program: *Program)
    {
        resolveEnds(program)
        .readMethods(program)
        .readStructs(program)
        .readTargets(program)
        var types: MemoryTypes
        types.start(program, ref .structs)

        let runtime = runtimeScope(program)
        var needsCircles: bool
        .items.resize(program.functions.count)
        .clauses.add(program.clauses.toSlice())
        for i in .items.count
        {
            let info = ref program.functions[i]
            let item = .items.opIndexPtr(i)
            item.never     = info.never
            item.isKnown   = true
            item.isRuntime = info.symbol != 0 and
                             info.container == runtime and
                             Utf8.startsWith(program.names.get(program.symbols[info.symbol].name), "__")
            if item.isRuntime
            {
                item.context = contextRoleOf(program.names.get(program.symbols[info.symbol].name))
            }

            if info.container == runtime and info.symbol != 0 and program.names.get(program.symbols[info.symbol].name) == "ownerOf"
            {
                .ownerOf = cast(u32, i)
            }

            needsCircles = needsCircles or info.never & .Recurses != .Zero and program.units[info.unit].isStrict

            if info.clauseCount != 0
            {
                item.clauses = .clauses[info.firstClause until info.firstClause + info.clauseCount]
            }

            item.isInferred = program.units[info.unit].isStrict and
                              isOnlyInSource(program, info) and
                              not saysMemory(item.clauses)

            readResult(ref types, program, info, item, .structs.allocator)
            if .methods.contains(cast(u32, i))
            {
                // A call finds the clauses of the interface, and not what this body does.
                item.isInferred = false
            }
        }

        // Nobody reads the body of a function value written outside of the functions, such as the one of a constant, of a field or of a
        // parameter: anyone can call it through its type.
        for ref known in program.lambdas where known.outer == NoValue
        {
            .items[known.function].isInferred = false
        }

        for ref info in program.functions where info.bodyState == .Done and info.target < program.module.functions.count
        {
            for ref inst in program.module.functions[info.target].code where inst.op == .FuncAddress or inst.op == .GlobalAddress
            {
                let named = .namedBy(inst)
                if named != NoValue
                {
                    .items[named].isValue = true
                }
            }
        }

        readEnds(program, .items, .starts)
        var states: Array!{u8}
        states.resize(program.functions.count)
        for i in .items.count
        {
            .items[i].isExchange = exchanges(program, me, cast(u32, i), ref states)
        }

        if needsCircles
        {
            .circles.build(ref program.module)
        }

        .readEnders(program)
        .hidden.read(program)
    }

    // Reads the facts of the structs again when what came after them added others, as the end of a value of a generic type does.
    mtd completeStructs(program: *Program)
    {
        const MaxTurns = 4
        for _ in MaxTurns
        {
            if .structs.isComplete(program)
            {
                return
            }

            .readStructs(program)
        }
    }

    private mtd readStructs(program: *Program)
    {
        .owners.clear()
        for ref layout in program.types.structs
        {
            .owners.add(layout.symbol != 0 and
                        layout.state == .Done and
                        hookOf(program, layout.type, .Drop) != 0)
        }

        .structs.read(program, ref .owners)
        .readViewing(program)
    }

    // Finds the interface method that each strict one gives a body to.
    //
    // It comes first: the signature of a method that nothing calls is only read here, and adds types and functions to the program.
    private mtd readMethods(program: *Program)
    {
        var index = 0_u32
        while index < program.functions.count
        {
            let info     = ref program.functions[index]
            let isMethod = info.container != 0 and
                           info.symbol != 0 and
                           info.isMethod and
                           program.units[info.unit].isStrict and
                           program.symbols[info.container].kind == .Implementation and
                           program.treeOf(info.unit).node(info.node).flags & NodeFlag.FuncImpl != 0
            let method = isMethod ? knownInterfaceMethod(program, index) : NoValue
            if method != NoValue
            {
                .methods.add(index, method)
            }

            index += 1
        }
    }

    private mtd readEnders(program: *Program)
    {
        var types: MemoryTypes
        types.start(program, ref .structs)
        for ref info, i in program.functions where info.isMethod and info.receiver != Native.Invalid
        {
            for ref clause in .items[i].clauses where clause.kind == .Ends
            {
                for ref written in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
                {
                    let place = placeOf(program, info, written)
                    if place.root == .Param and
                       place.index == 0 and
                       place.count != 0 and
                       types.wordAt(program.types.plainOf(info.receiver), place.steps[0].first).use == .View and
                       not Slice.contains(.through.toSlice(), cast(u32, i))
                    {
                        .through.add(cast(u32, i))
                    }
                }
            }
        }

        for ref layout, i in program.types.structs where .owners[i]
        {
            let index = program.symbols[hookOf(program, layout.type, .Drop)].index
            let info  = ref program.functions[index]
            for ref clause in .items[index].clauses where clause.kind == .Ends
            {
                for ref written in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
                {
                    let place   = placeOf(program, info, written)
                    let isOther = place.root != .Param or place.count != 0 and types.wordAt(layout.type, place.steps[0].first).use == .View
                    if isOther and not Slice.contains(.ending.toSlice(), index)
                    {
                        .ending.add(index)
                    }
                }
            }
        }
    }

    private mtd readTargets(program: *Program)
    {
        reset(ref .targets, program.module.functions.count, NoValue)
        reset(ref .hosts, program.module.hosts.count, NoValue)
        for ref info, i in program.functions
        {
            let isHost = info.kind == .Host or info.kind == .Foreign
            let list   = isHost ? ref .hosts : ref .targets
            if info.target < list.count and list[info.target] == NoValue
            {
                list[info.target] = cast(u32, i)
            }
        }

        // A foreign function has a place there for each way it is called.
        for ref known in program.foreignHosts where known.function < program.functions.count and
                                                    known.host < .hosts.count and
                                                    .hosts[known.host] == NoValue and
                                                    hasOneWordEach(program, ref program.functions[known.function])
        {
            .hosts[known.host] = known.function
        }

        for ref symbol, i in program.symbols where symbol.kind == .Global and
                                                   symbol.state == .Done and
                                                   symbol.value.type != Native.Invalid and
                                                   symbol.value.count == 0
        {
            .globals.add(StrictGlobal{symbol.value.bits, program.types.sizeOf(symbol.type), symbol.type, cast(u32, i)})
        }

        .globals.sort(func(left, right) => left.first <=> right.first)
        for key, value in program.closureData where key < .targets.count
        {
            .closed.add(value - 1, .targets[key])
        }
    }

    // Returns the function of a constant closure at a place of the data, or `NoValue`.
    mtd const closedAt(offset: u64)->u32
    {
        let found = .closed.tryFind(offset)
        return found != null ? found.value : NoValue
    }

    // Returns whether a value of a type can show something that it does not own. What its own objects show does not count.
    mtd const isView(program: *const Program, type: TypeId)->bool
        where never writes
    {
        let types  = ref program.types
        let item   = types.plainOf(type)
        let record = ref types.records[item]
        switch record.kind
        {
        case .Pointer, .BlockPointer, .CString, .Slice, .String, .Any, .Interface, .Closure:
            return true

        case .Array:
            return .isView(program, record.element)

        case .Struct, .Record:
            let index = types.structIndex(item)
            return index >= .viewing.count or .viewing[index]

        default:
            return false
        }
    }

    // Finds the structs whose values can show something that they do not own: one that ends its content says so for each field, and for those of
    // the values inside it, which it ends too.
    //
    // The runtime ends what its groups and tasks have, and the checker of the threads follows these types by their names. A round repeats
    // while the answer of one struct changes the one of another.
    private mtd readViewing(program: *const Program)
    {
        let types = ref program.types
        reset(ref .viewing, types.structs.count, false)
        reset(ref .borrowing, types.structs.count, false)

        var isChanged = true
        while isChanged
        {
            isChanged = false
            for ref layout, i in types.structs where not .viewing[i] or not .borrowing[i]
            {
                let isRuntime = .owners[i] and moduleOf(program, program.symbols[layout.symbol].unit) == RuntimeModule
                for k in layout.firstField until layout.firstField + layout.fieldCount where not isRuntime
                {
                    let borrows = .borrowsBy(types, cast(u32, k))
                    let isView  = .owners[i] ? borrows : .isView(program, types.fields[k].type)
                    isChanged     = isChanged or borrows and not .borrowing[i] or isView and not .viewing[i]
                    .borrowing[i] = .borrowing[i] or borrows
                    .viewing[i]   = .viewing[i] or isView
                }
            }
        }
    }

    // Returns whether a field, by its mark or without one, shows something that its struct does not own.
    private mtd const borrowsBy(types: *const TypeTable, index: u32)->bool
    {
        var type = types.plainOf(types.fields[index].type)
        while types.kindOf(type) == .Array
        {
            type = types.plainOf(types.get(type).element)
        }

        switch types.kindOf(type)
        {
        case .Struct, .Record: return .borrowing[types.structIndex(type)]
        case .Closure:         return true
        default:
            let use = .structs.useOf(index)
            return use != .None and use != .Owned
        }
    }
}

// Returns whether one of the clauses is about storage: the others say nothing of what the body does with it.
private func saysMemory(clauses: [..] const Clause)->bool
{
    for ref clause in clauses where clause.kind == .Result or clause.kind == .Keeps or clause.kind == .Ends or clause.kind == .Drops
    {
        return true
    }

    return false
}

// Returns whether only the source of a function can call it.
private func isOnlyInSource(program: *const Program, info: *const FunctionInfo)->bool
{
    // Nothing names a `#test`: only the runner calls it, so that what it does is for nobody else to read.
    if info.isLambda or info.kind == .Test
    {
        return true
    }

    var at = info.symbol
    while at != 0
    {
        let symbol = ref program.symbols[at]
        if symbol.isPrivate or symbol.kind == .Block and symbol.index == 0
        {
            return true
        }

        at = symbol.parent
    }

    return false
}

// Returns a place of a clause by its offsets.
func placeOf(program: *const Program, info: *const FunctionInfo, place: *const ClausePlace)->StrictPlace
{
    var result = StrictPlace{root: place.root, index: place.index, type: place.type}
    let types  = ref program.types
    var item   = Native.Invalid
    switch place.root
    {
    case .Param:  item = types.plainOf(program.params[info.firstParam + place.index].type)
    case .Global: item = types.plainOf(program.symbols[place.index].type)
    case .Class where place.fieldCount != 0: item = types.plainOf(place.type)
    default:      return result
    }

    // The value of a parameter leads to the object, and a variable has to be read first.
    var isStarted = place.root == .Global and place.fieldCount != 0 and TypeTable.isAddress(types.kindOf(item))
    if isStarted
    {
        result.steps[0] = {0, 8}
    }

    for name in rangeOf(ref program.clauseFields, place.firstField, place.fieldCount)
    {
        if TypeTable.isAddress(types.kindOf(item))
        {
            // The address of the object itself is the parameter.
            item = types.plainOf(types.get(item).element)
            if isStarted and result.count == MaxSteps
            {
                return result
            }

            result.count += isStarted ? 1 : 0
            isStarted    = false

            // The object of an element of a list of pointers.
            if TypeTable.isAddress(types.kindOf(item))
            {
                if result.count == MaxSteps
                {
                    return result
                }

                result.steps[result.count] = {AnyOffset, 8}
                result.count += 1
                item         = types.plainOf(types.get(item).element)
            }
        }

        if types.kindOf(item) != .Struct and types.kindOf(item) != .Record
        {
            return result
        }

        let layout = types.structOf(item)
        for i in layout.firstField until layout.firstField + layout.fieldCount where types.fields[i].name == name
        {
            let field = ref types.fields[i]
            let step  = ref result.steps[result.count]
            step.first = (isStarted ? step.first : 0_u64) + field.offset
            step.size  = types.sizeOf(field.type)
            isStarted  = true
            item       = types.plainOf(field.type)
            break
        }
    }

    result.count += isStarted ? 1 : 0
    return result
}

// Finds the part of an object that ends by a clause. A variable that is an address names the object that it shows, as a parameter does.
func placeOfEnd(program: *const Program, info: *const FunctionInfo, written: *const ClausePlace)->StrictPlace
{
    var result = placeOf(program, info, written)
    let types  = ref program.types
    let type   = result.root == .Global ? types.plainOf(result.type) : Native.Invalid
    if result.count == 0 and type != Native.Invalid and TypeTable.isAddress(types.kindOf(type))
    {
        result.steps[0] = {0, 8}
        result.steps[1] = {0, WholeSize}
        result.count    = 2
        result.type     = types.plainOf(types.get(type).element)
    }

    return result
}

// Finds the parameters that the result can show. A list of views shows what its elements do, though it owns them.
private func readResult(types: *MemoryTypes, program: *const Program, info: *const FunctionInfo, item: *StrictSignature, allocator: TypeId)
{
    for ref clause in item.clauses where clause.kind == .Result
    {
        item.hasResult   = true
        item.makesResult = item.makesResult or clause.isNew
        for ref place in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount) where place.root == .Param
        {
            item.result |= 1_u64 << Math.min(place.index, 63)
        }
    }

    if item.hasResult
    {
        return
    }

    if info.returnType == Native.Invalid or
       info.returnType == Native.Void or
       not types.hasView(info.returnType)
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

        let isView = param.type != Native.Invalid and
                     types.hasView(param.type) and
                     not staysAlways(ref program.types, param.type, allocator)
        views |= isView ? 1_u64 << Math.min(i, 63) : 0_u64
    }

    item.result      = views
    item.needsResult = views != 0 and views & (views - 1) != 0
}
