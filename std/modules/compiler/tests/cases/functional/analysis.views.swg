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
    expectEscape(Format.toString("% %", ListText, """func toOther()->[*] u64
                    {
                        var list: List
                        list.open(8)
                        let first = list.storage()
                        let other = #move list
                        discard other.count
                        return first     //!
                    }
                    #main { discard toOther() }"""), .SanityErrBorrowEscape)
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

// A name that the caller gives to a macro is in the source of the caller, whose tokens can be after the last of the macro.
#test
{
    var macros = SourceFile.fromText("m.swg", """struct Bag { values: [3] s32 }
              impl Bag
              {
                  #[Swag.Macro]
                  mtd opVisit!{ptr: bool}(stmt: #code(var item))
                  {
                      for i in 3 { #inject(stmt, item = cast(*s32, ref me.values[i])) }
                  }
              }""")
    var caller = SourceFile.fromText("t.swg", """func pad(a, b, c, d, e, f, g, h: s32)->s32 => a + b + c + d + e + f + g + h
              func wide(a, b, c, d, e, f, g, h: s32)->s32 => pad(a, b, c, d, e, f, g, h) * 2
              #main
              {
                  var bag = Bag{[1, 2, 3]}
                  var sum = wide(1, 2, 3, 4, 5, 6, 7, 8)
                  for number in bag { sum += deref number }
                  Swag.print(sum)
              }""")
    var first, second: SyntaxUnit
    first.parse(ref macros)
    second.parse(ref caller)
    let program = lowerSources([LoweringSource{ref macros, ref first}, LoweringSource{ref caller, ref second}])
    for ref item in second.diagnostics.items
    {
        Swag.require(false, item.message.toString())
    }

    Swag.require(program.errorCount == 0)
}

// Expects each message of `body` to be `ids`, in the order of the source, on a line that ends with `//!`.
private func expectReleases(body: string, ids: [..] const DiagnosticId, caller = #callerlocation)
{
    let source = Format.toString("""#global #[Swag.Sanity(.Lifecycle, true)]
                    #[Swag.NoInline]
                    func take()->*s32
                    {
                        var request: Swag.AllocatorRequest
                        request.size = 4
                        (unwrap Swag.getContext().allocator).alloc(ref request)
                        return assume cast(*s32, unwrap request.address)
                    }
                    #[Swag.NoInline]
                    func give(p: *s32)
                    {
                        var request: Swag.AllocatorRequest
                        request.address = p
                        request.size    = 4
                        (unwrap Swag.getContext().allocator).free(ref request)
                    }
                    %""", body)
    var file   = SourceFile.fromText("t.swg", source.toString())
    var unit: SyntaxUnit
    unit.parse(ref file)
    let program = lowerSources([LoweringSource{ref file, ref unit}])
    var count: u64
    for ref item in unit.diagnostics.items where item.severity == .Error
    {
        let text = file.text()
        var end  = cast(u64, item.start)
        while end < text.count and text[end] != '\n'
        {
            end += 1
        }

        Swag.require(count < ids.count and item.id == ids[count] and text[end - 1] == '!', item.message.toString(), caller)
        count += 1
    }

    Swag.require(count == ids.count and program.errorCount == ids.count, "a message is missing", caller)
}

// A block that was released is not used again, whatever name its address has.
#test
{
    expectReleases("""#main { let p = take(); give(p); deref p = 1 }     //!""", [.SanityErrUseAfterFree])
    expectReleases("""#main { let p = take(); let q = p; give(p); give(q) }     //!""", [.SanityErrDoubleFree])
    expectReleases("""#main { var v = 1; give(ref v) }     //!""", [.SanityErrFreeBorrowed])
    expectReleases("""var g: s32
                    #main { give(ref g) }     //!""", [.SanityErrFreeGlobal])
    expectReleases("""#[Swag.NoInline]
                    func pass(p: *s32, depth: u32)->*s32 => depth == 0 ? p : back(p, depth - 1)
                    #[Swag.NoInline]
                    func back(p: *s32, depth: u32)->*s32 => pass(p, depth)
                    #[Swag.NoInline]
                    func end(p: *s32) { give(pass(p, 2)) }
                    #main { let p = take(); end(p); deref p = 1 }     //!""", [.SanityErrUseAfterFree])
}

// A function that releases what a variable of the module holds is not judged by its callers.
#test
{
    expectReleases("""var held: maybe *s32
                    #[Swag.NoInline]
                    func reset() { give(unwrap held); held = null }
                    func resetOn(isTwice: bool)
                    {
                        give(unwrap held)
                        if isTwice { reset() }
                    }
                    #main { held = take(); resetOn(false) }     //!""", [])
}

// Each turn of a loop releases another block.
#test
{
    expectReleases("""struct Node { next: maybe *Node; value: s32 }
                    #[Swag.NoInline]
                    func giveNode(node: *Node) { give(ref node.value) }
                    func clear(first: maybe *Node)
                    {
                        var node = first
                        while node
                        {
                            let next = node.next
                            giveNode(node)
                            node = next
                        }
                    }
                    #main
                    {
                        clear(null)
                        for 3 { let p = take(); deref p = 1; give(p) }
                        var p = take()
                        give(p)
                        p = take()
                        deref p = 2
                        give(p)
                    }""", [])
}

// A pointer can receive its own value.
#test
{
    expectReleases("""#main { var p = take(); p = p; give(p) }""", [])
    expectReleases("""#main { var p = take(); let q = take(); p = deref q == 1 ? p : q; give(p) }""", [])
    expectReleases("""#main { var p = take(); for 3 { let t = p; p = t }; give(p) }""", [])
    expectReleases("""#main { var p = take(); p = p; give(p); deref p = 1 }     //!""", [.SanityErrUseAfterFree])
}

// The note about a name that the caller of a macro writes is in the source of the caller, not of the macro.
#test
{
    let bag  = SourceFile.fromText("bag.swg", """struct Item { a, b, c: s64 }
                                                struct Bag { items: [2] Item }
                                                impl Bag
                                                {
                                                    #[Swag.Macro]
                                                    mtd const opVisit!{ptr: bool}(stmt: #code(var item: Item))
                                                    {
                                                        discard ptr
                                                        for i in 2 { #inject(stmt, item = .items[i]) }
                                                    }
                                                }""")
    let user = SourceFile.fromText("user.swg", """func get(bag: *const Bag)->s64
                                                  {
                                                      var kept: maybe *const s64
                                                      for element in bag { kept = ref element.b }
                                                      return kept ? deref kept : 0
                                                  }
                                                  #main { var bag: Bag; discard get(ref bag) }""")
    var one, two: SyntaxUnit
    one.parse(ref bag)
    two.parse(ref user)
    let program = lowerSources([LoweringSource{ref bag, ref one}, LoweringSource{ref user, ref two}])
    Swag.require(program.errorCount == 1)
    Swag.require(one.diagnostics.items.count == 0)
    Swag.require(two.diagnostics.items[0].id == .SanityErrBorrowScopeEscape)
    let text  = user.text()
    var shown = 0
    for ref item in two.diagnostics.items where item.id == .SemaNoteBorrowSourceDeclaredHere
    {
        Swag.require(text[item.start to item.start + 6] == "element")
        shown += 1
    }

    Swag.require(shown == 1)
}

// The summary of a foreign function tells what it does with the addresses it receives.
#test
{
    expectEscape("""#[Swag.Foreign(module: "c", callconv: .C), Swag.BorrowSummary(1)]
                    func strrchr(s: [*] const u8, c: s32)->maybe [*] const u8;
                    func get()->maybe [*] const u8
                    {
                        var a: [4] u8 = [65, 66, 0, 0]
                        return strrchr(ref a[0], 66)     //!
                    }
                    #main { discard get() }""", .SanityErrBorrowEscape)
    expectEscape("""#[Swag.Foreign(module: "c", callconv: .C), Swag.BorrowSummary(0, stores: 2)]
                    func keep(n: u64, p: *void);
                    func get()
                    {
                        var v = 1
                        keep(1, ref v)     //!
                    }
                    #main { get() }""", .SanityErrBorrowEscape)
    expectEscape("""#[Swag.Foreign(module: "c", callconv: .C), Swag.BorrowSummary(0, into: 0x400)]
                    func put(text: string, target: **void);
                    #[Swag.Foreign(module: "c", callconv: .C), Swag.BorrowSummary(0, into: 0x400)]
                    func link(n: u64, target: **void, from: *void);
                    func get(target: **void)
                    {
                        var v = 1
                        link(1, target, ref v)     //!
                    }
                    #main { var v = 1; var p: *void = ref v; get(ref p); put("", ref p) }""", .SanityErrBorrowEscape)
    expectEscape("""#[Swag.Foreign(module: "c", callconv: .C), Swag.BorrowSummary(0, frees: 1)]
                    func free(p: *void);
                    #[Swag.Foreign(module: "c", callconv: .C)]
                    func malloc(size: u64)->*void;
                    func get()->u8
                    {
                        let p = malloc(8)
                        free(p)
                        return deref cast(*u8, p)     //!
                    }
                    #main { discard get() }""", .SanityErrUseAfterFree)
}

// What the caller gave can come back, and what a function without a summary does is not known.
#test
{
    let source =
        """#[Swag.Foreign(module: "c", callconv: .C), Swag.BorrowSummary(1)]
           func strrchr(s: [*] const u8, c: s32)->maybe [*] const u8;
           #[Swag.Foreign(module: "c", callconv: .C)]
           func memchr(s: [*] const u8, c: s32, n: u64)->maybe [*] const u8;
           func same(s: [*] const u8)->maybe [*] const u8 => strrchr(s, 66)
           func other()->maybe [*] const u8
           {
               var a: [4] u8 = [65, 66, 0, 0]
               return memchr(ref a[0], 66, 4)
           }
           #main { discard same(("ab").buffer); discard other() }"""
    let file = SourceFile.fromText("t.swg", source)
    var unit: SyntaxUnit
    unit.parse(ref file)
    let program = lowerSources([LoweringSource{ref file, ref unit}])
    Swag.require(unit.diagnostics.items.count == 0)
    Swag.require(program.errorCount == 0)
}

// An element at an index that is not known can be any element of its array, and never a field beside it.
#test
{
    const Types = """struct E { p: maybe *const s32, q: maybe *const s32, n: u64, m: u64 }
struct B { head: maybe *const s32, items: [4] E, tail: maybe *const s32, h: [3] u64, far: maybe *const s32 }
struct N { rows: [3] B }
func first(b: *const B, i: u64)->maybe *const s32 => b.items[i].p
#main { discard get(1) }
"""
    for body in ["b.items[i].p = ref x; return b.items[3].p",
                 "b.items[3].p = ref x; return b.items[i].p",
                 "b.items[3].p = ref x; return first(ref b, i)",
                 "b.items[1].q = ref x; let c = b.items[i]; return c.q",
                 "b.items[2].p = ref x; for e in b.items where e.n == i { return e.p }; return null",
                 "var n: N; n.rows[2].items[3].p = ref x; return n.rows[i].items[i].p"]
    {
        expectEscape(Format.toString("%func get(i: u64)->maybe *const s32 { var x = 1; var b: B; b.h[0] = i; % } //!\n", Types, body).toString(),
                     .SanityErrBorrowEscape)
    }

    for body in ["b.tail = ref x; discard b.tail; return b.items[i].p",
                 "b.far = ref x; discard b.far; return b.items[i].p",
                 "b.far = ref x; discard b.far; return first(ref b, i)",
                 "b.far = ref x; discard b.far; for e in b.items where e.n == i { return e.p }; return null"]
    {
        let source = Format.toString("%func get(i: u64)->maybe *const s32 { var x = 1; var b: B; b.h[0] = i; % }\n", Types, body)
        var file   = SourceFile.fromText("t.swg", source.toString())
        var unit: SyntaxUnit
        unit.parse(ref file)
        let program = lowerSources([LoweringSource{ref file, ref unit}])
        Swag.require(program.errorCount == 0, body)
    }
}

// What a variable owns ends with its block. A view of it is not read later, in whatever place it was put.
#test
{
    const Types = """using Swag
struct Text { data: maybe [*] u8, count: u64 }
impl Text
{
    mtd opDrop()
    {
        if not .data { return; }
        var request: AllocatorRequest
        request.address = .data
        request.size    = 8
        (unwrap Swag.getContext().allocator).free(ref request)
        .data = null
    }
    mtd const view()->string => .count == 0 ? "" : Swag.makeString(unwrap .data, .count)
}
#[Swag.NoInline]
func make()->Text
{
    var request: AllocatorRequest
    request.size = 8
    (unwrap Swag.getContext().allocator).alloc(ref request)
    let data = cast([*] u8, unwrap request.address)
    data[0] = 'a'
    return {data, 1}
}
struct Reader { text: string, rank: u64 }
impl Reader
{
    mtd start(text: string) { .text = text; .rank = 1 }
    mtd const peek()->u8 => .text[0]
}
func use(text: string)->u8 => text[0]
#main { discard get(1) }
"""

    // The variable, a known element, any element, a field, what a method kept, and the next turn of a loop.
    for body in ["var v = \"b\"; if i == 1 { let s = make(); v = s.view() }; return v[0]",
                 "var v = [\"b\", \"c\"]; if i == 1 { let s = make(); v[1] = s.view() }; return use(v[1])",
                 "var v = [\"b\", \"c\"]; if i == 1 { let s = make(); v[i] = s.view() }; return v[i][0]",
                 "var v = [\"b\", \"c\"]; if i == 1 { let s = make(); v[1] = s.view() }; for t in v where t[0] == 'a' { return 1 }; return 0",
                 "var r = Reader{\"b\", 0}; if i == 1 { let s = make(); r.text = s.view() }; return r.text[0]",
                 "var r = Reader{\"b\", 0}; if i == 1 { let s = make(); r.start(s.view()) }; return r.peek()",
                 "var v = \"b\"; for _ in 3 { discard use(v); let s = make(); v = s.view() }; return 0"]
    {
        expectEscape(Format.toString("%func get(i: u64)->u8 { % } //!\n", Types, body).toString(), .SanityErrBorrowScopeEscape)
    }

    // The value moved out, the view was replaced or read in the block, or only what is beside it is read.
    for body in ["var v = \"b\"; var o: Text; if i == 1 { var s = make(); v = s.view(); o = #move s }; return v[0] + cast(u8, o.count)",
                 "var v = [\"b\", \"c\"]; if i == 1 { let s = make(); v[1] = s.view() }; v[1] = \"d\"; return v[1][0]",
                 "var v = [\"b\", \"c\"]; if i == 1 { let s = make(); v[1] = s.view() }; return v[0][0]",
                 "var v = [\"b\", \"c\"]; var n: u8; for j in 2 { let s = make(); v[j] = s.view(); n += v[j][0] }; return n",
                 "var r = Reader{\"b\", 0}; var n: u8; for _ in 2 { let s = make(); r.start(s.view()); n += r.peek() }; return n"]
    {
        let source = Format.toString("%func get(i: u64)->u8 { discard i; % }\n", Types, body)
        var file   = SourceFile.fromText("t.swg", source.toString())
        var unit: SyntaxUnit
        unit.parse(ref file)
        let program = lowerSources([LoweringSource{ref file, ref unit}])
        Swag.require(program.errorCount == 0, unit.diagnostics.items.isEmpty() ? body : unit.diagnostics.items[0].message.toString())
    }
}
