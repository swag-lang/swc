#global internal
#global namespace Cook

using Core, Swag

private const SharedOwnerArgument = "--prism-shared-cook-owner"
private const SharedWorkerArgument = "--prism-shared-cook-worker"
private const SharedPayload = "payload"
private const SharedCancel = "cancel"
private const SharedRemote = "remote"
private const SharedComplete = "complete"

#init
{
    let args = Env.arguments()
    if args.count == 15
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
        let payload = Path.combine(control, SharedPayload)
        if job.kind == .Write
        {
            try requireSharedSpace(control, job.bytes.count, .sharedReserve)
            discard try File.writeAllBytes(payload, job.bytes.toSlice())
        }
        if .sharedCancelled(job)
        {
            return
        }

        let kind = job.kind == .Find ? "find" : job.kind == .Write ? "write" : "clean"
        let producer = Format.toString("%", job.producer)
        let key = Format.toString("%", job.key)
        let reserve = Format.toString("%", .sharedReserve)
        let target = job.kind == .Clean ? .path.toString() : job.path.toString()
        let args: [14] string = [SharedOwnerArgument, control, .path, target, .sharedJournal,
                                 kind, producer, key, job.whole ? "1" : "0", .wasRemote ? "1" : "0",
                                 .access != .Read ? "1" : "0", reserve, Env.sandboxRoot(), Env.corpusRoot()]
        var owner = try startSharedProcess(args)
        while not try owner.tryWaitForExit(20_ms)
        {
            if .sharedCancelled(job)
            {
                discard catch File.writeAllBytes(Path.combine(control, SharedCancel), "")
                if not (catch owner.tryWaitForExit(250_ms) orelse false)
                {
                    catch owner.kill()
                }
                return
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
            if job.whole or not job.producer
            {
                job.bytes = try File.readAllBytes(payload)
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
    let payload = Path.combine(control, SharedPayload)
    switch args[6]
    {
    case "clean":
        return 0
    case "write":
        var input = try File.MappedFile.open(payload)
        let bytes = try input.mapAll()
        try publishSharedStage(path, bytes.bytes(), directory, journal, remote)
        return 0
    case "find":
        var job = TierJob{kind: .Find, path: path, producer: try StrConv.toU64(args[7]),
                          key: try StrConv.toU64(args[8]), whole: args[9] == "1"}
        if job.whole
        {
            let info = try File.info(path)
            try requireSharedSpace(control, info.size, try StrConv.toU64(args[12]))
        }
        job.run(requireRemote: remote)
        if not job.found or (remote and not Directory.isRemote(directory))
        {
            return 1
        }
        if job.bytes.count
        {
            discard try File.writeAllBytes(payload, job.bytes.toSlice())
        }
        return 0
    }
    return 1
}

private func requireSharedSpace(directory: string, size, reserve: u64) fail
{
    let volume = try Directory.volumeSpace(directory)
    if volume.available < reserve or size > volume.available - reserve
    {
        fail CacheFreeSpaceError{"the shared cook transfer does not fit in temporary storage"}
    }
}

private func publishSharedStage(path: string, bytes: [..] const u8, directory, journal: string, remote: bool) fail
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

    try commitCookFile(ref staged, bytes, directory, requireRemote: remote)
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
