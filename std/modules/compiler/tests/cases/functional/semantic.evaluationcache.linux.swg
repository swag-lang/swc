#global if #os == Swag.TargetOs.Linux
#global private

using Core

// Only what the allocator needs from the system keeps the result of machine code.
#test
{
    const Source = """
        #[Swag.Foreign("libc.so.6", callconv: .C)]
        {
            func getpid()->s32
            func abs(value: s32)->s32
        }
        func unused()->u32 => 3
        func fill()->u32
        {
            var allocator: Swag.Allocator
            let source    = cast(Swag.IAllocator, ref allocator)
            var request = Swag.AllocatorRequest{size: 40000}
            source.alloc(ref request)
            let bytes = cast([*] u32, unwrap request.address)
            var result = 0_u32
            for i in 1000_u32 { bytes[i] = i }
            for i in 1000_u32 { result += bytes[i] }
            return result
        }
        const Result = #run fill()
        #main { Swag.print(Result, unused()) }
        """
    let store = ResultStore.create()
    store.compile(Source, 0, 1)
    store.compile(Source, 0, 1)
    store.compile(Source, 1, 0)

    // A function that did not run changes nothing, unlike one that did.
    store.compile(changed(Source, "=> 3", "=> 4"), 1, 0)
    store.compile(changed(Source, "= i }", "= i + 1 }"), 0, 1)

    // Another function of the program can ask for anything.
    for call in ["discard getpid()", "discard abs(-1)"]
    {
        let source = changed(Source, "return result", Format.toString("%; return result", call))
        store.compile(source, 0, 0)
        store.compile(source, 0, 0)
    }
}
