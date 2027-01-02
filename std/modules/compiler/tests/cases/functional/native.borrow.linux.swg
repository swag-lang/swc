#global if #os == Swag.TargetOs.Linux
#global private
#global #[Swag.StrictSafety]

using Core

const Writes = """

    var data: [64] u8
    #[Swag.NoInline]
    func fill(value: u8)
    {
        for i in data.count { data[i] = value }
        Swag.memset(ref data[32], 0, 32)
    }
    #main
    {
        fill(7)
        Swag.print(data[0], data[32])
    }

    """

func requireCallCount(module: *const IrModule, name: string, expected: u32)
{
    var calls: u32
    for ref code in module.functions where code.name == name
    {
        for inst in code.code where inst.op == .Call
        {
            calls += 1
        }
    }

    Swag.require(calls == expected, Format.toString("% calls to other functions from %, expected %", calls, name, expected).toString())
}

func requireCall(module: *const IrModule, name: string, expected: bool)
{
    for ref code in module.functions where code.name == name
    {
        for inst in code.code where inst.op == .Call
        {
            Swag.require(expected)
            return
        }

        Swag.require(not expected)
        return
    }

    Swag.require(false, name)
}

// A write to a global can only conflict with a value that some call holds. An object file does not see all its callers.
#test
{
    for alone in [true, false]
    {
        let parsed  = ParsedSources.from([Writes])
        var lowered = lowerSources(parsed.sources.toSlice(), {isFile: true, safety: {borrows: true}})
        Swag.require(lowered.errorCount == 0)
        var options: ProgramOptions
        if not alone
        {
            options.native.output = .Object
            options.exports       = [FunctionExport{"fill"}]
        }

        let program = expect finishProgram(ref lowered, parsed.sources.toSlice(), options)
        requireCall(ref lowered.module, "fill", not alone)
        if alone
        {
            let process   = runCompiled(ref program)
            Swag.require(process.exitCode() == 0 and process.standardOutput() == "70")
        }
    }
}

func requireConflict(source: string)
{
    let parsed  = ParsedSources.from([source])
    let program = expect compileProgram(parsed.sources.toSlice(), {lowering: {safety: {borrows: true}}})
    Swag.require(program.errorCount == 0)
    let process   = runCompiled(ref program)
    Swag.require(process.exitCode() != 0)
    let message = process.standardError()
    requirePart(message, "conflicts with the 16 bytes borrowed")
}

// Requires that `update` needs no check to write apart from what it borrows, and what the program prints.
func requireApart(source, expected: string, loc = #callerlocation)
{
    let parsed  = ParsedSources.from([source])
    var lowered = lowerSources(parsed.sources.toSlice(), {isFile: true, safety: {borrows: true}})
    Swag.require(lowered.errorCount == 0, "", loc)
    let program = expect finishProgram(ref lowered, parsed.sources.toSlice(), {})
    requireCall(ref lowered.module, "update", false)
    let process = runCompiled(ref program)
    Swag.require(process.exitCode() == 0 and process.standardOutput() == expected, process.standardOutput(), loc)
}

// The write is in a different function from the one that holds the value.
#test
{
    const Source = """

        struct Item { first, second: u64 }
        var item = Item{11, 12}
        #[Swag.NoInline]
        func change() { item.first = 19 }
        #[Swag.NoInline]
        func read(value: Item)->u64
        {
            change()
            return value.first
        }
        #main { Swag.print(read(item)) }

        """
    requireConflict(Source)
}

// The second argument can only change the first when its address also left the caller.
#test
{
    const Source   = """

        struct Item { first, second: u64 }
        #[Swag.NoInline]
        func read(value: Item, target: *Item)->u64
        {
            target.first = 19
            return value.first
        }

        """
    const Apart    = """

        #main
        {
            var item  = Item{11, 12}
            var other = Item{21, 22}
            Swag.print(read(item, ref other), other.first)
        }

        """
    const Together = """

        #main
        {
            var item = Item{11, 12}
            let address = cast(u64, ref item)
            Swag.print(read(item, cast(*Item, address)))
        }

        """
    for separate in [true, false]
    {
        let parsed  = ParsedSources.from([Source, separate ? Apart : Together])
        var lowered = lowerSources(parsed.sources.toSlice(), {isFile: true, safety: {borrows: true}})
        Swag.require(lowered.errorCount == 0)
        let program = expect finishProgram(ref lowered, parsed.sources.toSlice(), {})
        requireCall(ref lowered.module, "read", not separate)
        let process   = runCompiled(ref program)
        if separate
        {
            Swag.require(process.exitCode() == 0 and process.standardOutput() == "1119")
        }
        else
        {
            Swag.require(process.exitCode() != 0)
            let message = process.standardError()
            requirePart(message, "conflicts with the 16 bytes borrowed")
        }
    }
}

// An element of a constant array and a write into a variable stay apart only within their bounds.
#test
{
    const Source = """

        struct Item { first, second: u64 }
        const data: [2] Item = [{11, 12}, {21, 22}]
        var output: [2] u64
        #[Swag.NoInline]
        func read(value: Item, index: u64)->u64
        {
            output[index] = value.first
            return value.second
        }
        #main
        {
            for i in 2_u64 { Swag.print(read(data[i], i), output[i]) }
        }

        """
    let parsed = ParsedSources.from([Source])
    for checked in [true, false]
    {
        var lowered = lowerSources(parsed.sources.toSlice(), {isFile: true, safety: {borrows: true, bounds: checked}})
        Swag.require(lowered.errorCount == 0)
        let program = expect finishProgram(ref lowered, parsed.sources.toSlice(), {})
        requireCall(ref lowered.module, "read", not checked)
        let process   = runCompiled(ref program)
        Swag.require(process.exitCode() == 0 and process.standardOutput() == "12112221")
    }
}

// Taking away the const qualifier does not make an overlapping write safe.
#test
{
    const Source = """

        struct Item { first, second: u64 }
        const data: [2] Item = [{11, 12}, {21, 22}]
        #[Swag.NoInline]
        func read(value: Item, index: u64)->u64
        {
            let target = cast #unconst (*Item, ref data[index])
            target.first = 19
            return value.first
        }
        #main
        {
            for i in 2_u64 { Swag.print(read(data[i], i)) }
        }

        """
    requireConflict(Source)
}

// Each intrinsic checks its range once. An ordinary write after them still checks its own address.
#test
{
    const Source = """

        #[Swag.NoInline]
        func update(first, second: *u64)
        {
            Swag.memcpy(first, second, 8)
            Swag.memset(second, 0, 8)
            deref first = 5
        }

        #main
        {
            var a, b: u64
            update(ref a, ref b)
        }

        """
    let parsed  = ParsedSources.from([Source])
    var lowered = lowerSources(parsed.sources.toSlice(), {isFile: true, safety: {borrows: true}})
    Swag.require(lowered.errorCount == 0)
    discard expect finishProgram(ref lowered, parsed.sources.toSlice(), {native: {output: .Object}, exports: [FunctionExport{"update"}]})
    requireCallCount(ref lowered.module, "update", 3)
}

// Both value arguments come from the same stack slot. The pointer can write between them,
// but a write reaching even the first byte of the last field must still fail.
#test
{
    const Source = """

        struct Item { a, b: u64 }
        struct Row { first: Item, count: u64, last: Item }
        #[Swag.NoInline]
        func update(first: Item, target: *u64, last: Item)->u64
        {
            deref target = 31
            return first.a + last.b
        }
        #main
        {
            var row = Row{first: {11, 12}, last: {13, 14}}
            Swag.print(update(row.first, %, row.last), row.count)
        }

        """
    let apart   = Format.toString(Source, "ref row.count")
    requireApart(apart.toString(), "2531")
    for address in ["ref row.first.b", "ref row.last.a", "cast(*u64, cast(u64, ref row.count) + 1)"]
    {
        let overlap = Format.toString(Source, address)
        requireConflict(overlap.toString())
    }
}

// A fixed copy or clear must account for its entire range. The last byte
// can reach a borrowed field even when the first one is free.
#test
{
    const Source = """

        struct Item { a, b: u64 }
        struct Row { first: Item, middle: Item, last: Item }
        var source = Item{7, 9}
        #[Swag.NoInline]
        func update(first: Item, target: *Item, last: Item)->u64
        {
            %
            return first.a + last.b
        }
        #main
        {
            var row = Row{first: {11, 12}, middle: {1, 2}, last: {13, 14}}
            Swag.print(update(row.first, %, row.last), row.middle.b)
        }

        """
    for operation, i in ["Swag.memcpy(target, ref source, 16)", "Swag.memset(target, 0, 16)"]
    {
        let apart   = Format.toString(Source, operation, "ref row.middle")
        requireApart(apart.toString(), i == 0 ? "259" : "250")
        for address in ["ref row.first", "cast(*Item, cast(u64, ref row.middle) + 1)"]
        {
            let overlap = Format.toString(Source, operation, address)
            requireConflict(overlap.toString())
        }
    }
}

// Successive calls can write the same private slot between borrows.
// A write during either borrow must still respect that borrow's bytes.
#test
{
    const Source = """

        struct Item { a, b: u64 }
        struct Row { first: Item, count: u64, last: Item }
        #[Swag.NoInline]
        func set(target: *u64) { deref target = 19 }
        #[Swag.NoInline]
        func update(value: Item, target: *u64)->u64
        {
            deref target = 7
            return value.a
        }
        #main
        {
            var row = Row{first: {11, 12}, last: {31, 32}}
            set(ref row.first.a)
            let one = update(row.last, %)
            let two = update(row.first, %)
            Swag.print(one, two, row.count)
        }

        """
    let apart   = Format.toString(Source, "ref row.count", "ref row.count")
    requireApart(apart.toString(), "31197")
    requireConflict(Format.toString(Source, "ref row.last.b", "ref row.count").toString())
    requireConflict(Format.toString(Source, "ref row.count", "ref row.first.b").toString())
}

// The temporary's two writes need no protection after the read is proved harmless.
// A direct writer leaves it private, but a function that saves its address must keep both checks.
#test
{
    const Source  = """

        struct Item { first, second: u64 }
        var saved: u64
        #[Swag.NoInline]
        func save(item: *Item) { saved = cast(u64, item) }
        #[Swag.NoInline]
        func set(item: *Item) { item.first = 19 }
        #[Swag.NoInline]
        func read(value: Item)->u64 => value.first + value.second

        """
    const Local   = """

        func sum(i: u64)->u64 => read(Item{i, 5})

        """
    const Written = """

        func sum(i: u64)->u64
        {
            var item = Item{i, 5}
            set(ref item)
            return read(item)
        }

        """
    const Saved   = """

        func sum(i: u64)->u64
        {
            var item = Item{i, 5}
            save(ref item)
            return read(item)
        }

        """
    const Main    = "#main { Swag.print(sum(7)) }"
    const Expected: [3] u32 = [1, 2, 4]
    for body, i in [Local, Written, Saved]
    {
        let parsed  = ParsedSources.from([Source, body, Main])
        let lowered = lowerSources(parsed.sources.toSlice(), {isFile: true, safety: {borrows: true}})
        Swag.require(lowered.errorCount == 0)
        requireCallCount(ref lowered.module, "sum", Expected[i])
    }
}

// Later slots of a busy caller benefit from the same privacy proof as the first.
// Keep the two initialization checks only on the one whose address escapes.
#test
{
    var source = String.from("""

        struct Item { first, second: u64 }
        var saved: u64
        #[Swag.NoInline]
        func save(item: *Item) { saved = cast(u64, item) }
        #[Swag.NoInline]
        func set(item: *Item) { item.first = 19 }
        #[Swag.NoInline]
        func read(value: Item)->u64 => value.first + value.second
        func sum(i: u64)->u64
        {
            var total = 0_u64

        """)
    const Items = 16_u32
    for i in Items
    {
        source.appendFormat("var v% = Item{i, 5}\nset(ref v%)\n", i, i)
        if i == Items - 2
        {
            source.appendFormat("save(ref v%)\n", i)
        }

        source.appendFormat("total += read(v%)\n", i)
    }

    source.append("return total\n}\n#main { Swag.print(sum(7)) }")
    let parsed  = ParsedSources.from([source.toString()])
    let lowered = lowerSources(parsed.sources.toSlice(), {isFile: true, safety: {borrows: true}})
    Swag.require(lowered.errorCount == 0)
    requireCallCount(ref lowered.module, "sum", 2 * Items + 3)
}

// Both indices must be checked to keep the write inside the private slot.
// Even then a clear past the last element still needs the range check.
#test
{
    const Source = """

        struct Item { a, b: u64 }
        #[Swag.NoInline]
        func read(value: Item)->u64 => value.a + value.b
        func sum(i: u64)->u64
        {
            var items: [2][4] Item
            items[i >> 2][i & 3].a = i
            items[i >> 2][i & 3].b = 5
            Swag.memset(ref items[i >> 2][i & 3], 0, 17)
            return read(items[i >> 2][i & 3])
        }
        #main { Swag.print(sum(1)) }

        """
    let parsed = ParsedSources.from([Source])
    for checked in [true, false]
    {
        let lowered = lowerSources(parsed.sources.toSlice(), {isFile: true, safety: {borrows: true, bounds: checked}})
        Swag.require(lowered.errorCount == 0)
        requireCallCount(ref lowered.module, "sum", (checked ? 2 : 4))
    }
}

// A writer can receive an unrelated destination while it reads an indexed
// element. A pointer to a fixed element of the same array may alias it.
#test
{
    const Source = """

        struct Item { a, b: u64 }
        #[Swag.NoInline]
        func read(value: Item, dest: *Item)->u64
        {
            dest.b = value.b
            return value.a + value.b
        }
        #[Swag.NoInline]
        func set(item: *Item, i: u64)
        {
            item.a = i
            item.b = 5
        }
        func sum(i: u64, dest: *Item)->u64
        {
            var items: [4] Item
            %
            return read(items[i], %) + dest.a
        }
        #main
        {
            var output: Item
            Swag.print(sum(3, ref output))
        }

        """
    for setup, i in ["items[i].a = i\nitems[i].b = 5", "set(ref items[i], i)"]
    {
        let source = Format.toString(Source, setup, "dest")
        for checked in [true, false]
        {
            let parsed = ParsedSources.from([source.toString()])
            let lowered = lowerSources(parsed.sources.toSlice(), {isFile: true, safety: {borrows: true, bounds: checked}})
            Swag.require(lowered.errorCount == 0)
            requireCallCount(ref lowered.module, "sum", checked ? 1 + cast(u32, i) : 6 - cast(u32, i))
        }

        requireConflict(Format.toString(Source, setup, "ref items[3]").toString())
    }
}

// Both writes into the local array are private. An export, a callback
// or a third call can still use the same writer on a borrowed value.
#test
{
    const Source = """

        struct Item { a, b: u64 }
        var held = Item{7, 9}
        var other: Item
        #[Swag.NoInline]
        func putItem(target: *Item) { target.a = 19 }
        #[Swag.NoInline]
        func run(value: Item, dest: *Item)->u64
        {
            var items: [4] Item
            putItem(ref items[1])
            putItem(ref items[2])
            %
            return value.a + dest.a + items[1].a + items[2].a
        }
        #main { Swag.print(run(held, ref %)) }

        """
    let source = Format.toString(Source, "dest.a = 1", "other")
    let parsed = ParsedSources.from([source.toString()])
    for alone in [true, false]
    {
        var lowered = lowerSources(parsed.sources.toSlice(), {isFile: true, safety: {borrows: true}})
        Swag.require(lowered.errorCount == 0)
        var options: ProgramOptions
        if not alone
        {
            options.native.output = .Object
            options.exports       = [FunctionExport{"putItem"}]
        }

        let program = expect finishProgram(ref lowered, parsed.sources.toSlice(), options)
        requireCall(ref lowered.module, "putItem", not alone)
        if alone
        {
            let process   = runCompiled(ref program)
            Swag.require(process.exitCode() == 0 and process.standardOutput() == "46")
        }
    }

    for action in ["putItem(dest)", "let callback = ref putItem\ncallback(dest)"]
    {
        requireConflict(Format.toString(Source, action, "held").toString())
    }
}

// A runtime allocator can omit its direct registry call when the program
// cannot hold a value. A call that also fills a cache still has a result.
#test
{
    const Source = """

        #main
        {
            var word, cache: u64
            let location = #curlocation
            Swag.__valueBorrowWrite(ref word, 8, ref location%)
            Swag.print(cache != 0)
        }

        """
    const Borrow = 14_u32
    for cached in [false, true]
    {
        let source = Format.toString(Source, cached ? ", ref cache" : "")
        let file   = SourceFile.fromText("runtime.swg", source.toString())
        var syntax: SyntaxUnit
        syntax.parse(ref file, {allowReserved: true})
        Swag.require(not syntax.diagnostics.hasErrors())
        let program = expect compileProgram([LoweringSource{ref file, ref syntax}], {lowering: {safety: {borrows: true}}, countsChecks: true})
        Swag.require(program.errorCount == 0)
        Swag.require(program.checks.counts[Borrow] == (cached ? 1 : 0), program.checks.describe().toString())
        let process   = runCompiled(ref program)
        Swag.require(process.exitCode() == 0 and process.standardOutput() == (cached ? "true" : "false"), process.standardOutput())
    }
}

// Builds `sources` and returns the number of values that its code tells the runtime a call holds. `expected` is what the
// program prints, or is empty when a write has to stop it.
func heldValues(sources: [..] const string, expected: string, isDebugged = false, loc = #callerlocation)->u32
{
    let parsed  = ParsedSources.from(sources)
    var lowered = lowerSources(parsed.sources.toSlice(), {isFile: true, safety: {borrows: true}, showsVariables: isDebugged})
    Swag.require(lowered.errorCount == 0, "", loc)
    let program = expect finishProgram(ref lowered, parsed.sources.toSlice(), {hasDebugInfo: isDebugged})
    let process = runCompiled(ref program)
    if expected.count == 0
    {
        Swag.require(process.exitCode() != 0, "the write did not stop the program", loc)
        requirePart(process.standardError(), "conflicts with the")
    }
    else
    {
        Swag.require(process.exitCode() == 0 and process.standardOutput() == expected, process.standardOutput(), loc)
    }

    var held      = 0_u32
    let functions = lowered.module.functions.toSlice()
    for ref code in functions where code.name != "Swag.__openBorrow"
    {
        for ref inst in code.code where inst.op == .Call
        {
            let name = functions[inst.a].name
            held += name == "Swag.__openBorrow" or name == "Swag.__valueBorrowEnter" ? 1 : 0
        }
    }

    return held
}

// Each function reads its parameter after the write of the last one, so only what can write there matters.
const Chain = """

    struct Item { first, second: u64 }
    var item = Item{7, 5}
    var log:   [8] u64
    var saved: u64
    #[Swag.NoInline]
    func last(value: Item)->u64
    {
        change()
        return value.second
    }
    #[Swag.NoInline]
    func fifth(value: Item)->u64 => last(value) + value.first
    #[Swag.NoInline]
    func fourth(value: Item)->u64 => fifth(value) + value.first
    #[Swag.NoInline]
    func third(value: Item)->u64 => fourth(value) + value.first
    #[Swag.NoInline]
    func second(value: Item)->u64 => third(value) + value.first
    #[Swag.NoInline]
    func start(value: Item)->u64 => second(value) + value.first

    """

const ChangesLog   = "#[Swag.NoInline] func change() { log[item.first & 7] = 3 }"
const ChangesItem  = "#[Swag.NoInline] func change() { item.first = 3 }"
const ChangesSaved = "#[Swag.NoInline] func change() { if saved != 0 { deref cast(*u64, saved) = 3 } }"

// However far a private variable is given, nobody can write in it. Its address in a variable of the module changes that.
#test
{
    const Private = """

        #[Swag.NoInline]
        func update(i: u64)->u64
        {
            let own = Item{i, 5}
            return start(own)
        }
        #main { Swag.print(update(7)) }

        """
    const Shown   = """

        #[Swag.NoInline]
        func save(target: *Item) { saved = cast(u64, target) }
        #[Swag.NoInline]
        func update(i: u64)->u64
        {
            var own = Item{i, 5}
            save(ref own)
            return start(own)
        }
        #main { Swag.print(update(7)) }

        """
    Swag.require(heldValues([Chain, ChangesLog, Private], "40") == 0)
    Swag.require(heldValues([Chain, ChangesSaved, Private], "40") == 0)
    Swag.require(heldValues([Chain, ChangesSaved, Shown], "") != 0)
}

// The value of the first call stays held during all the others.
#test
{
    const Direct = "#main { Swag.print(start(item)) }"
    Swag.require(heldValues([Chain, ChangesLog, Direct], "40") == 1)
    Swag.require(heldValues([Chain, ChangesItem, Direct], "") == 1)

    // A call that does not hold it, or that is not known, leaves the work to the next ones.
    const Loose = """

        #[Swag.NoInline, Swag.Safety(.ValueBorrow, false)]
        func loose()->u64 => start(item)
        #main { Swag.print(loose()) }

        """
    const Named = """

        var target: func(Item)->u64 = ref start
        #main { Swag.print(target(item)) }

        """
    Swag.require(heldValues([Chain, ChangesItem, Loose], "") == 1)
    Swag.require(heldValues([Chain, ChangesItem, Named], "") != 0)

    // One such call among others is enough.
    const Both = """

        #[Swag.NoInline, Swag.Safety(.ValueBorrow, false)]
        func loose()->u64 => start(item)
        #main
        {
            let own = Item{1, 2}
            Swag.print(start(own))
            Swag.print(loose())
        }

        """
    Swag.require(heldValues([Chain, ChangesItem, Both], "") != 0)
}

// A field of a held value is held with it, as long as the first call holds all of it.
#test
{
    const Fields = """

        struct Pair { a, b: Item }
        var pair = Pair{Item{1, 2}, Item{3, 4}}
        #[Swag.NoInline]
        func inner(value: Item, target: *u64)->u64
        {
            deref target = 9
            return value.second
        }
        #[Swag.NoInline]
        func outer(value: Pair, target: *u64)->u64 => inner(value.b, target) + value.a.first

        """
    Swag.require(heldValues([Chain, ChangesLog, Fields, "#main { Swag.print(outer(pair, ref log[0])) }"], "5") == 1)
    Swag.require(heldValues([Chain, ChangesLog, Fields, "#main { Swag.print(outer(pair, ref pair.b.second)) }"], "") == 1)
}

// The first call reads its parameter before any write, so nothing holds it. The text that it gives stays held by the second one.
#test
{
    const Source = """

        struct Named { name: string }
        var item  = Named{"abc"}
        var other = Named{"abc"}
        #[Swag.NoInline]
        func change(target: *Named) { target.name = "a" }
        #[Swag.NoInline]
        func inner(name: string, target: *Named)->u64
        {
            change(target)
            return name.count
        }
        #[Swag.NoInline]
        func outer(value: Named, target: *Named)->u64 => inner(value.name, target)
        #main { Swag.print(outer(item, ref %)) }

        """
    Swag.require(heldValues([Format.toString(Source, "other").toString()], "3") == 1)
    Swag.require(heldValues([Format.toString(Source, "item").toString()], "") == 1)
}

// An argument that comes after the value can write in it before the call starts.
#test
{
    const Source = """

        struct Item { first, second: u64 }
        var log: u64
        #[Swag.NoInline]
        func read(value: Item, extra: u64)->u64
        {
            log = extra
            return value.first + extra
        }
        #[Swag.NoInline]
        func fill(target: *Item)->u64
        {
            target.first = 1
            return 2
        }
        #main
        {
            var own, other: Item
            Swag.print(read(own, fill(ref %)))
        }

        """
    Swag.require(heldValues([Format.toString(Source, "other").toString()], "2") == 0)
    Swag.require(heldValues([Format.toString(Source, "own").toString()], "") != 0)
}

// A debugger shows the variables themselves, so an address stored in one of them is still used by the program.
#test
{
    const Source = """

        struct Item { first, second: u64 }
        #[Swag.NoInline]
        func read(value: Item, place: **u64)->u64
        {
            deref deref place = 3
            return value.first
        }
        #[Swag.NoInline]
        func show(view: **const u64)->u64 => deref deref view
        #[Swag.NoInline]
        func keep(value: Item, target: *Item)->u64
        {
            var view: *const u64 = ref value.first
            target.first = 3
            return show(ref view)
        }
        #main
        {
            var own = Item{1, 2}
            %
        }

        """
    for isDebugged in [false, true]
    {
        let direct = Format.toString(Source, "var place: *u64 = ref own.first\nSwag.print(read(own, ref place))")
        Swag.require(heldValues([direct.toString()], "", isDebugged) != 0)
        let stored = Format.toString(Source, "Swag.print(keep(own, ref own))")
        Swag.require(heldValues([stored.toString()], "", isDebugged) != 0)
    }
}

// A borrow protects the call that holds the value, not the next one that gets the same address.
#test
{
    const Source = """

        #[Swag.NoInline]
        func quiet(value: Item)->u64
        {
            change()
            return value.second
        }
        #[Swag.NoInline]
        func inner(value: Item, target: *u64)->u64
        {
            deref target = 9
            return value.first
        }
        #[Swag.NoInline]
        func give(target: *Item, written: *u64)->u64 => inner(deref target, written)
        #[Swag.NoInline]
        func both(target: *Item, written: *u64)->u64 => quiet(deref target) + give(target, written)
        #main { Swag.print(both(ref item, ref %)) }

        """
    Swag.require(heldValues([Chain, ChangesLog, Format.toString(Source, "log[0]").toString()], "12") != 0)
    Swag.require(heldValues([Chain, ChangesLog, Format.toString(Source, "item.first").toString()], "") != 0)
}

const SharedWrites = """

    struct Item { first, second: u64 }
    struct Row { count: u64, item: Item, far: [12] u64 }
    var row, other: Row
    var log: u64
    #[Swag.NoInline]
    func read(value: Item, target: *Row, i: u64)->u64
    {
        write(target, i)
        return value.first + value.second
    }

    """

struct GuardCount
{
    asking: u32     // Checks that always call the runtime
    shared: u32     // Those that do when an earlier one did not answer for them
}

// Counts the checks that the native code of the function `write` makes.
func guardsOfWrite(body: string)->GuardCount
{
    const Main = "#main { Swag.print(read(row.item, ref other, 1)) }"
    let parsed  = ParsedSources.from([SharedWrites, body, Main])
    var lowered = lowerSources(parsed.sources.toSlice(), {isFile: true, safety: {borrows: true}})
    Swag.require(lowered.errorCount == 0)
    let program = expect finishProgram(ref lowered, parsed.sources.toSlice(), {})
    let process = runCompiled(ref program)
    Swag.require(process.exitCode() == 0 and process.standardOutput() == "0", process.standardOutput())

    var result: GuardCount
    let functions = lowered.module.functions.toSlice()
    for ref code in functions where code.name == "write"
    {
        for ref block, i in code.blocks
        {
            for at in block.first until block.first + block.count where code.code[at].op == .Call and
                                                                         (functions[code.code[at].a].name == "Swag.__guardWrite" or functions[code.code[at].a].name == "Swag.__guardWriteSmall")
            {
                var isShared = false
                for ref inst in code.code where inst.op == .Branch and inst.b == i
                {
                    isShared = isShared or code.code[at].dst == NoValue or inst.dst != code.code[at].dst
                }

                result.shared += isShared ? 1 : 0
                result.asking += isShared ? 0 : 1
            }
        }
    }

    return result
}

// Writes near one address share the answer of the runtime, and the same bytes are checked once.
#test
{
    let near = guardsOfWrite("#[Swag.NoInline]\nfunc write(target: *Row, i: u64)\n{\ntarget.count = i\ntarget.item.first = i + 1\ntarget.item.second = 3\n}")
    Swag.require(near.asking == 1 and near.shared == 2, Format.toString("% asking, % shared", near.asking, near.shared).toString())

    let same = guardsOfWrite("#[Swag.NoInline]\nfunc write(target: *Row, i: u64)\n{\ntarget.count = i\nlog = target.count\ntarget.count = i + 1\n}")
    Swag.require(same.shared == 0, Format.toString("% asking, % shared", same.asking, same.shared).toString())

    // The second write starts after the bytes that the first answer covers.
    let far = guardsOfWrite("#[Swag.NoInline]\nfunc write(target: *Row, i: u64)\n{\ntarget.count = i\ntarget.far[8] = i\n}")
    Swag.require(far.asking == 2 and far.shared == 0, Format.toString("% asking, % shared", far.asking, far.shared).toString())

    // Another thread can hold the value once it sees the atomic write.
    let atomic = guardsOfWrite("#[Swag.NoInline]\nfunc write(target: *Row, i: u64)\n{\ntarget.count = i\nSwag.atomicStore(ref log, i)\ntarget.item.first = i\n}")
    Swag.require(atomic.shared == 0, Format.toString("% asking, % shared", atomic.asking, atomic.shared).toString())
}

const LoopWrites = """

    struct Item { first, second: u64 }
    var g_Cells: [64] Item
    var g_Flag:  u64
    #[Swag.NoInline]
    func keep(value: u64) { g_Flag = value }
    #[Swag.NoInline]
    func read(value: Item, cells: [..] Item, count: u64)->u64
    {
        write(cells, count)
        return value.first + value.second
    }

    """

struct LoopGuards
{
    queries: u32     // Calls that ask before a loop
    checks:  u32     // Checks of one write
}

// Counts what the native code of the function `write` tests, for a program that has to write `output`.
func guardsOfLoop(body: string, output = "0")->LoopGuards
{
    const Main = "#main { Swag.print(read(g_Cells[63], g_Cells[0 until 60], 40), g_Cells[39].first) }"
    let parsed  = ParsedSources.from([LoopWrites, body, Main])
    var lowered = lowerSources(parsed.sources.toSlice(), {isFile: true, safety: {borrows: true}})
    Swag.require(lowered.errorCount == 0)
    let program = expect finishProgram(ref lowered, parsed.sources.toSlice(), {})
    let process = runCompiled(ref program)
    Swag.require(process.exitCode() == 0 and process.standardOutput() == output, process.standardOutput())

    var result: LoopGuards
    let functions = lowered.module.functions.toSlice()
    for ref code in functions where code.name == "write"
    {
        for ref inst in code.code where inst.op == .Call and (functions[inst.a].name == "Swag.__guardWrite" or functions[inst.a].name == "Swag.__guardWriteSmall")
        {
            result.queries += inst.detail == GuardQuery ? 1 : 0
            result.checks  += inst.detail == GuardQuery ? 0 : 1
        }
    }

    return result
}

// Runs a loop, and requires these counts in its code.
func requireLoop(body: string, output: string, queries, checks: u32)
{
    let source = Format.toString("#[Swag.NoInline]\nfunc write(cells: [..] Item, count: u64)\n{\n%\n}", body)
    let found  = guardsOfLoop(source.toString(), output)
    Swag.require(found.queries == queries and found.checks == checks, Format.toString("%: % queries, % checks", body, found.queries, found.checks).toString())
}

// A loop asks once about all that it writes, and what it writes in one element is one range. The loop as it is written stays
// for when a call holds a part of it.
#test
{
    requireLoop("for i in count { cells[i].first = i }", "039", 1, 1)
    requireLoop("for i in count\n{\ncells[i].first = i\ncells[i].second = 1\n}", "039", 1, 2)
    requireLoop("var i = count\nwhile i > 0\n{\ni -= 1\ncells[i].first = i\n}", "039", 1, 1)
    requireLoop("for i in count / 2 { cells[2 * i + 1].first = i }", "019", 1, 1)

    // Nothing tells before the loop where it writes.
    requireLoop("for i in count { cells[cells[i].second].first = i }", "00", 0, 1)

    // Another thread, or a call, can hold a value between two turns.
    requireLoop("for i in count\n{\ncells[i].first = i\nSwag.atomicStore(ref g_Flag, i)\n}", "039", 0, 2)
    requireLoop("for i in count\n{\ncells[i].first = i\nkeep(i)\n}", "039", 0, 1)
}

// The proofs name the functions by their index. They go when others leave the program before its end, and the checks stay.
#test
{
    const Main = "#main { Swag.print(start(item)) }"
    let parsed  = ParsedSources.from([Chain, ChangesLog, Main])
    var lowered = lowerSources(parsed.sources.toSlice(), {isFile: true, safety: {borrows: true}})
    Swag.require(lowered.errorCount == 0 and not lowered.borrowRelays.relays.isEmpty() and lowered.freeWrites[0] == NoValue)

    let count = lowered.module.functions.count
    keepWholeTests(ref lowered)
    Swag.require(lowered.module.functions.count < count and lowered.borrowRelays.relays.isEmpty() and lowered.privateWriters.isEmpty())

    let program = expect finishProgram(ref lowered, parsed.sources.toSlice(), {})
    let process = runCompiled(ref program)
    Swag.require(process.exitCode() == 0 and process.standardOutput() == "40", process.standardOutput())
}
