#global internal
#global namespace Cook

using Core, Swag

private const SharedOwnerArgument = "--prism-shared-cook-owner"
private const SharedWorkerArgument = "--prism-shared-cook-worker"
const SharedCancel = "cancel"
private const SharedRemote = "remote"
private const SharedComplete = "complete"
private const SharedCompressed = "compressed"

// The acquire and release on a block handoff protect the size and contents.
struct SharedTransferState
{
    ready: Swag.AtomicValue!{u32}
    count: u64
    bytesRead: Swag.AtomicValue!{u64}     // File bytes received, including partial transport blocks.
    offset: u64      // Offset requested by a range reader.
    compressed: bool
    total: u64       // Size of a download, published with its first block.
}

// A metadata lookup maps only the state to report progress without allocating a payload block.
struct SharedTransferBlock
{
    using state: SharedTransferState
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

        let control = try createSharedControl()
        defer catch Directory.delete(control, true)
        defer .observeSharedMount(File.exists(Path.combine(control, SharedRemote)))
        let sends = job.kind == .Write
        let finding = job.kind == .Find
        let receives = finding and (job.whole or not job.producer)
        var transfer: SharedTransfer
        if sends or finding
        {
            transfer = try SharedTransfer.open(Path.fileName(control) orelse "", create: true, progressOnly: finding and not receives)
        }
        if .sharedCancelled(job)
        {
            return
        }

        let kind = job.kind == .Find ? "find" : job.kind == .Write ? "write" :
                   "clean"
        let producer = Format.toString("%", job.producer)
        let key = Format.toString("%", job.key)
        let payload = sends ? (unwrap job.upload.get()).bytes.toSlice() : []
        let length = Format.toString("%", payload.count)
        let target = job.kind == .Clean ? .path.toString() : job.path.toString()
        let codec = Format.toString("%", cast(u32, job.compression))
        let args: [15] string = [SharedOwnerArgument, control, .path, target, .sharedJournal,
                                 kind, producer, key, job.whole ? "1" : "0", .hasSeenSharedMount() ? "1" : "0",
                                 .access != .Read ? "1" : "0", length, Env.sandboxRoot(), Env.corpusRoot(), codec]
        var owner = try startSharedProcess(args)
        defer stopSharedProcess(ref owner, control)

        var supplied = 0_u64
        var observed = 0_u64
        var sentAt = monotonicMilliseconds()
        for
        {
            if .sharedCancelled(job)
            {
                return
            }

            var progressed = false
            if let state = transfer.state where finding
            {
                let received = state.bytesRead.loadAcquire()
                progressed = received != observed
                observed = received
            }

            if let block = transfer.block
            {
                let ready = block.ready.loadAcquire()
                if sends and monotonicMilliseconds() - sentAt >= .rangeTimeout
                {
                    .setOffline(.rangeRetry)
                    return
                }
                if sends and not ready and supplied < payload.count
                {
                    let count = Math.min(SharedBlockBytes, payload.count - supplied)
                    sendSharedBlock(block, payload[supplied until supplied + count])
                    supplied += count
                    sentAt = monotonicMilliseconds()
                }
                else if receives and ready
                {
                    if not block.count or block.count > SharedBlockBytes or
                       job.bytes.count > block.total or block.count > block.total - job.bytes.count
                    {
                        return
                    }
                    if not job.bytes.count
                    {
                        job.compressed = block.compressed
                        if job.producer and not job.reserveSharedDownload(block.total)
                        {
                            job.limited = true
                            return
                        }

                        if not job.producer and block.total > maxSharedIndexBytes()
                        {
                            return
                        }
                    }
                    job.bytes.add(block.bytes[until block.count])
                    block.ready.storeRelease(0)
                    progressed = true
                }
            }

            if progressed
            {
                Sync.scopedLock(ref job.mutex)
                job.progress = monotonicMilliseconds()
                job.done.wakeAll()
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
            job.compressed = File.exists(Path.combine(control, SharedCompressed))
            job.found = true
        case .Clean, .Range: break
        }
    }

    mtd runRanges(job: *TierJob) fail
    {
        if .sharedReader.control.isEmpty()
        {
            try .startRangeWorker()
        }

        let session = ref .sharedReader
        defer if not job.found
        {
            .observeSharedMount(File.exists(Path.combine(session.control, SharedRemote)))
            session.stop()
        }

        let block = unwrap session.transfer.block
        if session.path != job.path
        {
            if job.path.count > block.bytes.count
            {
                return
            }
            block.count = job.path.count
            Slice.copy(block.bytes[until block.count], job.path.toSlice())
            session.transfer.signal(4)
            if not try .waitRangeReply(job, block, 0)
            {
                return
            }
            session.path = job.path
            .observeSharedMount(File.exists(Path.combine(session.control, SharedRemote)))
        }

        for read in job.rangeReads
        {
            var done = 0_u64
            while done < read.size
            {
                if .sharedCancelled(job)
                {
                    return
                }

                let count = Math.min(SharedBlockBytes, read.size - done)
                block.offset = read.offset + done
                block.count = count
                session.transfer.signal(2)
                if not try .waitRangeReply(job, block, 1)
                {
                    return
                }

                Slice.copy(read.destination[done until done + count], block.bytes[until count])
                done += count
            }
        }

        job.found = true
    }

    private mtd waitRangeReply(job: *TierJob, block: *SharedTransferBlock, ready: u32)->bool fail
    {
        var lastProgress = monotonicMilliseconds()
        var observed = block.bytesRead.loadAcquire()
        var state = block.ready.loadAcquire()
        while state != ready
        {
            if .sharedCancelled(job) or try .sharedReader.owner.tryWaitForExit(0_ms)
            {
                return false
            }

            let now = monotonicMilliseconds()
            let received = block.bytesRead.loadAcquire()
            if received != observed
            {
                observed = received
                lastProgress = now
            }

            if now - lastProgress >= .rangeTimeout
            {
                .setOffline(.rangeRetry)
                Sync.scopedLock(ref .mutex)
                .rangeTimeouts += 1
                return false
            }

            .sharedReader.transfer.waitForChange(state, 20)
            state = block.ready.loadAcquire()
        }

        return true
    }

    private mtd startRangeWorker() fail
    {
        let session = ref .sharedReader
        session.control = try createSharedControl()
        defer #fail session.stop()
        session.transfer = try SharedTransfer.open(Path.fileName(session.control) orelse "", create: true)
        let args: [15] string = [SharedOwnerArgument, session.control, .path, "", .sharedJournal,
                                 "range", "0", "0", "0", .hasSeenSharedMount() ? "1" : "0",
                                 "0", "0", Env.sandboxRoot(), Env.corpusRoot(), "0"]
        session.owner = try startSharedProcess(args)
    }

    private mtd sharedCancelled(job: *TierJob)->bool
    {
        scope
        {
            Sync.scopedLock(ref .mutex)
            if .closeAt and (job.kind == .Range or monotonicMilliseconds() >= .closeAt)
            {
                return true
            }
        }

        Sync.scopedLock(ref job.mutex)
        return job.kind == .Find and job.abandoned
    }
}

#[Swag.NoCopy]
struct SharedReaderSession
{
    control:  String
    path:     String
    owner:    Env.Process
    transfer: SharedTransfer
}

impl SharedReaderSession
{
    mtd stop()
    {
        if .control.isEmpty()
        {
            return
        }

        stopSharedProcess(ref .owner, .control)
        .owner = {}
        .transfer = {}
        catch Directory.delete(.control, true)
        .control = {}
        .path = {}
    }
}

private func createSharedControl()->String fail
{
    let control = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString(".prism-cook-io-%", Guid128.random()))
    try Directory.create(control)
    defer #fail catch Directory.delete(control, true)
    #static if #os == Swag.TargetOs.Linux
    {
        // Temporary storage can be shared by multiple accounts.
        if Linux.chmod(control.storage(), 0x1C0) != 0
        {
            try Errors.failLinuxError(Linux.errno(), control)
        }
    }

    return control
}

private func stopSharedProcess(owner: *Env.Process, control: string)
{
    if owner.isRunning()
    {
        discard catch File.writeAllBytes(Path.combine(control, SharedCancel), "")
        if not (catch owner.tryWaitForExit(250_ms) orelse false)
        {
            catch owner.kill()
        }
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
    return try superviseSharedProcess(args[2], childArgs.toSlice())
}

internal func superviseSharedProcess(control: string, args: [..] const string)->s32 fail
{
    let cancel = Path.combine(control, SharedCancel)
    var child = try startSharedProcess(args)
    while not try child.tryWaitForExit(20_ms)
    {
        if File.exists(cancel) or not Directory.exists(control)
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

    if args[11] == "1" and args[6] != "range"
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
    case "range":
        var transfer = try SharedTransfer.open(transferId, create: false)
        try serveRanges(directory, ref transfer, control, remote)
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
            var writer: SharedPackWriter
            try writer.open(file, codec, size)
            var remaining = size
            while remaining
            {
                try waitSharedBlock(block, 1, control)
                let count = block.count
                if count != Math.min(SharedBlockBytes, remaining)
                {
                    fail Errors.InvalidFormatError{}
                }
                try writer.append(file, block.bytes[until count])
                block.ready.storeRelease(0)
                remaining -= count
            }
            try writer.finish(file)
        }
        try publishSharedStage(path, directory, journal, remote, write)
        return 0
    case "find":
        var job = TierJob{kind: .Find, path: path, producer: try StrConv.toU64(args[7]),
                          key: try StrConv.toU64(args[8]), whole: args[9] == "1"}
        let receives = job.whole or not job.producer
        let transfer = try SharedTransfer.open(transferId, create: false, progressOnly: not receives)
        if receives
        {
            try downloadSharedPack(path, unwrap transfer.block, control)
        }
        else
        {
            job.run(requireRemote: remote, progress: ref (unwrap transfer.state).bytesRead)
            if not job.found
            {
                return 1
            }
            if job.compressed
            {
                discard try File.writeAllBytes(Path.combine(control, SharedCompressed), "")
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

private func serveRanges(directory: string, transfer: *SharedTransfer, control: string, remote: bool) fail
{
    let block = unwrap transfer.block
    var reader: SharedPackReader
    let cancel = Path.combine(control, SharedCancel)
    for
    {
        var ready = block.ready.loadAcquire()
        while ready != 2 and ready != 4
        {
            if File.exists(cancel) or not Directory.exists(control)
            {
                fail Swag.SystemError{"the shared cook transfer was cancelled"}
            }

            transfer.waitForChange(ready, 20)
            ready = block.ready.loadAcquire()
        }

        let count = block.count
        if not count or count > SharedBlockBytes
        {
            fail Errors.InvalidFormatError{}
        }

        if ready == 4
        {
            let path = cast(string, block.bytes[until count])
            if (Path.directoryName(path) orelse "") != directory or remote and not Directory.isRemote(directory)
            {
                fail Errors.InvalidFormatError{}
            }

            reader = try SharedPackReader.open(path)
            transfer.signal(0)
            continue
        }

        try reader.readRange(block.offset, block.bytes[until count], ref block.bytesRead)
        transfer.signal(1)
    }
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
        try reader.readBlock(block.bytes[until count], ref block.bytesRead)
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
