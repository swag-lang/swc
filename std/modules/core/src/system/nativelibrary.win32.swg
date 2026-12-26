#global if WINDOWS
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Win32

internal func loadNativeLibrary(path: string)->*const void fail
    where result from nothing
{
    let nativePath = Utf16.toZeroTerminated(path)

    // A full path identifies a deployable directory. Resolve its sibling DLL dependencies
    // there as well as in the application's normal search locations.
    let isRooted = Path.isRooted(path)
    var handle: HMODULE
    #[Swag.Trusted("'Utf16.toZeroTerminated' ended the path with a zero")]
    {
        handle = isRooted ?
                 LoadLibraryExW(nativePath.buffer, null, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS) :
                 LoadLibraryW(nativePath.buffer)
    }

    if not handle
    {
        try WinApi.failLastError()
    }

    return unwrap handle
}

internal func nativeLibrarySymbol(handle: *const void, name: string)->maybe *const void
    where result from handle
{
    // The symbol name is read up to its terminator, which a 'string' view does not guarantee.
    let symbolName = String.from(name)
    #[Swag.Trusted("A String ends with a zero, and the symbol stays as long as its library")]
    {
        return GetProcAddress(cast(HMODULE, handle), symbolName.buffer)
    }
}

// Closes `handle`, which nothing uses after this call.
internal func closeNativeLibrary(handle: *const void)
    where ends handle
{
    #[Swag.Trusted("The system refuses a handle that 'loadNativeLibrary' did not give, and this ends the views of the library")]
    {
        discard FreeLibrary(cast(HMODULE, handle))
    }
}
