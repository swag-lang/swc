#global #[Swag.StrictSafety]
#global private

using Swag

func expectInvalidNativeLibraryPath(path: string)
{
    requireError(try NativeLibrary.load(path), Errors.BadParameterError)
}

// An unresolved library path reports failure without leaving an owner behind.
#test
{
    let path = CoreTests.makeFilesystemTestPath(Format.toString("core_missing_library_%", Guid64.random()))
    Swag.require(not File.exists(path.toString()))

    requireError(try NativeLibrary.load(path.toString()))
}

// Neither the library path nor an exported symbol name may be truncated at an embedded zero.
#test
{
    #static if WINDOWS
    {
        let library = expect NativeLibrary.load("kernel32.dll")
        Swag.require(library.symbol("GetCurrentProcessId\0ignored") == null)
        expectInvalidNativeLibraryPath("kernel32.dll\0ignored")
    }
    else
    {
        let library = expect NativeLibrary.load("libc.so.6")
        Swag.require(library.symbol("printf\0ignored") == null)
        expectInvalidNativeLibraryPath("libc.so.6\0ignored")
    }
}
