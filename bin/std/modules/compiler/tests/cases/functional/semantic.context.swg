// Checks the context, its allocators, the arguments of the process and `Swag.panic`.

// A program has one context, which it can replace for a while.
#test
{
    let source =
        """func level()->u64 => Swag.getContext().user0
           
           func nested(value: u64)->u64
           {
               let outer = Swag.getContext()
               defer Swag.setContext(outer)
               var mine = deref outer
               mine.user0 += value
               Swag.setContext(mine)
               return value > 2 ? level() : nested(value + 1)
           }
           
           func inCompiler()->bool => Swag.jit() and Swag.runtimeFlags() == .FromCompiler and Swag.getContext().user0 == 0
           
           #main
           {
               let context = Swag.getContext()
               context.user0 = 7
               Swag.print(level(), " ", nested(1), " ", level(), "\\n")
               var other = deref context
               other.user3 = 9
               Swag.setContext(ref other)
               Swag.print(Swag.getContext() == ref other, " ", Swag.getContext().user3, "\\n")
               Swag.setContext(context)
               Swag.print(Swag.getContext() == context, " ", context.user3, "\\n")
               const K = #run inCompiler()
               Swag.print(K, Swag.jit(), Swag.runtimeFlags() == .Zero, #sizeof(Swag.Context), "\\n")
           }"""
    expectOutput(source, "7 13 7\ntrue 9\ntrue 0\ntruefalsetrue3056\n")
}

// The allocator of the context keeps the blocks apart, aligned, and gives their memory again.
#test
{
    let source =
        """using Swag
           
           func take(size: u64, alignment: u32 = 0)->[*] u8
           {
               var request = AllocatorRequest{size: size, alignment: alignment}
               (unwrap Swag.getContext().allocator).alloc(ref request)
               return cast([*] u8, unwrap request.address)
           }
           
           func give(address: *void, size: u64)
           {
               var request = AllocatorRequest{address: address, size: size}
               (unwrap Swag.getContext().allocator).free(ref request)
               Swag.require(request.address == null)
           }
           
           // Changes one of many blocks at each round, and checks that the others did not touch it.
           func churn(rounds: u32)->u64
           {
               var blocks: [100] maybe [*] u8
               var sizes:  [100] u64
               var seed = 7_u64
               for rounds
               {
                   seed = (seed * #wrap 6364136223846793005) + #wrap 1442695040888963407
                   let k = (seed >> 33) % 100
                   if let old = blocks[k]
                   {
                       Swag.require(old[0] == cast(u8, k) and old[sizes[k] - 1] == cast(u8, k))
                       give(old, sizes[k])
                   }
           
                   let alignment = 1_u32 << cast(u32, (seed >> 50) & 7)
                   sizes[k] = 1 + (seed >> 40) % ((seed >> 20) & 31 == 0 ? 60000_u64 : 700_u64)
                   let new = take(sizes[k], alignment)
                   Swag.require(cast(u64, new) & (alignment - 1) == 0)
                   new[0]            = cast(u8, k)
                   new[sizes[k] - 1] = cast(u8, k)
                   blocks[k] = new
               }
           
               var total = 0_u64
               for k in 100
               {
                   if let old = blocks[k]
                   {
                       total += old[0]
                       give(old, sizes[k])
                   }
               }
           
               return total
           }
           
           #main
           {
               const Known = #run churn(300)
               Swag.print(Known == churn(300), churn(3000), "\\n")
           
               // The same size finds the same block.
               let first = take(40)
               give(first, 40)
               Swag.print(take(33) == first, "\\n")
           
               var request = AllocatorRequest{size: 100}
               let allocator = unwrap Swag.getContext().allocator
               allocator.realloc(ref request)
               let block = cast([*] u8, unwrap request.address)
               for i in 100 { block[i] = cast(u8, i) }
               request.oldSize = 100
               request.size = 300000
               allocator.realloc(ref request)
               let large = cast([*] u8, unwrap request.address)
               Swag.print(large != block, large[99], "\\n")
               large[299999] = 3
               request.oldSize = 300000
               request.size = 20
               allocator.realloc(ref request)
               let small = cast([*] u8, unwrap request.address)
               Swag.print(small[0], small[19], "\\n")
               request.size = 0
               allocator.realloc(ref request)
               Swag.print(request.address == null)
               allocator.free(ref request)
               allocator.freeAll(ref request)
               request.size = 8
               request.alignment = 3
               allocator.alloc(ref request)
               Swag.print(request.address == null, "\\n")
           }"""
    expectOutput(source, "true4950\ntrue\ntrue99\n019\ntruetrue\n")
}

// The temporary allocator takes its buffer from the one of the context, which a program can write itself.
#test
{
    let source =
        """struct Counter
           {
               inner: Swag.IAllocator
               count, size: u64
           }
           
           impl Swag.IAllocator for Counter
           {
               mtd impl alloc(request: *Swag.AllocatorRequest)
               {
                   .count += 1
                   .size  += request.size
                   .inner.alloc(request)
               }
           
               mtd impl realloc(request: *Swag.AllocatorRequest) { .inner.realloc(request) }
               mtd impl free(request: *Swag.AllocatorRequest)
               {
                   .count -= 1
                   .inner.free(request)
               }
           }
           
           #main
           {
               let temporary = ref Swag.getContext().tempAllocator
               var request = Swag.AllocatorRequest{size: 100}
               temporary.IAllocator.alloc(ref request)
               Swag.print(request.address != null, temporary.used, " ")
               request.size = 200
               request.oldSize = 100
               temporary.IAllocator.realloc(ref request)
               Swag.print(temporary.used, " ")
               request.size = 5000000
               request.oldSize = 200
               temporary.IAllocator.realloc(ref request)
               Swag.print(temporary.totalLeak, " ")
               temporary.releaseAll()
               Swag.print(temporary.used, temporary.totalLeak, "\\n")
           
               var counter = Counter{unwrap Swag.getContext().allocator}
               var context = deref Swag.getContext()
               context.allocator = Swag.makeInterface(ref counter, Counter, Swag.IAllocator)
               let outer = Swag.getContext()
               defer Swag.setContext(outer)
               Swag.setContext(context)
               var blocks: [3] Swag.AllocatorRequest
               for ref it in blocks
               {
                   it.size = 1000
                   (unwrap Swag.getContext().allocator).alloc(it)
               }
           
               Swag.print(counter.count, " ", counter.size, " ")
               for ref it in blocks { (unwrap Swag.getContext().allocator).free(it) }
               Swag.print(counter.count, "\\n")
           }"""
    expectOutput(source, "true100 304 5000000 00\n3 3000 0\n")
}

// The arguments of the process. The helper of the tests names the program `tool`.
#test
{
    let source =
        """#main
           {
               let args = Swag.args()
               for arg in args { Swag.print("[", arg, "]") }
               Swag.print(Swag.args().buffer == args.buffer, Swag.processInfo().args == null, Swag.processInfo().modules.count)
               let known = Swag.processInfo().arguments
               if known != null { Swag.print(known.count) }
           }"""
    expectOutput(source, "[tool][][xy]truetrue03")
}

// A panic runs the hook of the context, then stops the program at the place that it was given.
#test
{
    expectOutput("""\
        #[Swag.NoReturn]
        func stop(loc = #callerlocation) { Swag.panic("stop", loc) }
        func find(x: s32)->s32
        {
            if x > 0 { return x }
            stop()
        }
        #main { Swag.print(find(4), " "); Swag.print(find(-1)) }
        """, "4 [panic at 6:1: stop]")
    expectOutput("""\
        #main
        {
            Swag.getContext().panic = func(message, loc) { Swag.print("hook ", message, " ", loc.lineStart, " ") }
            Swag.panic(null, #curlocation)
        }
        """, "hook  4 [panic at 4:18: ]")
}

// The same functions over the system, in a program without a host.
#test
{
    let source = """
        #main
        {
            for arg in Swag.args() { Swag.print("[", arg, "]") }
            var request = Swag.AllocatorRequest{size: 5000000}
            let allocator = unwrap Swag.getContext().allocator
            allocator.alloc(ref request)
            cast([*] u8, unwrap request.address)[4999999] = 1
            allocator.free(ref request)
            request.size = 10
            allocator.alloc(ref request)
            cast([*] u8, unwrap request.address)[9] = 1
            Swag.panic("done", #curlocation)
        }
        """
    for level in [OptimizationLevel.None, OptimizationLevel.Full]
    {
        let report = interpretProgram(source, level)
        Swag.require(report.output == "[tool][x]")
        Swag.require(report.error == "a.swg:13:20: error: panic: done\n" and report.exitCode == 102)
    }
}

// What the context refuses.
#test
{
    expectMessages("#main { Swag.setContext(5) }",
                   "1:25 sema_err_cannot_cast: cannot cast from 'integer' to '*const Context'\n1:25 sema_note_cast_explicit: consider an explicit cast if this conversion is intentional")
    expectMessages("#main { Swag.panic(\"a\", 5) }",
                   "1:25 sema_err_cannot_cast: cannot cast from 'integer' to 'SourceCodeLocation'")
    expectMessages("func f()->s32 { Swag.panic(\"a\", #curlocation)\n return 2 }\n#main { discard f(1) }",
                   "2:2 sema_warn_unreachable_code: unreachable code; [help] remove it, or move it before the statement that stops the flow\n1:22 sema_note_flow_stops_here: the flow of the block stops here\n3:19 sema_err_too_many_arguments: call to 'f' accepts 0 arguments, found 1")
    expectMessages("func f(x: s32)->s32 { if x == 1 { return 1 }\n Swag.panic(\"bad\", #curlocation) }\n#main { const K = #run f(2)\n Swag.print(K) }",
                   "2:20 sema_err_compiler_panic: compiler panic: bad")
    expectMessages("func stop(loc = #callerlocation) { Swag.panic(\"bad\", loc) }\n#run { let k = #run g()\n Swag.print(k) }\nfunc g()->s32 {\n stop()\n return 1 }",
                   "5:2 sema_err_compiler_panic: compiler panic: bad")
    expectMessages("#main { Swag.print(Swag.getContext().panicStackCount) }",
                   "1:38 sema_err_not_supported: this field of the context is not supported yet by this compiler")
    expectMessages("#[Swag.Foreign(\"libc.so.6\"), Swag.CallingConvention(.C)]\nfunc pthread_create(a: *u64, b: maybe *void, c: *void, d: maybe *void)->s32;\n#main { var t: u64\n discard pthread_create(ref t, null, ref t, null)\n Swag.print(Swag.getContext().user0) }",
                   "4:10 sema_err_not_supported: the call of a foreign function that does not follow the C convention is not supported yet by this compiler")
}

// How a function that must not return reaches its end.
#test
{
    expectMessages("#[Swag.NoReturn]\nfunc f() { for { break } }\n#main { f() }",
                   "2:6 sema_err_noreturn_reaches_end: function 'f' is marked '#[Swag.NoReturn]', but can reach its end; [help] call a terminating function on the path shown, or remove '#[Swag.NoReturn]' if the function can return\n2:18 sema_note_loop_break_continues: taking this 'break' leaves the loop and can reach the end of the function")
    expectMessages("#[Swag.NoReturn]\nfunc f(x: bool) { if x { unreachable } }\n#main { f(true) }",
                   "2:6 sema_err_noreturn_reaches_end: function 'f' is marked '#[Swag.NoReturn]', but can reach its end; [help] call a terminating function on the path shown, or remove '#[Swag.NoReturn]' if the function can return\n2:22 sema_note_condition_false_continues: when this condition is false, the function can reach its end")
    expectMessages("#[Swag.NoReturn]\nfunc f(x: bool) { scope(A) { if x { break to A }\n unreachable } }\n#main { f(true) }",
                   "2:6 sema_err_noreturn_reaches_end: function 'f' is marked '#[Swag.NoReturn]', but can reach its end; [help] call a terminating function on the path shown, or remove '#[Swag.NoReturn]' if the function can return\n2:37 sema_note_function_continues: the function can reach its end from here")
    expectMessages("#[Swag.NoReturn]\nfunc f() { }\n#main { f() }",
                   "2:6 sema_err_noreturn_reaches_end: function 'f' is marked '#[Swag.NoReturn]', but can reach its end; [help] call a terminating function on the path shown, or remove '#[Swag.NoReturn]' if the function can return\n2:10 sema_note_function_continues: the function can reach its end from here")
    expectMessages("#[Swag.NoReturn]\nfunc f(x: s32) { discard x }\n#main { f(1) }",
                   "2:6 sema_err_noreturn_reaches_end: function 'f' is marked '#[Swag.NoReturn]', but can reach its end; [help] call a terminating function on the path shown, or remove '#[Swag.NoReturn]' if the function can return\n2:18 sema_note_function_continues: the function can reach its end from here")
}

// A `switch` over an enum is whole when no other value is expected, and zero has a section.
#test
{
    expectMessages("#[Swag.Incomplete]\nenum E { A, B }\nfunc f(x: E)->s32 { switch x {\n case .A: return 1\n case .B: return 2\n } }\n#main { Swag.print(f(.A)) }",
                   "3:15 sema_err_missing_return: function 'f' can reach its end without returning a 's32'; [help] return a 's32' value on the path shown\n3:21 sema_note_switch_miss_continues: this switch does not guarantee a matching case, so control can reach the end of the function")
    expectMessages("enum E { A = 1, B }\nfunc f(x: E)->s32 { switch x {\n case .A: return 1\n case .B: return 2\n } }\n#main { Swag.print(f(.A)) }",
                   "2:15 sema_err_missing_return: function 'f' can reach its end without returning a 's32'; [help] return a 's32' value on the path shown\n2:21 sema_note_switch_miss_continues: this switch does not guarantee a matching case, so control can reach the end of the function")
}

// An open enum may leave values without a section.
#test
{
    let source =
        """#[Swag.Incomplete]
           enum E { A, B }
           #main
           {
               for it in E
               {
                   switch it
                   {
                   case .A: Swag.print("a")
                   }
               }
           }"""
    expectOutput(source, "a")
}

// The own field of a struct hides the one that `using` lends it.
#test
{
    let source =
        """struct Base { first: s64; value: s32 = 7 }
           struct Derived { using base: Base; value: s32 = 42 }
           
           #main
           {
               var it: Derived = {}
               Swag.print(it.value, it.base.value, it.first, " ")
               it.value = 5
               let p = ref it
               Swag.print(p.value, p.base.value)
           }"""
    expectOutput(source, "4270 57")
}

// A value of a few bytes travels as a number, and `#copy` makes one copy in a choice too.
#test
{
    let source =
        """struct Small { value: u32 }
           struct Holder { small: Small }
           struct Counted { value, b, c: u64 }
           var copies, drops: s32
           impl Counted
           {
               mtd opPostCopy() { copies += 1 }
               mtd opDrop() { drops += 1 }
           }
           
           #[Swag.NoInline]
           func change(holder: *Holder, small: Small)->u32
           {
               let before = small.value
               holder.small.value = 0
               return before + small.value
           }
           
           #[Swag.NoInline]
           func read(it: Counted)->u64 => it.value
           
           func choose(first: bool, a, b: *Counted)->u64 => read(first ? #copy deref a : #copy deref b)
           
           #main
           {
               var holder = Holder{Small{10}}
               Swag.print(change(ref holder, holder.small), holder.small.value, " ")
               var a = Counted{3, 0, 0}
               var b = Counted{4, 0, 0}
               Swag.print(choose(true, ref a, ref b), choose(false, ref a, ref b), " ", copies, drops)
           }"""
    expectOutput(source, "200 34 22")
}

// A value that is computed can be changed through an `any`, and one that is known cannot.
#test
{
    let source =
        """func add(value: any)->u64
           {
               let target = catch cast(*u64, value) { return 0 }
               deref target += 1
               return deref target
           }
           
           #main
           {
               var x = 5_u64
               let y = x + 1
               Swag.print(add(x), x, add(#copy x), x, add(x * 2), add(y), " ", add(7_u64))
           }"""
    expectOutput(source, "6676137 0")
}

// The private function of a source comes before what another one declares.
#test
{
    let sources = ParsedSources.from(["#global private\nnamespace B {}", "#global private\nfunc B(a: s32) => a\n#main { Swag.print(B(3)) }"])
    let result  = lowerSources(sources.sources.toSlice())
    Swag.require(result.errorCount == 0)
}

// The program can report an error or a warning of the compiler, which does nothing once it runs.
#test
{
    expectMessages("""func f(n: s32)->s32
        {
            Swag.compilerWarning("careful", #curlocation)
            if n > 1 { Swag.compilerError("too big", #curlocation) }
            return n
        }
        const A = #run f(1), B = #run f(2)
        #main { Swag.print(A, B, f(3)) }""",
                   """3:33 sema_warn_compiler_warning: compile-time warning: careful
                      4:42 sema_err_compiler_error: compile-time error: too big""")
    expectOutput("""func same(a, b: maybe string)->bool => Swag.stringCmp(a, b)
        #main
        {
            Swag.compilerError("not reported", #curlocation)
            Swag.print(same("ab", "ab"), same("ab", "ac"), same(null, ""), same(null, "a"))
        }""", "truefalsetruefalse")
}

// Large blocks are used again once free, and never two at a time.
#test
{
    const Source =
        """#main
           {
               var blocks: [14] maybe *void
               var sizes:  [14] u64
               let heap = unwrap Swag.getContext().allocator
               var bad  = 0
               var seed = 1_u32
               for 400
               {
                   seed = seed * #wrap 1103515245 + #wrap 12345
                   let at = (seed >> 16) % blocks.count
                   if blocks[at] != null
                   {
                       let bytes = cast([*] const u8, unwrap blocks[at])
                       if bytes[0] != cast(u8, at + 1) or bytes[sizes[at] - 1] != cast(u8, at + 1) { bad += 1 }
                       var gone = Swag.AllocatorRequest{address: blocks[at], size: sizes[at]}
                       heap.free(ref gone)
                       blocks[at] = null
                       continue
                   }

                   // From 16 KB to 32 MB.
                   sizes[at] = 20000_u64 << ((seed >> 8) % 12 & 15)
                   if at == 0 { sizes[at] = 34000000 }
                   var wanted = Swag.AllocatorRequest{size: sizes[at], alignment: at & 1 ? 4096 : 0}
                   heap.alloc(ref wanted)
                   blocks[at] = wanted.address
                   if blocks[at] == null { bad += 1; continue }
                   if at & 1 and cast(u64, blocks[at]) & 4095 != 0 { bad += 1 }
                   let bytes = cast([*] u8, unwrap blocks[at])
                   bytes[0]             = cast(u8, at + 1)
                   bytes[sizes[at] - 1] = cast(u8, at + 1)
               }

               Swag.print(bad)
           }"""

    expectOutput(Source, "0")
    expectCompiledOutput(Source, "0")
}

// Nothing is under way outside of a handler, which finds its error in the context.
#test
{
    let source =
        """func f(x: s32) fail { if x > 0 { fail x } }
           #main {
               let context = Swag.getContext()
               Swag.print(context.errorIndex, context.hasError, context.curError == null, context.errorCaptures == null)
               catch f(7)
               {
                   if context.curError is s32 as value { Swag.print(" ", deref value) }
                   catch f(8) { if context.curError is s32 as inner { Swag.print(" ", deref inner) } }
                   if context.curError is s32 as again { Swag.print(" ", deref again) }
               }

               Swag.print(" ", context.curError == null)
           }"""
    expectOutput(source, "00truetrue 7 8 7 true")
}
