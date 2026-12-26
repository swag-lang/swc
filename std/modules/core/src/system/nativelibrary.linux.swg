#global if #os == Swag.TargetOs.Linux
#global #[Swag.StrictSafety, Swag.NeverLocks]

internal func loadNativeLibrary(path: string)->*const void fail
    where result from nothing
{
    if not path.count
    {
        fail Swag.SystemError{"native library path is empty"}
    }

    let nativePath = String.from(path)
    var handle: maybe *const void
    #[Swag.Trusted("A String ends with a zero")]
    {
        handle = Linux.dlopen(nativePath.buffer, Linux.RTLD_NOW | Linux.RTLD_LOCAL)
    }

    if not handle
    {
        #[Swag.Trusted("The system gives a text that lasts until the next call for a library in this thread, and the error has a copy")]
        {
            let error   = Linux.dlerror()
            let message = error ? cast(string, cast(cstring, error)) : "cannot load native library"
            fail Swag.SystemError{Errors.mkString(message)}
        }
    }

    return handle
}

internal func nativeLibrarySymbol(handle: *const void, name: string)->maybe *const void
    where result from handle
{
    // The symbol name is read up to its terminator, which a 'string' view does not guarantee.
    let symbolName = String.from(name)
    #[Swag.Trusted("A String ends with a zero, and the symbol stays as long as its library")]
    {
        return Linux.dlsym(cast #unconst (*void, handle), symbolName.storage())
    }
}

// Closes `handle`, which nothing uses after this call.
internal func closeNativeLibrary(handle: *const void)
    where ends handle
{
    #[Swag.Trusted("The system refuses a handle that 'loadNativeLibrary' did not give, and this ends the views of the library")]
    {
        discard Linux.dlclose(cast #unconst (*void, handle))
    }
}
