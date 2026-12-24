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

// What a library and its program both declare, as with a module that both import.
const Common = #raw """
    namespace Shared
    {
        struct Refused { using base: Swag.BaseError; code: s32 }
        struct Point { x, y: s32 }
        struct Other { a, b: s32 }
        interface Shape { mtd const area()->s32 }
        struct Square { side: s32 }
        impl Shape for Square { mtd const impl area()->s32 => .side * .side }
    }
    """

const Raising = #raw """
    var P = Shared.Point{3, 4}
    var Q = Shared.Square{9}
    var M: Mine = {{5, 6}, 7}
    struct Mine { using point: Shared.Point; z: s32 }
    func refuse(code: s32) fail { if code == 1 { fail Swag.BaseError{"base"} }; fail Shared.Refused{"no way", code} }
    func point()->any => P
    func mine()->any => M
    func square()->any => Q
    func nothing()->maybe any => null
    func sees(value: any)->s32
    {
        switch value
        {
        case Shared.Point as p: return p.x
        case Shared.Refused as r: return r.code
        case s32 as n: return deref n
        default: return -1
        }
    }
    func checks(call: func() fail)->s32
    {
        var failure: Swag.Error
        discard catch call() into failure
        if let r = failure.value() is Shared.Refused { return r.code }
        return failure.value() is Swag.BaseError ? 100 : -1
    }
    """

const Recognizing = #raw """
    #[Swag.Foreign(module: "libc.so.6", callconv: .C)]
    {
        func dlopen(path: [*] const u8, flags: s32)->maybe *void
        func dlsym(library: *void, name: [*] const u8)->maybe *void
        func dlclose(library: *void)->s32
    }
    func early(value: maybe any)->maybe *const Shared.Point => expect cast(maybe *const Shared.Point, value)
    func raise() fail { fail Shared.Refused{"mine", 55} }
    func use(path: string)
    {
        let library = unwrap dlopen(path.buffer, 2)
        let refuse = cast(func(s32) fail, unwrap dlsym(library, "refuse".buffer))
        for code in [1_s32, 7]
        {
            discard catch refuse(code) as error
            {
                Swag.print(error is Swag.BaseError, " ", error is Shared.Refused, " ")
                if let r = error is Shared.Refused { Swag.print(r.code, " ", r.message orelse "", " ") }
            }
        }
        let point = cast(func()->any, unwrap dlsym(library, "point".buffer))()
        let mine = cast(func()->any, unwrap dlsym(library, "mine".buffer))()
        let square = cast(func()->any, unwrap dlsym(library, "square".buffer))()
        let nothing = cast(func()->maybe any, unwrap dlsym(library, "nothing".buffer))()
        Swag.print("| ", (expect cast(Shared.Point, point)).y, " ", point is Shared.Other, " ")
        if let p = mine is Shared.Point { Swag.print(p.x, " ") }
        if let s = square is Shared.Shape { Swag.print(s.area(), " ") }
        Swag.print(early(nothing) == null, " ")
        let sees = cast(func(any)->s32, unwrap dlsym(library, "sees".buffer))
        let checks = cast(func(func() fail)->s32, unwrap dlsym(library, "checks".buffer))
        Swag.print("| ", sees(Shared.Point{11, 0}), " ", sees(12_s32), " ", sees(Shared.Other{1, 2}), " ", checks(ref raise), "\n")
        discard dlclose(library)
    }
    #main
    {
        use("@ONE@")
        use("@TWO@")
        let near: any = Shared.Point{1, 2}
        Swag.print(near is Shared.Point, "\n")
    }
    """

// A program recognizes the types of the libraries that it loads, one after the other, and they recognize its own.
#test
{
    var work: DriverWorkspace
    work.add("lib.swg", String.join("\n", "#global public", Common, Raising).toString())
    work.require("build -f lib.swg -ak shared-library --module-namespace Same -od one -bc release -s", "exit 0\n")
    work.require("build -f lib.swg -ak shared-library --module-namespace Same -od two -bc devmode -s", "exit 0\n")
    work.require("build -f lib.swg -ak shared-library --module-namespace Another -od other -bc release -s", "exit 0\n")
    const Seen = "true false true true 7 no way | 4 false 5 81 true | 11 12 -1 55\n"
    for configuration in ["devmode", "release"]
    {
        for engine in ["native", "jit"]
        {
            var source = String.join("\n", Common, Recognizing)
            source.replace("@ONE@", Path.combine(work.directory, "one/lib.so"))
            source.replace("@TWO@", Path.combine(work.directory, "two/lib.so"))
            work.add("program.swg", source)
            let expected = String.join("", Seen, Seen, "true\nexit 0\n")
            work.require(Format.toString("run -f program.swg --module-namespace Same -e % -od out -bc % -s", engine, configuration), expected)
        }
    }

    // The same text in another module declares other types.
    const Strange = #raw """
        #[Swag.Foreign(module: "libc.so.6", callconv: .C)]
        {
            func dlopen(path: [*] const u8, flags: s32)->maybe *void
            func dlsym(library: *void, name: [*] const u8)->maybe *void
        }

        #main
        {
            let library = unwrap dlopen("@OTHER@".buffer, 2)
            let point   = cast(func()->any, unwrap dlsym(library, "point".buffer))()
            Swag.print(point is Shared.Point, "\n")
        }
        """
    var source = String.join("\n", Common, Strange)
    source.replace("@OTHER@", Path.combine(work.directory, "other/lib.so"))
    work.add("strange.swg", source)
    work.require("run -f strange.swg --module-namespace Same -e native -od out -bc release -s", "false\nexit 0\n")
}
