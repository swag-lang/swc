#global internal
#global namespace Cook

using Core, Swag

private const SharedOwnerArgument = "--prism-shared-cook-owner"
private const SharedWorkerArgument = "--prism-shared-cook-worker"
private const SharedCancel = "cancel"
private const SharedRemote = "remote"
private const SharedComplete = "complete"

// One process writes the block while it is empty, the other reads it while it is ready.
// The acquire and release on each handoff also protect the size and contents.
struct SharedTransferBlock
{
    ready: Swag.AtomicValue!{u32}
    count: u64
    total: u64       // Size of a download, published with its first block.
    compressed: bool // Whether the download was expanded from the shared representation.
    bytes: [SharedBlockBytes] u8
}

#init
{
    let args = Env.arguments()
    if args.count == 16
    {
        if args[1] == SharedOwnerArgument
        {
            Env.exit(catch superviseSharedJob(args) orelse 1)
        }
        if args[1] == SharedWorkerArgument
        {
            let result = catch executeSharedJob(args) orelse 1
            if result == 0
            {
                catch File.writeAllBytes(Path.combine(args[2], SharedComplete), "") { Env.exit(1) }
            }
            Env.exit(result)
        }
    }
}

internal impl CacheTier
{
    // The executor only accesses local files and its child process. The mount can leave any
    // filesystem call blocked, including opening or deleting a file.
    mtd runSharedJob(job: *TierJob) fail
    {
        if .sharedCancelled(job)
        {
            return
        }

        let control = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString(".prism-cook-io-%", Guid128.random()))
        try Directory.create(control)
        defer catch Directory.delete(control, true)
        #static if #os == Swag.TargetOs.Linux
        {
            // Temporary storage can be shared by multiple accounts.
            if Linux.chmod(control.storage(), 0x1C0) != 0
            {
                try Errors.failLinuxError(Linux.errno(), control)
            }
        }
        defer .wasRemote = .wasRemote or File.exists(Path.combine(control, SharedRemote))
        let sends = job.kind == .Write
        let receives = job.kind == .Find and (job.whole or not job.producer)
        var transfer: SharedTransfer
        if sends or receives
        {
            transfer = try SharedTransfer.open(Path.fileName(control) orelse "", create: true)
        }
        if .sharedCancelled(job)
        {
            return
        }

        let kind = job.kind == .Find ? "find" : job.kind == .Write ? "write" : "clean"
        let producer = Format.toString("%", job.producer)
        let key = Format.toString("%", job.key)
        let length = Format.toString("%", sends ? job.bytes.count : 0)
        let target = job.kind == .Clean ? .path.toString() : job.path.toString()
        let codec = Format.toString("%", cast(u32, job.compression))
        let args: [15] string = [SharedOwnerArgument, control, .path, target, .sharedJournal,
                                 kind, producer, key, job.whole ? "1" : "0", .wasRemote ? "1" : "0",
                                 .access != .Read ? "1" : "0", length, Env.sandboxRoot(), Env.corpusRoot(), codec]
        var owner = try startSharedProcess(args)
        defer if owner.isRunning()
        {
            discard catch File.writeAllBytes(Path.combine(control, SharedCancel), "")
            if not (catch owner.tryWaitForExit(250_ms) orelse false)
            {
                catch owner.kill()
            }
        }

        var supplied = 0_u64
        while true
        {
            if .sharedCancelled(job)
            {
                return
            }

            if let block = transfer.block
            {
                let ready = block.ready.loadAcquire()
                if sends and not ready and supplied < job.bytes.count
                {
                    let count = Math.min(SharedBlockBytes, job.bytes.count - supplied)
                    sendSharedBlock(block, job.bytes.toSlice()[supplied until supplied + count])
                    supplied += count
                }
                else if receives and ready
                {
                    if not block.count or block.count > SharedBlockBytes or
                       job.bytes.count > block.total or block.count > block.total - job.bytes.count
                    {
                        return
                    }
                    if block.compressed and not job.bytes.count and not job.reserveSharedDownload(block.total)
                    {
                        return
                    }
                    job.bytes.add(block.bytes[until block.count])
                    block.ready.storeRelease(0)
                }
            }

            if try owner.tryWaitForExit(1_ms)
            {
                break
            }
        }

        if owner.exitCode() != 0 or not File.exists(Path.combine(control, SharedComplete))
        {
            return
        }

        switch job.kind
        {
        case .Write: job.written = true
        case .Find:
            if receives
            {
                let block = unwrap transfer.block
                if not job.bytes.count or job.bytes.count != block.total
                {
                    return
                }
                if job.producer
                {
                    job.verifyPack()
                    return
                }
            }
            job.found = true
        case .Clean: break
        }
    }

    private mtd sharedCancelled(job: *TierJob)->bool
    {
        scope
        {
            Sync.scopedLock(ref .mutex)
            if .closeAt and monotonicMilliseconds() >= .closeAt
            {
                return true
            }
        }

        Sync.scopedLock(ref job.mutex)
        return job.kind == .Find and job.abandoned
    }
}

private func sendSharedBlock(block: *SharedTransferBlock, bytes: [..] const u8)
{
    Slice.copy(block.bytes[until bytes.count], bytes)
    block.count = bytes.count
    block.ready.storeRelease(1)
}

private func startSharedProcess(args: [..] const string)->Env.Process fail
{
    let image = try Env.Process.currentExecutablePath()
    return try Env.startProcess({fileName: image, arguments: args, consoleWindow: false,
                                 standardInput: .Discard, standardOutput: .Discard, standardError: .Discard})
}

private func superviseSharedJob(args: [..] const string)->s32 fail
{
    var childArgs: Array!{string}
    childArgs.add(SharedWorkerArgument)
    childArgs.add(args[2 to])
    let cancel = Path.combine(args[2], SharedCancel)
    var child = try startSharedProcess(childArgs.toSlice())
    while not try child.tryWaitForExit(20_ms)
    {
        if File.exists(cancel) or not Directory.exists(args[2])
        {
            catch child.kill()
            discard catch child.tryWaitForExit(150_ms)
            // The child can still be in the kernel after termination was requested. Exit
            // this supervisor without registering that child with Core's shutdown reaper.
            Env.exit(1)
        }
    }

    return child.exitCode()
}

private func executeSharedJob(args: [..] const string)->s32 fail
{
    if args[13].count
    {
        try Env.enterSandbox(args[13])
    }
    if args[14].count
    {
        try Env.grantCorpus(args[14])
    }

    let control = args[2]
    let directory = args[3]
    let path = args[4]
    let journal = args[5]
    let mounted = Path.combine(journal, SharedRemote)
    let remote = Directory.isRemote(directory)
    if not remote and (args[10] == "1" or File.exists(mounted))
    {
        return 1
    }
    if remote
    {
        discard try File.writeAllBytes(Path.combine(control, SharedRemote), "")
    }

    if args[11] == "1"
    {
        if args[6] == "clean"
        {
            // A killed worker can retain its lease until an interrupted filesystem call
            // unwinds. Give it time to release the lease when the share comes back.
            let started = monotonicMilliseconds()
            while cleanSharedStages(directory, journal, remote) and monotonicMilliseconds() - started < 2000
            {
                Threading.Thread.sleep(50_ms)
            }
        }
        else
        {
            discard cleanSharedStages(directory, journal, remote)
        }
    }
    let transferId = Path.fileName(control) orelse ""
    switch args[6]
    {
    case "clean":
        return 0
    case "write":
        let size = try StrConv.toU64(args[12])
        if not size
        {
            return 1
        }
        let codec = try sharedCompression(try StrConv.toU32(args[15]))
        let transfer = try SharedTransfer.open(transferId, create: false)
        let block = unwrap transfer.block
        let write = func|block, size, control, codec|(file: *File.FileStream) fail
        {
            try writeSharedPackHeader(file, codec, size)
            var remaining = size
            while remaining
            {
                try waitSharedBlock(block, 1, control)
                let count = block.count
                if count != Math.min(SharedBlockBytes, remaining)
                {
                    fail Errors.InvalidFormatError{}
                }
                try writeSharedPackBlock(file, codec, block.bytes[until count])
                block.ready.storeRelease(0)
                remaining -= count
            }
        }
        try publishSharedStage(path, directory, journal, remote, write)
        return 0
    case "find":
        var job = TierJob{kind: .Find, path: path, producer: try StrConv.toU64(args[7]),
                          key: try StrConv.toU64(args[8]), whole: args[9] == "1"}
        if job.whole or not job.producer
        {
            let transfer = try SharedTransfer.open(transferId, create: false)
            try downloadSharedPack(path, unwrap transfer.block, control)
        }
        else
        {
            job.run(requireRemote: remote)
            if not job.found
            {
                return 1
            }
        }
        if remote and not Directory.isRemote(directory)
        {
            return 1
        }
        return 0
    }
    return 1
}

private func waitSharedBlock(block: *SharedTransferBlock, ready: u32, control: string) fail
{
    let cancel = Path.combine(control, SharedCancel)
    while block.ready.loadAcquire() != ready
    {
        if File.exists(cancel) or not Directory.exists(control)
        {
            fail Swag.SystemError{"the shared cook transfer was cancelled"}
        }
        Threading.Thread.sleep(1_ms)
    }
}

private func downloadSharedPack(path: string, block: *SharedTransferBlock, control: string) fail
{
    var reader = try SharedPackReader.open(path)
    block.total = reader.size
    block.compressed = reader.codec != .None
    while reader.remaining
    {
        try waitSharedBlock(block, 0, control)
        let count = Math.min(SharedBlockBytes, reader.remaining)
        try reader.readBlock(block.bytes[until count])
        block.count = count
        block.ready.storeRelease(1)
    }

    // Completion implies that the receiver has consumed the last block.
    try waitSharedBlock(block, 0, control)
}

func publishSharedStage(path, directory, journal: string, remote: bool, write: func||(*File.FileStream) fail) fail
{
    try Directory.create(journal, true)
    if remote
    {
        discard try File.writeAllBytes(Path.combine(journal, SharedRemote), "")
    }
    try Directory.create(directory, true)
    var staged = File.stage(path)
    let record = Path.combine(journal, Path.fileName(staged.path) orelse "")
    var lease = try tryLockLocalWriter(record)
    if not lease.isOpen()
    {
        fail Swag.SystemError{"the shared cook staging record is busy"}
    }

    var size: u64
    scope
    {
        var file = try File.open(staged.path, .Create, .Write, .Zero)
        try write(ref file)
        size = try file.position()
        try file.flush()
    }

    if remote and not Directory.isRemote(directory)
    {
        fail Swag.SystemError{"the shared cook cache mount is unavailable"}
    }
    let info = try File.info(staged.path)
    if info.size != size
    {
        fail Errors.InvalidFormatError{"the file was not written whole"}
    }
    try staged.commit(durable: false)
    lease.close()
    catch File.delete(record)
}

// Every record names one stage and is locked by that stage's writer. An interrupted writer's
// record survives locally until its exact stage can be removed from the share.
internal func cleanSharedStages(directory, journal: string, requireRemote: bool)->bool
{
    let records = catch Directory.enumerateFiles(journal, ".tmp")
    {
        return false
    }
    var pending = false
    for record in records where File.isStagedPath(record.fullName)
    {
        var lease = catch tryLockLocalWriter(record.fullName) { continue }
        if not lease.isOpen()
        {
            pending = true
            continue
        }

        let staged = Path.combine(directory, Path.fileName(record.fullName) orelse "")
        catch File.delete(staged) as error
        {
            if not (error is Errors.FileNotFoundError)
            {
                pending = true
                continue
            }
        }
        if requireRemote and not Directory.isRemote(directory)
        {
            return true
        }

        lease.close()
        catch File.delete(record.fullName)
    }

    return pending
}
