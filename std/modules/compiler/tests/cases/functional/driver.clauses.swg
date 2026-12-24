#global private

using Core

const Lines = """using Core

                 struct Node { name: String; next: maybe *Node }
                 struct Bag  { items: Array!{Node}; shown: maybe *Node; total: u64 }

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
                     mtd impl reset(node: *Node) { .items.clear(); node.next = null }
                 }

                 func longest(a, b: string)->string
                 {
                     return a.count > b.count ? a : b
                 }

                 func constant(a, b: string)->string => a == b ? "x" : "y"
                 func destroy(node: maybe *Node) { Memory.delete(node) }
                 func swapThem!{T}(x, y: *T) { let z = deref x; deref x = deref y; deref y = z }

                 #main
                 {
                     var a, b: Node
                     swapThem(ref a.next, ref b.next)
                     destroy(null)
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
    "mtd impl reset(node: *Node) { .items.clear(); node.next = null }\n",
    "func longest(a, b: string)->string\n    where result from a or b\n{\n",
    "func constant(a, b: string)->string\n    where result from nothing => a == b",
    "func destroy(node: maybe *Node)\n    where ends node {"]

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
