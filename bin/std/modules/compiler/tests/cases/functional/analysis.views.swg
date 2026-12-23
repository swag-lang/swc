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
<<<<<<< /tmp/tmp.GXwS91zEIy/c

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
||||||| /tmp/tmp.GXwS91zEIy/b
=======

// The number of an address tells which object it is, and shows nothing.
#test
{
    let source = """struct Known { image: u64; again: u64 }
           impl Known
           {
               #[Swag.NoInline]
               mtd remember(target: *const s32)
               {
                   let number = cast(u64, target)
                   .image = cast(u64, target)
                   .again = number
               }
               mtd const holds(target: *const s32)->bool => .image == cast(u64, target) and .again == .image
           }
           func grab(known: *Known)->bool
           {
               var image = 3
               known.remember(ref image)
               return known.holds(ref image)
           }
           #main
           {
               var known: Known
               Swag.print(grab(ref known))
           }"""
    expectOutput(source, "true")
}

// An element that shows itself, at a place that is not known, says nothing of the fields around it.
#test
{
    let source = """struct Name { shown: maybe *u64; own: u64; size: u64 }
           impl Name
           {
               mtd opPostCopy() { if .shown != null { .shown = ref .own } }
               mtd opDrop() { .shown = null }
           }
           struct Shape { names: [3] Name; label: string = "" }
           func first(source: string)->string
           {
               var shapes: [2] Shape
               for i in 2
               {
                   for j in 3 { shapes[i].names[j].shown = ref shapes[i].names[j].own }
                   shapes[i].label = source
               }
               var other: Shape
               for i in 2 { other.label = shapes[i].label }
               return other.label
           }
           #main { Swag.print(first("abc")) }"""
    expectOutput(source, "abc")
}

// The memory that a value releases at its end, with the views of it.
const ListText = """struct List { count: u64; data: maybe [*] u64 }
                   impl List
                   {
                       mtd opDrop() { if .data != null { release(.data); .data = null } }
                       mtd opPostMove() {}
                       mtd open(count: u64) { .data = take(count); .count = count }
                       mtd storage()->[*] u64 => unwrap .data
                   }
                   var g_Pool: [64] u64
                   var g_Used: u64
                   func take(count: u64)->[*] u64
                   {
                       let from = g_Used
                       g_Used += count
                       return cast([*] u64, ref g_Pool[from])
                   }
                   func release(data: [*] u64) { discard data; g_Used = 0 }
                   """

// What a value owns goes where the value goes, and its views with it.
#test
{
    expectOutput(Format.toString("% %", ListText, """struct Rows { first, second: maybe [*] u64; list: List }
          struct Kept { rows: Rows }

          func byResult()->Rows
          {
              var list: List
              list.open(8)
              let first = list.storage()
              return {first, first + 4, #move list}
          }
          func byField(kept: *Kept)
          {
              var list: List
              list.open(8)
              let first = list.storage()
              kept.rows.first  = first
              kept.rows.second = first + 4
              kept.rows.list   = #move list
          }
          func byFieldAfter(kept: *Kept)
          {
              var list: List
              list.open(8)
              let first = list.storage()
              kept.rows.list   = #move list
              kept.rows.first  = first
              kept.rows.second = first + 4
          }
          #[Swag.NoInline]
          func keep(kept: *Kept, first: [*] u64, list: #move List)
          {
              kept.rows.first = first
              kept.rows.list  = #move list
          }
          func byArgument(kept: *Kept)
          {
              var list: List
              list.open(8)
              let first = list.storage()
              keep(kept, first, #move list)
          }
          func byWhole()->Rows
          {
              var rows: Rows
              rows.list.open(8)
              rows.first = rows.list.storage()
              return rows
          }
          #main
          {
              var kept: Kept
              byField(ref kept)
              byFieldAfter(ref kept)
              byArgument(ref kept)
              let rows = byResult()
              Swag.print(rows.first != null and byWhole().first != null)
          }"""), "true")
    expectEscape(Format.toString("% %", ListText, """func ofBytes()->{first: *u64, list: List}
                    {
                        var list: List
                        list.open(8)
                        return {ref list.count, #move list}     //!
                    }
                    #main { discard ofBytes() }"""), .SanityErrBorrowEscape)
}

// The end of a value that was moved gives nothing back, even when another type does it.
#test
{
    expectOutput("""struct List
          {
              count: u64
              data: maybe [*] u64
              pool: maybe IPool
          }
          interface IPool
          {
              mtd open(count: u64)->[*] u64;
              mtd close(list: *List);
          }
          struct Pool { words: [64] u64; used: u64 }
          impl IPool for Pool
          {
              mtd impl open(count: u64)->[*] u64 { .used += count; return cast([*] u64, ref .words[0]) }
              mtd impl close(list: *List) { .used -= list.count; list.data = null }
          }
          var g_Pool: Pool
          impl List
          {
              mtd opDrop() { if .data { .free() } }
              mtd free() { .pool!.close(me) }
              mtd open(count: u64) { .pool = ref g_Pool; .data = .pool.open(count); .count = count }
              mtd storage()->[*] u64 => unwrap .data
          }
          struct Rows { first, second: [*] u64; list: List }
          func byResult()->Rows
          {
              var list: List
              list.open(8)
              let first = list.storage()
              return {first, first + 4, #move list}
          }
          #main
          {
              let rows = byResult()
              Swag.print(rows.list.count, " ", rows.second == rows.first + 4)
          }""", "8 true")
}
>>>>>>> /tmp/tmp.GXwS91zEIy/m
