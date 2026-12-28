#global private

using Core

const Lines = """
    #global public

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
        mtd swapTwice() { .swap()
            .swap() }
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

    struct Label { public node: maybe *const Node, public names: maybe [..] const Node }

    func label(bag: *const Bag, other: *const Node)->*Label
        where result keeps other
    {
        let label = Memory.new!{Label}()
        label.node  = other
        label.names = bag.items.toSlice()
        return label
    }

    func labelSaid(bag: *const Bag, other: *const Node)->*Label
        where result keeps other
        where result keeps bag.items
    {
        let label = Memory.new!{Label}()
        label.node  = other
        label.names = bag.items.toSlice()
        return label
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
    "'M.label' does not say 'result keeps bag.items', which its body does",
    "'M.Bag.pick' does not say 'result from other', which its body does",
    "'M.Writer.finish' does not say 'ends .output.items', which its body does",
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

    for text in ["Bag.said", "Bag.forget", "signature of 'M.Bag.clearInside'", "Bag.swap", "'M.Bag.reload'", "Bag.markSaid", "Bag.addPage", "M.labelSaid"]
    {
        Swag.require(not Utf8.contains(cast([..] const u8, result), text), result.toString())
    }

    // The sources are not strict: nothing is said without the option.
    Swag.require(not Utf8.contains(cast([..] const u8, work.run("sema --module m")), "strict_err"))
}

// Several clauses that a group says are asked for by its name.
#test
{
    const Release = """
        #global public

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
        func three() { closeWindow()
            closeTheme()
            closeTimer() }
        func two() { closeWindow()
            closeTheme() }
        func said() where ends released { closeWindow()
            closeTheme()
            closeTimer() }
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

// What is asked for is the narrowest true clause: the field that ends and not all that leads to it. What is too far for a clause, or in a
// variable that no signature shows, is not asked for once the clauses name what leads to it.
#test
{
    const Narrow = """
        #global public

        using Core

        struct Font
        {
            private back: Array!{*Font}
            public size:  u32
        }

        struct Run { public font: maybe *Font }

        struct Page { public items: Array!{String} }

        struct Book
        {
            public first: maybe *Page
            public pages: Array!{*Page}
            public titles: Array!{String}
        }

        private var g_Hidden: Array!{String}
        var g_Shown: Array!{String}

        impl Font
        {
            mtd find(i: u32)->*Font => .back.isEmpty() ? me : .back[i]
        }

        impl Book
        {
            mtd current()->*Page => .first orelse .pages[0]
        }

        func clearHidden() { g_Hidden.clear() }
        func clearShown() { g_Shown.clear() }

        func choose(run: *Run, font: *Font) { run.font = font.find(1) }
        func chooseSaid(run: *Run, font: *Font)
            where run.font keeps font { run.font = font.find(1) }
        func chooseOther(run: *Run, font, other: *Font)
            where run.font keeps font { run.font = other.find(font.size) }

        func clearPage(book: *Book) { book.current().items.clear() }
        func clearPageSaid(book: *Book)
            where ends any Page.items { book.current().items.clear() }
        func clearPageTitles(book: *Book)
            where ends book.titles { book.current().items.clear() }

        func call(body: func||()->*Font)->*Font => body()
        func callSaid(body: func||()->*Font)->*Font
            where result from body => body()
        func callNothing(body: func||()->*Font)->*Font
            where result from nothing => body()
        """

    var work: DriverWorkspace
    work.root = rootOfSources()
    work.add("m/module.swg", "#import(\"core\", location: \"swag@std\")\n")
    work.add("m/src/a.swg", Narrow)
    let result = work.run("sema --module m --check-clauses")
    for text in ["'M.clearShown' does not say 'ends g_Shown', which",
                 "'M.choose' does not say 'run.font keeps font', which",
                 "'M.chooseOther' does not say 'run.font keeps other', which",
                 "'M.clearPage' does not say 'ends any Page.items', which",
                 "'M.clearPageTitles' does not say 'ends any Page.items', which",
                 "sema m, 5 errors"]
    {
        Swag.require(Utf8.contains(cast([..] const u8, result), text), result.toString())
    }
}

// An object that a function made is no object of a caller, even in a list that the function received: what it does with this object needs
// no clause. A clause `result keeps` says what this object shows itself, and is judged so.
#test
{
    const Made = """
        #global public

        using Core

        struct Style { public font: maybe *Item }

        struct Item
        {
            public parent:   maybe *Item
            public other:    maybe *Item
            public style:    maybe *Style
            public names:    Array!{String}
            #[Swag.Owns]
            public children: Array!{*Item}
        }

        impl Item
        {
            mtd clear()
                where ends .names { .names.clear() }
        }

        private func put(parent: *Item)->*Item
            where result keeps parent
        {
            let item = Memory.new!{Item}()
            item.parent = parent
            parent.children.add(item)
            return item
        }

        private func putSilent(parent: *Item)->*Item
        {
            let item = Memory.new!{Item}()
            item.parent = parent
            parent.children.add(item)
            return item
        }

        func make(parent: *Item)->*Item
            where result keeps parent
            where parent keeps parent
            where ends parent.children
        {
            let item = put(parent)
            item.clear()
            return item
        }

        func makeSilent(parent: *Item)->*Item
            where parent keeps parent
            where ends parent.children
        {
            let item = putSilent(parent)
            item.clear()
            return item
        }

        func makeOther(parent, other: *Item)->*Item
            where result keeps parent
            where parent keeps parent
            where parent keeps other
            where ends parent.children
        {
            let item = put(parent)
            item.other = other
            return item
        }

        func makeStyled(parent, from: *Item)->*Item
            where result keeps parent
            where parent keeps parent
            where parent keeps from.style
            where ends parent.children
        {
            let item = put(parent)
            item.style = from.style
            return item
        }

        func makeThrough(parent: *Item)->*Item
            where result from nothing
            where parent keeps parent
            where ends parent.children => make(parent)

        func keepMade(list: *Array!{*Item}, parent: *Item)
            where parent keeps parent
            where ends list
            where ends parent.children
        {
            list.add(make(parent))
        }

        func clearLast(parent: *Item)
        {
            parent.children.back().clear()
        }

        func clearOld(parent: *Item, isNew: bool)->*Item
            where result from parent
            where parent keeps parent
            where ends parent.children
        {
            var item = parent.children.back()
            if isNew
            {
                item = put(parent)
            }

            item.clear()
            return item
        }
        """

    var work: DriverWorkspace
    work.root = rootOfSources()
    work.add("m/module.swg", "#import(\"core\", location: \"swag@std\")\n")
    work.add("m/src/a.swg", Made)
    let result = work.run("sema --module m --check-clauses")
    for text in ["'M.makeOther' does not say 'result keeps other', which",
                 "'M.makeStyled' does not say 'result keeps from.style', which",
                 "'M.makeThrough' does not say 'result keeps parent', which",
                 "'M.keepMade' does not say 'list keeps parent'",
                 "'M.clearLast' does not say 'ends any Item.names', which",
                 "'M.clearOld' does not say 'ends parent', which",
                 "sema m, 6 errors"]
    {
        Swag.require(Utf8.contains(cast([..] const u8, result), text), result.toString())
    }
}

// A class that a private function ends is known by the part of its argument that leads there: a function that gives it an object of its own
// has nothing to say.
#test
{
    const Origin = """
        #global public

        using Core

        struct Path { public points: Array!{String} }
        struct Shape
        {
            public path: maybe *Path
            public next: maybe *Shape
        }
        private struct Reader
        {
            shapes: Array!{*Shape}
            current: maybe *Shape
        }

        // An opaque variable: anything can hang from it.
        private var g_Any: maybe any

        private func clearDeep(reader: *Reader)
        {
            let shape = reader.shapes.back()
            if shape.next and shape.next.path
            {
                shape.next.path.points.clear()
            }
        }

        private func clearTwice(reader: *Reader)
        {
            clearDeep(reader)
        }

        private func clearOne(reader: *Reader)
        {
            clearTwice(reader)
        }

        // Everything is its own.
        func parse(text: string)->u64
        {
            var shape: Shape
            var next:  Shape
            var path:  Path
            next.path  = ref path
            shape.next = ref next
            var reader: Reader
            reader.shapes.add(ref shape)
            clearOne(ref reader)
            return reader.shapes.count + text.count
        }

        // One shape is of the caller.
        func parseInto(shape: *Shape)->u64
        {
            var reader: Reader
            reader.shapes.add(shape)
            clearOne(ref reader)
            return reader.shapes.count
        }

        struct Drawing
        {
            public shapes: Array!{Shape}
        }

        private struct Parser { drawing: *Drawing }

        private func fill(parser: *Parser)
        {
            let shape = parser.drawing.shapes.backPtr()
            if shape.next and shape.next.path
            {
                shape.next.path.points.clear()
            }
        }

        // The result is new.
        func parseNew()->Drawing
        {
            var result: #returntype
            var parser = Parser{drawing: ref result}
            fill(ref parser)
            return result
        }

        private func parseWith(load: maybe func(*Parser))->Drawing
        {
            var result: #returntype
            var parser = Parser{drawing: ref result}
            fill(ref parser)
            if load
            {
                load(ref parser)
            }

            return result
        }

        func parseLoaded()->Drawing => parseWith(func(parser) => fill(parser))

        func parseNull()->Drawing => parseWith(null)

        private struct Loader
        {
            drawing: *Drawing
            load:    maybe func||(string)->bool
        }

        private func fillFor(loader: *Loader)
        {
            let shape = loader.drawing.shapes.backPtr()
            if shape.next and shape.next.path
            {
                shape.next.path.points.clear()
            }
        }

        // What the closure has is no part of the drawing.
        func parseBeside(load: func||(string)->bool)->Drawing
        {
            var result: #returntype
            var loader = Loader{drawing: ref result, load: load}
            fillFor(ref loader)
            return result
        }

        private func attachNext(reader: *Reader, shape: *Shape) 
        {
            reader.shapes.back().next = shape
        }

        private struct Two
        {
            first:  *Reader
            second: *Reader
        }

        private func clearSecond(t: *Two)
        {
            clearDeep(t.second)
        }

        private func swapped(t: *Two) 
        {
            let x = t.first
            t.first = t.second
            t.second = x
            clearDeep(t.first)
        }

        // Each of these has something of the caller.
        func clearNext(shape: *Shape)
        {
            var reader: Reader
            var own: Shape
            reader.shapes.add(ref own)
            attachNext(ref reader, shape)
            clearOne(ref reader)
        }

        func clearOther(shape: *Shape)
        {
            var a, b: Reader
            b.shapes.add(shape)
            var t = Two{first: ref a, second: ref b}
            swapped(ref t)
        }

        func clearPath(path: *Path)
        {
            var a: Reader
            var own, next: Shape
            next.path = path
            own.next = ref next
            a.shapes.add(ref own)
            clearOne(ref a)
        }

        func clearOwn(shape: *Shape)->bool
        {
            var a, b: Reader
            a.shapes.add(shape)
            var own: Shape
            b.shapes.add(ref own)
            var t = Two{first: ref a, second: ref b}
            clearSecond(ref t)
            return shape.next != null
        }
        """

    var work: DriverWorkspace
    work.root = rootOfSources()
    work.add("m/module.swg", "#import(\"core\", location: \"swag@std\")\n")
    work.add("m/src/a.swg", Origin)
    let result = work.run("sema --module m --check-clauses")
    for name in ["parseInto", "clearNext", "clearOther", "clearPath"]
    {
        let text = Format.toString("'M.%' does not say 'ends any Path.points', which", name)
        Swag.require(Utf8.contains(cast([..] const u8, result), text.toString()), result.toString())
    }

    Swag.require(Utf8.contains(cast([..] const u8, result), "sema m, 4 errors"), result.toString())
}

// What ends behind a field that shows an object has the name of this part of the object, in the function that has the field and in the one that
// gave the object to it.
#test
{
    const Behind = """
        #global public
        using Core

        #[Swag.NoCopy]
        struct Node
        {
            public parent: maybe *Node
            public next:   maybe *Node
            public tags:   Array!{u32}
            public names:  Array!{String}
        }

        impl Node
        {
            mtd setParent(who: maybe *Node)
                where .parent keeps who
                where ends .parent.tags
                where ends who.tags
            {
                if .parent
                {
                    .parent.tags.clear()
                }

                .parent = who
                if who
                {
                    who.tags.clear()
                }
            }

            // All that the field shows is said.
            mtd clearAround()
                where ends .parent
            {
                if .parent
                {
                    .parent.tags.clear()
                    .parent.names.clear()
                }
            }

            // One part of it is.
            mtd clearHalf()
                where ends .parent.tags
            {
                if .parent
                {
                    .parent.tags.clear()
                    .parent.names.clear()
                }
            }

            mtd clearUnsaid()
            {
                if .parent
                {
                    .parent.tags.clear()
                }
            }

            // The new object shows `parent` by its field, and ends its tags only.
            func create(parent: *Node)->*Node
                where result keeps parent
                where ends parent.tags
            {
                let result = Memory.new!{Node}()
                result.setParent(parent)
                return result
            }

            func createUnsaid(parent: *Node)->*Node
                where result keeps parent
                where ends parent.names
            {
                let result = Memory.new!{Node}()
                result.setParent(parent)
                return result
            }
        }
        """

    var work: DriverWorkspace
    work.root = rootOfSources()
    work.add("m/module.swg", "#import(\"core\", location: \"swag@std\")\n")
    work.add("m/src/a.swg", Behind)
    let result = work.run("sema --module m --check-clauses")
    for text in ["'M.Node.clearHalf' does not say 'ends .parent.names', which",
                 "'M.Node.clearUnsaid' does not say 'ends .parent.tags', which",
                 "'M.Node.createUnsaid' does not say 'ends parent.tags', which"]
    {
        Swag.require(Utf8.contains(cast([..] const u8, result), text), result.toString())
    }

    Swag.require(Utf8.contains(cast([..] const u8, result), "sema m, 3 errors"), result.toString())
}

// A private function receives a value to put it in a new object. The check reads there where the value went, so that the other parameters of this
// function, its receiver as one of them, do not show it too.
#test
{
    const Forwarded = """
        #global public
        using Core

        #[Swag.NoCopy]
        struct Entry!{T}
        {
            public prev:  maybe *Entry
            public value: T
        }

        #[Swag.NoCopy]
        struct Chain!{T}
        {
            #[Swag.Owns]
            public head: maybe *Entry
            public tail: maybe *Entry
        }

        impl Chain
        {
            mtd opDrop()
            {
                .head = null
            }

            mtd insert(node: *Entry, value: #fwd T)->*Entry
                where result keeps node.prev
                where .head keeps value
                where node.prev keeps value
            {
                let n = .createEntry(#fwd value)
                n.prev = node.prev
                if not n.prev
                {
                    .head = n
                }

                node.prev = n
                return n
            }

            mtd insertUnsaid(node: *Entry, value: #fwd T)->*Entry
                where result keeps node.prev
                where .head keeps value
            {
                let n = .createEntry(#fwd value)
                n.prev = node.prev
                if not n.prev
                {
                    .head = n
                }

                node.prev = n
                return n
            }

            private mtd createEntry(value: #fwd T)->*Entry
            {
                var entry = Entry!{T}{prev: null, value: #fwd value}
                let node  = cast(*Entry!{T}, Memory.alloc(#sizeof(Entry!{T}), alignment: #alignof(Entry!{T})))
                deref node = #relocate entry
                Swag.postMove(node, 1)
                return node
            }
        }

        func insertAll(chain: *Chain!{maybe string}, node: *Entry!{maybe string}, value: string)
        {
            discard chain.insert(node, value)
            discard chain.insertUnsaid(node, value)
        }
        """

    var work: DriverWorkspace
    work.root = rootOfSources()
    work.add("m/module.swg", "#import(\"core\", location: \"swag@std\")\n")
    work.add("m/src/a.swg", Forwarded)
    let result = work.run("sema --module m --check-clauses")
    for text in ["'Chain.insertUnsaid' does not say 'node.prev keeps value', which",
                 "'M.insertAll' does not say 'chain.head keeps value' and 'node.prev keeps value', which",
                 "sema m, 2 errors"]
    {
        Swag.require(Utf8.contains(cast([..] const u8, result), text), result.toString())
    }
}

// What ends in the objects of a list has no name by the list: the clause names their type.
#test
{
    const Listed = """
        #global public
        using Core

        struct Item
        {
            public name: String
        }

        struct Menu
        {
            public items: ArrayPtr!{Item}
        }

        impl Menu
        {
            mtd clearNames()
            {
                for item in .items
                {
                    if item
                    {
                        item.name = {}
                    }
                }
            }

            mtd clearSaid()
                where ends any Item.name
            {
                for item in .items
                {
                    if item
                    {
                        item.name = {}
                    }
                }
            }
        }
        """

    var work: DriverWorkspace
    work.root = rootOfSources()
    work.add("m/module.swg", "#import(\"core\", location: \"swag@std\")\n")
    work.add("m/src/a.swg", Listed)
    let result = work.run("sema --module m --check-clauses")
    for text in ["'M.Menu.clearNames' does not say 'ends any Item.name', which",
                 "sema m, 1 error"]
    {
        Swag.require(Utf8.contains(cast([..] const u8, result), text), result.toString())
    }
}
