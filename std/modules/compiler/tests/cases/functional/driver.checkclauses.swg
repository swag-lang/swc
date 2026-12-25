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
    "'M.Bag.pick' does not say 'result from other', which its body does",
    "'M.Writer.finish' does not say 'ends .output', which its body does",
    "'M.Shape.reset' does not say 'ends me', which 'M.Bag.Shape.reset' does"]

// What a caller of another module can see has to be in the signature: neither what the body hides, nor what an internal function
// does, is asked for.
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

    for text in ["Bag.said", "Bag.forget", "signature of 'M.Bag.clearInside'"]
    {
        Swag.require(not Utf8.contains(cast([..] const u8, result), text), result.toString())
    }

    // The sources are not strict: nothing is said without the option.
    Swag.require(not Utf8.contains(cast([..] const u8, work.run("sema --module m")), "strict_err"))
}
