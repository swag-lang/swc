#global internal
#global if #os == Swag.TargetOs.Windows
#global namespace Driver

using Core

#[Swag.Foreign(module: "kernel32", link: "kernel32", callconv: .C)]
{
    private func VirtualAlloc(address: maybe *void, size: u64, kind, protection: u32)->maybe *void
    private func VirtualFree(address: *void, size: u64, kind: u32)->s32
    private func CreateFileW(path: [*] const u16, access, share: u32, attributes: maybe *void, creation, flags: u32, pattern: u64)->u64
    private func CreateFileMappingW(file: u64, attributes: maybe *void, protection, sizeHigh, sizeLow: u32, name: maybe [*] const u16)->u64
    private func MapViewOfFileEx(mapping: u64, access, offsetHigh, offsetLow: u32, size: u64, address: maybe *void)->maybe *void
    private func UnmapViewOfFile(address: *const void)->s32
    private func CloseHandle(handle: u64)->s32
    private func GetModuleHandleA(name: maybe [*] const u8)->u64
}

// Returns a number that is only the same when the addresses of the compiler are the same.
func placeOfCompiler()->u64
{
    // The system can move the program and its own libraries each time it starts.
    const Kernel = "kernel32.dll\0"
    let places = Format.toString("% %", GetModuleHandleA(null), GetModuleHandleA(Kernel.buffer))
    return Hash.xxHash64(cast([..] const u8, places.toString()))
}

// Takes `size` bytes at `place` for this process, without any memory. Returns zero when something has them.
func reserveHeld(place, size: u64)->u64
{
    const Reserve  = 0x2000_u32
    const NoAccess = 1_u32
    return cast(u64, VirtualAlloc(cast(*void, place), size, Reserve, NoAccess))
}

// Gives back what [[reserveHeld]] or [[mapHeld]] took.
func releaseHeld(place: u64, _: u64)
{
    // The first one refuses the view of a file.
    const Release = 0x8000_u32
    if VirtualFree(cast(*void, place), 0, Release) == 0
    {
        discard UnmapViewOfFile(cast(*void, place))
    }
}

// Makes `size` bytes usable at `place`.
func commitHeld(place, size: u64)->bool
{
    const Commit    = 0x1000_u32
    const ReadWrite = 4_u32
    return VirtualAlloc(cast(*void, place), size, Commit, ReadWrite) != null
}

// Gives whole pages back to the system. They can still be read and written, but have nothing certain in them.
//
// This system keeps them. `DiscardVirtualMemory` took most of the time of the build that makes a memory, 38 of its
// 47 seconds for swagscope, and lowered the memory that this build holds by a few percent.
func emptyHeld(address, size: u64)
{
    discard address
    discard size
}

// Puts a file at `place`, in place of the `size` bytes that it was written from.
//
// This system can only do it once the place is free, and nothing would be left there if it refused the file: the memory
// stays as it is.
func followHeld(path: string, place, size: u64)
{
    discard path
    discard place
    discard size
}

// Puts a file at `place`. What this process writes there stays in it.
//
// Only the bytes of the file are taken: the system never puts anything after them by itself.
func mapHeld(path: string, place: u64, _: u64, _: u64)->bool
{
    const Read      = 0x8000_0000_u32
    const ShareAll  = 7_u32
    const Existing  = 3_u32
    const Invalid   = Swag.U64.Max
    const WriteCopy = 8_u32
    const Copy      = 1_u32
    let name = Utf16.toZeroTerminated(path)
    let file = CreateFileW(name.storage(), Read, ShareAll, null, Existing, 0, 0)
    if file == Invalid
    {
        return false
    }

    let mapping = CreateFileMappingW(file, null, WriteCopy, 0, 0, null)
    discard CloseHandle(file)
    if mapping == 0
    {
        return false
    }

    // The view keeps the file open. It is refused when something has the place.
    let found = MapViewOfFileEx(mapping, Copy, 0, 0, 0, cast(*void, place))
    discard CloseHandle(mapping)
    return found != null
}
