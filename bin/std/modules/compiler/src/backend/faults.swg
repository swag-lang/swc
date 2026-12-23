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

// Finds what stops the program whose code is at `instruction`. The handler of the system calls it, so it
// neither allocates nor locks.
func resumptionOf(kind: FaultKind, instruction, address: u64)->Resumption
{
    const NullPages = 0x1_0000_u64     // The system never gives the first addresses

    for ref place in g_Maps
    {
        let known = Swag.atomicLoad(place)
        if known == 0
        {
            continue
        }

        let map = cast(*FaultMap, known)
        if instruction < map.code + map.first or instruction >= map.code + map.end
        {
            continue
        }

        let code = kind == .Divide ? IrTrap.DivideByZero : address < NullPages ? .NullAddress : .BadAddress
        let site = unwrap map.known
        site.code     = cast(u8, code)
        site.position = positionAt(map, cast(u32, instruction - map.code))
        return {map.code + map.routine, site.code, site.position, map.site}
    }

    return {}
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
