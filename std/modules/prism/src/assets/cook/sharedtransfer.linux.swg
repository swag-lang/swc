#global if #os == Swag.TargetOs.Linux
#global internal
#global namespace Cook

using Core, Swag

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
private func posix_fallocate(fd: s32, offset, length: s64)->s32

#[Swag.NoCopy]
struct SharedTransfer
{
    block: maybe *SharedTransferBlock
    name:  String
}

impl SharedTransfer
{
    func open(id: string, create: bool)->SharedTransfer fail
    {
        let name = Format.toString("/%", id)
        let flags = Linux.O_RDWR | Linux.O_CLOEXEC | (create ? Linux.O_CREAT | Linux.O_EXCL : 0)
        let fd = Linux.shm_open(name.storage(), flags, 0x180)
        if fd < 0
        {
            try Errors.failLinuxError(Linux.errno())
        }
        defer discard Linux.close(fd)

        var result: #returntype
        if create
        {
            result.name = name
            // Reserve the pages now so a full memory filesystem fails before either process
            // can fault on a mapped page.
            let error = posix_fallocate(fd, 0, #sizeof(SharedTransferBlock))
            if error
            {
                try Errors.failLinuxError(error)
            }
        }
        else
        {
            var info: Linux.stat
            if Linux.fstat(fd, ref info) != 0
            {
                try Errors.failLinuxError(Linux.errno())
            }
            if info.st_size != #sizeof(SharedTransferBlock)
            {
                fail Errors.InvalidFormatError{}
            }

            // Both processes now hold the object. Remove its name even if the worker is killed
            // during a remote transfer.
            discard Linux.shm_unlink(name.storage())
        }

        let view = Linux.mmap(null, #sizeof(SharedTransferBlock), Linux.PROT_READ | Linux.PROT_WRITE, Linux.MAP_SHARED, fd, 0)
        if not view or cast(s64, view) == -1
        {
            try Errors.failLinuxError(Linux.errno())
        }
        result.block = assume cast(*SharedTransferBlock, view)
        return #move result
    }

    mtd signal(value: u32)
    {
        let block = unwrap .block
        block.ready.storeRelease(value)
        // The views have different addresses in each process, so use a
        // process-shared futex on the first word of the mapped block.
        discard Linux.syscall(Linux.SYS_futex, cast(*u32, ref block.ready), 1_s32, 1_u32)
    }

    mtd waitForChange(observed: u32, milliseconds: u32)
    {
        let block = unwrap .block
        let timeout = Linux.timespec{tv_sec: 0, tv_nsec: cast(s64, milliseconds) * 1_000_000}
        discard Linux.syscall(Linux.SYS_futex, cast(*u32, ref block.ready), 0_s32, observed, ref timeout)
    }

    mtd opDrop()
    {
        if .block
        {
            discard Linux.munmap(.block, #sizeof(SharedTransferBlock))
        }
        if not .name.isEmpty()
        {
            discard Linux.shm_unlink(.name.storage())
        }
    }
}
