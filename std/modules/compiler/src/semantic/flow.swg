#global internal
#global namespace Semantic

using Core, Swag

// Returns whether the nodes after `before`, up to `last`, can change something in memory.
func actsBetween(body: *Body, before, last: NodeId)->bool
{
    for i in before + 1 to last
    {
        let kind = body.tree().kindOf(i)
        if kind == .CallExpr or kind == .AssignStmt
        {
            return true
        }
    }

    return false
}

// Reads the left operand of an operator before the code of the right one runs, when this code can change it: operands are read from left to
// right. A structure goes to its operator by its address, as the receiver of a method, and is not copied.
//
// This is a function of its own because operators nest, and its operands would use the stack of each of them.
#[Swag.NoInline]
func keepLeft(body: *Body, left: *Operand, leftNode, rightNode: NodeId)
{
    if not left.isValue() or left.isKnown() or not actsInside(body, leftNode, rightNode)
    {
        return
    }

    if isVector(body.program, left.type)
    {
        deref left = heldVector(body, deref left)
    }
    else if not body.isAggregate(left.type) and not (left.flags & .Late)
    {
        let flags = left.flags & .Unproven
        deref left = body.detach(deref left)
        left.flags |= flags
    }
}

// Returns whether the nodes after `before`, up to `last`, can run code that changes something: also an atomic operation, or the operator
// that gives an element.
private func actsInside(body: *Body, before, last: NodeId)->bool
{
    for i in before + 1 to last
    {
        let kind = body.tree().kindOf(i)
        if kind == .CallExpr or kind == .AssignStmt or kind == .IntrinsicCallExpr or kind == .IndexExpr or kind == .IndexListExpr
        {
            return true
        }
    }

    return false
}

// A variable, or a field reached from one, that some code may change.
//
// Only names are compared, so another variable of the same name counts too.
struct WrittenPlace
{
    names:    Array!{NameId}     // Name of the variable, then those of the fields, `using` ones included
    holders:  Array!{TypeId}     // Struct that has each of these fields, `Invalid` for the variable
    root:     TypeId             // Type of the variable
    type:     TypeId             // Type of the place
    isCase:   bool               // It is a tagged union, about whose case something is proven
    isLoose:  bool               // A change of any part of it counts too
    isShared: bool               // A closure holds the address of the variable
}

// How the target of a write relates to a place.
enum TargetMatch
{
    None       // It is somewhere else
    Holder     // It holds the place
    Same
}

// Returns whether the code under `node` can change a place.
func changesPlace(body: *Body, node: NodeId, place: *const WrittenPlace, depth = 0_u32)->bool
{
    let tree = body.tree()
    if node == 0
    {
        return false
    }

    if depth > DepthLimit
    {
        return true
    }

    let kind = tree.kindOf(node)
    if kind == .Identifier and namesCode(body, node)
    {
        return codeChangesPlace(body, body.codes[body.locals[body.findLocal(body.nameOf(node)) - 1].value.first], place, depth + 1)
    }

    if kind == .CompilerInject and not namesCode(body, tree.slot(node, 0)) or kind == .CallExpr and callsMixin(body, node)
    {
        // What it writes is somewhere else.
        return true
    }

    if kind == .AssignStmt
    {
        // An operator that computes the new value of a pointer from the old one never makes it null.
        let isKept = not place.isLoose and body.operatorOf(node) != .SymEqual
        let match  = matchTarget(body, tree.child(node, Slot.AssignStmt.Left), place)
        if match == .Holder or match == .Same and not isKept
        {
            return true
        }
    }

    if kind == .UnaryExpr and
       body.operatorOf(node) == .KwdRef and
       matchTarget(body, tree.slot(node, 0), place) != .None
    {
        return true
    }

    if place.isLoose and
       kind == .MemberAccessExpr and
       matchTarget(body, tree.child(node, Slot.MemberAccessExpr.Left), place) != .None
    {
        // It can be a method that writes its receiver.
        return true
    }

    if kind == .ClosureArgument and
       tree.node(node).flags & NodeFlag.CaptureAddress != 0 and
       matchTarget(body, tree.child(node, Slot.ClosureArgument.Value), place) != .None
    {
        return true
    }

    if kind == .Identifier and place.isShared
    {
        // The closure can change it when it is called.
        let local = body.findLocal(body.nameOf(node))
        if local != 0 and body.kindOf(body.locals[local - 1].value.type) == .Closure
        {
            return true
        }
    }

    let layout = kind.layoutPtr()
    for i in cast(u32, layout.count)
    {
        switch layout.slots[i]
        {
        case .Node:
            if changesPlace(body, tree.slotAt(node, i), place, depth + 1)
            {
                return true
            }

        case .List:
            for child in tree.listOf(node, i)
            {
                if changesPlace(body, child, place, depth + 1)
                {
                    return true
                }
            }

        default:
            break
        }
    }

    return false
}

// Returns whether the code under `node` can change some place, as [[changesPlace]] tells it.
private func mayChange(body: *Body, node: NodeId, depth = 0_u32)->bool
{
    let tree = body.tree()
    if node == 0
    {
        return false
    }

    let kind = tree.kindOf(node)
    if depth > DepthLimit or kind == .CompilerInject or kind == .AssignStmt or kind == .CallExpr and callsMixin(body, node)
    {
        return true
    }

    if kind == .UnaryExpr and body.operatorOf(node) == .KwdRef or kind == .ClosureArgument and tree.node(node).flags & NodeFlag.CaptureAddress != 0
    {
        return true
    }

    if kind == .Identifier
    {
        let local = body.findLocal(body.nameOf(node))
        return local != 0 and body.kindOf(body.locals[local - 1].value.type) == .Closure or namesCode(body, node)
    }

    let layout = kind.layoutPtr()
    for i in cast(u32, layout.count)
    {
        switch layout.slots[i]
        {
        case .Node:
            if mayChange(body, tree.slotAt(node, i), depth + 1)
            {
                return true
            }

        case .List:
            for child in tree.listOf(node, i)
            {
                if mayChange(body, child, depth + 1)
                {
                    return true
                }
            }

        default:
            break
        }
    }

    return false
}

// Returns whether a node can call a macro or a mixin, whose code can write the variables of its caller.
private func callsMixin(body: *Body, node: NodeId)->bool
{
    if nextMixin(body, node, 0) == Swag.U64.Max
    {
        return false
    }

    let tree   = body.tree()
    var callee = tree.child(node, Slot.CallExpr.Callee)
    if tree.kindOf(callee) == .GenericArgListExpr
    {
        callee = tree.child(callee, Slot.GenericArgListExpr.What)
    }

    if tree.kindOf(callee) != .Identifier
    {
        return true
    }

    // One of this name can be somewhere else, where this code does not see it.
    let program = body.program
    let start   = findSymbol(body, body.nameOf(callee))
    if start == 0 or program.symbols[start].kind != .Function
    {
        return true
    }

    var next = nextMixin(body, node, 0)
    while next != Swag.U64.Max
    {
        var item = start
        while item != 0
        {
            let symbol = deref ref program.symbols[item]
            if symbol.kind == .Function and symbol.index == program.mixins[next].function
            {
                return true
            }

            item = symbol.next
        }

        next = nextMixin(body, node, next + 1)
    }

    return false
}

// Looks in the code given to a macro, whose names are those of its caller.
private func codeChangesPlace(body: *Body, code: CodeValue, place: *const WrittenPlace, depth: u32)->bool
{
    // The code sees its own names, not those that were met since: the macro that receives it can use the same ones.
    let site  = siteOf(body)
    let views = body.views.count
    enterSite(body, ref code.site)
    openView(body, code.site.resume, code.site.view)
    let result = changesPlace(body, code.node, place, depth) or changesPlace(body, code.condition, place, depth)
    enterSite(body, ref site)
    body.views.resize(views)
    return result
}

// Returns how the place that `node` names relates to another one.
func matchTarget(body: *Body, node: NodeId, place: *const WrittenPlace)->TargetMatch
{
    let tree = body.tree()
    if tree.kindOf(node) != .AssignList
    {
        var names = body.program.takeList()
        defer body.program.giveList(#move names)
        return matchNames(body, node, place, ref names)
    }

    for child in tree.childList(node, Slot.AssignList.Children)
    {
        let match = matchTarget(body, child, place)
        if match != .None
        {
            return match
        }
    }

    return .None
}

// Compares the place an expression names with another one. `names` receives the names it reads from right to
// left.
private func matchNames(body: *Body, node: NodeId, place: *const WrittenPlace, names: *Array!{NameId})->TargetMatch
{
    let tree = body.tree()
    var item = node
    for
    {
        switch tree.kindOf(item)
        {
        case .ParenExpr:
            item = tree.slot(item, 0)

        case .MemberAccessExpr:
            let name = tree.child(item, Slot.MemberAccessExpr.Name)
            if tree.kindOf(name) != .Identifier
            {
                return .None
            }

            names.add(body.nameOf(name))
            item = tree.child(item, Slot.MemberAccessExpr.Left)

        case .IndexExpr, .IndexListExpr where place.isLoose:
            names.clear()
            item = tree.slot(item, 0)

        case .UnaryExpr where body.operatorOf(item) == .KwdDeref:

            // What a pointer refers to holds the fields reached from it, not the pointer.
            let match = matchNames(body, tree.slot(item, 0), place, names)
            return match == .Same and not place.isLoose ? .None : match

        case .Identifier:
            names.add(body.nameOf(item))
            let match = compareNames(body.program, place, 0, names.toSlice())
            return match == .None ? compareNames(body.program, place, 1, names.toSlice()) : match

        case .AutoMemberAccessExpr:

            // What the leading dot stands for may be the variable, or any field on the way.
            names.add(body.nameOf(tree.child(item, Slot.AutoMemberAccessExpr.Name)))
            for start in 1 until place.names.count
            {
                let match = compareNames(body.program, place, start, names.toSlice())
                if match != .None
                {
                    return match
                }
            }

            return .None

        default:
            return .None
        }
    }

    return .None
}

// Compares names read from right to left with those of a place, from `start`.
private func compareNames(program: *Program, place: *const WrittenPlace, start: u64, read: [..] const NameId)->TargetMatch
{
    if start >= place.names.count or start == 0 and place.names[0] != read[read.count - 1]
    {
        return .None
    }

    let given = ref program.compared
    var order = program.takeList()
    defer program.giveList(#move order)
    given.names.clear()
    given.holders.clear()
    for name in reversed(read)
    {
        order.add(name)
    }

    if start == 0
    {
        given.names.add(order[0])
        given.holders.add(Native.Invalid)
        order.removeAtOrdered(0)
    }

    discard addFields(program, start == 0 ? place.root : start < place.holders.count ? place.holders[start] : Native.Invalid, order.toSlice(), given)
    let names = given.names.toSlice()
    let count = Swag.min(names.count, place.names.count - start)
    for i in count
    {
        if place.names[start + i] != names[i]
        {
            return .None
        }
    }

    if count == 0
    {
        return .None
    }

    if names.count > count
    {
        return place.isLoose ? .Same : .None
    }

    return start + count == place.names.count ? .Same : .Holder
}

// ------------------------------------------------------------------------------------------------
// What is known not to be null

// Number of paths that a function has room for at first.
private const FirstPaths = 8_u64

// Names a variable, or a field reached from one, about which something is proven.
//
// The paths of a function are numbered from one.
struct AccessPath
{
    parent: u32     // Path of what holds the field, or zero for a variable
    name:   u32     // Name of the field, or number of the variable
    field:  u32     // Last path met of one of its own fields, or zero
    next:   u32     // Path met before it of another field of the same parent, or zero
}

// Returns the number of a path met before, or zero.
func findPath(body: *const Body, parent, name: u32)->u32
{
    if parent == 0
    {
        return name < body.variablePaths.count ? body.variablePaths[name] : 0
    }

    var item = body.paths[parent - 1].field
    while item != 0 and body.paths[item - 1].name != name
    {
        item = body.paths[item - 1].next
    }

    return item
}

func addPath(body: *Body, parent, name: u32)->u32
    where ends body.paths
    where ends body.variablePaths
{
    let known = findPath(body, parent, name)
    if known != 0
    {
        return known
    }

    if body.paths.isEmpty()
    {
        body.paths.reserve(FirstPaths)
        body.variablePaths.grow(FirstPaths)
    }

    let next = parent == 0 ? 0_u32 : body.paths[parent - 1].field
    body.paths.add({parent: parent, name: name, next: next})
    let path = cast(u32, body.paths.count)
    if parent != 0
    {
        body.paths[parent - 1].field = path
        return path
    }

    if name >= body.variablePaths.count
    {
        body.variablePaths.resize(cast(u64, name) + 1)
    }

    body.variablePaths[name] = path
    return path
}

// Returns the path of a field that an expression reads or changes, or zero when nothing is known.
//
// The place can have a proof under another name.
func pathOfField(body: *Body, parent, name: u32)->u32
    where ends body.paths
    where ends body.variablePaths
{
    return body.checked.isEmpty() ? 0_u32 : addPath(body, parent, name)
}

// Returns the number of the variable a path starts from.
func rootOf(body: *const Body, path: u32)->u32
{
    var item = path
    while body.paths[item - 1].parent != 0
    {
        item = body.paths[item - 1].parent
    }

    return body.paths[item - 1].name
}

// Returns the path of the place an expression names, or zero when it is not followed.
func pathOf(body: *Body, node: NodeId)->u32
{
    let tree = body.tree()
    switch tree.kindOf(node)
    {
    case .ParenExpr:
        return pathOf(body, tree.slot(node, 0))

    case .Identifier:
        let name  = body.nameOf(node)
        let local = body.findLocal(name)
        if local != 0
        {
            // What another place of the program can write is read again each time.
            let known = ref body.locals[local - 1]
            return known.isCapture and known.value.flags & .Mutable ? 0 : addPath(body, 0, local)
        }

        let self    = body.receiver != Native.Invalid ? body.findReceiver() : 0_u32
        let isField = self != 0 and hasField(body, body.receiver, name)
        return isField ? addPath(body, addPath(body, 0, self), name) : 0

    case .MemberAccessExpr:
        let name   = tree.child(node, Slot.MemberAccessExpr.Name)
        let parent = tree.kindOf(name) == .Identifier
                     ? pathOf(body, tree.child(node, Slot.MemberAccessExpr.Left))
                     : 0_u32
        return parent == 0 ? 0 : addPath(body, parent, body.nameOf(name))

    case .AutoMemberAccessExpr:
        let name = body.nameOf(tree.child(node, Slot.AutoMemberAccessExpr.Name))
        for i in reversed(body.subjects.count)
        {
            let subject = body.subjects[i]
            if hasMember(body, subject, name)
            {
                return subject.path == 0 ? 0 : addPath(body, subject.path, name)
            }
        }

        let self = body.findReceiver()
        return self == 0 ? 0 : addPath(body, addPath(body, 0, self), name)

    default:
        return 0
    }
}

// Returns `value` with what is known about the path it was read from.
func withPath(body: *const Body, value: Operand, path: u32)->Operand
{
    var result = value
    result.path = path
    if path != 0 and body.checked.contains(path)
    {
        result.flags |= .Checked
    }

    return result
}

// Returns the type of a value, without `maybe` when it is proven not to be null.
func provenType(body: *const Body, value: Operand)->TypeId
    where ends any Program.types
{
    return value.flags & .Checked ? body.program.types.withoutFlags(value.type, .Maybe) : value.type
}

// Returns the paths proven not to be null at the current position.
func saveFacts(body: *Body)->FactSet
{
    return body.checked
}

// Goes back to what was known when `facts` were saved.
func restoreFacts(body: *Body, facts: *const FactSet)
    where body.checked keeps facts
{
    if not body.checked.isEmpty() or not facts.isEmpty()
    {
        body.checked = deref facts
    }
}

// Keeps only what is also in `facts`, where two paths meet or where a region ends.
func mergeFacts(body: *Body, facts: *const FactSet)
{
    body.checked.intersect(facts)
}

// Forgets what was known about a path that receives a new value, and about its fields.
func forgetPath(body: *Body, path: u32)
{
    forgetFields(body, path)
    body.checked.remove(path)
    forgetAliases(body, path, true)
}

// Forgets what was known about the fields reached from a path.
//
// An operator that computes the new value of a pointer from the old one never makes it null.
func forgetFields(body: *Body, path: u32)
{
    if path == 0
    {
        return
    }

    for var known = body.checked.after(0); known != 0; known = body.checked.after(known)
    {
        let isMark = isValueMark(body.paths[known - 1].name)
        var item   = body.paths[known - 1].parent
        while item != 0 and item != path
        {
            item = body.paths[item - 1].parent
        }

        if not isMark and item != 0
        {
            body.checked.remove(known)
        }
    }

    forgetAliases(body, path, false)
}

// Holds what an outcome of a condition does to what is known.
//
// The left part of a long chain of `and` or `or` is itself such a chain. Each part adds what it does to this, so that
// the chain is not looked at again for each of them.
struct PartFacts
{
    unit:    u32         // Source of the condition
    node:    NodeId      // Condition, or zero
    isTrue:  bool        // Outcome
    proven:  FactSet     // Paths that it proves
    changed: FactSet     // Paths that it can change, whose facts from before it do not hold
}

// Adds what the outcome of a condition proves, and returns what it does. When `body.part` already tells it for the start
// of this condition, only the rest is looked at.
func applyPart(body: *Body, node: NodeId, isTrue: bool)->PartFacts
{
    var result = PartFacts{unit: body.unit, node: node, isTrue: isTrue}
    let outer  = body.noted
    body.noted = ref result
    applyFacts(body, node, isTrue)
    body.noted = outer
    return result
}

// Remembers that a path is proven here.
func prove(body: *Body, path: u32)
    where ends any PartFacts.proven
    where ends body.checked
{
    body.checked.add(path)
    if let part = body.noted
    {
        part.proven.add(path)
    }
}

// Adds what the outcome of a condition proves.
func applyFacts(body: *Body, node: NodeId, isTrue: bool)
{
    let part  = ref body.part
    let noted = body.noted
    if noted and part.node == node and part.isTrue == isTrue and part.unit == body.unit
    {
        body.checked.replace(ref part.changed, ref part.proven)
        noted.changed = #move part.changed
        noted.proven  = #move part.proven
        body.part     = {}
        return
    }

    let tree = body.tree()
    switch tree.kindOf(node)
    {
    case .ParenExpr:
        applyFacts(body, tree.slot(node, 0), isTrue)

    case .UnaryExpr:
        if body.operatorOf(node) == .KwdNot
        {
            applyFacts(body, tree.slot(node, 0), not isTrue)
        }

    case .LogicalExpr:
        if (body.operatorOf(node) == .KwdAnd) == isTrue
        {
            // The second part runs after what the first one proves.
            applyFacts(body, tree.slot(node, 0), isTrue)
            forgetChanged(body, tree.slot(node, 1))
            applyFacts(body, tree.slot(node, 1), isTrue)
        }

    case .RelationalExpr:
        let operator = body.operatorOf(node)
        let left     = tree.slot(node, 0)
        let right    = tree.slot(node, 1)
        let isLeft   = tree.kindOf(right) == .NullLiteral
        if (isLeft or tree.kindOf(left) == .NullLiteral) and
           operator == (isTrue ? TokenKind.SymBangEqual : TokenKind.SymEqualEqual)
        {
            // An explicit cast of a pointer is null when the pointer is.
            var tested = isLeft ? left : right
            while tree.kindOf(tested) == .ParenExpr or tree.kindOf(tested) == .CastExpr and tree.node(tested).modifiers == 0
            {
                tested = tree.kindOf(tested) == .ParenExpr ? tree.slot(tested, 0) : tree.child(tested, Slot.CastExpr.Value)
            }

            addFact(body, tested)
        }
        else if operator == .SymEqualEqual or operator == .SymBangEqual
        {
            proveCompared(body, left, right, (operator == .SymEqualEqual) == isTrue)
        }

    case .IsTypeExpr:
        proveTested(body, node, isTrue)

    case .Identifier, .MemberAccessExpr, .AutoMemberAccessExpr:
        if isTrue
        {
            addFact(body, node)
        }

    default:
        break
    }
}

// Remembers that the place an expression names is not null.
func addFact(body: *Body, node: NodeId)
{
    let path = pathOf(body, node)
    if path == 0
    {
        return
    }

    prove(body, path)
    if body.expansion != 0
    {
        body.reproven.add(path)
    }
    else
    {
        body.doubted.remove(path)
    }
}

// Lets a loop assert again what is forgotten before entering it, although nothing there changes it.
//
// It forgets what starts with a name that the loop writes to, and every field when one of `me` is written.
func doubtFacts(body: *Body, nodes: NodeId...)
    where ends body.doubted
{
    let tree = body.tree()
    var names:  Array!{NameId}
    var isWide: bool     // A field of `me`, or of the subject of a `with`, is written
    var isAll:  bool     // Several places are written at once
    var stack:  Array!{u32}
    for node in nodes
    {
        stack.add(node)
    }

    while not stack.isEmpty()
    {
        let node = stack.back()
        stack.removeBack()
        if node == 0
        {
            continue
        }

        var written = 0_u32
        if tree.kindOf(node) == .AssignStmt and body.operatorOf(node) == .SymEqual
        {
            written = tree.child(node, Slot.AssignStmt.Left)
        }
        else if tree.kindOf(node) == .UnaryExpr and body.operatorOf(node) == .KwdRef
        {
            written = tree.slot(node, 0)
        }

        while written != 0 and (tree.kindOf(written) == .ParenExpr or tree.kindOf(written) == .MemberAccessExpr)
        {
            written = tree.slot(written, 0)
        }

        if written != 0 and tree.kindOf(written) == .Identifier
        {
            names.add(body.nameOf(written))
        }

        isWide = isWide or written != 0 and tree.kindOf(written) == .AutoMemberAccessExpr
        isAll  = isAll or written != 0 and tree.kindOf(written) == .AssignList
        tree.children(node, ref stack)
    }

    for path in body.checked where not isValueMark(body.paths[path - 1].name)
    {
        let isField = body.paths[path - 1].parent != 0
        let root    = body.locals[rootOf(body, path) - 1].name
        if isAll or isWide and isField or names.contains(root)
        {
            body.doubted.add(path)
        }
    }
}

// Name of a path that tells its parent received its first value.
const AssignedName = NoValue

// Name of a path that tells its parent certainly received no value yet.
const VacantName = NoValue - 1

// Returns whether the name of a path tells what is known about the value of its parent.
func isValueMark(name: NameId)->bool => name == AssignedName or name == VacantName

// Remembers that a variable just declared, and those of its fields that end with it, have no value yet.
func markVacant(body: *Body, index: u32)
{
    let type = body.locals[index - 1].value.type
    let path = addPath(body, 0, index)
    body.checked.add(addPath(body, path, VacantName))
    if body.kindOf(type) != .Struct and body.kindOf(type) != .Record
    {
        return
    }

    let layout = deref body.program.types.structOf(type)
    for i in layout.fieldCount
    {
        let field = deref ref body.program.types.fields[layout.firstField + i]
        if lifetimeOf(body.program, field.type) & .Drop
        {
            body.checked.add(addPath(body, addPath(body, path, field.name), VacantName))
        }
    }
}

// Returns whether nothing gave a value to a variable, or to its field, since its declaration, which no loop repeats.
func isVacant(body: *const Body, path: u32)->bool
{
    let root = rootOf(body, path)
    if root == 0
    {
        return false
    }

    let local = ref body.locals[root - 1]
    for i in local.jumpCount until body.jumps.count where body.jumps[i].kind == .Loop
    {
        return false
    }

    for mark in body.checked where body.paths[mark - 1].name == VacantName and body.paths[mark - 1].parent == path
    {
        return true
    }

    return false
}

// Adds the use of a variable that can still have no value to what the whole function can report, once.
func addEarlyUse(body: *Body, index: u32, id: DiagnosticId, node: NodeId, field: NameId = 0)
    where ends body.early
{
    let local = ref body.locals[index - 1]
    local.isUnset = false
    if body.program.quiet == 0
    {
        body.early.add(EarlyUse{id, body.unit, node, local.name, field, local.source, local.token, body.program.expansion})
    }
}

// Remembers that a place declared without a value has one.
func markAssigned(body: *Body, path: u32)
    where ends body.checked
    where ends body.paths
    where ends body.variablePaths
{
    if path == 0
    {
        return
    }

    let mark = addPath(body, path, AssignedName)
    body.checked.add(mark)

    // The variable and the field share what is left to give.
    for var known = body.checked.after(0); known != 0; known = body.checked.after(known)
    {
        if body.paths[known - 1].name == VacantName
        {
            let owner = body.paths[known - 1].parent
            if owner == path or
               body.paths[owner - 1].parent == path or
               owner == body.paths[path - 1].parent
            {
                body.checked.remove(known)
            }
        }
    }
}

// Forgets what was proven not to be null since `facts` were saved, and keeps which places have a value.
func forgetProofs(body: *Body, facts: maybe *const FactSet)
{
    for var path = body.checked.after(0); path != 0; path = body.checked.after(path)
    {
        if not isValueMark(body.paths[path - 1].name)
        {
            if not facts or not facts.contains(path)
            {
                body.checked.remove(path)
            }
        }
    }
}

// Forgets what was proven since `facts` were saved, and keeps which places have a value.
//
// `isFieldOnly` keeps what is known about whole variables.
func forgetNewProofs(body: *Body, facts: *const FactSet, isFieldOnly = false)
{
    for var path = body.checked.after(0); path != 0; path = body.checked.after(path)
    {
        let record = ref body.paths[path - 1]
        let isKept = isValueMark(record.name) or isFieldOnly and record.parent == 0
        if not isKept and not facts.contains(path)
        {
            body.checked.remove(path)
        }
    }
}

func isAssigned(body: *const Body, path: u32)->bool
{
    let mark = path == 0 ? 0 : findPath(body, path, AssignedName)
    return mark != 0 and body.checked.contains(mark)
}

// Returns whether a variable certainly has a value.
//
// A struct has one once each of its fields received one.
func hasValueAt(body: *Body, index: u32)->bool
    where ends any Program.names
{
    let local = body.locals[index - 1]
    let path  = findPath(body, 0, index)
    if not local.isUnset or isAssigned(body, path)
    {
        return true
    }

    let kind = body.kindOf(local.value.type)
    if path == 0 or kind != .Struct and kind != .Record
    {
        return false
    }

    let layout  = deref body.program.types.structOf(local.value.type)
    let isTuple = body.typeOf(local.value.type).flags & .Tuple
    if layout.tag != Native.Invalid
    {
        return false
    }

    for i in layout.fieldCount
    {
        let field = isTuple
                    ? body.program.names.intern(Format.toString("item%", i))
                    : body.program.types.fields[layout.firstField + i].name
        let known = findPath(body, path, field)
        if not body.program.types.fields[layout.firstField + i].isLate and (known == 0 or not isAssigned(body, known))
        {
            return false
        }
    }

    return layout.fieldCount != 0
}

// Reports the use of a variable that can still have no value, or of its field `name`.
func requireAssigned(body: *Body, index: u32, name: NameId, node: NodeId)->bool
    where ends any Program.names
    where ends body.early
{
    if body.isLooking or body.isCapturing or hasValueAt(body, index)
    {
        return true
    }

    if name != 0
    {
        let path = findPath(body, 0, index)
        if path != 0 and isAssigned(body, findPath(body, path, name))
        {
            return true
        }
    }

    // The errors of the function come first, which this could be a consequence of.
    addEarlyUse(body, index, name != 0 ? DiagnosticId.SemaErrDefiniteInitFieldUse : .SemaErrDefiniteInitUse, node, name)
    return true
}

// Forgets what is known about the places that a loop changes, before it is entered.
func forgetChanged(body: *Body, nodes: NodeId...)
{
    var isKept = true
    for node in nodes where isKept and not body.checked.isEmpty()
    {
        isKept = not mayChange(body, node)
    }

    if isKept
    {
        return
    }

    for var path = body.checked.after(0); path != 0; path = body.checked.after(path)
    {
        if isValueMark(body.paths[path - 1].name)
        {
            // What received a first value only gets others.
            continue
        }

        let record = deref ref body.paths[path - 1]
        if record.parent == 0 and
           record.name <= body.locals.count and
           body.locals[record.name - 1].value.flags & .Let
        {
            // Nothing gives another value to a `let`.
            continue
        }

        let place = placeOf(body, path)
        for node in nodes
        {
            if changesPlace(body, node, ref place)
            {
                body.checked.remove(path)
                if let part = body.noted
                {
                    part.proven.remove(path)
                    part.changed.add(path)
                }

                break
            }
        }
    }
}

// Returns the names of a path.
func placeOf(body: *const Body, path: u32)->WrittenPlace
{
    var names = body.program.takeList()
    defer body.program.giveList(#move names)
    var item = path
    while body.paths[item - 1].parent != 0
    {
        names.insertAt(0, body.paths[item - 1].name)
        item = body.paths[item - 1].parent
    }

    let local  = ref body.locals[body.paths[item - 1].name - 1]
    var result = WrittenPlace{root: local.value.type, isShared: local.isShared}
    result.names.reserve(names.count + 2)
    result.holders.reserve(names.count + 2)
    result.names.add(local.name)
    result.holders.add(Native.Invalid)
    result.isCase = not names.isEmpty() and names.back() & CaseMark != 0
    if result.isCase
    {
        names.removeBack()
    }

    result.type = addFields(body.program, local.value.type, names.toSlice(), ref result)
    return result
}
