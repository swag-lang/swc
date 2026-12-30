#global internal

using Core, Swag

// Keeps the optimized code of a module in a file, for the functions that are the same the next time.
//
// The optimizer reads more than the function it improves: the code of those that it copies or computes, and a few facts
// about all the others that it meets. The file tells what was read for each function. A function gets its code back when
// it is the same as before, and when all this is the same too. So a function that changed is optimized again, with
// those that read its code, and with nothing else when its optimized code ends up the same.
//
// The functions, the data and the sources of a module are numbered from one end to the other, so that nearly every number
// changes with any function. Two functions are the same when their code only differs by such numbers, in a way that is
// the same for the whole module: the optimizer does nothing else with them than copying them.
#[Swag.NoCopy]
struct KeptCode
{
    path:    string = ""               // The file, or nothing
    state:   u64                       // Changes with what makes the code of the same function another one: the compiler and its options
    places:  Array!{KeptPlace}         // Where the values of the data are, by offset
    sources: Array!{KeptSource}        // Those of the module, in the order of their positions
    texts:   Array!{#type [..] const u8}     // Their content

    private
    {
        mapped: File.MappedFile
        region: File.MappedRegion
        old:    KeptModule     // Content of the file
        isRead: bool           // There is one

        module:    maybe *const IrModule
        plan:      maybe *OptimizationPlan
        workers:   u32
        sums:      Array!{u64}              // Number made from the content of each value of the data, or zero for one that nothing asked for
        rows:      Array!{u32}              // First of `places` that can hold each group of bytes
        moves:     Array!{SourceMove}       // Parts of the sources that are the same as before
        functions: Array!{KeptFunction}     // As in the file
        inputs:    Array!{Array!{u32}}      // What the functions of each group named before the optimizer
        reads:     Array!{Array!{u32}}      // Functions whose code was read to optimize each one, with a [[KeptRead]]

        // Between the numbers of the file and those of the module.
        before:    Array!{u32}
        after:     Array!{u32}
        hostAfter: Array!{u32}
        dataAfter: Array!{u32}
        same:      Array!{u8}     // One bit of [[KeptRead]] for each function that did not change

        // The new file, until it is written.
        head:    Array!{u8}
        bodies:  Array!{Array!{u8}}
        writing: Swag.TaskGroup
        redone:  Swag.AtomicValue!{u64}     // Instructions of the functions that were optimized
    }

    reused: Swag.AtomicValue!{u64}     // Functions that got their code from the file
}

// What the optimizer knew of another function, from the least to the most.
enum KeptRead: u32
{
    Face        // How it is called, and what never changes during the optimization
    Outline     // That, with its size and with what it does to its parameters once optimized
    Input       // Its code before the optimizer
    Output      // Its optimized code
}

// A value of the module data.
struct KeptPlace
{
    offset: u64
    size:   u64
}

struct KeptSource
{
    path:      u64     // Number made from its path
    text:      u64     // The same for its content
    base:      u32     // Position of its first byte
    size:      u32
    firstLine: u32     // Its lines in [[KeptModule.lines]]
    lineCount: u32
}

// Bytes of the sources that are somewhere else than before.
private struct SourceMove
{
    now:    u32
    before: u32
    size:   u32
}

private struct KeptFunction
{
    name:        u64     // Numbers made from its name,
    face:        u64     // from what a [[KeptRead]] tells,
    outline:     u64
    input:       u64
    output:      u64
    body:        PackedCode     // Its code
    copy:        PackedCode     // What [[KeptFunctions]] has of it, or nothing
    use:         ParameterUse
    firstInput:  u32     // What it names before the optimizer, in [[KeptModule.names]],
    firstOutput: u32     // then after
    firstRead:   u32     // What was read for it, in [[KeptModule.reads]]
    readEnd:     u32
    isLeft:      u32     // Its code cannot be used again
}

// The parts of the file, in their order.
private struct KeptModule
{
    functions: [..] const KeptFunction = []
    hosts:     [..] const u64          = []
    places:    [..] const KeptPlace    = []
    sources:   [..] const KeptSource   = []
    lines:     [..] const u32          = []     // One number for the content of each line
    names:     [..] const u32          = []
    reads:     [..] const u32          = []     // A function and a [[KeptRead]], in the two low bits
    bodies:    [..] const u8           = []
}

private struct KeptHead
{
    mark:   u64
    state:  u64
    sum:    u64         // Number made from everything before the bodies
    size:   u64         // Bytes of the file
    counts: [8] u64     // Items of each part
}

// What a function names, and the numbers made from its code.
private struct CodeReading
{
    now:       u64      // With the positions of this module
    before:    u64      // With those of the file
    isMovable: bool     // Every number in it can be replaced
}

// In place of the first operand of a `GlobalAddress` that stands for the start of all the data: the offsets that the function adds
// to it cannot be replaced.
const WholeData = NoValue - 1

private const KeptMark = 0x3130_4544_4F43_5753_u64
private const RowBits  = 6_u64     // Bytes of the data that share an item of `rows`, as a power of two

impl KeptCode
{
    mtd opDrop() { .writing.wait() }

    mtd const isOpen()->bool => .path.count != 0

    // Takes the text of the next source of the module.
    mtd addSource(path: string, text: [..] const u8)
        where .texts keeps text
        where ends .sources
        where ends .texts
    {
        let last = .sources.count ? .sources.back() : KeptSource{}
        let base = .sources.count ? last.base + last.size + 1 : 0
        .sources.add({path: Hash.xxHash64(cast([..] const u8, path)), base: base, size: cast(u32, text.count)})
        .texts.add(text)
    }

    // Reads the file, then compares the functions of `module`, which is ready to be optimized with `plan`.
    mtd start(module: *const IrModule, plan: *OptimizationPlan, workers: u32)
    {
        .module  = module
        .plan    = plan
        .workers = workers
        .isRead  = .read()
        let count = module.functions.count
        .indexPlaces()
        Driver.forEachIndex(.sources.count, workers, func|me|(i: u64)
        {
            me.sources[i].text = hashItems(me.texts[i])
        })

        if .isRead
        {
            .compareSources()
        }

        .functions.resize(count)
        .reads.resize(count)
        .inputs.resize((count + GroupSize - 1) / GroupSize)
        forEachGroup(count, workers, func|me|(start, end: u64)
        {
            let names = ref me.inputs[start / GroupSize]
            for i in cast(u32, start) until cast(u32, end)
            {
                let function = ref me.module!.functions[i]
                let it       = ref me.functions[i]
                it.name       = Hash.xxHash64(cast([..] const u8, function.name.toString()))
                it.face       = me.faceOf(function, i)
                it.firstInput = cast(u32, names.count)
                let reading = me.readCode(function, i, names)
                it.input  = reading.now
                it.output = reading.before
                it.isLeft = reading.isMovable ? 0_u32 : 1
            }
        })

        if .isRead
        {
            .match()
        }
    }

    // Gives their code to the functions that depend on nothing that changed, and tells which ones in `isDone`.
    //
    // The other ones can have the same code too, once those that they depend on are finished.
    mtd reuseAll(functions: *Array!{IrFunction}, isDone: *Array!{bool})
        where ends isDone
    {
        let count = .functions.count
        if not .isRead
        {
            return
        }

        // Two functions of a cycle can depend on each other, so that each one has its code until something refutes it.
        reset(isDone, count, false)
        for i in cast(u32, count) where .isSame(i, .Input) and .old.functions[.before[i]].isLeft == 0
        {
            (deref isDone)[i] = true
        }

        var isStable: bool
        while not isStable
        {
            isStable = true
            for i in .plan!.links.order where (deref isDone)[i]
            {
                let it = ref .old.functions[.before[i]]
                for read in .old.reads[it.firstRead until it.readEnd]
                {
                    let other = .after[read >> 2]
                    if other == NoValue or not .isSame(other, read & 3 == cast(u32, KeptRead.Input) ? .Input : .Face) or read & 1 != 0 and not (deref isDone)[other]
                    {
                        (deref isDone)[i] = false
                        isStable = false
                        break
                    }
                }
            }
        }

        forEachGroup(count, .workers, func|me, functions, isDone|(start, end: u64)
        {
            for i in cast(u32, start) until cast(u32, end) where (deref isDone)[i]
            {
                (deref isDone)[i] = me.reuse(ref (deref functions)[i], i)
            }
        })
    }

    // Gives function `index` its code when what it depends on ended up the same, and returns false when it must be optimized.
    //
    // Those that the queue puts before it are finished.
    mtd reuseLate(function: *IrFunction, index: u32)->bool
    {
        if not .isRead or not .isSame(index, .Input)
        {
            return false
        }

        let it = ref .old.functions[.before[index]]
        for read in .old.reads[it.firstRead until it.readEnd]
        {
            let other = .after[read >> 2]
            if other == NoValue or .same[other] >> (read & 3) & 1 == 0
            {
                return false
            }
        }

        return it.isLeft == 0 and .reuse(function, index)
    }

    // Compares the code of function `index`, that was optimized again, with the one of the file.
    //
    // `reads` holds the functions whose code was read for that.
    mtd finish(index: u32, reads: *const Array!{u32})
    {
        .reads[index].add(reads.toSlice())
        discard .redone.add(.module!.functions[index].code.count)
        let it = ref .functions[index]
        it.outline = .outlineOf(index)
        if not .isRead or .before[index] == NoValue
        {
            return
        }

        let old = ref .old.functions[.before[index]]
        if it.outline == old.outline and .isSame(index, .Face)
        {
            .same[index] |= 1_u8 << cast(u32, KeptRead.Outline)
        }

        var names: Array!{u32}
        let reading = .readOutput(index, ref names)
        if reading.before == old.output and .areSameNames(.old.names[old.firstOutput until .outputEnd(.before[index])], names.toSlice())
        {
            .same[index] |= 1_u8 << cast(u32, KeptRead.Output)
        }
    }

    // Writes the file again when enough of it changed, while the program goes on. No pass can have changed the module since the
    // last function.
    mtd save()
        where ends .bodies
    {
        // Every build optimizes the same functions again until then. Writing the file takes about as long as two of them take for
        // this share of the code.
        const Share = 64_u64
        const Least = 4096_u64     // Instructions that take no time, in a small module
        let count = .functions.count
        var size  = 0_u64
        for ref function in .module!.functions
        {
            size += function.code.count
        }

        if .isRead and .redone.load() < Math.max(size / Share, Least)
        {
            return
        }

        // Read the optimized code.
        var outputs: Array!{Array!{u32}}
        outputs.resize(.inputs.count)
        .bodies.resize(.inputs.count)
        forEachGroup(count, .workers, func|me, ref outputs|(start, end: u64)
        {
            let names = ref outputs[start / GroupSize]
            let bytes = ref me.bodies[start / GroupSize]
            for i in cast(u32, start) until cast(u32, end)
            {
                let it = ref me.functions[i]
                it.firstOutput = cast(u32, names.count)
                let reading = me.readOutput(i, names)
                it.output = reading.now
                it.use    = me.plan!.parameters.uses[i]
                it.isLeft |= reading.isMovable ? 0_u32 : 1
                it.body   = PackedCode.pack(ref me.module!.functions[i], bytes)
                if me.plan.kept.functions[i]
                {
                    it.copy = PackedCode.pack(unwrap me.plan.kept.functions[i], bytes)
                }
            }
        })

        // Find what each function depends on.
        var reads: Array!{Array!{u32}}
        reads.resize(.inputs.count)
        forEachGroup(count, .workers, func|me, ref outputs, ref reads|(start, end: u64)
        {
            let list = ref reads[start / GroupSize]
            for i in cast(u32, start) until cast(u32, end)
            {
                me.functions[i].firstRead = cast(u32, list.count)
                me.addReads(i, ref outputs, list)
                me.functions[i].readEnd = cast(u32, list.count)
            }
        })

        .write(ref outputs, ref reads)
    }
}

private impl KeptCode
{
    // Gives function `index` the code that the file has for it, or returns false.
    mtd reuse(function: *IrFunction, index: u32)->bool
    {
        let it = ref .old.functions[.before[index]]
        var copy: IrFunction
        if it.copy.code
        {
            if not .copyCode(it.copy, ref copy)
            {
                return false
            }

            copy.name       = function.name
            copy.returnType = function.returnType
            copy.paramCount = function.paramCount
        }

        if not .copyCode(it.body, function)
        {
            return false
        }

        if it.copy.code
        {
            .plan!.kept.keep(copy, index)
        }

        .plan!.parameters.uses[index] = it.use
        .same[index] |= 1_u8 << cast(u32, KeptRead.Outline) | 1_u8 << cast(u32, KeptRead.Output)
        .functions[index].outline     = it.outline
        discard .reused.add(1)
        return true
    }

    mtd const isSame(index: u32, read: KeptRead)->bool => .same[index] >> cast(u32, read) & 1 != 0
    mtd const outputEnd(index: u32)->u32 => index + 1 < .old.functions.count ? .old.functions[index + 1].firstInput : cast(u32, .old.names.count)

    mtd read()->bool
    {
        .mapped = catch File.MappedFile.open(.path, .Read) { return false }
        .region = catch .mapped.mapAll() { return false }
        let bytes = .region.bytes()
        if bytes.count < #sizeof(KeptHead)
        {
            return false
        }

        let head = cast(*const KeptHead, bytes.buffer)
        if head.mark != KeptMark or head.state != .state or head.size != bytes.count
        {
            return false
        }

        var at = #sizeof(KeptHead)

        #[Swag.Macro]
        func take!{T}(part: *[..] const T, count: u64)->bool
        {
            let size = #sizeof(T) == 1 ? count : Memory.align(count * #sizeof(T), 8)
            if count > bytes.count or size > bytes.count - at
            {
                return false
            }

            deref part = Swag.makeSlice(cast([*] const T, bytes.buffer + at), count)
            at         += size
            return true
        }

        return take(ref .old.functions, head.counts[0]) and
               take(ref .old.hosts, head.counts[1]) and
               take(ref .old.places, head.counts[2]) and
               take(ref .old.sources, head.counts[3]) and
               take(ref .old.lines, head.counts[4]) and
               take(ref .old.names, head.counts[5]) and
               take(ref .old.reads, head.counts[6]) and
               Hash.xxHash64(bytes[#sizeof(KeptHead) until at]) == head.sum and
               take(ref .old.bodies, head.counts[7])
    }

    mtd write(outputs, reads: *const Array!{Array!{u32}})
    {
        // Put the lists of the groups one after the other.
        var nameCount, readCount:   u32
        var bodySize = 0_u64
        let count    = .functions.count
        var nameStarts, readStarts: Array!{u32}
        for ref list, group in .inputs
        {
            nameStarts.add(nameCount)
            readStarts.add(readCount)
            nameCount += cast(u32, list.count + (deref outputs)[group].count)
            readCount += cast(u32, (deref reads)[group].count)
        }

        var bodyStarts: Array!{u64}
        for ref bytes in .bodies
        {
            bodyStarts.add(bodySize)
            bodySize += bytes.count
        }

        // Read the lines.
        var lines: Array!{Array!{u32}}
        lines.resize(.sources.count)
        Driver.forEachIndex(.sources.count, .workers, func|me, ref lines|(i: u64)
        {
            readLines(me.texts[i], ref lines[i])
        })

        var lineCount = 0_u32
        for ref it, i in .sources
        {
            it.firstLine = lineCount
            it.lineCount = cast(u32, lines[i].count)
            lineCount    += it.lineCount
        }

        var hosts: Array!{u64}
        for ref host in .module!.hosts
        {
            hosts.add(hashOfHost(host))
        }

        var head  = KeptHead{mark: KeptMark, state: .state, counts: [count, hosts.count, .places.count, .sources.count, lineCount, nameCount, readCount, bodySize]}
        let sizes = [#sizeof(KeptFunction), 8_u64, #sizeof(KeptPlace), #sizeof(KeptSource), 4, 4, 4, 1]
        var starts: [8] u64
        var size  = #sizeof(KeptHead)
        for i in 8
        {
            starts[i] = size
            size      += Memory.align(head.counts[i] * sizes[i], 8)
        }

        let bytes = ref .head
        discard emplace(bytes, starts[7])
        let target = bytes.storage()
        let names  = cast([*] u32, target + starts[5])
        let ends   = cast([*] u32, target + starts[6])
        forEachGroup(count, .workers, func|me, outputs, reads, ref nameStarts, ref readStarts, ref bodyStarts, names, ends|(start, end: u64)
        {
            // Each function has what it names before then after the optimizer.
            let group = start / GroupSize
            let first = ref me.inputs[group]
            let last  = ref (deref outputs)[group]
            var at    = nameStarts[group]
            for i in start until end
            {
                let it       = ref me.functions[i]
                let isLast   = i + 1 == end
                let firstEnd = isLast ? cast(u32, first.count) : me.functions[i + 1].firstInput
                let lastEnd  = isLast ? cast(u32, last.count) : me.functions[i + 1].firstOutput
                let input    = first.toSlice()[it.firstInput until firstEnd]
                let output   = last.toSlice()[it.firstOutput until lastEnd]
                it.firstInput  = at
                it.firstOutput = at + cast(u32, input.count)
                Memory.copy(cast([*] u8, names + it.firstInput), cast([*] const u8, input.buffer), input.count * 4)
                Memory.copy(cast([*] u8, names + it.firstOutput), cast([*] const u8, output.buffer), output.count * 4)
                at            = it.firstOutput + cast(u32, output.count)
                it.firstRead  += readStarts[group]
                it.readEnd    += readStarts[group]
                it.body.place += bodyStarts[group]
                it.copy.place += bodyStarts[group]
            }

            let list = ref (deref reads)[group]
            Memory.copy(cast([*] u8, ends + readStarts[group]), cast([*] const u8, list.storage()), list.count * 4)
        })

        Memory.copy(target + starts[0], cast([*] const u8, .functions.storage()), count * sizes[0])
        Memory.copy(target + starts[1], cast([*] const u8, hosts.storage()), hosts.count * sizes[1])
        Memory.copy(target + starts[2], cast([*] const u8, .places.storage()), .places.count * sizes[2])
        Memory.copy(target + starts[3], cast([*] const u8, .sources.storage()), .sources.count * sizes[3])
        for ref list, i in lines
        {
            Memory.copy(target + starts[4] + .sources[i].firstLine * 4, cast([*] const u8, list.storage()), list.count * 4)
        }

        head.sum  = Hash.xxHash64(bytes.toSlice()[#sizeof(KeptHead) until starts[7]])
        head.size = starts[7] + bodySize
        deref cast(*KeptHead, target) = head

        // Windows does not replace a file that something maps.
        .old    = {}
        .region = {}
        .mapped = {}
        .isRead = false
        .writing.spawn(func|me|()
        {
            var parts: Array!{#type [..] const u8}
            parts.add(me.head.toSlice())
            for ref list in me.bodies
            {
                parts.add(list.toSlice())
            }

            Driver.writeCachedParts(me.path, parts.toSlice())
        })
    }

    // Gives `function` code of the file, with the numbers of this module. Returns false when one is not known.
    mtd copyCode(it: *const PackedCode, function: *IrFunction)->bool
    {
        var made: IrFunction
        if not it.unpack(.old.bodies, ref made)
        {
            return false
        }

        var move = 0_u64
        for ref inst in made.code
        {
            let position = .positionNow(inst.position, ref move)
            if position == NoValue and inst.position != NoValue
            {
                return false
            }

            inst.position = position
            switch inst.op
            {
            case .Call, .FuncAddress:
                inst.a = .after[inst.a]
                if inst.a == NoValue
                {
                    return false
                }

            case .CallHost, .HostAddress:
                inst.a = .hostAfter[inst.a]
                if inst.a == NoValue
                {
                    return false
                }

            case .GlobalAddress:
                let place = findPlace(.old.places, inst.imm)
                let other = place == NoValue ? NoValue : .dataAfter[place]
                if other == NoValue
                {
                    return false
                }

                inst.imm += #wrap .places[other].offset - #wrap .old.places[place].offset

            default:
                break
            }
        }

        swap(ref function.code, ref made.code)
        swap(ref function.blocks, ref made.blocks)
        swap(ref function.slots, ref made.slots)
        swap(ref function.arguments, ref made.arguments)
        swap(ref function.values, ref made.values)
        return true
    }

    // Pairs the functions of the file with those of the module, then compares what they name.
    mtd match()
    {
        let count = .functions.count
        reset(ref .before, count, NoValue)
        reset(ref .after, .old.functions.count, NoValue)
        reset(ref .same, count, 0)

        // The same function first, then those that still have their name.
        for step in 2
        {
            var known: HashTable!{u64, u32}
            var next:  Array!{u32}
            reset(ref next, .old.functions.count, NoValue)
            known.reserve(.old.functions.count)
            for i in reversed(.old.functions.count) where .after[i] == NoValue
            {
                let it    = ref .old.functions[i]
                let key   = step == 0 ? mixHash(it.name, it.input) : it.name
                let entry = known.tryFind(key)
                if entry
                {
                    next[i]     = entry.value
                    entry.value = cast(u32, i)
                }
                else
                {
                    known.add(key, cast(u32, i))
                }
            }

            for i in cast(u32, count) where .before[i] == NoValue
            {
                let it    = ref .functions[i]
                let entry = known.tryFind(step == 0 ? mixHash(it.name, it.output) : it.name)
                if entry and entry.value != NoValue
                {
                    .before[i]          = entry.value
                    .after[entry.value] = i
                    entry.value         = next[entry.value]
                }
            }
        }

        var hosts: HashTable!{u64, u32}
        for ref host, i in .module!.hosts
        {
            let key = hashOfHost(host)
            if not hosts.tryFind(key)
            {
                hosts.add(key, cast(u32, i))
            }
        }

        for key in .old.hosts
        {
            let entry = hosts.tryFind(key)
            .hostAfter.add(entry ? entry.value : NoValue)
        }

        // The first function that names a value of the data tells where it is now.
        var dataBefore: Array!{u32}
        reset(ref dataBefore, .places.count, NoValue)
        reset(ref .dataAfter, .old.places.count, NoValue)
        for i in cast(u32, count) where .before[i] != NoValue
        {
            let it  = ref .functions[i]
            let old = ref .old.functions[.before[i]]
            if it.face == old.face
            {
                .same[i] |= 1_u8 << cast(u32, KeptRead.Face)
            }

            if it.output != old.input or it.face != old.face or it.isLeft
            {
                continue
            }

            let names  = .inputOf(i)
            let known  = .old.names[old.firstInput until old.firstOutput]
            var isSame = names.count == known.count
            for name, k in names where isSame
            {
                let index = name & NameMask
                let other = known[k] & NameMask
                switch name >> NameBits
                {
                case 0:
                    isSame = .after[other] == index

                case 1:
                    isSame = .hostAfter[other] == index

                default:
                    if .dataAfter[other] == NoValue and dataBefore[index] == NoValue
                    {
                        .dataAfter[other] = index
                        dataBefore[index] = other
                    }

                    isSame = .dataAfter[other] == index
                }
            }

            if isSame
            {
                .same[i] |= 1_u8 << cast(u32, KeptRead.Input)
            }
        }
    }

    mtd const inputOf(index: u32)->[..] const u32
    {
        let list = ref .inputs[index / GroupSize]
        let end  = index % GroupSize == GroupSize - 1 or index + 1 == .functions.count ? cast(u32, list.count) : .functions[index + 1].firstInput
        return list.toSlice()[.functions[index].firstInput until end]
    }

    mtd const areSameNames(before, now: [..] const u32)->bool
    {
        if before.count != now.count
        {
            return false
        }

        for name, i in now
        {
            let kind  = name >> NameBits
            let other = before[i] & NameMask
            let found = kind == 0 ? .after[other] : kind == 1 ? .hostAfter[other] : .dataAfter[other]
            if before[i] >> NameBits != kind or found != name & NameMask
            {
                return false
            }
        }

        return true
    }

    // Finds the bytes of the sources that did not change.
    mtd compareSources()
    {
        var known: HashTable!{u64, u32}
        for ref it, i in .old.sources
        {
            if not known.tryFind(it.path)
            {
                known.add(it.path, cast(u32, i))
            }
        }

        for ref it, i in .sources
        {
            let entry = known.tryFind(it.path)
            if not entry
            {
                continue
            }

            let old = ref .old.sources[entry.value]
            if old.text == it.text and old.size == it.size
            {
                .moves.add({it.base, old.base, it.size + 1})
                continue
            }

            // Keep the lines before the first change, and those after the last one.
            var lines:  Array!{u32}
            var starts: Array!{u32}
            readLines(.texts[i], ref lines, ref starts)
            starts.add(it.size)
            let before = .old.lines[old.firstLine until old.firstLine + old.lineCount]
            let least  = Math.min(before.count, lines.count)
            var first  = 0_u64
            while first < least and before[first] == lines[first]
            {
                first += 1
            }

            var last = 0_u64
            while last < least - first and before[before.count - 1 - last] == lines[lines.count - 1 - last]
            {
                last += 1
            }

            .moves.add({it.base, old.base, starts[first]})
            let size = it.size - starts[lines.count - last]
            .moves.add({it.base + it.size - size, old.base + old.size - size, size + 1})
        }
    }

    // Gives a number to each line of a text.
    func readLines(text: [..] const u8, lines: *Array!{u32}, starts: maybe *Array!{u32} = null)
    {
        var start = 0_u64
        while start < text.count
        {
            var end = start
            while end < text.count and text[end] != '\n'
            {
                end += 1
            }

            end = Math.min(end + 1, text.count)
            lines.add(cast(u32, Hash.xxHash64(text[start until end]) & 0xFFFF_FFFF))
            if starts
            {
                starts.add(cast(u32, start))
            }

            start = end
        }
    }

    // Returns the position in the sources of the file, or `NoValue` for one that has none. `last` is the move that was used last.
    mtd const positionBefore(position: u32, last: *u64)->u32
    {
        // The sources of the compiler always have the same place when the program reads the same ones.
        if position >= Semantic.LibraryBase or position == 0
        {
            return position
        }

        if deref last < .moves.count and position - #wrap .moves[deref last].now < .moves[deref last].size
        {
            return position - #wrap .moves[deref last].now + #wrap .moves[deref last].before
        }

        var first = 0_u64
        var end   = .moves.count
        while first < end
        {
            let middle = (first + end) / 2
            if .moves[middle].now <= position
            {
                first = middle + 1
            }
            else
            {
                end = middle
            }
        }

        // An empty part can start where another one does.
        while first != 0
        {
            first -= 1
            let move = .moves[first]
            if position - move.now < move.size
            {
                deref last = first
                return position - move.now + move.before
            }

            if move.size != 0
            {
                break
            }
        }

        return NoValue
    }

    // Returns the position in the sources of this module.
    mtd const positionNow(position: u32, last: *u64)->u32
    {
        // The sources of the compiler always have the same place when the program reads the same ones.
        if position >= Semantic.LibraryBase or position == 0
        {
            return position
        }

        if deref last < .moves.count and position - #wrap .moves[deref last].before < .moves[deref last].size
        {
            return position - #wrap .moves[deref last].before + #wrap .moves[deref last].now
        }

        for move, i in .moves where position - #wrap move.before < move.size
        {
            deref last = i
            return position - #wrap move.before + #wrap move.now
        }

        return NoValue
    }

    mtd indexPlaces()
    {
        reset(ref .sums, .places.count, 0)
        .rows.resize((.module!.data.count >> RowBits) + 1)
        var at = 0_u32
        for i in .rows.count
        {
            // The last one that starts at or before the first byte.
            while at + 1 < .places.count and .places[at + 1].offset <= i << RowBits
            {
                at += 1
            }

            .rows[i] = at
        }
    }

    mtd const placeOf(offset: u64)->u32
    {
        if offset >> RowBits >= .rows.count or .places.isEmpty()
        {
            return NoValue
        }

        var at = .rows[offset >> RowBits]
        while at + 1 < .places.count and .places[at + 1].offset <= offset
        {
            at += 1
        }

        let place = .places[at]
        return offset - #wrap place.offset < place.size ? at : NoValue
    }

    // Returns the value that holds a byte, or the one after its last. The next value wins.
    internal func findPlace(places: [..] const KeptPlace, offset: u64)->u32
    {
        var first = 0_u64
        var end   = places.count
        while first < end
        {
            let middle = (first + end) / 2
            if places[middle].offset <= offset
            {
                first = middle + 1
            }
            else
            {
                end = middle
            }
        }

        return first != 0 and offset - places[first - 1].offset < places[first - 1].size ? cast(u32, first - 1) : NoValue
    }

    mtd contentOf(place: u32)->u64
    {
        if .sums[place] == 0
        {
            let it = .places[place]
            .sums[place] = Hash.xxHash64(.module!.data.toSlice()[it.offset until it.offset + it.size - 1]) | 1
        }

        return .sums[place]
    }

    // Reads what a function names, and makes a number from everything else.
    mtd readCode(function: *const IrFunction, index: u32, names: *Array!{u32})->CodeReading
    {
        let links     = ref .plan!.links
        let cycle     = links.cycleOf[index]
        var isMovable = true
        var hash      = mixHash(function.code.count | function.values.count << 32, function.blocks.count | function.arguments.count << 32)
        hash = mixHash(hash, hashItems(function.values.toSlice()))
        hash = mixHash(hash, hashItems(function.blocks.toSlice()))
        hash = mixHash(hash, hashItems(function.arguments.toSlice()))
        for ref slot in function.slots
        {
            hash = mixHash(hash, cast(u64, slot.size) | cast(u64, slot.align) << 32)
        }

        // A closure read through a constant can become a call after inlining.
        for target in .plan.addresses.targetsOf(index)
        {
            let place = .placeOf(target.offset)
            if place == NoValue
            {
                isMovable = false
                continue
            }

            names.add(place | 2_u32 << NameBits)
            names.add(target.index)
            hash = mixHash(hash, target.offset - .places[place].offset)
            hash = mixHash(hash, links.cycleOf[target.index] == cycle ? 1 : 0)
        }

        var now, before = hash
        var last        = 0_u64
        for ref inst in function.code
        {
            var a   = inst.a
            var imm = inst.imm
            switch inst.op
            {
            case .Call, .FuncAddress:
                names.add(a)
                a = links.cycleOf[a] == cycle ? 1_u32 : 0

            case .CallHost, .HostAddress:
                names.add(a | 1_u32 << NameBits)
                a = 0

            case .GlobalAddress:
                let place = .placeOf(imm)
                if place == NoValue or a == WholeData
                {
                    isMovable = false
                    break
                }

                names.add(place | 2_u32 << NameBits)
                imm -= .places[place].offset
                if inst.detail
                {
                    hash = mixHash(hash, .contentOf(place))
                }

                if inst.detail == 2
                {
                    // The optimizer can follow these addresses.
                    let from = .places[place]
                    for ref it in .plan.addresses.within(from.offset, from.size)
                    {
                        hash = mixHash(hash,
                                       (it.offset - from.offset) |
                                       cast(u64, it.parts) << 32 |
                                       cast(u64, it.isFunction ? 1_u32 : 0) << 40)
                        let target = it.isFunction ? NoValue : .placeOf(it.target)
                        if target == NoValue
                        {
                            // It is not read.
                            continue
                        }

                        names.add(target | 2_u32 << NameBits)
                        hash = mixHash(hash, it.target - .places[target].offset)
                        hash = it.leadsToFix ? mixHash(hash, .contentOf(target)) : hash
                    }
                }

            default:
                break
            }

            hash = mixHash(hash, cast(u64, inst.op) | cast(u64, inst.type) << 8 | cast(u64, inst.dst) << 32)
            hash = mixHash(hash, cast(u64, a) | cast(u64, inst.b) << 32)
            hash = mixHash(hash, imm ^ cast(u64, inst.detail) << 32)
            now  = mixHash(now, inst.position)
            if .isRead
            {
                let position = .positionBefore(inst.position, ref last)
                before = mixHash(before, position == NoValue and inst.position != NoValue ? Swag.U64.Max : position)
            }
        }

        return {mixHash(hash, now), mixHash(hash, before), isMovable}
    }

    // Does it for an optimized function, with what the evaluator keeps of it.
    mtd readOutput(index: u32, names: *Array!{u32})->CodeReading
    {
        var result = .readCode(ref .module!.functions[index], index, names)
        let copy   = .plan!.kept.functions[index]
        if copy
        {
            let other = .readCode(copy, index, names)

            // Often the same code: these numbers must not cancel each other.
            result.now    = mixHash(mixHash(result.now, 1), other.now)
            result.before = mixHash(mixHash(result.before, 1), other.before)
        }

        return result
    }

    mtd const faceOf(function: *const IrFunction, index: u32)->u64
    {
        let calls = ref .plan!.calls
        let links = ref .plan.links
        var flags = 0_u64
        let facts: [..] const bool = [
            function.isKept, function.isInlined, function.isOpening, function.findsContext,
            function.isLocal, function.hasNewResult, function.isWindows, function.readsDigits, function.isStrictFloat,
            calls.isRecursive[index], calls.callsItself[index], calls.hasOneCall(index), calls.callsOf(index).count != 0]
        for flag in facts
        {
            flags = flags << 1 | cast(u64, flag ? 1_u32 : 0)
        }

        var hash = mixHash(flags, cast(u64, function.returnType) | cast(u64, function.paramCount) << 32)
        hash = mixHash(hash, cast(u64, function.words[0]) | cast(u64, function.words[1]) << 8)
        hash = mixHash(hash, links.cycles[links.cycleOf[index] + 1] - links.cycles[links.cycleOf[index]] > 1 ? 1 : 0)
        return mixHash(hash, hashItems(rangeOf(ref function.values, 0, function.paramCount)))
    }

    mtd const outlineOf(index: u32)->u64
    {
        let use  = .plan!.parameters.uses[index]
        var hash = mixHash(.functions[index].face, use.kept)
        hash = mixHash(hash, use.read)
        hash = mixHash(hash, use.written)
        return mixHash(hash, outlineOfSize(ref .module!.functions[index], .plan.calls.hasOneCall(index), .plan.calls.hasTwoCalls(index)))
    }

    // Lists what the optimizer read for a function.
    mtd addReads(index: u32, outputs: *const Array!{Array!{u32}}, list: *Array!{u32})
    {
        let plan  = unwrap .plan
        let links = ref plan.links
        let cycle = links.cycleOf[index]
        let first = list.count

        // A function that got its code back depends on the same ones.
        if .isRead and .reads[index].isEmpty() and .isSame(index, .Input) and .isSame(index, .Output)
        {
            let old = ref .old.functions[.before[index]]
            for read in .old.reads[old.firstRead until old.readEnd]
            {
                if .after[read >> 2] != NoValue
                {
                    list.add(.after[read >> 2] << 2 | read & 3)
                }
            }

            // Another pass can have made it again for the same result.
            if list.count - first == old.readEnd - old.firstRead
            {
                return
            }

            list.resize(first)
        }

        #[Swag.Macro]
        func meet(names: [..] const u32, isOwn: bool)
        {
            for name in names where name >> NameBits == 0
            {
                // The code of the same cycle can be read at any time, except the one that comes first.
                let isFinal = links.cycleOf[name] != cycle or isOwn and not plan.calls.isRecursive[name] and not .module!.functions[name].isKept
                list.add(name << 2 | cast(u32, isFinal ? KeptRead.Outline : .Face))
            }
        }

        meet(.inputOf(index), true)
        for read in .reads[index]
        {
            let other = read >> 2
            list.add(read)
            if read & 3 == cast(u32, KeptRead.Input)
            {
                meet(.inputOf(other), false)
            }
            else
            {
                let names = ref (deref outputs)[other / GroupSize]
                let end   = other % GroupSize == GroupSize - 1 or other + 1 == .functions.count ? cast(u32, names.count) : .functions[other + 1].firstOutput
                meet(names.toSlice()[.functions[other].firstOutput until end], false)
            }
        }

        Slice.sort(list.toSlice()[first until list.count])
        var end = first
        for i in first until list.count where i == first or (deref list)[i] != (deref list)[i - 1]
        {
            (deref list)[end] = (deref list)[i]
            end += 1
        }

        list.resize(end)
    }

    func hashOfHost(host: *const IrHostFunction)->u64
    {
        var hash = mixHash(Hash.xxHash64(cast([..] const u8, host.name.toString())), Hash.xxHash64(cast([..] const u8, host.library.toString())))
        hash = mixHash(hash, Hash.xxHash64(cast([..] const u8, host.archive.toString())))
        hash = mixHash(hash, hashItems(host.params.toSlice()))
        hash = mixHash(hash, cast(u64, host.returnType) | cast(u64, host.words[0]) << 8 | cast(u64, host.words[1]) << 16)
        return mixHash(hash, (host.isShared ? 1_u64 : 0) | (host.isIndirect ? 2_u64 : 0) | (host.isWindows ? 4_u64 : 0))
    }
}

private const NameBits = 30_u32     // Bits of an index in a list of names; the others tell what it is
private const NameMask = (1_u32 << NameBits) - 1
