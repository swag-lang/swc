#global internal
#global if #os == Swag.TargetOs.Linux
#global namespace Driver

using Core

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
{
    private func mmap(address: maybe *void, size: u64, protection, flags, descriptor: s32, offset: s64)->maybe *void
    private func munmap(address: *void, size: u64)->s32
    private func mprotect(address: *void, size: u64, protection: s32)->s32
    private func madvise(address: *void, size: u64, advice: s32)->s32
}

private const ReadWrite = 3_s32

// Returns a number that is only the same when the addresses of the compiler are the same, or zero when it is not known.
func placeOfCompiler()->u64
{
    // The program is never moved. The number is the one of this start of the system, as a file that was not whole on the
    // disk when it stopped belongs to another one.
    let boot = catch File.readAllBytes("/proc/sys/kernel/random/boot_id") { return 0 }
    return Hash.xxHash64(boot.toSlice())
}

// Takes `size` bytes at `place` for this process, without any memory. Returns zero when something has them.
func reserveHeld(place, size: u64)->u64
{
    const None = 0_s32
    const PrivateUnused = 0x10_4022_s32     // Private, anonymous, without a reserve, and never over something else
    let found = cast(u64, mmap(cast(*void, place), size, None, PrivateUnused, -1, 0))
    if found == place
    {
        return place
    }

    if found != Swag.U64.Max
    {
        // An old system only takes the address as an advice.
        releaseHeld(found, size)
    }

    return 0
}

// Gives back what [[reserveHeld]] or [[mapHeld]] took.
func releaseHeld(place, size: u64) { discard munmap(cast(*void, place), size) }

// Makes `size` bytes usable at `place`.
func commitHeld(place, size: u64)->bool => mprotect(cast(*void, place), size, ReadWrite) == 0

// Gives whole pages back to the system. They can still be read and written, but have nothing certain in them.
func emptyHeld(address, size: u64)
{
    const DontNeed = 4_s32
    discard madvise(cast(*void, address), size, DontNeed)
}

// Puts a file at `place`, in place of the `size` bytes that it was written from. The pages that nothing looks at any
// more then take no memory.
func followHeld(path: string, place, size: u64)
{
    const PrivateFixed = 0x12_s32
    var stream = catch File.openRead(path)
    {
        return
    }
    let file   = catch stream.nativeFileDescriptor()
    {
        return
    }
    discard mmap(cast(*void, place), size, ReadWrite, PrivateFixed, file, 0)
}

// Puts a file of `size` bytes at `place`, where no more than `room` bytes are taken. What this process writes there
// stays in it.
func mapHeld(path: string, place, size, room: u64)->bool
{
    const PrivateFixed = 0x12_s32
    var stream = catch File.openRead(path) { return false }
    let file   = catch stream.nativeFileDescriptor() { return false }
    if reserveHeld(place, room) == 0
    {
        return false
    }

    // The pages come when something looks at them.
    if cast(u64, mmap(cast(*void, place), size, ReadWrite, PrivateFixed, file, 0)) != place
    {
        releaseHeld(place, room)
        return false
    }

    return true
}
