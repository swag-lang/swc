#global if #os == Swag.TargetOs.Linux
#global private

using Core

// An evaluation that calls a library runs in each build: what it gives can change, as the clock does.
#test
{
    const Source = """
        struct Moment
        {
            seconds, rest: s64
        }
        #[Swag.Foreign("libc.so.6", callconv: .C)]
        {
            func getpid()->s32
            func clock_gettime(clock: s32, moment: *Moment)->s32
        }
        #[Swag.ConstExpr]
        func fill()->u64
        {
            var result = 0_u64
            for i in 100000_u64 { result ^= i * i }
            return result
        }
        const Result = #run fill()
        #main { Swag.print(Result) }
        """
    let store = ResultStore.create()
    store.compile(Source, 0, 1)
    store.compile(Source, 1, 0)
    for call in ["discard getpid()", "var now: Moment; discard clock_gettime(1, ref now); result += now.seconds < 0 ? 1_u64 : 0"]
    {
        let source = changed(Source, "return result", Format.toString("%; return result", call))
        store.compile(source, 0, 0)
        store.compile(source, 0, 0)
        store.compile(source, 0, 0)
    }
}
