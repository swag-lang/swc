#global internal
#global namespace Semantic

using Core

// Gives the interpreter some functions of Windows when the compiler runs on another system, where its libraries are not.
//
// A program can keep the date of its compilation, or prepare a table with what allocates memory. An evaluation has one
// thread, so a lock is always free. What a program does with files, threads and windows stays refused.
func bindWindows(program: *Program, interpreter: *Interpreter, memory: *CompilerMemory)
{
    if program.system != .Windows or #os == .Windows
    {
        return
    }

    for ref host, i in program.module.hosts where host.library.length != 0 and not host.isIndirect and not host.isWindows
    {
        let index = cast(u32, i)
        switch host.name.toString()
        {
        case "AcquireSRWLockExclusive", "AcquireSRWLockShared", "ReleaseSRWLockExclusive", "ReleaseSRWLockShared":
            interpreter.bindHost(index, func(_) {})

        case "TryAcquireSRWLockExclusive", "TryAcquireSRWLockShared":
            interpreter.bindHost(index, func(call) { call.result = 1 })

        case "GetLocalTime":  interpreter.bindHost(index, func|memory|(call) { writeClock(call, memory, Time.DateTime.now()) })
        case "GetSystemTime": interpreter.bindHost(index, func|memory|(call) { writeClock(call, memory, Time.DateTime.utcNow()) })
        case "VirtualAlloc":  interpreter.bindHost(index, func|memory|(call) { call.result = reservePages(call, memory) })
        case "VirtualFree":   interpreter.bindHost(index, func|memory|(call) { call.result = freePages(call, memory) })

        case "TlsAlloc", "FlsAlloc":
            interpreter.bindHost(index, func|memory|(call)
            {
                memory.slots.add(0)
                call.result = memory.slots.count - 1
            })

        case "TlsFree", "FlsFree":
            interpreter.bindHost(index, func(call) { call.result = 1 })

        case "TlsGetValue", "FlsGetValue":
            interpreter.bindHost(index, func|memory|(call)
            {
                let slot = call.arguments[0]
                call.result = slot < memory.slots.count ? memory.slots[slot] : 0
            })

        case "TlsSetValue", "FlsSetValue":
            interpreter.bindHost(index, func|memory|(call)
            {
                let slot = call.arguments[0]
                if slot < memory.slots.count
                {
                    memory.slots[slot] = call.arguments[1]
                    call.result        = 1
                }
            })

        default:
            break
        }
    }
}

// Writes a `SYSTEMTIME` where a call asks for it.
private func writeClock(call: *InterpreterHostCall, memory: *CompilerMemory, now: Time.DateTime)
{
    memory.hasClock = true
    let fields = [now.year, now.month, cast(u16, now.dayOfWeek()), now.day, now.hour, now.minute, now.second, now.millisecond]
    let place  = call.interpreter.readable(call.arguments[0], #sizeof(fields))
    if place == null
    {
        call.stops = true
        return
    }

    Swag.memcpy(cast #unconst ([*] u8, place), ref fields, #sizeof(fields))
}

// Reserves pages, or gives back the address of those that a call only makes ready.
private func reservePages(call: *InterpreterHostCall, memory: *CompilerMemory)->u64
{
    const MemoryLimit = 4096_u64 * 1024 * 1024

    let address = call.arguments[0]
    let size    = call.arguments[1]
    if address != 0
    {
        return address
    }

    var total = size
    for ref known in memory.pages
    {
        total += known.size
    }

    if size == 0 or size > MemoryLimit or total > MemoryLimit
    {
        return 0
    }

    var pages = catch ExecutableMemory.reserve(size)
    {
        return 0
    }

    let start = cast(u64, pages.pages)
    call.interpreter.allowMemory(unwrap pages.pages, size)
    memory.pages.add(#move pages)
    return start
}

// Clears the pages that a call no longer needs, or gives all those of a reservation back.
private func freePages(call: *InterpreterHostCall, memory: *CompilerMemory)->u64
{
    const Decommit = 0x4000

    let address = call.arguments[0]
    let size    = call.arguments[1]
    if call.arguments[2] == Decommit
    {
        let place = call.interpreter.readable(address, size)
        if place == null
        {
            return 0
        }

        Memory.clear(cast #unconst ([*] u8, place), size)
        return 1
    }

    for i in memory.pages.count where cast(u64, memory.pages[i].pages) == address
    {
        call.interpreter.forbidMemory(cast([*] const void, unwrap memory.pages[i].pages))
        memory.pages.removeAt(i)
        return 1
    }

    return 0
}
