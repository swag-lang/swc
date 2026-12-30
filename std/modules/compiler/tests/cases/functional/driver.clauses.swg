#global private

using Core

const Lines = """
    using Core

    struct Node { name: String, next: maybe *Node }
    struct Bag  { items: Array!{Node}, shown: maybe *Node, total: u64 }

    interface Shape
    {
        mtd reset(node: *Node)
    }

    impl Bag
    {
        mtd clear() { .items.clear() }
        mtd keep(node: *Node) { .shown = node }
        mtd count(value: *const u64) { .total += deref value }
        mtd const pick(other: *const Node, useOther: bool)->*const Node => useOther ? other : ref .items[0]
        private mtd hidden() { .items.clear() }
    }

    impl Shape for Bag
    {
        mtd impl reset(node: *Node) { .items.clear()
            node.next = null }
    }

    func longest(a, b: string)->string
    {
        return a.count > b.count ? a : b
    }

    func constant(a, b: string)->string => a == b ? "x" : "y"
    func destroy(node: maybe *Node) { Memory.delete(node) }
    func destroyBoth(a, b: maybe *Node) { Memory.delete(a)
        Memory.delete(b) }
    func nodeAfter(bag: *const Bag, next: *Node)->*Node
    {
        let node = Memory.new!{Node}()
        node.next = bag.total != 0 ? next : bag.shown
        return node
    }

    func nodeOf(bag: *Bag, next: *Node)->*Node
    {
        if bag.items.count
        {
            return ref bag.items[0]
        }

        let node = Memory.new!{Node}()
        node.next = bag.shown
        return next.next ? next : node
    }

    func swapThem!{T}(x, y: *T) { let z = deref x
        deref x = deref y
        deref y = z }

    #main
    {
        var a, b: Node
        swapThem(ref a.next, ref b.next)
        destroy(null)
        destroyBoth(null, null)
        Swag.print(longest(constant("", ""), "yes"), "\\n")
    }

    """

const Expected = [
    "mtd reset(node: *Node)\n        where ends me\n",
    "mtd clear()\n        where ends .items { .items.clear() }\n",
    "mtd keep(node: *Node)\n        where .shown keeps node { .shown = node }\n",
    "mtd count(value: *const u64) { .total += deref value }\n",
    "->*const Node\n        where result from me or other => useOther",
    "private mtd hidden() { .items.clear() }\n",
    "mtd impl reset(node: *Node) { .items.clear()\n        node.next = null }\n",
    "func longest(a, b: string)->string\n    where result from a or b\n{\n",
    "func constant(a, b: string)->string\n    where result from nothing => a == b",
    "func nodeAfter(bag: *const Bag, next: *Node)->*Node\n    where result keeps bag.shown, next\n{",
    "func nodeOf(bag: *Bag, next: *Node)->*Node\n    where result from bag or next\n    where result keeps bag.shown\n{",
    "func destroy(node: maybe *Node)\n    where ends node {",
    "func destroyBoth(a, b: maybe *Node)\n    where ends a, b {"]

// The clauses go under their signatures, once, and change nothing to what the program does.
#test
{
    var work = DriverWorkspace{root: rootOfSources()}
    work.add("m/module.swg", "#import(\"core\", location: \"swag@std\")\n")
    work.add("m/src/a.swg", Lines)
    let before = work.text("m/src/a.swg")
    let dry    = work.run("fix --clauses --dry-run --module m")
    Swag.require(Utf8.contains(cast([..] const u8, dry), "Would write:\n  Clauses: ") and Utf8.endsWith(cast([..] const u8, dry), "command ok: fix m\nexit 0\n"), dry.toString())
    Swag.require(work.text("m/src/a.swg") == before)

    let first = work.run("fix --clauses --module m")
    Swag.require(Utf8.contains(cast([..] const u8, first), "Written:\n  Clauses: "), first.toString())
    let after = work.text("m/src/a.swg")
    for lines in Expected
    {
        Swag.require(Utf8.contains(cast([..] const u8, after), lines), after.toString())
    }

    work.require("run -s --module m", "yes\nexit 0\n")
    let again = work.run("fix --clauses --module m")
    Swag.require(Utf8.contains(cast([..] const u8, again), "Clauses: 0 in 0 files"), again.toString())
    Swag.require(work.text("m/src/a.swg") == after)
}

// Only the functions that make a caller forget what proves a test have to say that they never write, with what they call.
#test
{
    const Row = """
        using Core

        struct Row { count: u64, values: [8] u64 }

        func isFull(row: *const Row)->bool => countOf(row) == 8
        func countOf(row: *const Row)->u64 => row.count
        func isEmpty(row: *const Row)->bool => row.count == 0
        func empty(row: *Row) { row.count = 0 }

        func first(row: *Row)->u64
        {
            if row.count < 8
            {
                let isLast = isFull(row)
                return isLast ? 0 : row.values[row.count]
            }

            return isEmpty(row) ? 1 : 2
        }

        func second(row: *Row)->u64
        {
            if row.count < 8
            {
                empty(row)
                return row.values[row.count]
            }

            return 0
        }

        #main
        {
            var row: Row
            discard first(ref row) + second(ref row)
        }

        """

    var work = DriverWorkspace{root: rootOfSources()}
    work.add("m/module.swg", "#import(\"core\", location: \"swag@std\")\n")
    work.add("m/src/a.swg", Row)
    let done  = work.run("fix --clauses --module m")
    let after = work.text("m/src/a.swg")
    Swag.require(Utf8.contains(cast([..] const u8, done), "Clauses: 2 in 1 file"), done.toString())
    Swag.require(Utf8.contains(cast([..] const u8, after), "func isFull(row: *const Row)->bool\n    where never writes => countOf(row) == 8"), after.toString())
    Swag.require(Utf8.contains(cast([..] const u8, after), "func countOf(row: *const Row)->u64\n    where never writes => row.count"), after.toString())
    let again = work.run("fix --clauses --module m")
    Swag.require(Utf8.contains(cast([..] const u8, again), "Clauses: 0 in 0 files"), again.toString())
}

// A closure that only runs during a call writes for its caller, so the function that calls it can still say that it never writes.
#test
{
    const Row = """
        struct Row { count: u64, values: [8] u64 }

        func isFull(row: *const Row, test: func||(u64)->bool)->bool => test(row.count)

        func first(row: *Row)->u64
        {
            if row.count < 8
            {
                let isLast = isFull(row, func(n: u64)->bool => n == 8)
                return isLast ? 0 : row.values[row.count]
            }

            return 0
        }

        #main
        {
            var row: Row
            discard first(ref row)
        }

        """

    var work = DriverWorkspace{root: rootOfSources()}
    work.add("m/module.swg", "#import(\"core\", location: \"swag@std\")\n")
    work.add("m/src/a.swg", Row)
    let done  = work.run("fix --clauses --module m")
    let after = work.text("m/src/a.swg")
    Swag.require(Utf8.contains(cast([..] const u8, done), "Clauses: 1 in 1 file"), done.toString())
    Swag.require(Utf8.contains(cast([..] const u8, after), "->bool\n    where never writes => test(row.count)"), after.toString())
}

// A group takes the place of its clauses when a function lacks at least three of them, and a function that names it lacks none.
#test
{
    const Release = """
        using Core

        struct Window { name: String }
        struct Theme  { name: String }
        struct Timer  { name: String }
        struct App
        {
            #[Swag.View]
            window: maybe *Window
            #[Swag.View]
            theme: maybe *Theme
            #[Swag.View]
            timer: maybe *Timer
        }

        #[Swag.EndsGroup]
        func released()
            where ends any Window
            where ends any Theme
            where ends any Timer
        {}

        func three(app: *App) { Memory.delete(app.window)
            Memory.delete(app.theme)
            Memory.delete(app.timer) }
        func two(app: *App) { Memory.delete(app.window)
            Memory.delete(app.theme) }
        func hasOne(app: *App)
            where ends any Window
        {
            three(app)
        }

        func hasAll(app: *App)
            where ends released
        {
            three(app)
        }

        // The parameter hides the short name of the group.
        func hides(released: *App) { three(released) }
        """

    var work = DriverWorkspace{root: rootOfSources()}
    work.add("m/module.swg", "#import(\"core\", location: \"swag@std\")\n")
    work.add("m/src/a.swg", Release)
    let done  = work.run("fix --clauses --module m")
    let after = work.text("m/src/a.swg")
    Swag.require(Utf8.contains(cast([..] const u8, done), "Clauses: 6 in 1 file"), done.toString())
    for lines in ["func three(app: *App)\n    where ends released {",
                  "func two(app: *App)\n    where ends any Theme, Window {",
                  "    where ends any Window\n    where ends any Theme, Timer\n{\n    three(app)",
                  "    where ends released\n{\n    three(app)",
                  "func hides(released: *App)\n    where ends M.released {"]
    {
        Swag.require(Utf8.contains(cast([..] const u8, after), lines), after.toString())
    }

    let again = work.run("fix --clauses --module m")
    Swag.require(Utf8.contains(cast([..] const u8, again), "Clauses: 0 in 0 files"), again.toString())
}

// A clause `keeps` names the parameter for its object and what this owns, and else the field that shows what is kept.
#test
{
    const Desk = """
        using Core

        struct Node { name: String, next: maybe *Node, text: string }
        struct Ref  { node: maybe *Node }
        struct Bag  { items: Array!{Node}, shown: maybe *Node, label: string }

        impl Bag
        {
            mtd keep(node: *Node) { .shown = node }
            mtd keepNext(node: *Node) { .shown = node.next }
            mtd keepName(node: *Node) { .label = node.name.toString() }
            mtd keepText(node: *Node) { .label = node.text }
            mtd keepRef(other: *Ref) { .shown = other.node }
            mtd keepValue(other: Ref) { .shown = other.node }
            mtd keepItem(other: *Bag) { .shown = ref other.items[0] }
            mtd keepShown(other: *Bag) { .shown = other.shown }
        }

        #main {}
        """

    var work = DriverWorkspace{root: rootOfSources()}
    work.add("m/module.swg", "#import(\"core\", location: \"swag@std\")\n")
    work.add("m/src/a.swg", Desk)
    let done  = work.run("fix --clauses --module m")
    let after = work.text("m/src/a.swg")
    Swag.require(Utf8.contains(cast([..] const u8, done), "Clauses: 8 in 1 file"), done.toString())
    for lines in ["where .shown keeps node { .shown = node }",
                  "where .shown keeps node.next { .shown = node.next }",
                  "where .label keeps node { .label = node.name.toString() }",
                  "where .label keeps node.text { .label = node.text }",
                  "where .shown keeps other { .shown = other.node }\n    mtd keepValue(",
                  "where .shown keeps other { .shown = other.node }\n    mtd keepItem(",
                  "where .shown keeps other { .shown = ref other.items[0] }",
                  "where .shown keeps other.shown { .shown = other.shown }"]
    {
        Swag.require(Utf8.contains(cast([..] const u8, after), lines), after.toString())
    }

    let again = work.run("fix --clauses --module m")
    Swag.require(Utf8.contains(cast([..] const u8, again), "Clauses: 0 in 0 files"), again.toString())
}

// A module with an error stays as it is, and the clauses need a module.
#test
{
    var work: DriverWorkspace
    work.add("m/module.swg", "#run {}\n")
    work.add("m/src/a.swg", "func one(a, b: string)->string => a\nfunc two()->u32 => missing\n")
    let before = work.text("m/src/a.swg")
    let result = work.run("fix --clauses --module m")
    Swag.require(Utf8.contains(cast([..] const u8, result), "sema_err_unknown_symbol"), result.toString())
    Swag.require(work.text("m/src/a.swg") == before)
    for command in ["fix --clauses", "fix --clauses --edits out --module m", "fix --edits out --module m"]
    {
        let text = work.run(command)
        Swag.require(Utf8.startsWith(cast([..] const u8, text), "error[cmd_err_") and Utf8.endsWith(cast([..] const u8, text), "exit 1\n"), text.toString())
    }
}
