#global #[Swag.StrictSafety]
#global if WINDOWS
#global private

// A loaded library resolves its exports, and closing it clears the owner without requiring drop.
#test
{
    var library = expect NativeLibrary.load("kernel32.dll")
    Swag.require(library.isOpen())
    Swag.require(library.symbol("GetCurrentProcessId") != null)
    Swag.require(library.symbol("MissingSymbolThatDoesNotExist") == null)
    let processId = library.load!{func()->u32}("GetCurrentProcessId")
    Swag.require(processId != null and cast(u64, processId()) == Env.Process.currentProcessId())
    Swag.require(library.load!{func()->u32}("MissingSymbolThatDoesNotExist") == null)

    library.close()
    Swag.require(not library.isOpen())
    Swag.require(library.symbol("GetCurrentProcessId") == null)
    Swag.require(library.load!{func()->u32}("GetCurrentProcessId") == null)

    // Cleanup is idempotent so an early explicit close and the owner drop compose safely.
    library.close()
}
