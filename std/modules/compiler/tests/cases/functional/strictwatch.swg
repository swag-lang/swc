#global private

using Core

const Support = #include("../../../../../../tests/strict/support/core.swg")

// Runs the function `work` of a source of the namespace `Attack`, with each order of its tasks.
private func watch(source: string)->String
{
    let text    = Format.toString("#global namespace Attack\nusing Core\n%\nvar g_Sum: Swag.AtomicValue!{u32}\nfunc use(value: u32) { g_Sum.add(value) }", source)
    let sources = ParsedSources.from([text.toString(), Swag.makeString(ref Support[0], Support.count)])
    var program = lowerSources(sources.sources.toSlice(), {skipsValues: true})
    for ref item in sources.units[0].diagnostics.items where item.severity == .Error
    {
        return Format.toString("error: %", item.message)
    }

    var result = String.from("fine")
    for ref function, i in program.module.functions where function.name == "Attack.work"
    {
        for schedule in 4_u64
        {
            var watcher = StrictWatcher{module: ref program.module, schedule: schedule * 0x5555_5555_5555_5555}
            Swag.require(watcher.start())
            watcher.run(cast(u32, i), 0)
            if watcher.fault != .None
            {
                // A lock is taken in the code of a macro, whose place is in another source.
                if watcher.fault == .Deadlock or watcher.fault == .LockOrder
                {
                    return Format.toString("%", watcher.fault)
                }

                let place = sources.files[0].locationOf(watcher.position)
                return Format.toString("% at line %", watcher.fault, place.line - 2)
            }

            if watcher.stopped.length
            {
                result = watcher.stopped
            }
        }
    }

    return result
}

private const Programs: [..] const struct {wanted: string, source: string} = [
    {"StrictFault.Released at line 6",  """
        func work()
        {
        var name = String.from("a")
        let text = name.toString()
        name.clear()
        use(text[0])
        }
        """},
    {"StrictFault.EndedView at line 7", """
        func work()
        {
        var list: Array!{u32}
        list.add(1)
        let first = ref list[0]
        list.clear()
        use(deref first)
        }
        """},
    {"StrictFault.EndedView at line 7", """
        func work()
        {
        var list: Array!{u32}
        list.add(1)
        let all = list.toSlice()
        list.clear()
        use(all[0])
        }
        """},
    {"StrictFault.Released at line 8",  """
        func work()
        {
        var list: Array!{String}
        list.add(String.from("a"))
        let text = list[0].toString()
        let same = text
        list.clear()
        use(same[0])
        }
        """},
    {"fine",                            """
        func work()
        {
        var list: Array!{u32}
        list.add(1)
        list.add(2)
        var first = ref list[0]
        list.clear()
        list.add(3)
        first = ref list[0]
        deref first += 1
        use(deref first)
        }
        """},
    {"fine",                            """
        func work()
        {
        var list: Array!{String}
        list.add(String.from("a"))
        list.add(String.from("b"))
        for ref item in list
        {
        item.append("c")
        use(item.toString()[0])
        }
        let copy = list[1]
        list.clear()
        use(copy.toString()[1])
        }
        """},
    {"StrictFault.Released at line 8",  """
        func work()
        {
        var list: Array!{u32}
        list.add(1)
        for ref item in list
        {
        list.add(2)
        use(deref item)
        }
        }
        """},
    {"StrictFault.Race at line 5",      """
        func work() fail
        {
        var total = 0_u32
        var group: Swag.TaskGroup
        group.spawn(func|ref total|() { total += 1 })
        total += 1
        try group.join()
        }
        """},
    {"fine",                            """
        func work() fail
        {
        var total = 0_u32
        var group: Swag.TaskGroup
        group.spawn(func|ref total|() { total += 1 })
        try group.join()
        total += 1
        }
        """},
    {"StrictFault.Race at line 6",      """
        func work() fail
        {
        var total = 0_u32
        var group: Swag.TaskGroup
        group.spawn(func|ref total|() { total += 1 })
        group.spawn(func|ref total|() { total += 1 })
        try group.join()
        }
        """},
    {"StrictFault.Race at line 6",      """
        func work()
        {
        var values: [4] u32
        parallel for |ref values| _ in 4
        {
        values[0] += 1
        }
        }
        """},
    {"fine",                            """
        func work()
        {
        var values: [4] u32
        var total: Swag.AtomicValue!{u32}
        parallel for |ref values, ref total| index in 4
        {
        values[index] = 1
        total.add(1)
        }
        use(values[1])
        }
        """},
    {"fine",                            """
        func work() fail
        {
        var lock: Swag.Mutex
        var total = 0_u32
        var group: Swag.TaskGroup
        group.spawn(func|ref lock, ref total|() { Swag.scopedLock(ref lock)
            total += 1 })
        scope
        {
        Swag.scopedLock(ref lock)
        total += 1
        }
        try group.join()
        }
        """},
    {"StrictFault.Deadlock",            """
        func work() fail
        {
        var lock: Swag.Mutex
        var group: Swag.TaskGroup
        group.spawn(func|ref lock|() { Swag.scopedLock(ref lock) })
        Swag.scopedLock(ref lock)
        try group.join()
        }
        """},
    {"StrictFault.LockOrder",           """
        func work()
        {
        var first:  Swag.Mutex
        var second: Swag.Mutex
        scope
        {
        Swag.scopedLock(ref first)
        Swag.scopedLock(ref second)
        }
        scope
        {
        Swag.scopedLock(ref second)
        Swag.scopedLock(ref first)
        }
        }
        """}]

#test
{
    for ref item in Programs
    {
        let found = watch(item.source)
        Swag.require(found == item.wanted)
    }
}

// Whether the checkers must find a fault in every program that has it. Who makes a checker do it says it here.
private const Judged: [..] const struct {fault: StrictFault, isJudged: bool} = [
    {.EndedView, true},
    {.Released,  true},
    {.Race,      true},
    {.Deadlock,  true},
    {.LockOrder, true}]

private const FaultCount = 6

// Counts what the watcher found, in the functions that the checkers refuse and in the others.
private struct Campaign
{
    refused:  [FaultCount] u32
    accepted: [FaultCount] u32
    holes:    [FaultCount] String     // The first accepted function that has this fault
}

private impl Campaign
{
    // Returns whether no function had one of the faults.
    mtd const hasMissingFault()->bool
    {
        for i in 1 until FaultCount where .refused[i] + .accepted[i] == 0
        {
            return true
        }

        return false
    }
}

// Returns all that the compiler says of a source.
private func textOf(list: *const DiagnosticList)->String
{
    var result: String
    for ref item in list.items
    {
        result.append(Format.toString("% % % %\n", item.start, item.length, item.id.name(), item.message))
    }

    return result
}

// Writes some functions, asks the checkers about them, and runs them all.
private func attack(campaign: *Campaign, seed, count: u32, isWide: bool)
{
    var writer = StrictWriter{dice: IrDice{seed}, isWide: isWide}
    var ends: Array!{u32}
    writer.text.append(StrictHeader)
    let start = writer.text.length
    for i in count
    {
        writer.write(i)
        ends.add(cast(u32, writer.text.length))
    }

    // The clauses that the second source lacks once a function shows its list are written, and the functions are judged with them.
    var second = strictSecond(false)
    var judged = ParsedSources.from([writer.text.toString(), Swag.makeString(ref Support[0], Support.count), second.toString()])
    discard lowerSources(judged.sources.toSlice(), {workers: 1})
    if judged.units[2].diagnostics.hasErrors()
    {
        second = strictSecond(true)
        judged = ParsedSources.from([writer.text.toString(), Swag.makeString(ref Support[0], Support.count), second.toString()])
        discard lowerSources(judged.sources.toSlice(), {workers: 1})
        Swag.require(not judged.units[2].diagnostics.hasErrors())
    }

    // Neither the number of threads nor another run changes a word.
    let again = ParsedSources.from([writer.text.toString(), Swag.makeString(ref Support[0], Support.count), second.toString()])
    discard lowerSources(again.sources.toSlice(), {workers: 4})
    Swag.require(textOf(ref judged.units[0].diagnostics) == textOf(ref again.units[0].diagnostics))
    var isRefused: Array!{bool}
    isRefused.resize(count)
    for ref item in judged.units[0].diagnostics.items where Utf8.startsWith(item.id.name(), "strict_err_")
    {
        Swag.require(item.start >= start)
        var at = 0_u64
        while ends[at] <= item.start
        {
            at += 1
        }

        isRefused[at] = true
    }

    // The code only exists without errors, so nothing is judged here.
    let sources = ParsedSources.from([writer.text.toString(), Swag.makeString(ref Support[0], Support.count), second.toString()])
    var program = lowerSources(sources.sources.toSlice(), {skipsValues: true})
    Swag.require(not sources.units[0].diagnostics.hasErrors())
    Swag.require(not sources.units[1].diagnostics.hasErrors())
    for number in count
    {
        let name  = Format.toString("Attack.work%", number)
        var index = 0_u32
        while program.module.functions[index].name != name
        {
            index += 1
        }

        var fault = StrictFault.None
        for turn in 8_u32 where fault == .None
        {
            var watcher = StrictWatcher{module: ref program.module, schedule: cast(u64, turn & 3) * 0x5555_5555_5555_5555}
            Swag.require(watcher.start())
            watcher.run(index, seed * #wrap 31 + #wrap turn * 0x1234_5677)
            Swag.require(watcher.stopped.isEmpty() or
                         watcher.stopped == StoppedByCheck or
                         watcher.stopped == StoppedByLimit)
            fault = watcher.fault
        }

        let kind = cast(u32, fault)
        if isRefused[number]
        {
            campaign.refused[kind] += 1
            continue
        }

        campaign.accepted[kind] += 1
        if campaign.holes[kind].isEmpty()
        {
            let first = number ? cast(u64, ends[number - 1]) : start
            campaign.holes[kind] = String.from(writer.text.toString()[first until ends[number]])
        }
    }
}

// Looks for a program that the checkers accept and that breaks a rule. `SWAG_TEST_SEEDS=20` in the environment tries 20 times
// more of them, with the forms that the checkers are known to miss, and prints the first program of each fault.
#test
{
    var campaign: Campaign
    let count  = seedCount(16)
    let isLong = count > 16
    for seed in cast(u32, count)
    {
        attack(ref campaign, seed, 40, isLong)
    }

    // The rarest fault does not come with each small number of seeds.
    var next = cast(u32, count)
    while next < 4 * count and campaign.hasMissingFault()
    {
        attack(ref campaign, next, 40, isLong)
        next += 1
    }

    for item, i in Judged
    {
        let isHole = campaign.accepted[i + 1] != 0 and (isLong or item.isJudged)
        if isLong
        {
            Console.println(item.fault, ": ", campaign.refused[i + 1], " refused, ", campaign.accepted[i + 1], " accepted")
        }

        if isHole
        {
            Console.println(campaign.holes[i + 1])
        }

        // The functions have each fault, or this test looks for nothing.
        Swag.require(campaign.refused[i + 1] + campaign.accepted[i + 1] != 0)
        Swag.require(campaign.accepted[i + 1] == 0 or not item.isJudged)
    }

    // Those without a fault are here too, or a checker that refuses everything would pass.
    if isLong
    {
        Console.println("fine: ", campaign.refused[0], " refused, ", campaign.accepted[0], " accepted")
    }

    Swag.require(campaign.accepted[0] != 0)
}
