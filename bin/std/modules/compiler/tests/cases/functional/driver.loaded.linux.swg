#global if #os == Swag.TargetOs.Linux
#global private

using Core

// Allocates while the system loads it, and keeps a thread of the runtime until it is unloaded.
const Loaded = #raw """
    #global public

    private var g_Block: Swag.AllocatorRequest
    private var g_Drops: maybe *s32

    #init
    {
        g_Block = Swag.AllocatorRequest{size: 100}
        (unwrap Swag.getContext().allocator).alloc(ref g_Block)
    }

    #drop
    {
        (unwrap Swag.getContext().allocator).free(ref g_Block)
        if let drops = g_Drops { deref drops += 1 }
    }

    func context()->u64 => cast(u64, Swag.getContext())
    func count(drops: *s32) { g_Drops = drops }

    func give()->*void
    {
        var request = Swag.AllocatorRequest{size: 5000}
        (unwrap Swag.getContext().allocator).alloc(ref request)
        return unwrap request.address
    }

    func work()->u64
    {
        var task: Swag.Task!{u64}
        task.submit(func()->u64 => 6 * 7)
        return expect task.take()
    }

    func fails()->bool
    {
        func refuse(code: s32) fail { if code { fail Swag.BaseError{"refused"} } }
        var failure: Swag.Error
        discard catch refuse(1) into failure
        return failure.value() is Swag.BaseError
    }
    """

const Loader = #raw """
    #[Swag.CallingConvention(.C)]
    alias Entry = func(maybe *void)->maybe *void

    #[Swag.Foreign(module: "libc.so.6", callconv: .C)]
    {
        func dlopen(path: [*] const u8, flags: s32)->maybe *void
        func dlsym(library: *void, name: [*] const u8)->maybe *void
        func dlclose(library: *void)->s32
        func pthread_create(thread: *u64, attributes: maybe *const void, entry: Entry, parameter: maybe *void)->s32
        func pthread_join(thread: u64, result: maybe *maybe *void)->s32
    }

    const Library = "@PATH@"

    func isShared(library: *void)->bool
    {
        let context = cast(func()->u64, unwrap dlsym(library, "context".buffer))
        return context() == cast(u64, Swag.getContext())
    }

    #[Swag.CallingConvention(.C)]
    func other(library: maybe *void)->maybe *void
    {
        return isShared(unwrap library) ? library : null
    }

    #main
    {
        var drops: s32
        for 3
        {
            let library = unwrap dlopen(Library.buffer, 2)
            Swag.print(isShared(library))
            var thread: u64
            var result: maybe *void
            discard pthread_create(ref thread, null, ref other, library)
            discard pthread_join(thread, ref result)
            Swag.print(" ", result != null)
            cast(func(*s32), unwrap dlsym(library, "count".buffer))(ref drops)
            Swag.print(" ", cast(func()->u64, unwrap dlsym(library, "work".buffer))())
            Swag.print(" ", cast(func()->bool, unwrap dlsym(library, "fails".buffer))())
            var request = Swag.AllocatorRequest{address: cast(func()->*void, unwrap dlsym(library, "give".buffer))(), size: 5000}
            discard dlclose(library)
            if @SHARED@
            {
                // The block and its allocator outlive the library.
                (unwrap Swag.getContext().allocator).free(ref request)
            }

            var after = Swag.AllocatorRequest{size: 5000}
            (unwrap Swag.getContext().allocator).alloc(ref after)
            Swag.print(" ", after.address != null, " ", drops, "\n")
            (unwrap Swag.getContext().allocator).free(ref after)
        }
    }
    """

// A library takes the contexts of the program that loads it, and the program goes on when the library is gone. A
// program that the compiler runs in memory lends nothing: the library then has a runtime of its own.
#test
{
    var work: DriverWorkspace
    work.add("loaded.swg", Loaded)
    for configuration in ["devmode", "release"]
    {
        work.require(Format.toString("build -f loaded.swg -ak shared-library -od % -bc % -s", configuration, configuration), "exit 0\n")
        let library = Path.combine(work.directory, Path.combine(configuration, "loaded.so"))
        for isFile in [true, false]
        {
            var source = String.from(Loader)
            source.replace("@PATH@", library)
            source.replace("@SHARED@", isFile ? "true" : "false")
            work.add("loader.swg", source)
            let shared   = isFile ? "true true" : "false false"
            let expected = Format.toString("% 42 true true 1\n% 42 true true 2\n% 42 true true 3\nexit 0\n", shared, shared, shared)
            work.require(Format.toString("run -f loader.swg -e % -od out -bc % -s", isFile ? "native" : "jit", configuration), expected)
        }
    }
}

// A library built for another layout of the context stops the process before it uses anything of the program.
#test
{
    var work: DriverWorkspace
    work.add("loaded.swg", Loaded)
    work.require("build -f loaded.swg -ak shared-library -od lib -bc release -s", "exit 0\n")
    let library = Path.combine(work.directory, "lib/loaded.so")
    var bytes   = expect File.readAllBytes(library)
    let layout  = Semantic.contextLayout()
    var count: u32
    for i in bytes.count - 7
    {
        if Swag.memcmp(ref bytes[i], cast(*const u8, ref layout), 8) == 0
        {
            bytes[i] ^= 1
            count    += 1
        }
    }

    Swag.require(count == 1)
    discard expect File.writeAllBytes(library, bytes.toSlice())
    var source = String.from(Loader)
    source.replace("@PATH@", library)
    source.replace("@SHARED@", "true")
    work.add("loader.swg", source)
    let actual = work.run("run -f loader.swg -e native -od out -bc release -s")
    Swag.require(actual.contains("different layouts of `Swag.Context`") and not actual.contains("true"), actual.toString())
}
