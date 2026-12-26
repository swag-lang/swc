#global public
#global #[Swag.StrictSafety]

using Core.Errors

private const SwagRuntimeHookSymbol        = "__swc_rt_stage"
private const SwagRuntimeHookSync          = 0_u64
private const SwagRuntimeHookDynamicLoad   = 4_u64
private const SwagRuntimeHookDynamicUnload = 5_u64

private func callSwagRuntimeHook(handle: *const void, stage: u64)
{
    // Every Swag library exports this symbol with this signature.
    let hook = NativeLibrary.loadFrom!{func(u64, u64, u64, *const maybe string)}(handle, SwagRuntimeHookSymbol)
    if hook
    {
        hook(stage, Swag.getContext().runtimeTlsIdPlusOne, cast(u64, Swag.getContext().runtimeFlags), ref Swag.processInfo().args)
    }
}

// Owns one dynamically loaded native library.
//
// Loading may run code owned by the library. Resolve symbols only while this value remains open;
// every address returned by [[Core.NativeLibrary.symbol]] becomes invalid after [[Core.NativeLibrary.close]].
// Dropping the value closes it automatically.
#[Swag.NoCopy]
struct NativeLibrary
{
    #[Swag.Owns]
    internal handle: maybe *const void     // Platform module handle, or null while closed.
}

impl NativeLibrary
{
    // Closes the library and invalidates every symbol address borrowed from it.
    mtd opDrop()
        where ends .handle
    {
        .close()
    }

    // Reports whether a native library is currently loaded.
    mtd const isOpen()->bool => .handle != null

    // Resolves an exported symbol, or returns null when the name contains a zero byte or has no export.
    //
    // The returned address is borrowed from this library and remains valid only until [[Core.NativeLibrary.close]].
    mtd const symbol(name: string)->maybe *const void
    {
        if not .handle
        {
            return null
        }

        return Env.hasZeroByte(name) ? null : nativeLibrarySymbol(.handle, name)
    }

    // Resolves the exported function `name` as a function of the type `F`, or returns null when [[Core.NativeLibrary.symbol]] does.
    //
    // `F` must be the type that the library gives to this function: the library does not say it, and a call through
    // another type breaks the program. The function can be called only until [[Core.NativeLibrary.close]].
    //
    // ```swag
    // #[Swag.CallingConvention(.C)]
    // alias UnaryDouble = func(f64)->f64
    //
    // let cosine = library.load!{UnaryDouble}("cos")
    // ```
    mtd const load!{F}(name: string)->maybe F => .handle ? loadFrom!{F}(.handle, name) : null

    // Resolves the exported function `name` of the library that the system knows as `handle`, as [[Core.NativeLibrary.load]] does.
    //
    // It is for a library that this type does not own, because it was opened with other options or stays loaded.
    // `F` must be the real type of the function, as [[Core.NativeLibrary.load]] says: nothing checks it.
    func loadFrom!{F}(handle: *const void, name: string)->maybe F
    {
        #static if Reflection.resolveAliases(F).kind != .Func
        {
            #error("the type of an exported function must be a function")
        }

        if Env.hasZeroByte(name)
        {
            return null
        }

        #[Swag.Trusted("The address is the one that the library exports under this name. Nothing here proves the type F: see the documentation")]
        {
            return cast(maybe F, nativeLibrarySymbol(handle, name))
        }
    }

    // Releases the loaded library. Repeated calls have no effect.
    //
    // For a Swag library, this releases one dynamic lifecycle reference and runs its `#drop`
    // blocks before unloading when no static or dynamic owner remains. Every address returned by
    // [[Core.NativeLibrary.symbol]] becomes invalid.
    mtd close()
        where ends .handle
    {
        if not .handle
        {
            return
        }

        callSwagRuntimeHook(.handle, SwagRuntimeHookDynamicUnload)
        closeNativeLibrary(.handle)
        .handle = null
    }

    // Loads a native library from `path`.
    //
    // The returned owner closes the library automatically. For a Swag library, loading adopts the
    // caller's runtime context and runs `#init` and `#premain` once before this function returns.
    // Repeated loads hold independent lifecycle references. Embedded zero bytes are rejected;
    // loading also fails when the platform loader cannot resolve the file or one of its dependencies.
    func load(path: string)->NativeLibrary fail
    {
        if Env.hasZeroByte(path)
        {
            fail BadParameterError{"native library paths must not contain zero bytes"}
        }

        var result: #returntype
        result.handle = try loadNativeLibrary(path)

        callSwagRuntimeHook(result.handle, SwagRuntimeHookSync)
        callSwagRuntimeHook(result.handle, SwagRuntimeHookDynamicLoad)

        return result
    }
}
