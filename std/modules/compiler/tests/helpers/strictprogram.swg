#global internal

using Core

// Writes strict functions at random, right or wrong, about what `docs/design/safety` protects: owners, views, what ends them,
// tasks and locks. Whether a checker accepts them is compared with what [[Compiler.StrictWatcher]] sees.
//
// Each function is named `Attack.work`, then its number, and takes the seed of its own choices.
struct StrictWriter
{
    dice:    IrDice
    text:    String     // The functions
    places:  Array!{StrictPlace}
    indent:  u32
    names:   u32        // Numbers given to the variables of this function
    budget:  u32        // Statements left
    group:   String     // The group of tasks that can be used here, or nothing
    isTask:  bool       // Writes the body of a task, which starts no other one
    isPlain: bool       // This function has no lock and no task, so a fault about them hides no other one
    isWide:  bool       // Also writes what the checkers are known to miss: closures as values, and what they give or keep (design.safety.004)
    hasPart: bool       // Writes a function that receives nodes, and its caller
    isNamed: bool       // This function names what it ends, so that its caller can be right
    held:    String     // The structure whose own lock is held here, or nothing
}

enum StrictKind: u8
{
    Number       // `u32`
    Name         // `String`
    Numbers      // `Array!{u32}`
    Names        // `Array!{String}`
    Box          // An owner with one field of each kind of owner
    Item         // An owner that an interface can show
    Drawer       // An owner with a list that no signature shows. Another source ends it, and its functions say nothing
    Registry     // An owner of objects, which gives handles to them. Its variable has one, named with an `h` after it
    Shared       // An owner whose fields are guarded by its lock
    Tree         // An owner of nodes, each made by a call that says nothing of where it goes
    Text         // A view: `string`
    One          // A view: `*u32`
    Row          // A view: `*String`
    Some         // A view: `[..] u32`
    Shown        // A structure with a view
    Found        // A view: `*Item`, that a handle found
    Node         // A view: `*Node`, that a call made
    Seen         // A view: `IText`
    Link         // A structure whose field shows a `Box`
    Fork         // A structure with two fields that lead to a `Box`, the same one or not
}

// What a function can name.
struct StrictPlace
{
    text: String     // How it is written
    kind: StrictKind
    base: String     // The variable that holds it
    lock: String     // The variable whose lock guards it, or nothing
}

// The second source of the programs. Its functions end the list of a `Drawer`, and no clause says it. A program that shows the list to others
// makes these clauses owed, and is judged again with them.
func strictSecond(isTold: bool)->String
{
    return Format.toString(StrictSecond, isTold ? " where ends drawer.names" : "", isTold ? " where ends any Drawer.names" : "", isTold ? " where ends drawer.names" : "", isTold ? "\n        where ends bell.all" : "")
}

private const StrictSecond = """
    #global #[Swag.StrictSafety]
    #global namespace Attack
    #global public
    using Core

    struct Drawer
    {
        internal names: Array!{String}
    }

    struct Stand
    {
        #[Swag.View]
        drawer: *Drawer
    }

    func stash(drawer: *Drawer)% { drawer.names.add(String.from("uv")) }

    func stashIn(stand: *Stand)% { stand.drawer.names.add(String.from("uv")) }

    func unstash(drawer: *Drawer)% { drawer.names.clear() }

    func counted(drawer: *const Drawer)->u64
        where never writes => drawer.names.count

    func runs(what: func||()) { what() }

    struct Bell
    {
        all: Array!{func||()}
    }

    func hang(bell: *Bell, what: func||())%
        where bell keeps what { bell.all.add(what) }

    func ring(bell: *Bell)
    {
        for i in bell.all.count { bell.all[i]() }
    }
    """

// What each source starts with.
const StrictHeader = """
    #global #[Swag.StrictSafety]
    #global namespace Attack
    #global public
    #global #[Swag.LevelOrder("Low", "Shared", "High", "Leaf")]
    using Core

    struct Locks
    {
    #[Swag.Level("Low")]
    first: Swag.Mutex
    #[Swag.Level("High")]
    second: Swag.Mutex
    }

    struct Box
    {
    name:    String
    numbers: Array!{u32}
    }

    struct Shown
    {
    #[Swag.View]
    text: string
    }

    struct Shared
    {
    #[Swag.Level("Shared")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    name: String
    #[Swag.GuardedBy("lock")]
    numbers: Array!{u32}
    }

    struct Item
    {
    name: String
    }

    // Two objects of it show several parts of the same board.
    struct Card
    {
    #[Swag.View]
    top: string = ""
    #[Swag.View]
    down: string = ""
    }

    struct Board
    {
    #[Swag.View]
    left: string = ""
    #[Swag.View]
    right: string = ""
    #[Swag.View]
    other: string = ""
    first:  Array!{Card}
    second: Array!{Card}
    #[Swag.View]
    one: maybe *Card
    #[Swag.View]
    two: maybe *Card
    }

    struct Link
    {
    #[Swag.View]
    box: *Box
    }

    struct Fork
    {
    #[Swag.View]
    left: *Link
    #[Swag.View]
    right: *Link
    }

    interface IText
    {
    mtd const size()->u64
    where never locks,
    mtd text()->string
    where never locks
    where result from me,
    mtd empty()
    where locks Leaf
    where ends me,
    }

    impl IText for Item
    {
    mtd const impl size()->u64
    where never locks => .name.length

    mtd impl text()->string
    where never locks
    where result from me => .name.toString()

    mtd impl empty()
    where locks Leaf
    where ends me
    {
    .name.clear()
    }
    }

    struct Button
    {
    #[Swag.View]
    onClick: func||()
    }

    struct Registry
    {
    owners: Array!{Own!{Item}}
    table:  HandleTable!{Item}
    }

    impl Registry
    {
    mtd create(name: string)->Handle!{Item}
    where ends me
    {
    var own    = Own!{Item}.create(Item{String.from(name)})
    let handle = .table.add(own.getMutable())
    .owners.add(#move own)
    return handle
    }

    mtd const find(handle: Handle!{Item})->maybe *Item
    where never locks => .table.find(handle)

    mtd release(handle: Handle!{Item})
    where ends me
    where ends any Item
    {
    let found = .table.find(handle)
    discard .table.remove(handle)
    for i in .owners.count
    {
    if .owners[i].get() == found
    {
    .owners.removeAt(i)
    return
    }
    }
    }
    }

    struct Node
    {
    name: String
    #[Swag.Owns]
    nodes: Array!{*Node}
    }

    impl Node
    {
    mtd opDrop()
    where ends .nodes
    where drops Node
    {
    .clear()
    }

    mtd create()->*Node
    where ends .nodes
    where result from .nodes
    {
    let node = Memory.new!{Node}()
    .nodes.add(node)
    return node
    }

    mtd clear()
    where ends .nodes
    where drops Node
    {
    while not .nodes.isEmpty()
    {
    Memory.delete(.nodes.popBack())
    }
    }
    }

    struct Keeper
    {
    #[Swag.View]
    node: *Node
    }

    struct Note
    {
    #[Swag.View]
    text: string = ""
    #[Swag.View]
    next: maybe *Note
    }

    struct Desk
    {
    #[Swag.View]
    notes: Array!{*Note}
    #[Swag.View]
    last: maybe *Note
    }

    func clearNode(node: *Node)
    where ends any Node
    where drops Node
    {
    node.clear()
    }

    var g_Sum:  Swag.AtomicValue!{u32}
    var g_Dice: Swag.AtomicValue!{u32}

    func use(value: u32)
    where never locks
    {
    discard g_Sum.add(value)
    }

    func trip(value: u64) fail
    where never locks
    {
    if value > 1000
    {
    fail "the loop is too long"
    }
    }

    func flips()->bool
    where never locks => (g_Dice.add(0x9E37_79B1) >> 15) & 1 == 0

    func textOf(name: *const String)->string
    where result from name
    where never locks => name.toString()

    func firstOfAll(texts: string...)->string
    where result from texts
    where never locks => texts[0]

    func textIn(value: any)->string
    where never locks => assume cast(string, value)

    func same(text: string)->string
    where result from text
    where never locks => text

    func wipe(name: *String)
    where ends name
    where locks Leaf
    {
    name.clear()
    }

    func grow(numbers: *Array!{u32})
    where ends numbers
    where locks Leaf
    {
    numbers.add(1)
    }

    func firstOf(names: *Array!{String})->*String
    where result from names
    where never locks => ref names[0]

    func choose(left, right: string)->string
    where result from left or right
    where never locks => flips() ? left : right

    func linkOf(fork: *Fork)->*Link
    where result from fork
    where never locks => flips() ? fork.left : fork.right

    func boxOf(fork: *Fork)->*Box
    where result from fork
    where never locks => flips() ? fork.left.box : fork.right.box

    func boxIn(link: *Link)->*Box
    where result from link
    where never locks => link.box

    func shows(shown: *Shown, text: string)
    where shown keeps text
    where never locks
    {
    shown.text = text
    }


    """

private const Owners:   [10] StrictKind   = [.Drawer, .Name, .Numbers, .Names, .Box, .Item, .Registry, .Shared, .Shared, .Tree]
private const LinkWays: [..] const string = ["%.box", "boxIn(ref %)"]
private const ForkWays: [..] const string = ["%.left.box", "%.right.box", "linkOf(ref %).box", "boxOf(ref %)"]
private const Views:    [7] StrictKind    = [.Text, .One, .Row, .Some, .Shown, .Seen, .Node]

impl StrictWriter
{
    // Adds the function `number`.
    mtd write(number: u32)
    {
        .places.clear()
        .group   = ""
        .held    = ""
        .names   = 0
        .indent  = 0
        .budget  = 6 + .dice.below(14)
        .isPlain = .dice.chance(50)
        if .dice.chance(6)
        {
            .elements(number)
            return
        }

        if .dice.chance(12)
        {
            if .dice.chance(75)
            {
                .made(number)
            }
            else if .dice.chance(50)
            {
                .shown(number)
            }
            else
            {
                .several(number)
            }

            return
        }

        if .dice.chance(10)
        {
            if .dice.chance(50)
            {
                .leaves(number)
            }
            else
            {
                .many(number)
            }

            return
        }

        .hasPart = .dice.chance(20)
        .isNamed = .hasPart and .dice.chance(90)
        if .hasPart
        {
            .part(number)
        }

        .line(Format.toString("func work%(seed: u32) fail", number))
        .line("    where ends any Item")
        if .hasPart
        {
            if not .isNamed
            {
                .line("    where ends any Node")
            }

            .line("    where drops Node")
        }

        .open()
        .line("g_Dice.store(seed)")
        .line("var locks: Locks")
        .line("discard locks")
        if .hasPart
        {
            // The caller keeps its objects apart, so that it is right, and only the other function is judged.
            .budget = 0
            .line("var root = Node{name: String.from(\"wx\")}")
            .line("var held = Node{name: String.from(\"yz\")}")
            .line("let low = held.create()")
            .line("discard low.create()")
            .line("discard root.create()")
            .line("var keeper = Keeper{low}")
            .line(Format.toString("try part%(ref root, ref keeper)", number))
            .line("use(cast(u32, root.nodes.count))")
        }
        else if .dice.chance(30)
        {
            // Nearly all that such a function does is about the box, by one way or by another.
            .isPlain = true
            .budget  = 6 + .dice.below(6)
            for _ in 5
            {
                .fork()
            }
        }
        else if .dice.chance(30)
        {
            .nodes()
        }
        else
        {
            .declare(.dice.pick(Owners))
        }

        while .budget != 0
        {
            .statement()
        }

        .close()
        .text.append("\n")
    }

    // Makes objects by calls, one below the other or not, and ends some of them.
    private mtd nodes()
    {
        .isPlain = true
        .budget  = 6 + .dice.below(6)
        if .find(.Node).isEmpty()
        {
            .declare(.Tree)
        }

        for _ in 2 + .dice.below(2)
        {
            .declare(.Node)
        }

        .declare(.dice.chance(50) ? .Text : .Node)
        let place = .pick()
        .change(place.text, place.kind)
    }

    // Writes a function that receives nodes, and one that something else shows too, so that what ends there is found by its type.
    private mtd part(number: u32)
    {
        .line(Format.toString("func part%(top: *Node, keeper: *Keeper) fail", number))
        .line("    where ends any Item")
        if .isNamed
        {
            .line("    where ends top.name")
            .line("    where ends top.nodes")
            .line("    where ends keeper.node.name")
            .line("    where ends keeper.node.nodes")
        }
        else
        {
            // Its caller is always refused, since `keeper` shows such an object.
            .line("    where ends any Node")
        }

        .line("    where drops Node")
        .open()
        .line("use(cast(u32, top.nodes.count + keeper.node.nodes.count))")
        .add("top", .Node)
        .add("keeper.node", .Node)
        .nodes()
        while .budget != 0
        {
            .statement()
        }

        .close()
        .text.append("\n")
        .places.clear()
        .group = ""
        .names = 0
    }

    // Writes a function that gives a view to one element of a list, by a constant place, and reads one after what it showed ended or not.
    // The elements can change places meanwhile, and one of them can have another value.
    private mtd elements(number: u32)
    {
        const Count = 3_u32
        .indent = 0
        .line(Format.toString("func work%(seed: u32) fail", number))
        .open()
        .line("g_Dice.store(seed)")
        .line("var name = String.from(\"a text that is long enough to have its own storage\")")
        .line("var rows: Array!{Shown}")
        for _ in Count
        {
            .line("rows.add(Shown{\"\"})")
        }

        let isSlice = .dice.chance(75)
        if isSlice
        {
            .line("let list = rows.toSlice()")
        }

        let list = isSlice ? "list" : "rows"
        let at   = .dice.below(Count)
        .line(Format.toString("%[%].text = name.toString()", list, at))
        let isMoved = .dice.chance(50)
        if isMoved
        {
            .line(Format.toString("rows.swap(%, %)", .dice.below(Count), at))
        }

        let isEnded = .dice.chance(70)
        let isFirst = .dice.chance(50)
        if isEnded and isFirst
        {
            .line(.dice.chance(50) ? "wipe(ref name)" : "name = String.from(\"another text that is as long as the first one was\")")
        }

        if .dice.chance(50)
        {
            .line(Format.toString("%[%].text = \"other\"", list, .dice.below(Count)))
        }

        if isEnded and not isFirst
        {
            .line(.dice.chance(50) ? "wipe(ref name)" : "name = String.from(\"another text that is as long as the first one was\")")
        }

        let read = .dice.chance(60) ? at : .dice.below(Count)
        if .dice.chance(30)
        {
            .line(Format.toString("let row = %[%]", list, read))
            .line("use(row.text.count ? row.text[0] : 0)")
        }
        else
        {
            .line(Format.toString("use(%[%].text.count ? %[%].text[0] : 0)", list, read, list, read))
        }

        .close()
        .text.append("\n")
    }

    // Writes a function that makes objects, gives a view to one of them and leaves one to its caller, and this caller. The clause is the right
    // one, or another one, or there is none.
    private mtd made(number: u32)
    {
        const Clauses: [..] const string = ["desk.last keeps name", "desk.notes keeps name", "desk keeps name", "desk.last.next keeps name"]
        let isResult  = .dice.chance(25)
        let isList    = not isResult and .dice.chance(40)
        let hasSecond = .dice.chance(40)
        let isInner   = hasSecond and .dice.chance(60)
        let isLate    = .dice.chance(30)
        let isChoice  = not isResult and .dice.chance(30)
        let isNew     = isResult and .dice.chance(60)
        let isLeft    = isNew and .dice.chance(50)
        let isOld     = isNew and .dice.chance(30)
        let holder    = isInner ? "second" : "first"
        let goal      = isChoice ? "goal" : "desk"
        let leaves    = isResult ? isLeft ? "desk.notes.add(first)" : "" : Format.toString(isList ? "%.notes.add(first)" : "%.last = first", goal)
        .indent = 0
        .line(Format.toString("func post%(%desk: *Desk, name: *const String)%", number, isChoice ? "other: *Desk, " : "", isResult ? "->*Note" : ""))
        if isResult
        {
            if isNew
            {
                .line(.dice.chance(80) ? "    where result keeps name" : "    where result keeps desk")
            }
            else if .dice.chance(80)
            {
                .line(.dice.chance(80) ? "    where result from name" : "    where result from desk")
            }

            // The note stays on the desk too, or the desk had it.
            if isLeft and .dice.chance(80)
            {
                .line("    where desk.notes keeps name")
            }

            if isOld and .dice.chance(75)
            {
                .line("    where result from desk.notes")
            }
        }
        else if .dice.chance(80)
        {
            .line(Format.toString("    where %", .dice.chance(75) ? Clauses[isList ? 1 : 0] : .dice.pick(Clauses)))
        }

        // The note goes to one of two desks, and the clause of the second one can be missing.
        if isChoice and .dice.chance(60)
        {
            .line(isList ? "    where other.notes keeps name" : "    where other.last keeps name")
        }

        .line("    where ends desk.notes")
        if isChoice
        {
            .line("    where ends other.notes")
        }

        .open()
        if isChoice
        {
            .line("let goal = flips() ? desk : other")
        }

        if isOld
        {
            .line("if desk.notes.count and flips()")
            .open()
            .line("return desk.notes[0]")
            .close()
        }

        .line("let first = Memory.new!{Note}()")
        if hasSecond
        {
            .line("let second = Memory.new!{Note}()")
            if .dice.chance(80)
            {
                .line("first.next = second")
            }
            else if not isInner
            {
                .line("discard second")
            }
        }

        if isLate
        {
            .line(leaves)
        }

        .line(Format.toString(.dice.chance(70) ? "%.text = name.toString()" : "%.text = textOf(name)", holder))
        if not isLate
        {
            .line(leaves)
        }

        .line("use(cast(u32, desk.notes.count))")
        if isResult
        {
            .line("return first")
        }

        .close()
        .line(Format.toString("func work%(seed: u32) fail", number))
        .open()
        .line("g_Dice.store(seed)")
        .line("var desk: Desk")
        if isChoice
        {
            .line("var other: Desk")
        }

        if isResult
        {
            .line("var note = Memory.new!{Note}()")
        }

        // The text is too long to be in the string itself.
        let isBlock = .dice.chance(30)
        if isBlock
        {
            .line("scope")
            .open()
        }

        .line("var name = String.from(\"a text that is long enough to have its own storage\")")
        let desks = isChoice ? .dice.chance(50) ? "ref other, ref desk" : "ref desk, ref other" : "ref desk"
        .line(Format.toString("%post%(%, ref name)", isResult ? "note = " : "", number, desks))
        if isBlock
        {
            .close()
        }
        else if .dice.chance(60)
        {
            .line(.dice.chance(50) ? "wipe(ref name)" : "name = String.from(\"another text that is as long as the first one was\")")
        }

        if isList
        {
            .line("let note = desk.notes.count ? desk.notes[0] : null")
        }
        else if not isResult
        {
            .line("let note = desk.last")
        }

        if not isResult
        {
            .line("if note")
            .open()
        }

        if isInner
        {
            .line("let next = note.next")
            .line("if next")
            .open()
            .line("use(next.text.count ? next.text[0] : 0)")
            .close()
        }
        else
        {
            .line("use(note.text.count ? note.text[0] : 0)")
        }

        if not isResult
        {
            .close()
        }

        .close()
        .text.append("\n")
    }

    // Writes a function that gives two numbers to a task, in a group of its caller, and this caller. What the signature says of them can be
    // false, or be about one of them only.
    private mtd leaves(number: u32)
    {
        const Said = ["",
                      "    where lends one",
                      "    where lends one to group",
                      "    where lends one to other",
                      "    where lends two to group",
                      "    where lends one to group\n    where lends two to group",
                      "    where lends one\n    where lends two"]
        let said     = Said[.dice.below(cast(u32, Said.count))]
        let isJoined = .dice.chance(25)
        let isLate   = .dice.chance(40)
        let used     = .dice.chance(50) ? "one" : "two"
        .indent = 0
        .line(Format.toString("%func leave%(group, other: *Swag.TaskGroup, one, two: *u32) fail", .dice.chance(50) ? "private " : "", number))
        if said.count != 0
        {
            .line(said)
        }

        .open()
        .line("other.spawn(func||() { use(1) })")
        .line("group.spawn(func|one, two|() { deref one += #wrap 1\n    deref two += #wrap 1 })")
        if isJoined
        {
            .line("try group.join()")
        }

        .close()
        .line(Format.toString("func work%(seed: u32) fail", number))
        .open()
        .line("g_Dice.store(seed)")
        .line("var one, two = 1_u32")
        .line("var group, other: Swag.TaskGroup")
        .line(Format.toString("try leave%(ref group, ref other, ref one, ref two)", number))
        if isLate
        {
            .line("try group.join()")
        }

        .line(Format.toString(.dice.chance(50) ? "% += #wrap 1" : "use(%)", used))
        .line("try group.join()")
        .line("try other.join()")
        .close()
        .text.append("\n")
    }

    // Writes a function that runs the closure of its caller, in several tasks or in one, and this caller. What the signature says of it can be false.
    private mtd many(number: u32)
    {
        const Said = ["", "    where lends work", "    where lends work", "    where lends work", "    where lends work to group"]
        const Runs = ["let shown = ref work\ngroup.spawn(func|shown|() { (deref shown)() })\ngroup.spawn(func|shown|() { (deref shown)() })",
                      "let shown = ref work\ngroup.spawn(func|shown|() { (deref shown)() })\n(deref shown)()",
                      "let shown = ref work\nparallel for |shown| at in 2_u64 { use(cast(u32, at))\n    (deref shown)() }",
                      "group.spawn(work)\ngroup.spawn(work)",
                      "group.spawn(work)"]
        const Bodies = ["ref one|() { one += #wrap 1 }",
                        "ref one|() { use(one) }",
                        "ref all|() { discard all.add(1) }",
                        "var one|() { one += #wrap 1 }"]
        let said = Said[.dice.below(cast(u32, Said.count))]
        let isIn = .dice.chance(50)
        .indent = 0
        .line(Format.toString("%func many%(%work: func||()) fail", .dice.chance(50) ? "private " : "", number, isIn ? "" : "group: *Swag.TaskGroup, "))
        if said.count != 0 and not (isIn and Utf8.endsWith(said, "group"))
        {
            .line(said)
        }

        .open()
        .line(isIn ? "var group: Swag.TaskGroup" : "group.spawn(func||() { use(1) })")

        .line(Runs[.dice.below(cast(u32, Runs.count))])
        if isIn or .dice.chance(40)
        {
            .line("try group.join()")
        }

        .close()
        .line(Format.toString("func work%(seed: u32) fail", number))
        .open()
        .line("g_Dice.store(seed)")
        .line("var one = 1_u32")
        .line("var all: Swag.AtomicValue!{u32}")
        .line("var group: Swag.TaskGroup")
        .line(Format.toString("try many%(%func|%)", number, isIn ? "" : "ref group, ", Bodies[.dice.below(cast(u32, Bodies.count))]))
        .line("try group.join()")
        .line("use(one + #wrap all.load())")
        .close()
        .text.append("\n")
    }

    // Writes a function that gives a view to a note that its caller has, and this caller, which reads the note by its own name or through the desk.
    private mtd shown(number: u32)
    {
        let isList    = .dice.chance(50)
        let isPrivate = .dice.chance(40)
        let isLater   = .dice.chance(50)
        .indent = 0
        .line(Format.toString("%func post%(desk: *Desk, name: *const String)", isPrivate ? "private " : "", number))
        if not isPrivate and .dice.chance(80)
        {
            .line(isList == .dice.chance(80) ? "    where desk.notes keeps name" : "    where desk.last keeps name")
        }

        .open()
        .line(isList ? "let note = desk.notes.count ? desk.notes[0] : null" : "let note = desk.last")
        .line("if note")
        .open()
        .line("note.text = name.toString()")
        .close()
        .close()
        .line(Format.toString("func work%(seed: u32) fail", number))
        .open()
        .line("g_Dice.store(seed)")
        .line("var note: Note")
        .line("var desk: Desk")
        .line(isList ? "desk.notes.add(ref note)" : "desk.last = ref note")
        .line("scope")
        .open()
        .line("var name = String.from(\"a text that is long enough to have its own storage\")")
        .line(Format.toString("post%(ref desk, ref name)", number))
        if not isLater
        {
            .line("use(note.text.count ? note.text[0] : 0)")
        }

        .close()
        if isLater
        {
            .line(.dice.chance(50) ? "use(note.text.count ? note.text[0] : 0)" : "discard note.text.count")
        }

        .close()
        .text.append("\n")
    }

    // Writes a private function that makes several objects, each with several views of its parameter, and a caller that ends what one of these
    // views shows, then reads one of the objects. Nothing says which part of the parameter each object has: the body does.
    private mtd several(number: u32)
    {
        const Parts: [..] const string = ["left", "right", "other"]
        const Lists: [..] const string = ["first", "second"]
        const Fields: [..] const string = ["top", "down"]
        .indent = 0
        .line(Format.toString("private func fill%(board: *Board)", number))
        .open()
        for _ in 1 + .dice.below(4)
        {
            let isMaybe = .dice.chance(20)
            if isMaybe
            {
                .line("if flips()")
                .open()
            }

            let top  = .dice.pick(Parts)
            let down = .dice.pick(Parts)
            let list = .dice.pick(Lists)
            if .dice.chance(50)
            {
                .madeCard(list == Lists[0] ? "one" : "two", top, down)
            }
            else if .dice.chance(50)
            {
                .line(Format.toString("board.%.add(Card{board.%, board.%})", list, top, down))
            }
            else
            {
                .newCard(list, top, down)
            }

            if isMaybe
            {
                .close()
            }
        }

        .close()
        .line(Format.toString("func work%(seed: u32) fail", number))
        .open()
        .line("g_Dice.store(seed)")
        .line("var kept = String.from(\"a text that is long enough to stay in its own storage\")")
        .line("var board: Board")
        for part in Parts
        {
            .line(Format.toString("board.% = kept.toString()", part))
        }

        // The part of the text that ends, and those that show it when the objects are made.
        .line("scope")
        .open()
        .line("var name = String.from(\"a text that is long enough to have its own storage\")")
        let ended = .dice.pick(Parts)
        .line(Format.toString("board.% = name.toString()", ended))
        if .dice.chance(80)
        {
            .line(Format.toString("fill%(ref board)", number))
        }

        .line(Format.toString("board.% = kept.toString()", ended))
        .close()
        if .dice.chance(30)
        {
            .line(Format.toString("fill%(ref board)", number))
        }

        let list  = .dice.pick(Lists)
        let field = .dice.pick(Fields)
        if .dice.chance(50)
        {
            .line(Format.toString("let card = board.%", list == Lists[0] ? "one" : "two"))
            .line("if card")
            .open()
            .line(Format.toString("let shown = card.%", field))
            .line("use(shown.count ? shown[0] : 0)")
            .close()
            .close()
            .text.append("\n")
            return
        }

        .line(Format.toString("if board.%.count", list))
        .open()
        .line(Format.toString("let shown = board.%[%].%", list, .dice.chance(70) ? "0" : Format.toString("board.%.count - 1", list).toString(), field))
        .line("use(shown.count ? shown[0] : 0)")
        .close()
        .close()
        .text.append("\n")
    }

    // Writes the lines that make one of these objects apart, and leave it in a field.
    private mtd madeCard(field, top, down: string)
    {
        let name = .newName()
        .line(Format.toString("let % = Memory.new!{Card}()", name))
        .line(Format.toString("%.top = board.%", name, top))
        .line(Format.toString("%.down = board.%", name, down))
        .line(Format.toString("board.% = %", field, name))
    }

    // Writes the lines that make one of these objects field by field.
    private mtd newCard(list, top, down: string)
    {
        let name = .newName()
        .line(Format.toString("var %: Card", name))
        .line(Format.toString("%.top = board.%", name, top))
        .line(Format.toString("%.down = board.%", name, down))
        .line(Format.toString("board.%.add(%)", list, name))
    }

    private mtd line(text: string)
    {
        for _ in .indent
        {
            .text.append("    ")
        }

        .text.append(text)
        .text.append("\n")
    }

    private mtd open()
    {
        .line("{")
        .indent += 1
    }

    private mtd close()
    {
        .indent -= 1
        .line("}")
    }

    private mtd newName()->String
    {
        .names += 1
        return Format.toString("v%", .names)
    }

    // Tells whether a place is guarded by nothing, or by the lock that is held. Some functions forget the lock.
    private mtd reaches(place: *const StrictPlace)->bool => place.lock.isEmpty() or place.lock == .held or .dice.chance(4)

    // Returns what a variable holds.
    private mtd const kindOf(name: string)->StrictKind
    {
        for ref place in .places where place.text == name
        {
            return place.kind
        }

        return .Number
    }

    // Returns a place at random. There is always one, since a structure with a lock is not guarded itself.
    private mtd pick()->StrictPlace
    {
        for
        {
            let place = .places.opIndexPtr(.dice.below(.places.count))
            if .reaches(place)
            {
                return deref place
            }
        }
    }

    // Returns a place of this kind, or nothing.
    private mtd find(kind: StrictKind)->String
    {
        var found: Array!{u32}
        for ref place, i in .places where place.kind == kind and .reaches(place)
        {
            found.add(cast(u32, i))
        }

        return found.isEmpty() ? "" : .places[found[.dice.below(found.count)]].text
    }

    private mtd add(text: String, kind: StrictKind)
    {
        .places.add(StrictPlace{text: text, kind: kind, base: text})
        let lock = kind == .Shared ? text : ""
        if kind == .Box or
           kind == .Shared or
           kind == .Item or
           kind == .Found or
           kind == .Tree or
           kind == .Node
        {
            .places.add(StrictPlace{text: Format.toString("%.name", text), kind: .Name, base: text, lock: lock})
        }

        if kind == .Drawer
        {
            .places.add(StrictPlace{text: Format.toString("%.names", text), kind: .Names, base: text})
        }

        if kind == .Box or kind == .Shared
        {
            .places.add(StrictPlace{text: Format.toString("%.numbers", text), kind: .Numbers, base: text, lock: lock})
        }

        // The box is behind one field or two, and a call gives a part of the way.
        let ways: [..] const string = kind == .Link ? LinkWays : kind == .Fork ? ForkWays : []
        for way in ways where .dice.chance(50)
        {
            let box = Format.toString(way, text)
            .places.add(StrictPlace{text: Format.toString("%.name", box), kind: .Name, base: text})
            .places.add(StrictPlace{text: Format.toString("%.numbers", box), kind: .Numbers, base: text})
        }
    }

    // Returns an expression of this kind that shows something here, or nothing.
    private mtd view(kind: StrictKind)->String
    {
        switch kind
        {
        case .Text:
            let choice = .dice.below(6)
            let name   = .find(choice < 4 ? .Name : .Row)
            let text   = .find(.Text)
            if not text.isEmpty() and .dice.chance(25)
            {
                let other = .find(.Text)
                switch .dice.below(5)
                {
                case 0:  return text
                case 1:  return Format.toString("same(%)", text)
                case 2:  return Format.toString("firstOfAll(%, %)", text, other)
                case 3:  return Format.toString("textIn(%)", text)
                default: return Format.toString("choose(%, %)", text, other)
                }
            }

            let seen = .find(.Seen)
            if not seen.isEmpty() and .dice.chance(25)
            {
                return Format.toString("%.text()", seen)
            }

            let shown = .find(.Shown)
            if not shown.isEmpty() and .dice.chance(25)
            {
                return Format.toString("%.text", shown)
            }

            if name.isEmpty()
            {
                return ""
            }

            return .dice.chance(70) ? Format.toString("%.toString()", name) : Format.toString(choice < 4 ? "textOf(ref %)" : "textOf(%)", name)

        case .One:
            let one = .find(.One)
            if not one.isEmpty() and .dice.chance(25)
            {
                return one
            }

            let numbers = .find(.dice.chance(70) ? .Numbers : .Some)
            return numbers.isEmpty() ? "" : Format.toString("ref %[0]", numbers)

        case .Row:
            let names = .find(.Names)
            return names.isEmpty() ? "" : Format.toString(.dice.chance(60) ? "ref %[0]" : "firstOf(ref %)", names)

        case .Some:
            let numbers = .find(.Numbers)
            return numbers.isEmpty() ? "" : Format.toString("%.toSlice()", numbers)

        case .Node:
            let from = .find(.dice.chance(50) ? .Node : .Tree)
            return from.isEmpty() ? "" : Format.toString("%.create()", from)

        case .Seen:
            let item = .find(.Item)
            return item.isEmpty() ? "" : Format.toString("cast(IText, ref %)", item)

        default:
            let text = .view(.Text)
            return text.isEmpty() ? "" : Format.toString("Shown{%}", text)
        }
    }

    // Declares a variable, and uses it at once: a variable that nothing reads is an error.
    private mtd declare(kind: StrictKind)
    {
        let name = .newName()
        switch kind
        {
        case .Number:
            .line(Format.toString("var % = 1_u32", name))

        case .Name:
            let from = .find(.Name)
            if not from.isEmpty() and .dice.chance(25)
            {
                .line(Format.toString(.dice.chance(50) ? "var % = #move %" : "var % = %", name, from))
            }
            else
            {
                .line(Format.toString("var % = String.from(\"ab\")", name))
            }

        case .Numbers:
            .line(Format.toString("var %: Array!{u32}", name))
            .line(Format.toString("%.add(1)", name))

        case .Names:
            .line(Format.toString("var %: Array!{String}", name))
            .line(Format.toString("%.add(String.from(\"cd\"))", name))

        case .Box:
            .line(Format.toString("var % = Box{name: String.from(\"ef\")}", name))
            .line(Format.toString("%.numbers.add(1)", name))

        case .Item:
            .line(Format.toString("var % = Item{String.from(\"mn\")}", name))

        case .Drawer:
            .line(Format.toString("var %: Drawer", name))
            .line(Format.toString("stash(ref %)", name))

        case .Registry:
            .line(Format.toString("var %: Registry", name))
            .line(Format.toString("let %h = %.create(\"op\")", name, name))

        case .Shared:
            .line(Format.toString("var %: Shared", name))

        case .Tree:
            .line(Format.toString("var % = Node{name: String.from(\"wx\")}", name))

        case .Link:
            let box = .find(.Box)
            if box.isEmpty()
            {
                return
            }

            .line(Format.toString("var % = Link{ref %}", name, box))

        case .Fork:
            let left  = .find(.Link)
            let right = .find(.Link)
            if left.isEmpty()
            {
                return
            }

            .line(Format.toString("var % = Fork{ref %, ref %}", name, left, right))

        default:
            let value = .view(kind)
            if value.isEmpty()
            {
                return
            }

            .line(Format.toString("var % = %", name, value))
        }

        .add(name, kind)
        .read(name, kind)
    }

    // Reads what is behind a place.
    private mtd read(place: string, kind: StrictKind)
    {
        switch kind
        {
        case .Number:         .line(Format.toString("use(%)", place))
        case .Name:           .line(Format.toString("if %.length { use(%.toString()[0]) }", place, place))
        case .Numbers, .Some: .line(Format.toString("if %.count { use(%[0]) }", place, place))
        case .Names:          .line(Format.toString("if %.count { use(cast(u32, %[0].length)) }", place, place))
        case .Box:            .line(Format.toString("use(cast(u32, %.numbers.count))", place))
        case .Text:           .line(Format.toString("if %.count { use(%[0]) }", place, place))
        case .One:            .line(Format.toString("use(deref %)", place))
        case .Row:            .line(Format.toString("use(cast(u32, %.length))", place))
        case .Item:           .line(Format.toString("if %.name.length { use(%.name.toString()[0]) }", place, place))
        case .Drawer:         .line(Format.toString("use(cast(u32, counted(ref %)))", place))
        case .Seen:           .line(Format.toString("use(cast(u32, %.size()))", place))
        case .Tree, .Node:    .line(Format.toString("use(cast(u32, %.name.length + %.nodes.count))", place, place))
        case .Found:          .line(Format.toString("use(cast(u32, %.name.length))", place))
        case .Registry:       .line(Format.toString("if let found = %.find(%h) { use(cast(u32, found.name.length)) }", place, place))
        case .Shared:         .guarded(place)
        case .Link:           .line(Format.toString("use(cast(u32, %.box.numbers.count))", place))
        case .Fork:           .line(Format.toString("use(cast(u32, %.left.box.name.length + %.right.box.name.length))", place, place))
        case .Shown:          .line(Format.toString("if %.text.count { use(%.text[0]) }", place, place))
        }
    }

    // Changes what is behind a place, which can end what shows it.
    private mtd change(place: string, kind: StrictKind)
    {
        let choice = .dice.below(5)
        switch kind
        {
        case .Number:
            .line(Format.toString("% += 1", place))

        case .Name, .Row:
            switch choice
            {
            case 0:  .line(Format.toString("%.clear()", place))
            case 1:  .line(Format.toString(kind == .Name ? "wipe(ref %)" : "wipe(%)", place))
            case 2:  .line(Format.toString(kind == .Name ? "% = String.from(\"gh\")" : "deref % = String.from(\"gh\")", place))
            default: .line(Format.toString("%.append(\"xyz\")", place))
            }

        case .Numbers:
            switch choice
            {
            case 0:  .line(Format.toString("%.clear()", place))
            case 1:  .line(Format.toString("grow(ref %)", place))
            case 2:  .line(Format.toString("if %.count { %.removeAt(0) }", place, place))
            case 3:  .line(Format.toString("if %.count { %[0] += 1 }", place, place))
            default: .line(Format.toString("%.add(2)", place))
            }

        case .Names:
            switch choice
            {
            case 0:  .line(Format.toString("%.clear()", place))
            case 1:  .line(Format.toString("if %.count { %[0].append(\"z\") }", place, place))
            case 2:  .line(Format.toString("if %.count { %.removeAt(0) }", place, place))
            default: .line(Format.toString("%.add(String.from(\"ij\"))", place))
            }

        case .Box:
            .line(Format.toString("% = Box{name: String.from(\"kl\")}", place))

        case .Item:
            .line(Format.toString("% = Item{String.from(\"qr\")}", place))

        case .Drawer:
            switch choice
            {
            case 0:
                .line(Format.toString("unstash(ref %)", place))

            case 1:
                .line(Format.toString("runs(func|ref %|() { stash(ref %) })", place, place))

            case 2:
                let stand = .newName()
                .line(Format.toString("var % = Stand{ref %}", stand, place))
                .line(Format.toString("stashIn(ref %)", stand))

            default:
                .line(Format.toString("stash(ref %)", place))
            }

        case .Registry:
            .line(Format.toString(.dice.chance(50) ? "%.release(%h)" : "discard %.create(\"st\")\ndiscard %h", place, place))

        case .Shared:
            .guarded(place)

        case .Found:
            .line(Format.toString("%.name.clear()", place))

        case .Tree, .Node:
            switch choice
            {
            case 0:  .line(Format.toString("%.clear()", place))
            case 1:  .line(Format.toString(kind == .Node and .hasPart and not .isNamed ? "clearNode(%)" : "%.clear()", place))
            case 2:  .line(Format.toString("%.name.clear()", place))
            default: .line(Format.toString("discard %.create()", place))
            }

        case .Seen:
            .line(Format.toString("%.empty()", place))

        case .One:
            .line(Format.toString("deref % += 1", place))

        case .Some:
            .line(Format.toString("if %.count { %[0] += 1 }", place, place))

        case .Link:
            let box = .find(.Box)
            if not box.isEmpty()
            {
                .line(Format.toString("%.box = ref %", place, box))
            }

        case .Fork:
            let link = .find(.Link)
            if not link.isEmpty()
            {
                .line(Format.toString(.dice.chance(50) ? "%.left = ref %" : "%.right = ref %", place, link))
            }

        case .Text, .Shown:
            let value = .view(kind)
            if kind == .Shown and .dice.chance(50)
            {
                let text = .view(.Text)
                if not text.isEmpty()
                {
                    .line(Format.toString("shows(ref %, %)", place, text))
                }
            }
            else if not value.isEmpty() and value != place
            {
                .line(Format.toString("% = %", place, value))
            }
        }
    }

    // Uses the fields of a structure under its own lock, or only its lock when another one of these is held.
    private mtd guarded(place: string)
    {
        let held = .held
        .line("scope")
        .open()
        .line(Format.toString("Swag.scopedLock(ref %.lock)", place))
        .held = String.from(place)
        let count = .places.count
        for _ in 1 + .dice.below(3)
        {
            let name    = Format.toString("%.name", place)
            let numbers = Format.toString("%.numbers", place)
            switch .dice.below(.isTask ? 4 : 6)
            {
            case 0:
                .read(name, .Name)

            case 1:
                .change(name, .Name)

            case 2:
                .read(numbers, .Numbers)

            case 3:
                .change(numbers, .Numbers)

            case 4:
                .declare(.dice.pick(Views))

            default:
                let text = .find(.Text)
                if not text.isEmpty()
                {
                    .change(text, .Text)
                }
            }
        }

        .close()
        .held = held
        .places.resize(count)
    }

    // Looks for the object of a handle, and does something with it.
    private mtd look()
    {
        let registry = .find(.Registry)
        if registry.isEmpty()
        {
            return
        }

        let name  = .newName()
        let count = .places.count
        .line(Format.toString("if let %h = %.find(%h)", name, registry, registry))
        .add(name, .Found)
        .block(name, .Found)
        .places.resize(count)
    }

    // Writes some statements between braces, after the read of `place` when there is one.
    private mtd block(place: string = "", kind = StrictKind.Number)
    {
        let count = .places.count
        let group = .group
        .open()

        // A closure does not keep what the test of the handle showed.
        if kind == .Found
        {
            .line(Format.toString("let %: *Item = %h", place, place))
        }

        if place.count
        {
            .read(place, kind)
        }

        for _ in 1 + .dice.below(4)
        {
            .statement()
        }

        .close()
        .group = group
        .places.resize(count)
    }

    private mtd statement()
    {
        .budget = .budget ? .budget - 1 : 0
        let choice = .dice.below(100)
        if .places.isEmpty() or choice < 12
        {
            .declare(.dice.chance(15) ? .Number : .dice.pick(Owners))
        }
        else if choice < 32
        {
            if .dice.chance(30)
            {
                .fork()
            }
            else
            {
                .declare(.dice.pick(Views))
            }
        }
        else if choice < 52
        {
            let place = .pick()
            .change(place.text, place.kind)
        }
        else if choice < 70
        {
            let place = .pick()
            .read(place.text, place.kind)
        }
        else if .indent > 4
        {
            .line("use(1)")
        }
        else if choice < 76
        {
            .line("if flips()")
            .block()
        }
        else if choice < 80
        {
            .line("for _ in 2")
            .block()
        }
        else if choice < 83
        {
            .line("scope")
            .block()
        }
        else if choice < 85
        {
            if .dice.chance(50)
            {
                .visit()
            }
            else
            {
                .look()
            }
        }
        else if choice < 91 and not .isPlain
        {
            .lock()
        }
        else if choice < 93 or .isPlain
        {
            if .dice.chance(60) or not .isWide
            {
                .closure()
            }
            else
            {
                .capture()
            }
        }
        else
        {
            .tasks()
        }
    }

    // Declares one more step of a way to a box, from the box to the structure that has two of them.
    private mtd fork()
    {
        let kind: StrictKind = .find(.Box).isEmpty() ? .Box : .find(.Link).isEmpty() ? .Link : .dice.chance(70) ? .Fork : .Link
        .declare(kind)
    }

    // Walks a list, by address.
    private mtd visit()
    {
        let isText = .dice.chance(50)
        let list   = .find(isText ? .Names : .Numbers)
        if list.isEmpty()
        {
            return
        }

        let kind  = isText ? StrictKind.Row : StrictKind.One
        let name  = .newName()
        let count = .places.count
        .line(Format.toString("for ref % in %", name, list))
        .places.add(StrictPlace{text: name, kind: kind, base: name})
        .block(name, kind)
        .places.resize(count)
    }

    private mtd lock()
    {
        .line("scope")
        .open()
        .line(Format.toString("Swag.scopedLock(ref %)", .dice.chance(50) ? "locks.first" : "locks.second"))
        let place = .pick()
        .change(place.text, place.kind)
        if .dice.chance(70)
        {
            .line("scope")
            .open()
            .line(Format.toString("Swag.scopedLock(ref %)", .dice.chance(50) ? "locks.first" : "locks.second"))
            .read(place.text, place.kind)
            .close()
        }

        .close()
    }

    // Changes something in a closure, which runs later in the same task.
    private mtd closure()
    {
        let place = .pick()
        let kind  = .kindOf(place.base)
        if kind == .Text or kind == .Shown or kind == .Registry or kind == .Shared or kind >= .Link
        {
            return
        }

        // The checkers do not see yet that a closure drops the objects of a list (design.safety.004).
        if kind == .Tree or kind == .Node
        {
            return
        }

        let name = .newName()
        .line(Format.toString(kind >= .Text ? "let % = func|%|()" : "let % = func|ref %|()", name, place.base))
        .open()
        .line(Format.toString("discard %", place.base))
        .change(place.text, place.kind)
        .close()
        if .dice.chance(60)
        {
            .statement()
        }

        switch .isWide ? .dice.below(6) : 5
        {
        case 0:
            let copy = .newName()
            .line(Format.toString("let % = %", copy, name))
            .line(Format.toString("%()", copy))

        case 1:
            let button = .newName()
            .line(Format.toString("let % = Button{%}", button, name))
            .line(Format.toString("%.onClick()", button))

        case 2, 3:
            .bell(name)

        default:
            .line(Format.toString("%()", name))
        }
    }

    // Puts a closure in a list, which runs it or not: what the closure ends is only gone when something calls it.
    private mtd bell(closure: string)
    {
        let bell = .newName()
        var hung = String.from(bell)
        .line(Format.toString("var %: Bell", bell))
        if .dice.chance(30)
        {
            let other = .newName()
            hung = .newName()
            .line(Format.toString("var %: Bell", other))
            .line(Format.toString("let % = flips() ? ref % : ref %", hung, bell, other))
            .line(Format.toString("hang(%, %)", hung, closure))
        }
        else
        {
            .line(.dice.chance(50) ? Format.toString("hang(ref %, %)", hung, closure) : Format.toString("%.all.add(%)", hung, closure))
        }

        .statement()
        if .dice.chance(40)
        {
            .line(.dice.chance(50) ? Format.toString("ring(ref %)", bell) : Format.toString("for i in %.all.count { %.all[i]() }", bell, bell))
        }
    }

    // Takes a view in a closure, which gives it or leaves it in a variable.
    private mtd capture()
    {
        let owner = .find(.Name)
        let text  = .find(.Text)
        if owner.isEmpty()
        {
            return
        }

        var base = String.from(owner)
        for ref place in .places where place.text == owner
        {
            base = place.base
        }

        // The object that a handle found or that a call made is a pointer.
        let kind = .kindOf(base)
        if kind == .Found or kind == .Node or kind == .Shared
        {
            return
        }

        let name = .newName()
        if not text.isEmpty() and .kindOf(text) == .Text and .dice.chance(50)
        {
            .line(Format.toString("let % = func|ref %, ref %|() { % = %.toString() }", name, text, base, text, owner))
            .line(Format.toString("%()", name))
            .read(text, .Text)
            return
        }

        let given = .newName()
        .line(Format.toString("let % = func|ref %|()->string { return %.toString() }", name, base, owner))
        .line(Format.toString("var % = %()", given, name))
        .add(given, .Text)
        .read(given, .Text)
    }

    // Declares a group, starts a task or waits for them.
    private mtd tasks()
    {
        if .isTask
        {
            return
        }

        if .held.isEmpty() and .dice.chance(25)
        {
            .turns()
            return
        }

        if .group.isEmpty()
        {
            .group = .newName()
            .line(Format.toString("var %: Swag.TaskGroup", .group))
            .line(Format.toString("try %.join()", .group))
        }
        else if .dice.chance(50)
        {
            .line(Format.toString("try %.join()", .group))
            return
        }

        let place = .pick()

        let kind = .kindOf(place.base)
        if kind == .Registry or not .held.isEmpty()
        {
            return
        }

        // A view is copied into the task, and an owner is shown to it.
        let isCopied  = kind == .Text or kind == .Shown or kind >= .Link
        let isPointer = kind >= .Text and not isCopied
        .line(Format.toString("%.spawn(func|% %, ref locks|()", .group, isCopied ? "var" : isPointer ? "" : "ref", place.base))
        let held = #move .places
        .places = Array!{StrictPlace}{}
        for ref item in held where item.base == place.base
        {
            .places.add(item)
        }

        .isTask = true
        .open()
        .line("discard locks")
        .line(Format.toString("discard %", place.base))
        for _ in 1 + .dice.below(2)
        {
            if .dice.chance(30)
            {
                .lock()
            }
            else if .dice.chance(50)
            {
                .change(place.text, place.kind)
            }
            else
            {
                .read(place.text, place.kind)
            }
        }

        .indent -= 1
        .line("})")
        .isTask = false
        .places = held
    }

    // Writes a parallel loop over numbers of its own. Its turns meet or not, and its body can fail or not.
    private mtd turns()
    {
        let name = .newName()
        let form = .dice.below(8)
        let way  = .dice.below(4)
        let isIn = form >= 6
        .line(Format.toString("var %: [8] u32", name))
        if isIn
        {
            // The other side of a cut comes from the same run of it, or from the one before.
            .line(Format.toString("var %k: [..] u32 = []", name))
            .line("for turn in 1_u64 to 2")
            .open()
        }

        var captured = Format.toString("ref %", name)
        var body     = Format.toString(form == 0 ? "%[at] += 1" : form == 1 ? "%[at / 2] += 1" : "%[at] = %[3 - at]", name, name)
        if form >= 3
        {
            // What is read is on the other side of the cut, or not.
            .line(Format.toString("let %c = Swag.splitAt(%, %)", name, name, isIn ? "8 - turn * 4" : "4"))
            .line(Format.toString("let %p = Swag.partsOf(%c.%, 1)", name, name, form == 4 ? "before" : "after"))
            .line(Format.toString(form == 7 ? "let %r = %k" : "let %r = %c.before", name, name))
            captured = Format.toString("%r, const %p", name, name)
            body     = Format.toString("let own = %p[at]\nown[0] = %r.count > 3 ? %r[3 - at] : 1", name, name, name)
        }

        .line(Format.toString("%parallel for |%| at in 4_u64", way == 0 or way == 1 ? "" : way == 2 ? "try " : "catch ", captured))
        .open()
        if way >= 2
        {
            .line("try trip(at)")
        }

        .line(body)
        .close()
        if way == 3
        {
            .line("as e { discard e }")
        }

        if isIn
        {
            .line(Format.toString("%k = %c.before", name, name))
            .line(Format.toString("use(cast(u32, %k.count))", name))
            .close()
        }

        .line(Format.toString("use(%[0])", name))
    }
}
