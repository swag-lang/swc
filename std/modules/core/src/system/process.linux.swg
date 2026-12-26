#global if #os == Swag.TargetOs.Linux
#global public
#global namespace Env
#global #[Swag.StrictSafety, Swag.NeverLocks]

internal func processEnvironmentStoredName(name: string)->String => String.from(name)

// Exits the current process; the parent observes the low eight bits of `exitCode`.
#[Swag.NoReturn]
func exit(exitCode: s32)
{
    #[Swag.Trusted("The call takes one number")]
    {
        Linux.exit(exitCode)
    }
}

// Returns a copy of the current process environment variable `name`.
//
// Names are case-sensitive. An unset variable, an empty value, or an invalid name returns
// an empty string. The caller must synchronize this with any concurrent environment mutation.
func variable(name: string)->String
{
    if not validEnvironmentVariableName(name)
    {
        return ""
    }

    let native = String.from(name)
    #[Swag.Trusted("A String ends with a zero, and so does the value, which is copied before any other call")]
    {
        let value = Linux.getenv(native.storage())
        return value ? String.from(cast(string, cast(cstring, value))) : String{}
    }
}

internal func setVariableNative(name: string, value: string) fail
{
    let nativeName  = String.from(name)
    let nativeValue = String.from(value)
    #[Swag.Trusted("A String ends with a zero, and the system copies both")]
    {
        if Linux.setenv(nativeName.storage(), nativeValue.storage(), 1) != 0
        {
            try Errors.failLinuxError(Linux.errno())
        }
    }
}

internal func removeVariableNative(name: string) fail
{
    let nativeName = String.from(name)
    #[Swag.Trusted("A String ends with a zero")]
    {
        if Linux.unsetenv(nativeName.storage()) != 0
        {
            try Errors.failLinuxError(Linux.errno())
        }
    }
}

impl Process
{
    // Returns the current operating-system process identifier.
    func currentProcessId()->u64
    {
        #[Swag.Trusted("The call takes nothing and gives a number")]
        {
            return cast(u64, Linux.getpid())
        }
    }

    // Returns the current operating-system thread identifier (Linux TID, not pthread_t).
    func currentThreadId()->u64
    {
        #[Swag.Trusted("The call takes nothing and gives a number")]
        {
            return cast(u64, Linux.gettid())
        }
    }

    // Copies the diagnostic name of a thread in the current process, or returns an empty string
    // if the thread is gone or procfs does not expose its name.
    func threadName(threadId: u64)->String
        where locks Core
    {
        let path = Format.toString("/proc/self/task/%/comm", threadId)
        var name = catch File.readAllText(path) orelse {}
        if name.count and name[name.count - 1] == '\n'
        {
            name.removeBack()
        }

        return name
    }
}

// glibc owns the environment table. Keep its address, since setenv/clearenv can replace the table.
// No loader allocation or Core storage is retained by the returned view.
internal func nativeEnvironmentAddress()->*const maybe [*] maybe [*] u8 fail
    where result from nothing
{
    #[Swag.Trusted("The name is the one of the table, which the C library holds for as long as the process runs")]
    {
        let image = Linux.dlopen(null, Linux.RTLD_NOW | Linux.RTLD_LOCAL)
        if not image
        {
            fail Swag.SystemError{"cannot open the current process image"}
        }

        defer discard Linux.dlclose(unwrap image)
        let address = Linux.dlsym(image, "environ".buffer)
        if not address
        {
            fail Swag.SystemError{"cannot find the current process environment"}
        }

        return cast(*const maybe [*] maybe [*] u8, address)
    }
}

// Returns the entry at `index` of the environment, whose end is the first null one.
private func environmentEntry(address: *const maybe [*] maybe [*] u8, index: u64)->maybe string
{
    #[Swag.Trusted("The caller stops at the first null entry, and each entry ends with a zero")]
    {
        let values = deref address
        let entry  = values ? values[index] : null
        return entry ? cast(string, cast(cstring, entry)) : null
    }
}

// Returns an owned snapshot of the process environment, preserving case-sensitive names.
//
// Changing the snapshot does not change this process. The caller must synchronize with any
// concurrent native environment mutation. An unavailable native table yields an empty snapshot.
func currentEnvironment()->ProcessEnvironment
{
    let address = catch nativeEnvironmentAddress() { return {} }
    var result: #returntype
    var index   = 0_u64
    for
    {
        let text = environmentEntry(address, index)
        if not text
        {
            return result
        }

        let separator = Utf8.indexOf(cast([..] const u8, text), "=")
        if separator != Swag.U64.Max and separator != 0
        {
            result.set(text[until separator], text[separator + 1 to])
        }

        index += 1
    }
}

impl Process
{
    // Returns the absolute native image path reported by /proc/self/exe.
    //
    // Fails when procfs is unavailable or the link cannot be read. Linux appends " (deleted)"
    // when the executable was unlinked; that spelling is retained and may not name an openable file.
    func currentExecutablePath()->String fail
    {
        var buffer: Array!{u8}
        buffer.reserve(256)
        for
        {
            var count: s64
            #[Swag.Trusted("A literal ends with a zero. The system writes no more than the bytes of the array")]
            {
                buffer.resizeUninitialized(buffer.capacity)
                count = Linux.readlinkat(Linux.AT_FDCWD, "/proc/self/exe".buffer, buffer.storage(), buffer.count)
                buffer.truncate(count > 0 ? cast(u64, count) : 0)
            }

            if count < 0
            {
                let error = Linux.errno()
                if error == Linux.EINTR
                {
                    continue
                }

                try Errors.failLinuxError(error, "/proc/self/exe")
            }

            if cast(u64, count) < buffer.capacity
            {
                return String.from(cast(string, buffer.toSlice()))
            }

            // readlink has no terminator, and filling the whole buffer can mean truncation.
            if buffer.capacity > Swag.U64.Max / 2
            {
                fail Errors.OverflowError{}
            }

            buffer.reserve(buffer.capacity * 2)
        }
    }
}
