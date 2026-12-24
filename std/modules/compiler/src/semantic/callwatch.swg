#global internal
#global namespace Semantic

using Core

// Bytes of the instructions of one function.
private const WatchSize = 32_u64

// Tells which functions of the libraries a run of machine code called, or gave the address of to one that called it.
//
// The code gets the address of a few instructions instead of the one of the function. They set a byte, then jump to
// the function with every argument in place. They use `r11`, which no convention of calls gives a meaning.
#[Swag.NoCopy]
struct CallWatch
{
    private
    {
        memory: ExecutableMemory
        called: Array!{u8}     // One byte for each function
        count:  u64            // Number of functions that have their instructions
    }
}

impl CallWatch
{
    // Prepares the watch of `count` functions at most. Returns false when the system gives no memory for it.
    mtd open(count: u64)->bool
    {
        let size   = ExecutableMemory.toPages(Math.max(count, 1) * WatchSize)
        var memory = catch ExecutableMemory.reserve(size)
        {
            return false
        }

        .memory = #move memory
        .called.resize(count)
        return true
    }

    // Returns the address that stands for the function at `address`.
    mtd add(address: *const void)->*const void
    {
        const SetByte: [4] u8 = [0x41, 0xC6, 0x03, 0x01]     // mov byte ptr [r11], 1
        const Leave:   [3] u8 = [0x41, 0xFF, 0xE3]           // jmp r11
        let start = unwrap .memory.pages + .count * WatchSize
        writeMove(start, cast(u64, .called.storage() + .count))
        Memory.copy(start + 10, ref SetByte[0], 4)
        writeMove(start + 14, cast(u64, address))
        Memory.copy(start + 24, ref Leave[0], 3)
        .count += 1
        return cast(*const void, start)
    }

    // Ends the list, after which the code can run.
    mtd close()->bool
    {
        catch .memory.protect(.memory.size)
        {
            return false
        }

        return true
    }

    // Returns whether the function that was added at this place of the list was called.
    mtd const wasCalled(place: u64)->bool => .called[place] != 0

    // Writes `mov r11, value`.
    private func writeMove(target: [*] u8, value: u64)
    {
        target[0] = 0x49
        target[1] = 0xBB
        Memory.copy(target + 2, cast([*] const u8, ref value), 8)
    }
}
