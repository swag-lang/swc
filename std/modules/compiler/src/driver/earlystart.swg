#global internal
#global namespace Driver

using Core

// Runs a large script before all of its functions are compiled.
//
// The first part has the functions that nothing knows yet and those that a script needed at its start before. The
// others come from another thread while the first part runs, which waits for them when it calls one that is not there.
// This thread also writes the files of the cache.
#[Swag.NoCopy]
struct EarlyStart
{
    owner:    maybe *SourceProgram = null
    lowering: Lowering
    use:      FunctionUse

    private
    {
        lowered: maybe *LoweredProgram = null     // First part
        printed: maybe *Printed        = null     // Context of the program
        split:   ProgramSplit
        before:  IrModule        // Data of the first part, before anything changed it
        moved:   Array!{u32}     // Place in the first part of each function
        runner:  ProgramRunner
        rest:    JitImage         // Second part
        awaited: Array!{bool}     // Slots that the program waited for
        traces:  u64              // Place in the data of the calls of the second part, or zero when they are not noted
        ready:   Sync.Event       // The first part is in memory, or cannot be
        done:    Sync.Event       // The second part is there, or `failure` tells why it cannot
        ended:   Sync.Event       // The program returned
        needed:  Sync.Event       // The program waits for the second part, or returned. Only used on demand
        failure: String
        thread:  Threading.Thread
    }
}

// Bytes kept for the second part of a program. They only take memory when something uses them.
private const RoomOfPart = 128 * 1024 * 1024_u64

impl EarlyStart
{
    // Checks the sources. Returns the first part of the program, or all of it when it is not worth running early.
    mtd lower(sources: [..] const LoweringSource, options: LoweringOptions, isSplit: *bool)->LoweredProgram
    {
        .use.open(unwrap .owner!.cache)
        .lowering.parts = ref Semantic.WholeParts
        .lowering.start(sources, options, .use.isKnown ? ref .use.unused : null)
        deref isSplit = .lowering.isSplit() or not .use.isKnown and .lowering.count() >= .owner.options.earlyStartSize
        return deref isSplit ? .lowering.split(ref .split) : .lowering.finish()
    }

    // Runs the program, and returns when the second part and the cache are written too.
    mtd run(lowered: *LoweredProgram, printed: *Printed)
    {
        .lowered = lowered
        .printed = printed
        let owner   = unwrap .owner
        let level   = owner.level()
        let workers = owner.options.workers
        .before.data        = lowered.module.data
        .before.relocations = lowered.module.relocations
        .awaited.resize(.split.count)
        .ready.init(manual: true)
        .done.init(manual: true)
        .ended.init(manual: true)
        .needed.init(manual: true)
        let isStarted = .startThread()
        .traceCalls(ref lowered.module, .split.keys.toSlice(), .split.calls)
        .moved = .removeUnused(lowered, .split.count)
        for slot, i in .split.slots where slot != 0 and .moved[i] != NoValue
        {
            lowered.module.functions[.moved[i]].isReplaced = true
        }

        optimizeModule(ref lowered.module, level, workers)
        let reason = .load(ref lowered.module)
        if reason.length
        {
            owner.writer.error("cmd_err_program_not_loaded", reason)
            .failure = "the first part is not there"
        }

        .ready.signal()
        if not isStarted
        {
            .compileRest()
        }

        if reason.isEmpty()
        {
            owner.runEntries(ref .runner, ref lowered.entries)
        }

        .ended.signal()
        .needed.signal()
        if isStarted
        {
            .thread.wait()
        }
    }

    // Makes each function whose use is not known note that it runs in the byte of its index after the place `calls` of
    // the data, before the optimizer copies its code elsewhere.
    private mtd const traceCalls(module: *IrModule, keys: [..] const u64, calls: u64)
    {
        for ref function, i in module.functions where .use.isNew(keys[i]) and
                                                      function.blocks.count != 0 and
                                                      function.blocks[0].count != 0
        {
            let entry    = function.blocks[0].first
            let position = function.code[entry].position
            let value    = cast(u32, function.values.count)
            function.values.add(IrType.I64)
            function.values.add(IrType.I8)
            let added = [IrInst{op: .GlobalAddress, type: .I64, dst: value, imm: calls + i, position: position},
                         IrInst{op: .Const, type: .I8, dst: value + 1, imm: 1, position: position},
                         IrInst{op: .Store, type: .I8, dst: NoValue, a: value, b: value + 1, position: position}]
            function.code.insertAt(entry, added)
            for ref block, j in function.blocks where j != 0 and block.first >= entry
            {
                block.first += cast(u32, added.count)
            }

            function.blocks[0].count += cast(u32, added.count)
        }
    }

    private mtd startThread()->bool
    {
        catch .thread.init(func(thread) { cast(*EarlyStart, unwrap thread.userParam).compileRest() }, me)
        {
            return false
        }

        expect .thread.start()
        return true
    }

    // Leaves out what nothing runs, and returns the new place of each function.
    private mtd const removeUnused(program: *LoweredProgram, slots: u32)->Array!{u32}
    {
        var kept: Array!{u32}
        for ref entry in program.entries
        {
            kept.add(entry.function)
        }

        let moved = removeUnusedFunctions(ref program.module, kept.toSlice())
        for ref entry in program.entries
        {
            entry.function = moved[entry.function]
        }

        // The two parts call these functions in each other, so that they keep their parameters.
        for slot, i in .split.slots where slots != 0 and slot != 0 and moved[i] != NoValue
        {
            program.module.functions[moved[i]].isLocal = false
            program.module.functions[moved[i]].isKept  = true
        }

        return moved
    }

    // Puts the first part in memory, and returns why it cannot be.
    private mtd load(module: *IrModule)->String
    {
        var slots:    Array!{u32}
        var isAbsent: Array!{bool}
        slots.resize(module.functions.count)
        isAbsent.resize(module.functions.count)
        for place, from in .moved where place != NoValue
        {
            slots[place]    = .split.slots[from]
            isAbsent[place] = .split.isAbsent[from]
        }

        let room  = .split.count != 0 ? RoomOfPart : 0_u64
        let split = JitSplit{slots.toSlice(), isAbsent.toSlice(), .split.slotData, room, room, cast(*const void, ref awaitFunction), cast(u64, me)}
        let image = catch JitImage.make(module, engineOptions(.owner!.options.workers), split: ref split)
        {
            return "the program is too large"
        }

        return .runner.loadCode(ref image, module, unwrap .printed)
    }

    // Compiles what the first part does not have, then fills the cache.
    private mtd compileRest()
    {
        let owner   = unwrap .owner
        var workers = owner.options.workers != 0 ? owner.options.workers : Hardware.processorCount()
        workers = Math.max(workers - 1, 1)
        if .split.count == 0
        {
            .done.signal()
            .ready.wait()
            if .failure.isEmpty()
            {
                owner.keepImage(unwrap .lowered, workers)
                .noteUse(.split.keys.toSlice())
            }

            return
        }

        // Without a thread, the program has not started, so that nothing can ask for the rest.
        if owner.options.earlyStartOnDemand and .thread.isValid()
        {
            .needed.wait()
        }

        var keys: Array!{u64}
        var program = .lowering.finish(ref keys)
        if program.errorCount != 0
        {
            // The functions left for later had no error in another program.
            .use.forget()
            .ready.wait()
            .refuse("the rest of the program has an error")
            return
        }

        // The program waits once for all the functions that it lacks. It then notes the others that it needs, so that
        // the next one does not wait for each of them in turn.
        if .hasWaited()
        {
            .traces = program.module.data.count
            program.module.data.resize(.traces + keys.count)
            .traceCalls(ref program.module, keys.toSlice(), .traces)
        }

        let changes = JitChanges.between(ref .before, ref program.module)
        let moved   = .removeUnused(ref program, .split.count)
        optimizeModule(ref program.module, owner.level(), workers)
        .ready.wait()
        if not .failure.isEmpty()
        {
            .done.signal()
            return
        }

        let reason = .extend(ref program.module, moved.toSlice(), ref changes, workers)
        if reason.length
        {
            .refuse(reason)
            return
        }

        .done.signal()
        owner.keepImage(ref program, workers)
        .noteUse(keys.toSlice())
    }

    private mtd const hasWaited()->bool
    {
        for isAwaited in .awaited where isAwaited
        {
            return true
        }

        return false
    }

    private mtd refuse(reason: string)
    {
        .failure = reason
        .done.signal()
    }

    // Puts the second part in memory, and returns why it cannot be.
    private mtd extend(module: *IrModule, moved: [..] const u32, changes: *const JitChanges, workers: u32)->String
    {
        let first = .runner.program()
        var entries: Array!{u32}
        entries.resize(module.functions.count)
        entries.fill(NoValue)
        for place, from in moved where place != NoValue and from < .moved.count and .moved[from] != NoValue
        {
            entries[place] = first.entryOf(.moved[from])
        }

        let places = first.places(entries.toSlice())
        .rest = catch JitImage.make(module, engineOptions(workers), outer: ref places)
        {
            return "the program is too large"
        }

        let reason = .runner.extend(ref .rest, module, changes)
        if reason.length
        {
            return reason
        }

        for slot, from in .split.slots where slot != 0 and moved[from] != NoValue
        {
            first.fill(.split.slotData + (slot - 1) * 8, moved[from])
        }

        return {}
    }

    // Remembers the functions of the program, and those that its start needed. The program can go on, and the system can
    // stop it at any time.
    private mtd noteUse(keys: [..] const u64)
    {
        if .owner!.options.earlyStartOnDemand
        {
            .ended.wait()
        }
        else
        {
            discard expect .ended.waitFor(2_s)
        }

        let calls  = cast([*] const u8, .runner.program().dataAddress(.split.calls))
        let traces = cast([*] const u8, .runner.program().dataAddress(.traces))
        for key, i in keys
        {
            let slot     = i < .split.slots.count ? .split.slots[i] : 0
            let isCalled = i < .split.keys.count and calls[i] != 0 or .traces != 0 and traces[i] != 0
            .use.add(key, isCalled or slot != 0 and .awaited[slot - 1])
        }

        .use.save()
    }
}

// Waits for a function that the program calls and that is not there yet.
#[Swag.CallingConvention(.C)]
private func awaitFunction(start: *EarlyStart, slot: u64)
{
    start.awaited[slot] = true
    start.needed.signal()
    start.done.wait()
    if not start.failure.isEmpty()
    {
        start.runner.stop(start.failure.toString())
    }
}
