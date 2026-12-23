// Views that outlive what they show, and programs near them that are right.

// Expects `body`, the content of a source, to be refused by the message `id` at the only line that ends with `//!`.
private func expectEscape(source: string, id: DiagnosticId, caller = #callerlocation)
{
    var file = SourceFile.fromText("t.swg", source)
    var unit: SyntaxUnit
    unit.parse(ref file)
    let program = lowerSources([LoweringSource{ref file, ref unit}])
    var count: u64
    for ref item in unit.diagnostics.items where item.severity == .Error
    {
        count += 1
        let text = file.text()
        var end  = cast(u64, item.start)
        while end < text.count and text[end] != '\n'
        {
            end += 1
        }

        Swag.require(item.id == id and text[end - 3] == '/' and text[end - 1] == '!', item.message.toString(), caller)
    }

    Swag.require(count == 1 and program.errorCount == 1, "one message is expected", caller)
}

#test
{
    expectEscape("""func get()->*s32
                    {
                        var v = 1
                        return ref v     //!
                    }
                    #main { discard get() }""", .SanityErrBorrowEscape)
    expectEscape("""var kept: maybe *s32
                    func keep()
                    {
                        var v = 1
                        kept = ref v     //!
                    }
                    #main { keep() }""", .SanityErrBorrowEscape)
    expectEscape("""func all(values: [4] s32)->[..] const s32 => values     //!
                    #main { discard all([1, 2, 3, 4]) }""", .SanityErrBorrowEscape)
    expectEscape("""func sum()
                    {
                        var view: maybe *s32
                        scope
                        {
                            var v = 1
                            view = ref v     //!
                        }
                        if view != null { discard deref view }
                    }
                    #main { sum() }""", .SanityErrBorrowScopeEscape)
    expectEscape("""func get(v: s32)->[..] const s32
                    {
                        let list = [1, 2, v]
                        let view: [..] const s32 = list
                        return view     //!
                    }
                    #main { discard get(3) }""", .SanityErrBorrowEscape)
}

// Another function keeps or returns the view.
#test
{
    expectEscape("""func same(p: *s32)->*s32 => p
                    func get()->*s32
                    {
                        var v = 1
                        return same(ref v)     //!
                    }
                    #main { discard get() }""", .SanityErrBorrowEscape)
    expectEscape("""struct Node { next: maybe *Node; value: s32 }
                    func link(node, next: *Node) { node.next = next }
                    func grow(node: *Node)
                    {
                        var last = Node{value: 3}
                        link(node, ref last)     //!
                    }
                    #main { var node: Node; grow(ref node) }""", .SanityErrBorrowEscape)
    expectEscape("""struct Pair!{T} { p: maybe *T }
                    func fill!{T}(pair: *Pair!{T}, p: *T, n: u32)
                    {
                        if n != 0 { fill(pair, p, n - 1) }
                        pair.p = p
                    }
                    func give!{T}(pair: *Pair!{T})
                    {
                        var v: T
                        fill(pair, ref v, 2)     //!
                    }
                    #main { var a: Pair!{s32}; var b: Pair!{u8}; give(ref a); give(ref b) }""", .SanityErrBorrowEscape)
}

// What has no name ends with its statement when something runs at its end.
#test
{
    expectEscape("""struct Item { v: s32 = 1 }
                    impl Item { mtd const at()->*const s32 => ref .v }
                    func make()->Item => {5}
                    #main
                    {
                        let p = make().at()     //!
                        Swag.print(deref p)
                    }""", .SanityErrBorrowTemporary)
}

// No option of the program turns the rule off.
#test
{
    expectEscape("""#global #[Swag.Sanity(.All, false), Swag.Safety(.All, false), Swag.Optimize(true)]
                    func get()->*s32
                    {
                        var v = 1
                        return ref v     //!
                    }
                    #main { discard get() }""", .SanityErrBorrowEscape)
}

#test
{
    let source =
        """func same(p: *s32)->*s32 => p
           func get()->*s32
           {
               var v = 1
               return same(ref v)
           }

           const Bad = #run deref get()
           #main {}"""
    let expected =
        """5:5 sanity_err_borrow_escape: borrowed data from local variable 'v' escapes through a return value; [help] copy the data or keep 'v' alive longer
           4:9 sema_note_borrow_source_declared_here: borrow source 'v' is declared here"""
    expectMessages(source, expected)
}

// Views that end first, that something takes back, and that only show what the caller owns.
#test
{
    let source =
        """struct Node { next: maybe *Node; value: s32 }
           struct Tree { left, right, parent: maybe *Tree; value: s32 }
           struct Item { v: s32 }
           impl Item { mtd const at()->*const s32 => ref .v }
           func make(v: s32)->Item => {v}

           var kept: maybe *s32
           func borrow(p: *s32)->s32
           {
               kept = p
               let result = deref p + 1
               kept = null
               return result
           }

           func lend()->s32 { var v = 4; return borrow(ref v) }

           func last(node: *Node)->*Node
           {
               var item = node
               while item.next != null { item = item.next }
               return item
           }

           func depth(tree: maybe *Tree)->s32
           {
               if tree == null { return 0 }
               return 1 + Swag.max(depth(tree.left), depth(tree.right))
           }

           func attach(tree: *Tree)->*Tree
           {
               var root = tree
               while root.parent != null { root = root.parent }
               return root
           }

           func pick(a, b: *s32, isFirst: bool)->*s32 => isFirst ? a : b

           func count()->u64
           {
               let list = [1, 2, 3]
               let view: [..] const s32 = list
               return view.count
           }

           #main
           {
               Swag.print(lend(), make(7).at() == null ? 0 : 1, deref make(6).at(), "|")
               var a = Node{value: 1}
               var b = Node{value: 2}
               a.next = ref b
               Swag.print(last(ref a).value, "|")

               var root = Tree{value: 3}
               var leaf = Tree{value: 4}
               root.left   = ref leaf
               leaf.parent = ref root
               Swag.print(depth(ref root), attach(ref leaf).value, "|")

               var x = 8
               var y = 9
               let p = pick(ref x, ref y, false)
               Swag.print(deref p, count())
           }"""
    expectOutput(source, "516|2|23|93")
}

// A caught error gives a copy of what it holds, and a pool only lends what it gives.
#test
{
    let source =
        """struct Bad { v: s32 }
           func work(v: s32) fail { fail Bad{v} }

           func codeOf(error: any)->s32 => error is Bad ? (assume cast(*const Bad, error)).v : 0

           func again() fail
           {
               var one: Swag.Error
               catch try work(5) into one
               fail unwrap one.value()
           }

           struct Saver { kept: Swag.Error }
           impl Saver { mtd save(failure: Swag.Error) { .kept = failure } }

           func save(saver: *Saver)
           {
               var two: Swag.Error
               catch try work(6) into two
               saver.save(two)
           }

           struct Job { input: maybe *const s32 }
           struct Pool { items: [2] maybe *Job }
           impl Job { mtd run(input: *const s32)->s32 { .input = input; return deref input * 2 } }
           var ended: maybe *const Ender
           struct Ender { v: s32 }
           impl Ender { mtd opDrop() { ended = me } }
           func end(v: Ender)->s32 => v.v

           var job:  Job
           var pool: Pool
           func use()->s32
           {
               let input = 21
               return (unwrap pool.items[0]).run(ref input)
           }

           #main
           {
               catch try again() as error { Swag.print(codeOf(error), "|") }
               var saver: Saver
               save(ref saver)
               catch saver.kept.raise() as error { Swag.print(codeOf(error), "|") }
               pool.items[0] = ref job
               Swag.print(use(), end({7}))
           }"""
    expectOutput(source, "5|6|427")
}

// A copy without name ends with its statement, and a store under a condition also keeps the view.
#test
{
    expectEscape("""struct Data { values: [3] u64 }
                    func get(data: *Data)->[..] const u64
                    {
                        return (#copy deref data).values     //!
                    }
                    #main { var d: Data; discard get(ref d) }""", .SanityErrBorrowTemporary)
    expectEscape("""struct Bag { items: maybe [*] maybe *s32; count: u64; store: [4] maybe *s32 }
                    impl Bag
                    {
                        mtd add(p: *s32)
                        {
                            if .items == null { .items = ref .store[0] }
                            .items[.count] = p
                            .count += 1
                        }
                    }
                    func fill(bag: *Bag) { var v = 1; bag.add(ref v) }     //!
                    #main { var bag: Bag; fill(ref bag) }""", .SanityErrBorrowEscape)
    expectEscape("""struct Bad { v: s32 }
                    func work() fail { fail Bad{1} }
                    func keep(goal: *maybe any)
                    {
                        var one: Swag.Error
                        catch work() into one
                        deref goal = one.value()     //!
                    }
                    #main { var a: maybe any; keep(ref a) }""", .SanityErrBorrowEscape)
}

// The address of a variable that becomes a number is no longer a view, wherever the number goes.
#test
{
    let source = """struct Mark { top: u64; seen: [2] u64 }
                    impl Mark
                    {
                        mtd note(value: *s32) { .top = cast(u64, ref value) }
                        mtd see(place: u64)   { .seen[1] = place }
                    }
                    func fill(mark: *Mark)
                    {
                        var v = 1
                        mark.note(ref v)
                        mark.see(cast(u64, ref v))
                        discard Swag.atomicExchange(ref mark.seen[0], cast(u64, ref v))
                        Swag.atomicStore(ref mark.top, cast(u64, ref v))
                    }
                    #main
                    {
                        var mark: Mark
                        fill(ref mark)
                        Swag.print(mark.top != 0, mark.seen[0] != 0, mark.seen[1] != 0)
                    }"""
    expectOutput(source, "truetruetrue")
}
