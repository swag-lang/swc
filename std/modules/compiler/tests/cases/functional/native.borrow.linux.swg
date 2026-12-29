#global if #os == Swag.TargetOs.Linux
#global private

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
            let directory = ElfDirectory.create()
            let process   = expect Env.runProcess(directory.add("program", program.bytes.toSlice()).toString())
            Swag.require(process.exitCode() == 0 and process.standardOutput() == "70")
        }
    }
}

func requireConflict(source: string)
{
    let parsed  = ParsedSources.from([source])
    let program = expect compileProgram(parsed.sources.toSlice(), {lowering: {safety: {borrows: true}}})
    Swag.require(program.errorCount == 0)
    let directory = ElfDirectory.create()
    let process   = expect Env.runProcess(directory.add("program", program.bytes.toSlice()).toString())
    Swag.require(process.exitCode() != 0)
    let message = process.standardError()
    Swag.require(Utf8.contains(cast([..] const u8, message), "conflicts with the 16 bytes borrowed"), message)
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
        let directory = ElfDirectory.create()
        let process   = expect Env.runProcess(directory.add("program", program.bytes.toSlice()).toString())
        if separate
        {
            Swag.require(process.exitCode() == 0 and process.standardOutput() == "1119")
        }
        else
        {
            Swag.require(process.exitCode() != 0)
            let message = process.standardError()
            Swag.require(Utf8.contains(cast([..] const u8, message), "conflicts with the 16 bytes borrowed"), message)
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
        let directory = ElfDirectory.create()
        let process   = expect Env.runProcess(directory.add("program", program.bytes.toSlice()).toString())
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
    let parsed  = ParsedSources.from([apart.toString()])
    var lowered = lowerSources(parsed.sources.toSlice(), {isFile: true, safety: {borrows: true}})
    Swag.require(lowered.errorCount == 0)
    let program = expect finishProgram(ref lowered, parsed.sources.toSlice(), {})
    requireCall(ref lowered.module, "update", false)
    let directory = ElfDirectory.create()
    let process   = expect Env.runProcess(directory.add("program", program.bytes.toSlice()).toString())
    Swag.require(process.exitCode() == 0 and process.standardOutput() == "2531")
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
        let parsed  = ParsedSources.from([apart.toString()])
        var lowered = lowerSources(parsed.sources.toSlice(), {isFile: true, safety: {borrows: true}})
        Swag.require(lowered.errorCount == 0)
        let program = expect finishProgram(ref lowered, parsed.sources.toSlice(), {})
        requireCall(ref lowered.module, "update", false)
        let directory = ElfDirectory.create()
        let process   = expect Env.runProcess(directory.add("program", program.bytes.toSlice()).toString())
        Swag.require(process.exitCode() == 0 and process.standardOutput() == (i == 0 ? "259" : "250"))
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
    let parsed  = ParsedSources.from([apart.toString()])
    var lowered = lowerSources(parsed.sources.toSlice(), {isFile: true, safety: {borrows: true}})
    Swag.require(lowered.errorCount == 0)
    let program = expect finishProgram(ref lowered, parsed.sources.toSlice(), {})
    requireCall(ref lowered.module, "update", false)
    let directory = ElfDirectory.create()
    let process   = expect Env.runProcess(directory.add("program", program.bytes.toSlice()).toString())
    Swag.require(process.exitCode() == 0 and process.standardOutput() == "31197")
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
        let parsed = ParsedSources.from([source.toString()])
        for checked in [true, false]
        {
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
            let directory = ElfDirectory.create()
            let process   = expect Env.runProcess(directory.add("program", program.bytes.toSlice()).toString())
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
        let directory = ElfDirectory.create()
        let process   = expect Env.runProcess(directory.add("program", program.bytes.toSlice()).toString())
        Swag.require(process.exitCode() == 0 and process.standardOutput() == (cached ? "true" : "false"), process.standardOutput())
    }
}
