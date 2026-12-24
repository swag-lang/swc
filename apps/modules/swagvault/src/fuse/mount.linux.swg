#global if #os == Swag.TargetOs.Linux

using Core

namespace Fuse
{
    struct Runtime
    {
        library:       maybe *void
        references:    u64
        late create:   Linux.fuse_new_fn
        late mount:    Linux.fuse_mount_fn
        late exit:     Linux.fuse_void_fn
        late unmount:  Linux.fuse_void_fn
        late destroy:  Linux.fuse_void_fn
        late loop:     Linux.fuse_loop_fn
        late context:  Linux.fuse_get_context_fn
        late freeArgs: Linux.fuse_opt_free_args_fn
    }

    internal var g_Runtime:     maybe *Runtime
    private var g_RuntimeMutex: Swag.Mutex

    func acquireRuntime()->*Runtime fail
    {
        g_RuntimeMutex.lock()
        defer g_RuntimeMutex.unlock()
        if g_Runtime
        {
            g_Runtime!.references += 1
            return unwrap g_Runtime
        }

        func symbol!{T}(library: *void, name: string)->T fail
        {
            let address = Linux.dlsym(library, name.buffer)
            if not address
            {
                fail volumeError(.DriverUnavailable)
            }

            return cast(T, address)
        }

        var library = Linux.dlopen("libfuse3.so.4".buffer, Linux.RTLD_NOW | Linux.RTLD_LOCAL)
        if not library
        {
            library = Linux.dlopen("libfuse3.so.3".buffer, Linux.RTLD_NOW | Linux.RTLD_LOCAL)
        }

        if not library
        {
            fail volumeError(.DriverUnavailable)
        }

        defer #fail discard Linux.dlclose(unwrap library)
        let result = Memory.new!{Runtime}()
        defer #fail Memory.delete(result)
        result.library    = library
        result.create     = try symbol!{Linux.fuse_new_fn}(library, "fuse_new_31")
        result.mount      = try symbol!{Linux.fuse_mount_fn}(library, "fuse_mount")
        result.exit       = try symbol!{Linux.fuse_void_fn}(library, "fuse_exit")
        result.unmount    = try symbol!{Linux.fuse_void_fn}(library, "fuse_unmount")
        result.destroy    = try symbol!{Linux.fuse_void_fn}(library, "fuse_destroy")
        result.loop       = try symbol!{Linux.fuse_loop_fn}(library, "fuse_loop")
        result.context    = try symbol!{Linux.fuse_get_context_fn}(library, "fuse_get_context")
        result.freeArgs   = try symbol!{Linux.fuse_opt_free_args_fn}(library, "fuse_opt_free_args")
        result.references = 1
        g_Runtime         = result
        return result
    }

    func releaseRuntime(runtime: *Runtime)
        where ends runtime
    {
        g_RuntimeMutex.lock()
        defer g_RuntimeMutex.unlock()
        runtime.references -= 1
        if runtime.references
        {
            return
        }

        discard Linux.dlclose(unwrap runtime.library)
        g_Runtime = null
        Memory.delete(runtime)
    }

    func current()->*MountedVolume
    {
        let context = (g_Runtime!.context)()
        return cast(*MountedVolume, unwrap context.private_data)
    }

    #[Swag.NoCopy]
    struct MountedVolume
    {
        volume:             Volume
        volumeOpen:         bool
        runtime:            maybe *Runtime
        native:             maybe *void
        mounted:            bool
        createdDestination: bool
        destination:        String
        worker:             Threading.Thread
        workerStarted:      bool
        ready:              u32
        uid:                u32
        gid:                u32
        activity:           MountActivity
    }

    impl MountedVolume
    {
        mtd start(path: string, password: [..] const u8, target: string, readOnly: bool, protectionPassword: [..] const u8) fail
            where ends .worker
        {
            if target.count == 0 or target[0] != '/' or not Utf8.isValid(target)
            {
                fail volumeError(.InvalidInput)
            }

            for byte in target where byte == 0
            {
                fail volumeError(.InvalidInput)
            }

            .destination = target
            .uid         = Linux.geteuid()
            .gid         = Linux.getegid()
            if not Directory.exists(target)
            {
                let made = Linux.mkdirat(Linux.AT_FDCWD, unwrap .destination.buffer, 0x1C0)
                if made != 0
                {
                    fail volumeError(.AccessDenied, cast(u64, Linux.errno()))
                }

                .createdDestination = true
            }

            var info: Linux.stat
            if Linux.fstatat(Linux.AT_FDCWD, unwrap .destination.buffer, ref info, Linux.AT_SYMLINK_NOFOLLOW) != 0 or
               (info.st_mode & Linux.S_IFMT) != Linux.S_IFDIR or
               info.st_uid != .uid or
               (info.st_mode & (Linux.S_IWGRP | Linux.S_IWOTH)) != 0
            {
                fail volumeError(.AccessDenied)
            }

            let entries = try Directory.enumerate(target, {})
            if not entries.isEmpty()
            {
                fail volumeError(.DirectoryNotEmpty)
            }

            .volume     = try Volume.open(path, password, readOnly, protectionPassword)
            .volumeOpen = true
            .runtime    = try acquireRuntime()
            var program = String.from("swagvault")
            var flag    = String.from("-o")
            var options = String.from("fsname=SwagVault,subtype=swagvault,default_permissions,attr_timeout=0,entry_timeout=0,negative_timeout=0")
            if readOnly
            {
                options += ",ro"
            }

            var arguments: [3]maybe *u8 = [cast(maybe *u8, program.buffer), cast(maybe *u8, flag.buffer), cast(maybe *u8, options.buffer)]
            var args = Linux.fuse_args{argc: 3, argv: ref arguments[0]}
            defer (.runtime!.freeArgs)(ref args)
            let operations = makeOperations()
            .native = (.runtime.create)(ref args, ref operations, #sizeof(Linux.fuse_operations), me)
            if not .native
            {
                fail volumeError(.DriverUnavailable)
            }

            if (.runtime.mount)(.native, .destination.buffer) != 0
            {
                fail volumeError(.DriverUnavailable, cast(u64, Linux.errno()))
            }

            .mounted = true
            Atomic.exchange(ref .ready, 0)
            try .worker.init(ref serve, me)
            try .worker.start()
            .workerStarted = true
            let deadline = Time.monotonicMilliseconds() + 5000
            while Atomic.get(ref .ready) == 0 and Time.monotonicMilliseconds() < deadline
            {
                Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
            }

            if Atomic.get(ref .ready) != 1
            {
                fail volumeError(.DriverUnavailable)
            }
        }

        mtd stop()
            where ends .worker
            where ends any Runtime
        {
            // Detaching wakes fuse_loop and prevents new kernel requests. Join before any
            // callback-visible memory, crypto keys or the dynamic library can disappear.
            if .mounted
            {
                (.runtime!.exit)(unwrap .native)
                (.runtime.unmount)(.native)
                .mounted = false
            }

            if .worker.isValid()
            {
                if not .workerStarted
                {
                    .worker.userLambda = null
                    expect .worker.start()
                }

                .worker.wait()
                .workerStarted = false
            }

            if .native
            {
                (.runtime!.destroy)(.native)
                .native = null
            }

            if .runtime
            {
                releaseRuntime(.runtime)
                .runtime = null
            }

            if .createdDestination
            {
                discard catch Directory.delete(.destination)
                .createdDestination = false
            }
        }

        // A regular kernel unmount also detects references such as a process's working
        // directory. libfuse's unmount helper detaches lazily, so reserve it for force.
        mtd prepareStop(force: bool) fail
        {
            if not .mounted
            {
                return
            }

            // The kernel may post release after close(2) returns. Drain those callbacks
            // briefly before treating a still-live descriptor as occupied.
            try .activity.beginStop(force, 100)
            if force
            {
                return
            }

            defer #fail .activity.cancelStop()
            let result = try Env.runProcess("fusermount3", ["-u", .destination.toString()])
            if result.exitCode() != 0
            {
                fail volumeError(.Io)
            }

            .mounted = false
        }

        mtd close(force = false) fail
            where ends .volume
            where ends .worker
            where ends any Runtime
        {
            try .prepareStop(force)
            .stop()
            if not .volumeOpen
            {
                return
            }

            defer
            {
                .volume.close()
                .volumeOpen = false
            }

            if .volume.dirty and not .volume.readOnly
            {
                try .volume.commit()
            }
        }

        mtd opDrop() { discard catch .close(force: true) }
    }

    private func serve(thread: *const Threading.Thread)
    {
        let owner = cast(*MountedVolume, unwrap thread.userParam)
        discard (owner.runtime!.loop)(unwrap owner.native)
        Atomic.exchange(ref owner.ready, 2)
    }
}

func mountVaultNative(path: string, password: [..] const u8, destination: string, readOnly: bool, protectionPassword: [..] const u8)->*void fail
    where result from nothing
{
    let owner = Memory.new!{Fuse.MountedVolume}()
    defer #fail Memory.delete(owner)
    try owner.start(path, password, destination, readOnly, protectionPassword)
    return owner
}

func unmountVaultNative(handle: *maybe *void, force: bool) fail
{
    let owner = cast(*Fuse.MountedVolume, unwrap deref handle)
    try owner.prepareStop(force)
    deref handle = null
    defer Memory.delete(owner)
    try owner.close(force: true)
}

func mountedVaultSpaceNative(handle: *void)->MountedVaultSpace
{
    let owner = cast(*Fuse.MountedVolume, handle)
    owner.volume.accessLock.lockShared()
    defer owner.volume.accessLock.unlockShared()
    return {total: owner.volume.totalBytes(), available: owner.volume.freeBytes()}
}

func availableMountDestinationsNative()->Array!{MountDestination}
{
    var result: #returntype
    let base = Path.combine(Env.getSpecialDirectory(.UserAppData), "swag", "vault", "mounts")
    catch Directory.create(base, true)
    {
        return result
    }

    for index in 1 until 17
    {
        let path = Path.combine(base, Format.toString("volume%", index))
        if not Directory.exists(path)
        {
            result.add({id: path, label: path})
        }
    }

    return result
}

func isMountHostInvocationNative()->bool => false

// Linux serves mounts in this process; there is no helper command to execute.
func runMountHostNative()->s32 => 1
