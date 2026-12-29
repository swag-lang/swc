#global internal
#global namespace Semantic

using Core, Swag

// Names what an instruction does to the storage that views can show.
enum ChangeKind: u8
{
    Drop          // Ends values where they are, as `Swag.drop` does
    Case          // Gives another case to a tagged union
    Error         // Gives another error to a `Swag.Error`, which releases the one it held
    Structure     // Calls a method that can write its receiver
    Set           // Calls the `opSet` that makes a value of a type with a lifetime
    End           // Ends a variable with its block
}

// Tells that an instruction changes what is at an address.
struct ChangeMark
{
    at:       u32     // Index of the instruction
    kind:     ChangeKind
    address:  IrValue     // Address of what changes, less `offset`
    offset:   u64
    size:     u64
    position: u32        // Byte offset in the source, as in [[Compiler.IrInst]]
    name:     NameId     // What the source calls to do it
    type:     TypeId     // Type of the receiver of a method
}

// Tells that some instructions visit the elements of a value.
struct VisitMark
{
    first, last: u32         // Indices of the first instruction, and of the one after the last
    address:     IrValue     // Address of the value, less `offset`
    offset:      u64
    type:        TypeId
    position:    u32     // Byte offset in the source of the expression that gives it
    body:        u32     // The same for what runs on each element
}

// Tells which instructions one of the loops of the source runs on each element.
struct TurnMark
{
    first, last: u32     // Indices of the first instruction, and of the one after the last
    position:    u32     // Byte offset in the source of the statement
}

// Holds the changes that the source states about the code of one function, for the analysis of the views.
struct ChangeMarks
{
    changes: Array!{ChangeMark}     // In the order of the instructions
    visits:  Array!{VisitMark}
    turns:   Array!{TurnMark}
    open:    u32     // Visits whose end is not written yet
}

impl ChangeMarks
{
    mtd clear()
    {
        .changes.clear()
        .visits.clear()
        .turns.clear()
        .open = 0
    }

    // Forgets what follows `count` instructions.
    mtd rewind(count: u64)
    {
        while not .changes.isEmpty() and .changes.back().at >= count
        {
            .changes.removeBack()
        }

        while not .visits.isEmpty() and .visits.back().last > count
        {
            .visits.removeBack()
        }

        while not .turns.isEmpty() and .turns.back().last > count
        {
            .turns.removeBack()
        }
    }

    // Adds a mark in the order of the instructions, after the others of its own.
    mtd insert(mark: ChangeMark)
        where ends .changes
    {
        var index = .changes.count
        while index != 0 and .changes[index - 1].at > mark.at
        {
            index -= 1
        }

        .changes.insertAt(index, mark)
    }

    // Follows the instructions, once the one at each index is at the place that `places` tells.
    mtd moveTo(places: [..] const u32)
    {
        for ref item in .changes
        {
            // A guard comes before the instruction that it protects.
            item.at = places[item.at + 1] - 1
        }

        for ref item in .visits
        {
            item.first = places[item.first]
            item.last  = places[item.last]
        }

        for ref item in .turns
        {
            item.first = places[item.first]
            item.last  = places[item.last]
        }
    }
}

// Holds the same for the analysis, once the function is written.
struct KeptChanges
{
    changes: [..] const ChangeMark = []     // In the order of the instructions
    visits:  [..] const VisitMark  = []
    turns:   [..] const TurnMark   = []
}

impl KeptChanges
{
    // Returns whether an instruction only serves to go from an element to the next one, in the code of a collection.
    mtd const isBetween(at: u32)->bool
    {
        for ref visit in .visits where visit.first <= at and at < visit.last
        {
            var isInside = false
            for ref turn in .turns where turn.position == visit.body and turn.first <= at and at <= turn.last
            {
                isInside = true
                break
            }

            if not isInside
            {
                return true
            }
        }

        return false
    }

    // Returns whether the source asks for the end of a value at an instruction.
    mtd const isDrop(at: u32)->bool => .isKind(at, .Drop)

    // Returns whether a variable ends with its block at an instruction.
    mtd const isBlockEnd(at: u32)->bool => .isKind(at, .End)

    private mtd const isKind(at: u32, kind: ChangeKind)->bool
    {
        let index = .find(at)
        return index < .changes.count and .changes[index].at == at and .changes[index].kind == kind
    }

    // Returns the first change at or after an instruction, by index.
    mtd const find(at: u32)->u64
    {
        var low, high = 0_u64
        high = .changes.count
        while low < high
        {
            let middle = (low + high) / 2
            if .changes[middle].at < at
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low
    }
}

// Tells the analysis of the views that the instruction just written changes what is in `place`.
func markChange(body: *Body, kind: ChangeKind, place: Operand, name = "")
{
    let builder = ref body.builder
    if builder.isDead or place.kind != .Place or builder.target.code.isEmpty()
    {
        return
    }

    let at = cast(u32, builder.target.code.count) - 1
    builder.marks.changes.changes.add(ChangeMark{at, kind, place.first, place.bits, body.sizeOf(place.type), builder.position, body.program.names.intern(name)})
}

// Returns whether a method can write its receiver.
func canWriteReceiver(program: *const Program, info: *const FunctionInfo)->bool
{
    return info.isMethod and
           info.paramCount != 0 and
           program.types.kindOf(info.receiver) == .Struct and
           not (program.types.get(program.params[info.firstParam].type).flags & .Const)
}

// Tells the same of the call just written, when it is of a method that can change the structure of a visited value.
func markStructure(body: *Body, info: *const FunctionInfo, first: u64)
    where ends body.builder.marks.changes.changes
{
    let program = body.program
    let builder = ref body.builder
    if builder.marks.changes.open == 0 or info.symbol == 0
    {
        return
    }

    // An operator reaches the elements, and keeps the structure.
    let name = program.names.get(program.symbols[info.symbol].name)
    if not canWriteReceiver(program, info) or name.count > 1 and name[0] == 'o' and name[1] == 'p'
    {
        return
    }

    let at = lastCall(body, info, first)
    if at == NoValue
    {
        return
    }

    // The place of the result comes before the receiver.
    let inst  = ref builder.target.code[at]
    let place = returnsInMemory(program, info.returnType) ? 1_u32 : 0
    if place < inst.imm
    {
        let address = builder.target.arguments[inst.b + place]
        builder.marks.changes.insert(ChangeMark{at, .Structure, address, 0, 0, inst.position, program.symbols[info.symbol].name, info.receiver})
    }
}

// Tells that the code written since `first` makes the value in `place` with a function `opSet` of its type.
func markSet(body: *Body, place: Operand, info: *const FunctionInfo, first: u64)
{
    let builder = ref body.builder
    if place.kind != .Place or lifetimeOf(body.program, place.type) == .Zero
    {
        return
    }

    let at = lastCall(body, info, first)
    if at != NoValue
    {
        let position = builder.target.code[at].position
        builder.marks.changes.insert(ChangeMark{at, .Set, place.first, place.bits, body.sizeOf(place.type), position, 0, place.type})
    }
}

// Returns the last call of a function in the code written since `first`, or `NoValue`.
//
// Other calls can follow it: when it fails, what the function has built ends there.
private func lastCall(body: *Body, info: *const FunctionInfo, first: u64)->u32
{
    let program = body.program
    let code    = ref body.builder.target.code
    var target  = info.target
    var shared  = info.shared
    while shared != 0
    {
        target = program.function(shared - 1).target
        shared = program.function(shared - 1).shared
    }

    for i in reversed(code.count - first) where code[first + i].op == .Call and code[first + i].a == target
    {
        return cast(u32, first + i)
    }

    return NoValue
}

// Tells that the instructions from `first` on visit the elements of `value`.
func markVisit(body: *Body, value: Operand, first: u64, node, turn: NodeId)
    where ends body.builder.marks.changes.visits
{
    let builder = ref body.builder
    let last    = builder.target.code.count
    if value.kind == .Place and last > first
    {
        let position = positionOf(body.program, body.unit, node)
        builder.marks.changes.visits.add(VisitMark{cast(u32, first), cast(u32, last), value.first, value.bits, body.program.types.plainOf(value.type), position, positionOf(body.program, body.unit, turn)})
    }
}

// Tells that the instructions from `first` on are what a loop runs on an element.
func markTurn(body: *Body, code: *const CodeValue, first: u64)
    where ends body.builder.marks.changes.turns
{
    let builder = ref body.builder
    let last    = builder.target.code.count
    if builder.marks.changes.open != 0 and last > first
    {
        let position = positionOf(body.program, body.expansions[code.site.expansion].unit, code.node)
        builder.marks.changes.turns.add(TurnMark{cast(u32, first), cast(u32, last), position})
    }
}

// Returns whether a struct has a tagged union inside, by itself. Only the strict checkers ask it.
private func holdsTagged(program: *Program, type: TypeId, depth: u32)->bool
{
    const MaxDepth = 8
    let item   = program.types.plainOf(type)
    let record = deref program.types.get(item)
    if record.kind == .Array
    {
        return holdsTagged(program, record.element, depth + 1)
    }

    if record.kind != .Struct and record.kind != .Record
    {
        return false
    }

    if isTagged(program, item)
    {
        return true
    }

    let layout = deref program.types.structOf(item)
    for i in layout.fieldCount where depth < MaxDepth
    {
        if holdsTagged(program, program.types.fields[layout.firstField + i].type, depth + 1)
        {
            return true
        }
    }

    return false
}

// Tells that the instruction just written gives a value to a place, which changes the case of a tagged union.
func markCase(body: *Body, place: Operand)
{
    if place.kind == .Place and
       body.program.types.kindOf(place.type) == .Struct and
       (isTagged(body.program, place.type) or body.builder.isStrict and holdsTagged(body.program, place.type, 0))
    {
        markChange(body, .Case, place, "assignment")
    }
}

// Tells that an assignment writes over a lock or an atomic. These are made once and then used by their operations, which every task
// can do at the same time: a write around them is safe only when nothing else has the storage, which nothing proves here.
func markOverwrite(body: *Body, place: Operand, node: NodeId)
{
    if body.builder.isStrict and place.kind == .Place and holdsShared(body.program, place.type, 0)
    {
        markRaw(body, .Overwrite, node)
    }
}

// Returns whether a value of a type has in itself something that every task can use at the same time.
private func holdsShared(program: *const Program, type: TypeId, depth: u32)->bool
{
    const MaxDepth = 8
    let item   = program.types.plainOf(type)
    let record = ref program.types.records[item]
    if record.kind == .Array
    {
        return holdsShared(program, record.element, depth)
    }

    if record.kind != .Struct and record.kind != .Record or depth >= MaxDepth
    {
        return false
    }

    let layout = deref program.types.structOf(item)
    if layout.symbol != 0 and
       moduleOf(program, program.symbols[layout.symbol].unit) == RuntimeModule and
       isSharedName(program.names.get(program.symbols[layout.symbol].name))
    {
        return true
    }

    for i in layout.fieldCount
    {
        if holdsShared(program, program.types.fields[layout.firstField + i].type, depth + 1)
        {
            return true
        }
    }

    return false
}
