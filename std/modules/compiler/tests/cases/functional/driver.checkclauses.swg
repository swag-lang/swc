#global private

using Core

const Lines = """#global public

                 using Core

                 struct Node { public name: String }

                 struct Bag
                 {
                     public items: Array!{Node}
                     private scratch: Array!{Node}
                     private hidden: Array!{Node}
                     public shown: maybe *Node
                     private last: maybe *Node
                     #[Swag.Owns]
                     private pages: Array!{*Node}
                 }

                 struct Writer { output: maybe *Bag }

                 impl Writer
                 {
                     mtd finish() { (unwrap .output).items.clear() }
                     mtd start(output: *Bag)
                         where .output keeps output { .output = output }
                 }

                 interface Shape
                 {
                     mtd reset()
                 }

                 impl Bag
                 {
                     mtd clear() { .items.clear() }
                     mtd clearLater() { .clearInside() }
                     mtd said()
                         where ends .items { .items.clear() }
                     mtd forget() { .scratch.clear() }
                     mtd drop() { .hidden.clear() }
                     mtd const peek()->*const Node => ref .hidden[0]
                     mtd keep(node: *Node) { .shown = node }
                     mtd const pick(other: *const Node, useOther: bool)->*const Node => useOther ? other : ref .items[0]
                     internal mtd clearInside() { .items.clear() }
                     #[Swag.Trusted("The items come back before the call returns")]
                     mtd swap() { .items.clear() }
                     mtd swapTwice() { .swap(); .swap() }
                     #[Swag.Trusted("The clause says it all")]
                     private mtd reload()
                         where ends .items {}
                     mtd reloadLater() { .reload() }
                     mtd mark(node: *Node) { .last = node }
                     mtd markSaid(node: *Node)
                         where me keeps node { .last = node }
                     mtd addPage()->*Node
                     {
                         let page = Memory.new!{Node}()
                         .pages.add(page)
                         return page
                     }
                 }

                 impl Shape for Bag
                 {
                     mtd impl reset() { .items.clear() }
                 }
                 """

const Missing = [
    "'M.Bag.clear' does not say 'ends .items', which its body does",
    "'M.Bag.clearLater' does not say 'ends .items', which its body does",
    "'M.Bag.drop' does not say 'ends .hidden', which its body does",
    "'M.Bag.keep' does not say '.shown keeps node', which its body does",
    "'M.Bag.mark' does not say '.last keeps node', which its body does",
    "'M.Bag.reloadLater' does not say 'ends .items', which its body does",
    "'M.Bag.pick' does not say 'result from other', which its body does",
    "'M.Writer.finish' does not say 'ends .output', which its body does",
    "'M.Shape.reset' does not say 'ends me', which 'M.Bag.Shape.reset' does"]

// What a caller of another module can see has to be in the signature: neither what the body hides, nor what an internal function
// does, is asked for. A trusted function does what its clauses say, and its body is not read. What a private field keeps is said by the
// value that has the field, and the objects of a list that owns them do not move when it grows.
#test
{
    var work = DriverWorkspace{root: rootOfSources()}
    work.add("m/module.swg", "#import(\"core\", location: \"swag@std\")\n")
    work.add("m/src/a.swg", Lines)
    let result = work.run("sema --module m --check-clauses")
    for text in Missing
    {
        Swag.require(Utf8.contains(cast([..] const u8, result), text), result.toString())
    }

    for text in ["Bag.said", "Bag.forget", "signature of 'M.Bag.clearInside'", "Bag.swap", "'M.Bag.reload'", "Bag.markSaid", "Bag.addPage"]
    {
        Swag.require(not Utf8.contains(cast([..] const u8, result), text), result.toString())
    }

    // The sources are not strict: nothing is said without the option.
    Swag.require(not Utf8.contains(cast([..] const u8, work.run("sema --module m")), "strict_err"))
}

// Several clauses that a group says are asked for by its name.
#test
{
    const Release = """#global public

                       struct Window { public size: u32 }
                       struct Theme  { public size: u32 }
                       struct Timer  { public size: u32 }

                       #[Swag.EndsGroup]
                       func released()
                           where ends any Window
                           where ends any Theme
                           where ends any Timer
                       {}

                       func closeWindow() where ends any Window {}
                       func closeTheme() where ends any Theme {}
                       func closeTimer() where ends any Timer {}
                       func three() { closeWindow(); closeTheme(); closeTimer() }
                       func two() { closeWindow(); closeTheme() }
                       func said() where ends released { closeWindow(); closeTheme(); closeTimer() }
                       """

    var work: DriverWorkspace
    work.add("m/module.swg", "#run {}\n")
    work.add("m/src/a.swg", Release)
    let result = work.run("sema --module m --check-clauses")
    Swag.require(Utf8.contains(cast([..] const u8, result), "'M.three' does not say 'ends released', which its body does"), result.toString())
    Swag.require(Utf8.contains(cast([..] const u8, result), "help: add 'where ends released' to it"), result.toString())
    Swag.require(Utf8.contains(cast([..] const u8, result), "'M.two' does not say 'ends any Theme' and 'ends any Window', which its body does"), result.toString())
    Swag.require(not Utf8.contains(cast([..] const u8, result), "'M.said'"), result.toString())
}
