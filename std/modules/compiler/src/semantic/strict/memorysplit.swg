#global internal
#global namespace Semantic

using Core

// Gives a value of its own to each independent use of a variable that keeps an address: `text = first(); use(text); text = second()`
// has two views, and the end of one says nothing about the other. The writes that a same read can find keep one value.
//
// The variable of a block starts with what the blocks before it leave. Only a start that something reads joins them, so that each
// one is looked at once.

// Holds the code of a function whose variables are split, and reuses its memory.
struct MemorySplit
{
    code:      IrFunction
    origin:    Array!{u32}     // By value of this code: the one that the marks know. Nothing when no variable is split
    variables: Array!{SplitVariable}
    variable:  Array!{u32}      // By value of the first code: its place in `variables`, or `NoValue`
    parent:    Array!{u32}      // By version: another one that it is the same as, or itself. The starts of the blocks come first
    owner:     Array!{u32}      // By version: its variable
    number:    Array!{u32}      // By version that stands for itself: its value, or `NoValue`
    isRead:    Array!{bool}     // By start of a block
    last:      Array!{u32}      // By block and variable: the version that it leaves
    current:   Array!{u32}      // By variable
    waiting:   Array!{u32}
    before:    Array!{u32}     // Where the blocks before each one start in `froms`
    froms:     Array!{u32}
    reads:     Array!{SplitRead}
    known:     HashTable!{u64, u32}     // By variable and instruction: the version that a mark reads
}

// Holds a variable that is written several times. The count that goes with an address is in the next value.
struct SplitVariable
{
    value:  u32
    isPair: bool
}

// Holds what a mark reads without an instruction.
struct SplitRead
{
    at:    u32
    value: u32
}

impl MemoryChecker
{
    // Replaces the code by one where the variables are split, when one of them needs it.
    private mtd splitVariables()
    {
        const MaxStarts = 1_000_000
        let code  = unwrap .code
        let split = ref .split
        split.origin.clear()
        split.known.clear()
        .findVariables()
        let width = split.variables.count
        if width == 0 or width * code.blocks.count > MaxStarts
        {
            return
        }

        .graph.steps += code.code.count + width * code.blocks.count / 4
        .findBefore()
        .findReads()
        split.code = #copy deref code
        split.parent.clear()
        split.owner.clear()
        split.waiting.clear()
        for i in width * code.blocks.count
        {
            discard .addVersion(cast(u32, i % width))
        }

        reset(ref split.isRead, split.parent.count, false)
        split.last.resize(split.parent.count)
        split.current.resize(width)
        let base = cast(u32, code.values.count)
        var next = 0_u64
        for ref block, b in code.blocks
        {
            for i in width
            {
                split.current[i] = cast(u32, b * width + i)
            }

            for at in block.first until block.first + block.count
            {
                while next < split.reads.count and split.reads[next].at <= at
                {
                    let read    = split.reads[next]
                    let version = split.current[split.variable[read.value]]
                    split.known.add(cast(u64, read.value) << 32 | read.at, version)
                    .markRead(version)
                    next += 1
                }

                .splitInstruction(at, base)
            }

            for i in width
            {
                split.last[b * width + i] = split.current[i]
            }
        }

        .joinStarts()
        .numberVersions(base)
        .code = ref split.code
    }

    private mtd addVersion(variable: u32)->u32
    {
        let version = cast(u32, .split.parent.count)
        .split.parent.add(version)
        .split.owner.add(variable)
        return version
    }

    // Puts the version of each variable in an instruction, beside its place in a pair.
    private mtd splitInstruction(at, base: u32)
    {
        let split = ref .split
        let inst  = ref split.code.code[at]
        let isOwn = inst.op == .Branch
        visitReads(ref split.code, inst)
        {
            let value = deref operand
            if value < base and split.variable[value] != NoValue
            {
                let version = split.current[split.variable[value]]
                .markRead(version)
                deref operand = base + version * 2 + value - split.variables[split.variable[value]].value
            }
        }

        if isOwn or inst.dst == NoValue or split.variable[inst.dst] == NoValue
        {
            return
        }

        // The two parts of a pair are written one after the other.
        let index    = split.variable[inst.dst]
        let first    = split.variables[index].value
        let code     = ref .code!.code
        let other    = split.variables[index].isPair ? inst.dst == first ? first + 1 : first : NoValue
        let isSecond = other != NoValue and at != 0 and code[at - 1].dst == other and code[at - 1].op != .Branch
        let isAlone  = other != NoValue and
                       inst.dst != first and
                       (at + 1 == code.count or code[at + 1].dst != other)
        if not isSecond and not isAlone
        {
            split.current[index] = .addVersion(index)
        }
        else if isAlone and not isSecond
        {
            // A count alone goes with the same address.
            .markRead(split.current[index])
        }

        inst.dst = base + split.current[index] * 2 + inst.dst - first
    }

    // Finds the variables that keep an address and that are written several times.
    private mtd findVariables()
    {
        let code  = unwrap .code
        let types = ref .program!.types
        .split.variables.clear()
        var hasMark: bool
        for mark in .marks!.strict where mark.kind == .Place and mark.what != 0
        {
            let kind = types.storageKind(types.plainOf(mark.what))
            hasMark = hasMark or TypeTable.isPair(kind) or TypeTable.isAddress(kind)
        }

        if not hasMark
        {
            return
        }

        reset(ref .writes, code.values.count, 0_u32)
        for ref inst in code.code where inst.dst != NoValue and inst.op != .Branch
        {
            .writes[inst.dst] += 1
        }

        reset(ref .split.variable, code.values.count, NoValue)
        for mark in .marks.strict where mark.kind == .Place and mark.what != 0 and mark.first < code.values.count
        {
            let kind = types.storageKind(types.plainOf(mark.what))
            if (TypeTable.isPair(kind) or TypeTable.isAddress(kind)) and
               .writes[mark.first] > (mark.first < code.paramCount ? 0_u32 : 1) and
               .split.variable[mark.first] == NoValue
            {
                let isPair = TypeTable.isPair(kind)
                let index  = cast(u32, .split.variables.count)
                .split.variables.add({mark.first, isPair})
                .split.variable[mark.first] = index
                if isPair
                {
                    .split.variable[mark.first + 1] = index
                }
            }
        }
    }

    // Lists the blocks that go to each one.
    private mtd findBefore()
    {
        let code  = unwrap .code
        let split = ref .split
        reset(ref split.before, code.blocks.count + 2, 0_u32)
        for ref block in code.blocks
        {
            let next = successorsOf(ref code.code[block.first + block.count - 1])
            for goal in [next.first, next.second] where goal != NoValue
            {
                split.before[goal + 2] += 1
            }
        }

        for i in 2 until split.before.count
        {
            split.before[i] += split.before[i - 1]
        }

        split.froms.resize(split.before.back())
        for ref block, b in code.blocks
        {
            let next = successorsOf(ref code.code[block.first + block.count - 1])
            for goal in [next.first, next.second] where goal != NoValue
            {
                split.froms[split.before[goal + 1]] = cast(u32, b)
                split.before[goal + 1] += 1
            }
        }
    }

    // Lists what the marks read, in the order of the code.
    private mtd findReads()
    {
        let marks = unwrap .marks
        .split.reads.clear()
        for mark in marks.strict where mark.kind == .Use
        {
            .addRead(mark.first, mark.last)
        }

        for ref mark in marks.takes
        {
            .addRead(mark.source, mark.at)
            .addRead(mark.target, mark.at)
        }

        for ref mark in marks.leaves
        {
            .addRead(mark.address, mark.at)
        }

        .split.reads.sort(func(left, right) => left.at <=> right.at)
    }

    private mtd addRead(value: IrValue, at: u32)
    {
        if value != NoValue and value < .split.variable.count and .split.variable[value] != NoValue
        {
            .split.reads.add({at, value})
        }
    }

    private mtd markRead(version: u32)
    {
        if version < .split.isRead.count and not .split.isRead[version]
        {
            .split.isRead[version] = true
            .split.waiting.add(version)
        }
    }

    // Joins each start that something reads with what the blocks before leave there.
    private mtd joinStarts()
    {
        let split = ref .split
        let width = cast(u32, split.variables.count)
        while not split.waiting.isEmpty()
        {
            let version = split.waiting.popBack()
            let block   = version / width
            for i in split.before[block] until split.before[block + 1]
            {
                let found = split.last[split.froms[i] * width + version % width]
                .graph.steps += 1
                split.parent[.standsFor(found)] = .standsFor(version)
                .markRead(found)
            }
        }
    }

    private mtd standsFor(version: u32)->u32
    {
        var at = version
        while .split.parent[at] != at
        {
            .split.parent[at] = .split.parent[.split.parent[at]]
            at = .split.parent[at]
        }

        return at
    }

    // Gives its value to each version. A parameter keeps its own at the start of the function.
    private mtd numberVersions(base: u32)
    {
        let split = ref .split
        reset(ref split.number, split.parent.count, NoValue)
        split.origin.resize(base)
        for i in base
        {
            split.origin[i] = i
        }

        for ref variable, i in split.variables where variable.value < .code!.paramCount
        {
            split.number[.standsFor(cast(u32, i))] = variable.value
        }

        for i in split.code.code.count
        {
            let inst = ref split.code.code[i]
            visitReads(ref split.code, inst)
            {
                if deref operand >= base
                {
                    deref operand = .numberOf(deref operand, base)
                }
            }

            if inst.op != .Branch and inst.dst != NoValue and inst.dst >= base
            {
                inst.dst = .numberOf(inst.dst, base)
            }
        }

        for read in split.reads
        {
            discard .valueAt(read.value, read.at)
        }
    }

    private mtd numberOf(value, base: u32)->u32
    {
        let split   = ref .split
        let version = .standsFor((value - base) / 2)
        let part    = (value - base) % 2
        if split.number[version] == NoValue
        {
            let first = split.variables[split.owner[version]]
            split.number[version] = split.code.addValue(.I64)
            split.origin.add(first.value)
            if first.isPair
            {
                discard split.code.addValue(split.code.values[first.value + 1])
                split.origin.add(first.value + 1)
            }
        }

        return split.number[version] + part
    }

    // Returns the value of the code that a mark reads at an instruction.
    private mtd valueAt(value: IrValue, at: u32)->IrValue
    {
        let split = ref .split
        if split.origin.isEmpty() or value == NoValue
        {
            return value
        }

        let known = split.known.tryFind(cast(u64, value) << 32 | at)
        if known == null
        {
            return value
        }

        let base = cast(u32, split.variable.count)
        return .numberOf(base + known.value * 2 + value - split.variables[split.variable[value]].value, base)
    }

    // Returns the value that the marks know for one of the code.
    private mtd const originOf(value: IrValue)->IrValue => .split.origin.isEmpty() ? value : .split.origin[value]

    // Returns whether a value is one of the views that a variable has in turn.
    private mtd const isTurn(value: IrValue)->bool => not .split.origin.isEmpty() and .split.origin[value] != value

    // Gives to the new values what the marks say of the variables.
    private mtd copyMarks()
    {
        for i in .split.origin.count where .split.origin[i] != i
        {
            let origin = .split.origin[i]
            .typeOf[i] = .typeOf[origin]
            .nameOf[i] = .nameOf[origin]
            .pairOf[i] = .pairOf[origin] != NoValue ? cast(u32, i) - 1 : NoValue
        }
    }
}
