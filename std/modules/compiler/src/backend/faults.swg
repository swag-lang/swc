#global internal
#global namespace Faults

using Core

// Tells which part of the sources each place of a compiled program comes from.
//
// It belongs to a [[Compiler.JitProgram]] and does not move while it is registered.
struct FaultMap
{
    lines:   Array!{Native.LineRow}     // In the order of the code
    code:    u64                        // Address of the code
    first:   u32                        // Offset of the first function, after the shared routines
    end:     u32                        // Offset of what follows the last one
    routine: u32                        // Offset of the routine that stops the program
    site:    u32                        // Number of the trap site that receives the place of a fault
    known:   maybe *X64.TrapSite        // This site
    entries: Array!{u32}                // Offset of the entry of each function
    context: u64                        // Address of the [[X64.Context]] of the program

    isAbandoned: u32     // Nothing waits for the program any more: a thread that runs it sleeps
}

// States what the processor could not do.
enum FaultKind
{
    Address     // It used an address that the process does not have
    Divide      // It divided an integer by zero
}

// Tells where to go on after a fault, and with which arguments.
struct Resumption
{
    routine:  u64     // Address to run, on the same stack; zero when the fault is not the one of a program
    code:     u64     // First argument
    position: u64     // Second argument
    site:     u64     // Third argument, and result register
}

// Programs that run in this process. A handler reads them without a lock.
private var g_Maps:  [256] u64
private var g_Count: u32
private var g_Lock:  Swag.Mutex

// Lets a program stop on the faults of its code, until [[forget]]. Past the limit, a fault ends the process.
func remember(map: *FaultMap)
{
    g_Lock.lock()
    defer g_Lock.unlock()
    g_Count += 1
    if g_Count == 1
    {
        install()
    }

    for ref place in g_Maps where deref place == 0
    {
        discard Swag.atomicExchange(place, cast(u64, map))
        return
    }
}

func forget(map: *FaultMap)
{
    g_Lock.lock()
    defer g_Lock.unlock()
    for ref place in g_Maps where deref place == cast(u64, map)
    {
        discard Swag.atomicExchange(place, 0)
        break
    }

    g_Count -= 1
    if g_Count == 0
    {
        uninstall()
    }
}

// Returns whether `instruction` belongs to a program that was abandoned. The handler of the system calls it.
#[Swag.Safety(.All, false)]
func isAbandoned(instruction: u64)->bool
{
    for ref place in g_Maps
    {
        let known = Swag.atomicLoad(place)
        if known == 0
        {
            continue
        }

        let map = cast(*FaultMap, known)
        if Swag.atomicLoad(ref map.isAbandoned) != 0 and
           instruction >= map.code and
           instruction < map.code + map.end
        {
            return true
        }
    }

    return false
}

// Finds what stops the program whose code is at `instruction`, or called the function that is there and that no
// program has. `stack` is the address of the last word on the stack.
//
// The handler of the system calls it, so it neither allocates nor locks.
#[Swag.Safety(.All, false)]
func resumptionOf(kind: FaultKind, instruction, address, stack: u64)->Resumption
{
    const NullPages = 0x1_0000_u64     // The system never gives the first addresses

    var found: maybe *FaultMap
    var at     = instruction
    var caller = Swag.U64.Max
    for ref place in g_Maps
    {
        let known = Swag.atomicLoad(place)
        if known == 0
        {
            continue
        }

        let map = cast(*FaultMap, known)
        if instruction >= map.code + map.first and instruction < map.code + map.end
        {
            found = map
            at    = instruction
            break
        }

        // The last call that a program made is the closest one on the stack.
        let word = map.findCaller(stack)
        if word < caller
        {
            found  = map
            caller = word
            at     = deref cast(*const u64, word) - 1
        }
    }

    if let map = found
    {
        let code = kind == .Divide ? IrTrap.DivideByZero : address < NullPages ? .NullAddress : .BadAddress
        let site = unwrap map.known
        site.code = cast(u8, code)
        for entry, i in map.entries where entry <= at - map.code
        {
            site.function = cast(u32, i)
        }

        site.position = positionAt(map, cast(u32, at - map.code))
        return {map.code + map.routine, site.code, site.position, map.site}
    }

    return {}
}

// Highest part of the stack to search for the place of the program that called a function outside of it.
private const SearchSize = 8 * 1024 * 1024_u64

private impl FaultMap
{
    // Returns the address of the word of the stack where the last call out of the program must return, or `U64.Max`.
    #[Swag.Safety(.All, false)]
    mtd const findCaller(stack: u64)->u64
    {
        let context = cast(*const X64.Context, .context)
        var top     = context.entry >= stack ? context.entry : Swag.U64.Max
        for i in X64.ThreadEntries
        {
            let other = context.threads[i]
            if other >= stack and other < top
            {
                top = other
            }
        }

        if top - stack > SearchSize or stack & 7 != 0
        {
            return Swag.U64.Max
        }

        var at = stack
        while at < top
        {
            let value = deref cast(*const u64, at)
            if value >= .code + .first + 8 and
               value < .code + .end and
               isAfterCall(cast([*] const u8, value - 8))
            {
                return at
            }

            at += 8
        }

        return Swag.U64.Max
    }
}

// Returns whether an instruction that calls a function ends after eight bytes.
#[Swag.Safety(.All, false)]
private func isAfterCall(bytes: [*] const u8)->bool
{
    if bytes[3] == 0xE8
    {
        return true
    }

    // The forms through a register or the memory take two to seven bytes.
    for i in 1 to 6 where i != 3
    {
        if bytes[i] == 0xFF and (bytes[i + 1] >> 3) & 7 == 2
        {
            return true
        }
    }

    return false
}

// Returns the position of the last row that starts at `offset` or before.
private func positionAt(map: *const FaultMap, offset: u32)->u32
{
    let lines = map.lines.storage()
    var low   = 0_u64
    var high  = map.lines.count
    while low < high
    {
        let middle = (low + high) / 2
        if lines[middle].at <= offset
        {
            low = middle + 1
        }
        else
        {
            high = middle
        }
    }

    return low == 0 ? NoValue : lines[low - 1].position
}
