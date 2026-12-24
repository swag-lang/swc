#global private

// Returns the names of the types that end with a value of the type called `name`, in the order of the letters.
private func endedBy(program: *Semantic.Program, name: string)->String
{
    for ref symbol in program.symbols where symbol.kind == .Struct and program.names.get(symbol.name) == name
    {
        let end = Semantic.endOf(program, symbol.type)
        var names: Array!{String}
        for type in end.types
        {
            names.add(program.typeName(type))
        }

        Slice.sort(names.toSlice())
        var result: String
        for ref item in names
        {
            result += result.isEmpty() ? "" : " "
            result += item.toString()
        }

        result += end.never & .Panics ? " never panics" : ""
        return result
    }

    return "?"
}

#test
{
    const Text = """struct Leaf { value: u64 }
                    impl Leaf { mtd opDrop() where never panics { .value = 0 } }
                    struct Plain { value: u64; other: maybe *Leaf }
                    struct Holder { leaf: Leaf; plain: Plain }
                    struct Row { leaves: [3] Leaf }
                    struct Bag { items: maybe [*] Leaf }
                    impl Bag { mtd opDrop() { .items = null } }
                    struct Tree { #[Swag.Owns] under: maybe *Tree; other: maybe *Bag; leaf: Leaf }
                    impl Tree { mtd opDrop() where never panics { .under = null } }
                    struct Pool { bytes: maybe [*] u8 }
                    impl Pool { mtd opDrop() where drops Bag where never panics { .bytes = null } }
                    #main { var a: Holder; var b: Row; var c: Tree; var d: Pool; discard a.plain.value + b.leaves[0].value + c.leaf.value; discard d.bytes }"""

    var file = SourceFile.fromText("t.swg", Text)
    var unit: SyntaxUnit
    unit.parse(ref file)
    var lowering = Lowering{}
    lowering.start([LoweringSource{ref file, ref unit}], {})
    let program = ref lowering.program
    Swag.require(program.errors == 0)
    const Cases: [..] const {name, types: string} = [
        {"Leaf",   "Leaf never panics"},
        {"Plain",  " never panics"},
        {"Holder", "Leaf never panics"},
        {"Row",    "Leaf never panics"},
        {"Bag",    "Bag Leaf"},
        {"Tree",   "Leaf Tree never panics"},
        {"Pool",   "Bag Leaf Pool"}]
    for item in Cases
    {
        let found = endedBy(program, item.name)
        Swag.require(found == item.types, found.toString())
    }
}
