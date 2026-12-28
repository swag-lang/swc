using Core

// The analyses of the finished code tell the same things from one thread and from several.

// Returns a program with enough code for several threads, and with mistakes in some of its functions.
private func manyFunctions(count: u32)->String
{
    var text: String
    text.append("""
        #global private
        #[Swag.NoInline]
        func release(address: *void)
        {
        var request: Swag.AllocatorRequest
        request.address = address
        request.size    = 16
        (unwrap Swag.getContext().allocator).free(ref request)
        }
        #[Swag.NoInline]
        func leave(address: *void) { release(address) }
        #[Swag.NoInline]
        func same1(p: *s32)->*s32 => p
        var kept: maybe *s32
        func work0(p: *s32, v: s32)->*s32 => v > 0 ? work1(p, v - 1) : p
        func work1(p: *s32, v: s32)->*s32 => v > 1 ? work0(p, v - 2) : p

        """)
    for i in 2 until count
    {
        // Each function gives back what it receives, after calls of others that are far before it or next to it.
        text.append(Format.toString("""
            func work%(p: *s32, v: s32)->*s32
            {
            var a = [v, v + 1, v + 2, v + 3]
            var view: maybe *s32
            scope { var local = v
                view = ref local
                a[0] += deref view }
            for i in 4 { a[i] += deref work%(ref a[i], v - 1) }
            let steps: [2] func(*s32, s32)->*s32 = [ref work%, ref work%]
            deref p += a[0] + a[1] * a[2] - a[3]
            return steps[cast(u32, v & 1)](work%(p, v - 1), v - 2)
            }
            #[Swag.NoInline]
            func same%(p: *s32)->*s32 => same%(p)
            const Steps%: [1] func(*s32)->*s32 = [ref same%]
            func later%(v: s32)->*s32 { var own = v
                let steps: [..] const func(*s32)->*s32 = Steps%
                return steps[0](ref own) }

            """,
                                    i,
                                    i / 2,
                                    i - 1,
                                    Math.min(i + 7, count - 1),
                                    i - 2,
                                    i,
                                    i / 2,
                                    i,
                                    i,
                                    i,
                                    i))
        if i % 40 == 0
        {
            text.append(Format.toString("func wrong%(v: s32)->*s32 { var own = v\n    return same%(ref own) }\n", i, i / 2))
            text.append(Format.toString("func twice%(p: *s32) { leave(p)\n    discard work%(p, 1)\n    leave(p) }\n", i, i / 4))
        }
    }

    text.append("#main\n{\n    var v = 1\n")
    for i in 2 until count
    {
        text.append(Format.toString("    discard work%(ref v, 1)\n    discard same%(ref v)\n    discard later%(1)\n", i, i, i))
        if i % 40 == 0
        {
            text.append(Format.toString("    discard wrong%(1)\n    if kept { twice%(kept) }\n", i, i))
        }
    }

    text.append("}\n")
    return text
}

// Returns the messages about a source that `workers` threads judge, in their order.
private func messagesFrom(source: string, workers: u32)->String
{
    var file = SourceFile.fromText("t.swg", source)
    var unit: SyntaxUnit
    unit.parse(ref file)
    discard lowerSources([LoweringSource{ref file, ref unit}], {workers: workers})
    var result: String
    for ref item in unit.diagnostics.items
    {
        result.append(Format.toString("% % %\n", item.start, item.id, item.message))
    }

    return result
}

#test
{
    let source  = manyFunctions(400)
    let correct = messagesFrom(source.toString(), 1)
    Swag.require(Utf8.contains(correct.toString(), "SanityErrBorrowEscape") and Utf8.contains(correct.toString(), "SanityErrDoubleFree"), correct.toString())
    for workers in [2_u32, 3, 8]
    {
        Swag.require(messagesFrom(source.toString(), workers) == correct, "the threads change the messages")
    }
}
