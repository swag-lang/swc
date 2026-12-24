#global internal

using Core

#static if #os == Swag.TargetOs.Windows
{
    #[Swag.Foreign(module: "kernel32", link: "kernel32", callconv: .C)]
    {
        private func VirtualAlloc(address: maybe *void, size: u64, kind, protection: u32)->maybe *void
        private func VirtualFree(address: *void, size: u64, kind: u32)->s32
        private func VirtualProtect(address: *void, size: u64, protection: u32, previous: *u32)->s32
        private func GetCurrentProcess()->maybe *void
        private func FlushInstructionCache(process: maybe *void, address: *const void, size: u64)->s32
        private func RtlAddFunctionTable(table: *const void, count: u32, start: u64)->u8
        private func RtlDeleteFunctionTable(table: *const void)->u8
    }
}
else
{
    #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
    {
        private func mmap(address: maybe *void, size: u64, protection, flags, descriptor: s32, offset: s64)->maybe *void
        private func munmap(address: *void, size: u64)->s32
        private func mprotect(address: *void, size: u64, protection: s32)->s32
        private func getpagesize()->s32
    }
}

// Owns pages that first hold data, then code. No page is ever writable and executable at once.
#[Swag.NoCopy]
struct ExecutableMemory
{
    pages:  maybe [*] u8
    size:   u64
    tables: Array!{u64}     // Addresses of the tables that Windows knows
}

impl ExecutableMemory
{
    mtd opDrop() { .release() }

    // Leaves the memory to the process, which keeps it until it ends.
    mtd forget()
    {
        .pages = null
        .size  = 0
        .tables.clear()
    }

    // Tells Windows how to leave the functions of the code at `first`, whose table is at `table`. Without it, neither
    // a trace of the stack nor an exception goes past them.
    mtd describe(first, table: u64, count: u32)
        where ends .tables
    {
        #static if #os == Swag.TargetOs.Windows
        {
            let start = cast(u64, unwrap .pages) + first
            if count != 0 and RtlAddFunctionTable(cast(*const void, start + table), count, start) != 0
            {
                .tables.add(start + table)
            }
        }
        else
        {
            discard first
            discard table
            discard count
        }
    }

    // Returns the size of a page.
    func pageSize()->u64
    {
        #static if #os == Swag.TargetOs.Windows
        {
            return 4096
        }
        else
        {
            return cast(u64, getpagesize())
        }
    }

    // Returns the size of the whole pages that hold `size` bytes.
    func toPages(size: u64)->u64 => (size + pageSize() - 1) & ~(pageSize() - 1)

    // Reserves `size` zero bytes that can be written.
    func reserve(size: u64)->ExecutableMemory fail
    {
        var result: #returntype
        #static if #os == Swag.TargetOs.Windows
        {
            const CommitAndReserve = 0x3000_u32
            const ReadWrite        = 0x04_u32
            let pages = VirtualAlloc(null, size, CommitAndReserve, ReadWrite)
            if not pages
            {
                fail Swag.SystemError{"the system refused memory for compiled code"}
            }

            result.pages = cast([*] u8, pages)
        }
        else
        {
            const ReadWrite        = 3_s32
            const PrivateAnonymous = 0x22_s32
            let pages = mmap(null, size, ReadWrite, PrivateAnonymous, -1, 0)
            if not pages or cast(s64, pages) == -1
            {
                fail Swag.SystemError{"the system refused memory for compiled code"}
            }

            result.pages = cast([*] u8, pages)
        }

        result.size = size
        return result
    }

    // Makes `size` bytes executable from the page at `first`, and no longer writable.
    mtd protect(size: u64, first = 0_u64) fail
    {
        let pages = unwrap .pages + first
        #static if #os == Swag.TargetOs.Windows
        {
            const ExecuteRead = 0x20_u32
            var previous: u32
            let isDone = VirtualProtect(pages, size, ExecuteRead, ref previous) != 0
            discard FlushInstructionCache(GetCurrentProcess(), pages, size)
        }
        else
        {
            const ExecuteRead = 5_s32
            let isDone = mprotect(pages, size, ExecuteRead) == 0
        }

        if not isDone
        {
            fail Swag.SystemError{"the system refused to make compiled code executable"}
        }
    }

    // Makes the pages of the first `size` bytes readable only.
    #static if #os == Swag.TargetOs.Linux
    {
        mtd disarm(size: u64)
        {
            const ReadOnly = 1_s32
            discard mprotect(unwrap .pages, size & ~(pageSize() - 1), ReadOnly)
        }
    }

    // Gives the pages back to the system.
    mtd release()
    {
        let pages = .pages
        if not pages
        {
            return
        }

        #static if #os == Swag.TargetOs.Windows
        {
            const Release = 0x8000_u32
            for table in .tables
            {
                discard RtlDeleteFunctionTable(cast(*const void, table))
            }

            .tables.clear()
            discard VirtualFree(pages, 0, Release)
        }
        else
        {
            discard munmap(pages, .size)
        }

        .pages = null
        .size  = 0
    }
}
