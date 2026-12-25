#global private

using Core

// Each source has functions that call each other in a circle and say nothing of what they end, and one that calls a private method of
// a type of the next source.
const Lines = """#global public
                 #global #[Swag.StrictSafety]

                 using Core

                 struct Bag@
                 {
                     items: Array!{String}
                     names: Array!{String}
                     spare: Array!{String}
                 }

                 private func first(bag: *Bag@, depth: u32)
                 {
                     bag.items.clear()
                     if depth != 0 { second(bag, depth - 1) }
                 }

                 private func second(bag: *Bag@, depth: u32)
                 {
                     bag.names.clear()
                     if depth != 0 { third(bag, depth - 1) }
                 }

                 private func third(bag: *Bag@, depth: u32)
                 {
                     bag.spare.clear()
                     if depth != 0 { first(bag, depth - 1) }
                 }

                 impl Bag@
                 {
                     private mtd reset() { .items.clear() }

                     mtd clear()
                         where ends .spare
                     {
                         third(me, 3)
                         .reset()
                     }
                 }

                 impl Bag#
                 {
                     mtd forget()->string
                         where ends .names
                     {
                         let shown = .items[0].toString()
                         .reset()
                         return shown
                     }
                 }
                 """

const Sources = 12_u32

// The verdict of a source is the same, in the same order, whatever the number of threads.
#test
{
    var work = DriverWorkspace{root: rootOfSources()}
    work.add("m/module.swg", "#import(\"core\", location: \"swag@std\")\n")
    for i in Sources
    {
        var text = String.from(Lines)
        text.replace("@", Format.toString("%", i))
        text.replace("#\n", Format.toString("%\n", (i + 1) % Sources))
        work.add(Format.toString("m/src/s%.swg", i).toString(), text.toString())
    }

    var known: String
    for threads in [1_u32, 2, 4]
    {
        for 3
        {
            let result = work.run(Format.toString("sema --module m --rebuild -j %", threads).toString())
            var errors: String
            for line in Tokenize.split(result.toString(), "\n") where Utf8.contains(line, "error[strict_err")
            {
                errors.append(line)
                errors.append("\n")
            }

            Swag.require(not errors.isEmpty(), result.toString())
            if known.isEmpty()
            {
                known = String.from(errors.toString())
            }

            Swag.require(errors == known, Format.toString("%\n%", known, errors))
        }
    }

    // The private method that another source calls has to say what it ends: the sources are checked apart.
    Swag.require(Utf8.contains(known.toString(), "s0.swg:33:"), known.toString())
}
