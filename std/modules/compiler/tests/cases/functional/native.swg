#global private

using Core

// Builds two functions, `main` and `other`, that both call the host functions `exit` and `quit`.
func buildSample()->IrModule
{
    var module: IrModule
    module.data.resize(40)
    addHost(ref module, "exit", null, .Void, [.I32])
    addHost(ref module, "quit", null, .Void, [.I32])
    for name in ["main", "other"]
    {
        let b = IrWriter.start(ref module, name, .Void)
        discard b.call(.CallHost, .Void, 0, [b.integer(.I32, 0)])
        discard b.call(.CallHost, .Void, 1, [b.integer(.I32, 0)])
        b.retVoid()
    }

    let b = IrWriter.start(ref module, "half", .F64, [.F64])
    b.ret(0)
    return module
}

func requireRefused(module: *const IrModule, options: NativeOptions, message: string)
{
    discard catch buildNative(module, options) as e
    {
        let refusal = expect cast(Errors.BadParameterError, e)
        let found   = refusal.message orelse ""
        Swag.require(found == message, found)
        return
    }

    Swag.require(false, message)
}

const Libc: [2] NativeImport = [{library: "libc.so.6"}, {library: "libc.so.6"}]

// Every option that cannot be followed is refused with its reason.
#test
{
    let module = buildSample()
    requireRefused(ref module, {output: .Executable}, "an executable needs an entry function")
    requireRefused(ref module, {entry: 3}, "the entry function 3 does not exist")
    requireRefused(ref module, {entry: 2}, "the entry function `half` does not have the signature of an entry")
    requireRefused(ref module, {trap: 3}, "the trap function 3 does not exist")
    requireRefused(ref module, {trap: 0}, "the trap function `main` does not take three `I32` and return nothing")
    requireRefused(ref module, {exit: 0}, "an exit function needs an entry function")
    requireRefused(ref module, {entry: 0, exit: 2}, "the exit function 2 does not exist")
    requireRefused(ref module, {constantSize: 48}, "the 48 constant bytes are not a multiple of 16 inside the 40 bytes of data")
    requireRefused(ref module, {constantSize: 40}, "the 40 constant bytes are not a multiple of 16 inside the 40 bytes of data")
    requireRefused(ref module, {output: .Executable, entry: 0}, "the host function `exit` has no library")
    requireRefused(ref module, {output: .SharedLibrary, entry: 0}, "a shared library has no entry function")
    requireRefused(ref module, {output: .SharedLibrary, initialize: 3}, "the function 3 that starts or ends the library does not exist")
    requireRefused(ref module, {output: .SharedLibrary, finalize: 2}, "the function `half` that starts or ends the library has parameters")
    requireRefused(ref module, {format: .Pe, initialize: 0}, "only a shared library has a name, and an executable or an object for Windows has no functions that start and end it")
    requireRefused(ref module, {output: .Executable, entry: 0, libraryName: "a"}, "only a shared library has a name, and an executable or an object for Windows has no functions that start and end it")
    requireRefused(ref module, {output: .Executable, entry: 0, imports: Libc, loader: ""}, "a symbol, a library or a loader has an empty name, or a zero byte in it")
}

// A symbol belongs to one function.
#test
{
    let module  = buildSample()
    var exports = [NativeExport{0, "same"}, NativeExport{1, "same"}]
    requireRefused(ref module, {exports: exports}, "two functions have the symbol `same`")
    exports[1].symbol = "quit"
    requireRefused(ref module, {exports: exports}, "the symbol `quit` is both imported and defined")
    exports[1].symbol = "_start"
    requireRefused(ref module, {entry: 0, exports: exports}, "two functions have the symbol `_start`")
    exports[1].symbol = "a\0b"
    requireRefused(ref module, {exports: exports}, "a symbol, a library or a loader has an empty name, or a zero byte in it")
    exports[1] = NativeExport{7}
    requireRefused(ref module, {exports: exports}, "the exported function 7 does not exist")

    let imports = [NativeImport{"exit", "a.so"}, NativeImport{"exit", "b.so"}]
    requireRefused(ref module, {imports: imports}, "the symbol `exit` is imported from two libraries")
}

// Two host functions can be the same function of a library.
#test
{
    let module  = buildSample()
    let imports = [NativeImport{"_exit", "libc.so.6"}, NativeImport{"_exit", "libc.so.6"}]
    let bytes   = expect buildNative(ref module, {output: .Executable, format: .Elf, entry: 0, imports: imports})
    let elf     = ElfReader.open(bytes.toSlice(), 2)
    Swag.require(elf.symbols(".dynsym").count == 2 and elf.relocations(".rela.dyn").count == 1)
}
