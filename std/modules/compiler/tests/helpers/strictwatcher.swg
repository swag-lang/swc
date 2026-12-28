#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Tells which rule of strict safety a program broke while it ran.
enum StrictFault: u8
{
    None
    EndedView     // It used an address taken before the event that ended what is there
    Released      // It used memory after its release, its block or its function
    Race          // Two tasks used the same storage at the same time, and one of them wrote it
    Deadlock      // A task waits for a lock that it has, or that who waits for it has
    LockOrder     // Two tasks take the same locks in two orders
}

// Runs a program in the reference way, and remembers who owns each byte.
//
// Each address knows when it was taken, and each byte which event ended it last and which task used it last. The sources of
// `tests/strict/support` tell where a view starts and where an event is, by `watchView` and `watchEnd`. Only what the functions
// of the namespace `Attack` do is judged: the others are trusted, but for memory that was released.
//
// A task runs as a whole where it is started or where it is joined, as `schedule` says. What it does at the same time as another
// one does not depend on this: the order of the tasks comes from what starts them, joins them and locks them.
struct StrictWatcher
{
    module:   *const IrModule
    schedule: u64               // One bit for each task: it runs when it starts, or when somebody waits for it
    steps:    u64 = 200_000     // Instructions left before it gives up
    fault:    StrictFault       // First rule that was broken
    position: u32               // Where, in the source of the program
    stopped:  String            // Why it did not go to its end, for another reason

    private
    {
        kinds:   Array!{WatchedCall}      // What stands for each function
        trusts:  Array!{WatchedTrust}     // How each function is judged
        memory:  maybe [*] u8             // The data of the module, then what the program takes, which never comes back
        base:    u64                      // Address of the first byte
        top:     u64                      // Bytes in use
        stamps:  Array!{u32}              // When the address in each word was taken, or zero
        cells:   Array!{WatchedCell}      // One for each four bytes
        now:     u32 = 1                  // Changes with each event
        place:   u32                      // Position of the last instruction that is judged
        task:    u32                      // The one that runs
        tasks:   Array!{WatchedTask}
        waiting: Array!{WatchedChild}     // The children that nobody joined
        locks:   Array!{WatchedLock}
        depth:   u32
    }
}

private enum WatchedTrust: u8
{
    Strict      // Everything is judged
    Trusted     // It can use what it ended: it is the inside of an owner
    Runtime     // The same, and what it does between the tasks is not judged either
}

private enum WatchedCall: u8
{
    Plain
    Allocate
    Free
    View
    End
    Spawn
    Wait
    Lock
    Unlock
    Loop
}

private const WatchedNames: [..] const struct {name: string, kind: WatchedCall} = [
    {"Core.allocateBytes",                    .Allocate},
    {"Core.freeBytes",                        .Free},
    {"Core.watchView",                        .View},
    {"Core.watchEnd",                         .End},
    {"Swag.TaskGroup.spawn",                  .Spawn},
    {"Swag.TaskGroup.wait",                   .Wait},
    {"Swag.Mutex.lock",                       .Lock},
    {"Swag.Mutex.unlock",                     .Unlock},
    {"Swag.parallel.__parallelRange",         .Loop},
    {"Swag.parallel.__parallelRangeFallible", .Loop}]

// Says that the program stopped as it must, for a test that failed.
const StoppedByCheck = "a check of the program"

// Says that the program is too large to be watched to its end.
const StoppedByLimit = "a limit of the watcher"

private const MaxTasks      = 16_u32
private const MaxDepth      = 200_u32
private const ArenaSize     = 512 * 1024_u64
private const FirstFunction = 0x7000_0000_0000_u64     // Address of the first function, which no memory has
private const ClosureSize   = 72_u64

private struct WatchedCell
{
    ended:    u32      // When the last event was, or zero
    isFree:   bool     // It was released
    writer:   u32      // Task of the last write
    written:  u32      // Clock of this task then, or zero
    isAtomic: bool     // This write was one operation
    reads:    [MaxTasks] u32     // Clock of each task at its last read
}

private struct WatchedTask
{
    clocks: [MaxTasks] u32     // What this task knows of the others
    held:   Array!{u64}        // Locks
    taken:  Array!{u64}        // The same, with the ones that it released
}

private struct WatchedChild
{
    group:   u64
    closure: u64     // Address of its copy
    task:    u32
    isDone:  bool
}

private struct WatchedLock
{
    address: u64
    clocks:  [MaxTasks] u32
    after:   Array!{u64}     // Locks that somebody took while it had this one
}

private struct WatchedValue
{
    bits:  u64
    stamp: u32     // When this address was taken, or zero when it is not known
}

impl StrictWatcher
{
    mtd opDrop()
    {
        if .memory
        {
            Memory.free(.memory, ArenaSize + 16)
        }
    }

    // Reads the module. Returns false when it is too large to be watched.
    mtd start()->bool
    {
        let module = .module
        for ref function in module.functions
        {
            var kind = WatchedCall.Plain
            for item in WatchedNames where function.name == item.name
            {
                kind = item.kind
            }

            .kinds.add(kind)
            .trusts.add(trustOf(function.name.toString()))
        }

        if module.data.count + 64 > ArenaSize / 2
        {
            return false
        }

        .memory = Memory.alloc(ArenaSize + 16)
        .base   = (cast(u64, .memory) + 15) & ~15_u64
        Memory.copy(cast([*] u8, .base), module.data.storage(), module.data.count)
        for ref item in module.relocations
        {
            if not .relocate(item)
            {
                return false
            }
        }

        .grow((module.data.count + 31) & ~15_u64)
        .tasks.add(WatchedTask{})
        .tasks[0].clocks[0] = 1
        return true
    }

    // Runs one function that takes at most a number, and gives it `seed`.
    mtd run(index, seed: u32)
    {
        let error = WatchedValue{.take(16), 0}
        if .module.functions[index].paramCount == 2
        {
            discard .call(index, [WatchedValue{seed, 0}, error])
        }
        else
        {
            discard .call(index, [error])
        }
    }

    private mtd relocate(item: IrRelocation)->bool
    {
        if item.parts != 0xFF
        {
            return false
        }

        deref cast(*u64, .base + item.offset) = item.isFunction ? FirstFunction + item.target * 16 : .base + item.target
        return true
    }

    // Changes the number of bytes in use.
    private mtd grow(count: u64)
    {
        .top = count
        .stamps.growResize(count / 8)
        .cells.growResize(count / 4)
    }

    // Returns zeroed storage, whose address is never given twice.
    private mtd take(size: u64)->u64
    {
        let address = .base + .top
        let whole   = (size + 31) & ~15_u64
        if .top + whole > ArenaSize
        {
            .stop(StoppedByLimit)
            return .base
        }

        Memory.clear(cast([*] u8, address), whole)
        .grow(.top + whole)
        return address
    }

    // Ends some bytes, which nobody uses again when they are released.
    private mtd end(address, size: u64, isReleased: bool)
    {
        let offset = address - .base
        if size == 0 or offset + size > .top
        {
            return
        }

        .now += 1
        for i in offset / 4 to (offset + size - 1) / 4
        {
            .cells[i].ended  = .now
            .cells[i].isFree = isReleased
        }
    }

    private mtd stop(reason: string)
    {
        if .stopped.isEmpty() and .fault == .None
        {
            .stopped = reason
        }
    }

    private mtd const isStopped()->bool => .fault != .None or .stopped.length != 0

    private mtd report(fault: StrictFault)
    {
        if not .isStopped()
        {
            .fault    = fault
            .position = .place
        }
    }

    // Tells whether something that a task did is over for the one that runs.
    private mtd const isBefore(task, clock: u32)->bool => clock <= .tasks[.task].clocks[task]

    // Judges an access, and returns whether it can be done.
    private mtd access(address: WatchedValue, size: u64, trust: WatchedTrust, isWritten: bool, isAtomic = false)->bool
    {
        let offset = address.bits - .base
        if .isStopped() or size == 0
        {
            return not .isStopped()
        }

        if offset >= .top or size > .top - offset
        {
            // The block of a variable ended, and its next turn cleared the address that was there.
            .report(.Released)
            return false
        }

        let clock = .tasks[.task].clocks[.task]
        for i in offset / 4 to (offset + size - 1) / 4
        {
            let cell = ref .cells[i]
            if cell.isFree
            {
                .report(.Released)
                return false
            }

            if trust == .Strict and address.stamp != 0 and cell.ended > address.stamp
            {
                .report(.EndedView)
                return false
            }

            if trust == .Runtime and not isAtomic
            {
                continue
            }

            var isRace = cell.written != 0 and
                         not .isBefore(cell.writer, cell.written) and
                         not (isAtomic and cell.isAtomic)
            if isWritten
            {
                for i in .tasks.count
                {
                    isRace = isRace or not .isBefore(cast(u32, i), cell.reads[i])
                }

                cell.writer   = .task
                cell.written  = clock
                cell.isAtomic = isAtomic
            }
            else if not isAtomic
            {
                cell.reads[.task] = clock
            }

            if isRace
            {
                .report(.Race)
                return false
            }
        }

        return true
    }

    // Reads the time when the address in a word was taken.
    private mtd const stampAt(address: u64)->u32
    {
        let offset = address - .base
        return offset & 7 or offset >= .top ? 0 : .stamps[offset / 8]
    }

    // Writes a number that is not an address, or the time when an address was taken.
    private mtd setStamps(address, size: u64, stamp: u32)
    {
        let offset = address - .base
        for i in offset / 8 to (offset + size - 1) / 8
        {
            .stamps[i] = stamp
        }
    }

    private mtd copy(target, source, size: u64)
    {
        if size == 0
        {
            return
        }

        Memory.copy(cast([*] u8, target), cast([*] const u8, source), size)
        if (target | source) & 7
        {
            .setStamps(target, size, 0)
            return
        }

        for i in (size + 7) / 8
        {
            .stamps[(target - .base) / 8 + i] = .stamps[(source - .base) / 8 + i]
        }
    }

    // Makes a task that starts here, and returns its number.
    private mtd fork()->u32
    {
        let index = cast(u32, .tasks.count)
        if index == MaxTasks
        {
            .stop(StoppedByLimit)
            return 0
        }

        var child: WatchedTask
        child.clocks        = .tasks[.task].clocks
        child.clocks[index] = 1
        .tasks.add(#move child)
        return index
    }

    private mtd runTask(task: u32, function: u32, arguments: [..] const WatchedValue)
    {
        let before = .task
        .task = task
        discard .call(function, arguments)
        .task = before
    }

    // Learns what a task did, once it ended.
    private mtd join(task: u32)
    {
        let mine = .tasks.opIndexPtr(.task)
        let his  = .tasks.opIndexPtr(task)
        for i in MaxTasks
        {
            mine.clocks[i] = Math.max(mine.clocks[i], his.clocks[i])
        }

        for lock in his.taken
        {
            mine.taken.addOnce(lock)
            if mine.held.contains(lock)
            {
                .report(.Deadlock)
            }
        }
    }

    private mtd callClosure(task: u32, closure: u64, before: [..] const WatchedValue)
    {
        var arguments: Array!{WatchedValue}
        arguments.add(before)
        arguments.add(WatchedValue{.take(16), 0})
        arguments.add(WatchedValue{closure + 8, .now})
        let function = deref cast(*const u64, closure)
        if function < FirstFunction or (function - FirstFunction) / 16 >= .module.functions.count
        {
            .stop("a closure without a function")
            return
        }

        .runTask(task, cast(u32, (function - FirstFunction) / 16), arguments.toSlice())
    }

    private mtd spawn(group, closure: u64)
    {
        let own = .take(ClosureSize)
        .copy(own, closure, ClosureSize)
        let task = .fork()
        .tasks[.task].clocks[.task] += 1
        if .isStopped()
        {
            return
        }

        // What waits for a lock of the task that starts it could go on later.
        let isDone = .tasks[.task].held.isEmpty() and .schedule >> task & 1 != 0
        .waiting.add(WatchedChild{group, own, task, isDone})
        if isDone
        {
            .callClosure(task, own, [])
        }
    }

    private mtd wait(group: u64)
    {
        for i in .waiting.count where .waiting[i].group == group
        {
            let child = .waiting[i]
            .waiting[i].group = 0
            if not child.isDone
            {
                .callClosure(child.task, child.closure, [])
            }

            .join(child.task)
        }
    }

    private mtd loop(first, last, closure: u64)
    {
        var tasks: Array!{u32}
        for _ in Math.min(last - Math.min(first, last), MaxTasks)
        {
            tasks.add(.fork())
        }

        for task, i in tasks where not .isStopped()
        {
            .callClosure(task, closure, [WatchedValue{first + i, 0}, WatchedValue{first + i + 1, 0}])
        }

        for task in tasks where not .isStopped()
        {
            .join(task)
        }
    }

    private mtd lock(address: u64)
    {
        // Who has it waits for this task, or is this task.
        for ref task in .tasks where task.held.contains(address)
        {
            .report(.Deadlock)
            return
        }

        var place = .locks.count
        for ref item, i in .locks where item.address == address
        {
            place = i
        }

        if place == .locks.count
        {
            .locks.add(WatchedLock{address: address})
        }

        let mine = .tasks.opIndexPtr(.task)
        for held in mine.held
        {
            if .leads(address, held)
            {
                .report(.LockOrder)
                return
            }

            for ref item in .locks where item.address == held
            {
                item.after.addOnce(address)
            }
        }

        for i in MaxTasks
        {
            mine.clocks[i] = Math.max(mine.clocks[i], .locks[place].clocks[i])
        }

        mine.held.add(address)
        mine.taken.addOnce(address)
    }

    private mtd unlock(address: u64)
    {
        let mine = .tasks.opIndexPtr(.task)
        for ref item in .locks where item.address == address
        {
            item.clocks = mine.clocks
        }

        mine.clocks[.task] += 1
        mine.held.remove(address)
    }

    // Tells whether a lock was taken under another one, or under one that was.
    private mtd const leads(first, last: u64)->bool
    {
        var seen: Array!{u64}
        seen.add(first)
        var at = 0_u64
        while at < seen.count
        {
            for ref item in .locks where item.address == seen[at]
            {
                for next in item.after
                {
                    seen.addOnce(next)
                }
            }

            at += 1
        }

        return seen.contains(last) and first != last
    }

    // Does what stands for a function of the runtime or of the sources of the tests.
    private mtd callWatched(kind: WatchedCall, arguments: [..] const WatchedValue)->WatchedValue
    {
        switch kind
        {
        case .Allocate:
            return {.take(arguments[0].bits), .now}

        case .Free:
            if .access(arguments[0], arguments[1].bits, .Trusted, true)
            {
                .end(arguments[0].bits, arguments[1].bits, true)
            }

        case .View:
            return {arguments[0].bits, .now}

        case .End:
            if arguments[0].bits != 0 and .access(arguments[0], arguments[1].bits, .Trusted, true)
            {
                .end(arguments[0].bits, arguments[1].bits, false)
            }

        case .Spawn:
            .spawn(arguments[0].bits, arguments[1].bits)

        case .Wait:
            .wait(arguments[0].bits)

        case .Lock:
            .lock(arguments[0].bits)

        case .Unlock:
            .unlock(arguments[0].bits)

        case .Loop:
            .loop(arguments[0].bits, arguments[1].bits, arguments[2].bits)

        default:
            break
        }

        return {}
    }

    private mtd call(index: u32, arguments: [..] const WatchedValue)->WatchedValue
    {
        if .isStopped()
        {
            return {}
        }

        if .kinds[index] != .Plain
        {
            return .callWatched(.kinds[index], arguments)
        }

        .depth += 1
        defer .depth -= 1
        if .depth > MaxDepth
        {
            .stop(StoppedByLimit)
            return {}
        }

        let function = .module.functions.opIndexPtr(index)
        let trust    = .trusts[index]
        var slots:  Array!{u64}
        var values: Array!{WatchedValue}
        values.resize(function.values.count)
        for argument, i in arguments where i < function.paramCount
        {
            values[i] = argument
        }

        for slot in function.slots
        {
            slots.add(.take(slot.size))
        }

        let result = .runBlocks(function, trust, values.toSlice(), slots.toSlice())
        for slot, i in slots where not .isStopped()
        {
            .end(slot, function.slots[i].size, true)
        }

        return result
    }

    private mtd runBlocks(function: *const IrFunction, trust: WatchedTrust, values: [..] WatchedValue, slots: [..] const u64)->WatchedValue
    {
        var block = 0_u32
        var at    = 0_u32
        while not .isStopped()
        {
            let inst = function.code.opIndexPtr(function.blocks[block].first + at)
            let type = inst.type
            at += 1
            if .steps == 0
            {
                .stop(StoppedByLimit)
                break
            }

            .steps -= 1
            if trust == .Strict
            {
                .place = inst.position
            }

            if isAtomic(inst.op)
            {
                .runAtomic(inst, values, trust)
                continue
            }

            switch inst.op
            {
            case .Jump:
                block = inst.a
                at    = 0

            case .Branch:
                block = values[inst.dst].bits ? inst.a : inst.b
                at    = 0

            case .Return:
                return type == .Void ? WatchedValue{} : values[inst.a]

            case .Trap:
                .stop(StoppedByCheck)

            case .Nop, .Prefetch:
                break

            case .Const:
                values[inst.dst] = {clip(type, inst.imm), 0}

            case .Copy:
                values[inst.dst] = values[inst.a]

            case .Load:
                let place = WatchedValue{values[inst.a].bits + inst.imm, values[inst.a].stamp}
                if .access(place, widthOf(type), trust, false)
                {
                    var bits: u64
                    Memory.copy(ref bits, cast([*] const u8, place.bits), widthOf(type))
                    values[inst.dst] = {bits, type == .I64 ? .stampAt(place.bits) : 0}
                }

            case .Store:
                let place = WatchedValue{values[inst.a].bits + inst.imm, values[inst.a].stamp}
                if .access(place, widthOf(type), trust, true)
                {
                    Memory.copy(cast([*] u8, place.bits), ref values[inst.b].bits, widthOf(type))
                    .setStamps(place.bits, widthOf(type), type == .I64 and place.bits & 7 == 0 ? values[inst.b].stamp : 0)
                }

            case .SlotAddress:
                values[inst.dst] = {slots[inst.a] + inst.imm, .now}

            case .GlobalAddress:
                values[inst.dst] = {.base + inst.imm, .now}

            case .FuncAddress:
                values[inst.dst] = {FirstFunction + cast(u64, inst.a) * 16, 0}

            case .MemCopy:
                if .access(values[inst.b], inst.imm, trust, false) and .access(values[inst.a], inst.imm, trust, true)
                {
                    .copy(values[inst.a].bits, values[inst.b].bits, inst.imm)
                }

            case .MemZero:
                if inst.imm != 0 and .access(values[inst.a], inst.imm, trust, true)
                {
                    Memory.clear(cast([*] u8, values[inst.a].bits), inst.imm)
                    .setStamps(values[inst.a].bits, inst.imm, 0)
                }

            case .MemEqual:
                let size = values[inst.imm].bits
                if .access(values[inst.a], size, trust, false) and .access(values[inst.b], size, trust, false)
                {
                    let isSame = size == 0 or Memory.compare(cast([*] const u8, values[inst.a].bits), cast([*] const u8, values[inst.b].bits), size) == 0
                    values[inst.dst] = {isSame ? 1 : 0, 0}
                }

            case .Select:
                values[inst.dst] = values[inst.imm].bits ? values[inst.a] : values[inst.b]

            case .Call, .CallIndirect:
                var target = inst.a
                if inst.op == .CallIndirect
                {
                    let address = values[inst.a].bits
                    if address < FirstFunction or (address - FirstFunction) / 16 >= .module.functions.count
                    {
                        .stop("a call to nothing")
                        break
                    }

                    target = cast(u32, (address - FirstFunction) / 16)
                }

                var passed: Array!{WatchedValue}
                for i in inst.imm
                {
                    passed.add(values[function.arguments[inst.b + i]])
                }

                if trust == .Strict and
                   .trusts[target] != .Strict and
                   .kinds[target] == .Plain and
                   not .checkPassed(passed.toSlice())
                {
                    break
                }

                let result = .call(target, passed.toSlice())
                if inst.dst != NoValue
                {
                    values[inst.dst] = {clip(function.values[inst.dst], result.bits), result.stamp}
                }

            case .HostAddress:
                values[inst.dst] = {}

            case .CallHost:
                let name = .module.hosts[inst.a].name.toString()
                .stop(name == "Swag.__StopWithPanic" ? StoppedByCheck : name)

            case .LoadThread, .MulAddF, .Vector, .Packed, .Breakpoint:
                .stop("an operation that is not watched")

            default:
                let left  = values[inst.a]
                let right = inst.b != NoValue ? values[inst.b] : WatchedValue{}
                if (inst.op == .DivU or inst.op == .DivS or inst.op == .RemU or inst.op == .RemS) and right.bits == 0
                {
                    .stop("a division by zero")
                    break
                }

                let bits = clip(function.values[inst.dst], compute(inst.op, type, function.values[inst.a], left.bits, right.bits))
                values[inst.dst] = {bits, inst.op == .Add or inst.op == .Sub ? Math.max(left.stamp, right.stamp) : 0}
            }
        }

        return {}
    }

    // Judges the views that a call gives to a trusted function, which reads them.
    private mtd checkPassed(arguments: [..] const WatchedValue)->bool
    {
        for item in arguments where item.stamp != 0 and item.bits - .base < .top
        {
            let cell = .cells.opIndexPtr((item.bits - .base) / 4)
            if cell.isFree or cell.ended > item.stamp
            {
                .report(cell.isFree ? .Released : .EndedView)
                return false
            }
        }

        return true
    }

    private mtd runAtomic(inst: *const IrInst, values: [..] WatchedValue, trust: WatchedTrust)
    {
        let type  = inst.type
        let place = values[inst.a]
        if not .access(place, widthOf(type), trust, inst.op != .AtomicLoad, true)
        {
            return
        }

        var old: u64
        Memory.copy(ref old, cast([*] const u8, place.bits), widthOf(type))
        let given = inst.b != NoValue ? values[inst.b].bits : 0
        var next  = old
        switch inst.op
        {
        case .AtomicAdd:     next = old + given
        case .AtomicAnd:     next = old & given
        case .AtomicOr:      next = old | given
        case .AtomicXor:     next = old ^ given
        case .AtomicStore, .AtomicExchange: next = given
        case .AtomicCompare: next = old == values[inst.imm].bits ? given : old
        default:             break
        }

        Memory.copy(cast([*] u8, place.bits), ref next, widthOf(type))
        if inst.dst != NoValue
        {
            values[inst.dst] = {old, 0}
        }
    }
}

private func trustOf(name: string)->WatchedTrust
{
    if name == "func" or Utf8.startsWith(name, "Attack.")
    {
        return .Strict
    }

    for prefix in ["Swag.", "TaskGroup.", "AtomicValue.", "Error."] where Utf8.startsWith(name, prefix)
    {
        return .Runtime
    }

    return .Trusted
}
