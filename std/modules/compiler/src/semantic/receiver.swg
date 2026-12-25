#global internal
#global namespace Semantic

using Core, Swag

// What a method that is not `const` does to its receiver, which tells whether a `let` accepts it.
//
// The code is only read, without the types of its variables. Only what is proven to write counts, so as to let a
// `let` call any method, so what cannot be followed is accepted.

// What the code of a function reaches from its first parameters.
private struct Reached
{
    type:     TypeId = Native.Invalid     // Its type, or `Invalid` when it is not known
    isInside: bool     // It is a part of what the parameter points to
    isSelf:   bool     // It is an address of this part, and not the part
}

// A name of the code read, and what it stands for.
private struct KnownName
{
    name:  NameId      // Name
    place: Reached     // Nothing for a name that hides another one
}

// What was found about a parameter of a function.
private enum WriteState: u8
{
    Reading     // Its code is being read
    Clear       // No write is proven
    Writes      // One is
}

// What is being followed.
private struct ReceiverReader
{
    program: *Program
    states:  HashTable!{u64, WriteState}     // What is known of each function, with the number of a parameter
    unit:    u32         // Source of the function read now
    type:    TypeId      // Struct it is a method of, or `Invalid`
    names:   Array!{KnownName}     // Names it has given to parts of what the parameter points to
    first:   u64         // First of these names that the code can use
    dot:     Reached     // What a dot without a name before it stands for
}

// Returns whether the code of a function is proven to change what its first parameter points to, by itself or
// through the functions it calls.
func writesReceiver(program: *Program, function: u32)->bool
{
    let entry = program.receivers.tryFind(function)
    if entry
    {
        return entry.value
    }

    var reader = ReceiverReader{program: program}
    let result = reader.isWriter(function, 0)
    program.receivers.add(function, result)
    return result
}

impl ReceiverReader
{
    // Returns whether a function is proven to change what its parameter `index` points to.
    //
    // A function met again while it is read proves nothing.
    private mtd isWriter(function, index: u32)->bool
    {
        let key   = cast(u64, function) << 32 | index
        let known = .states.tryFind(key)
        if known
        {
            return known.value == .Writes
        }

        resolveSignature(.program, function)
        let info   = deref .program.function(function)
        let isRead = info.kind == .Normal and
                     info.node != 0 and
                     .program.treeOf(info.unit).kindOf(info.node) == .FunctionDecl
        if not isRead or index >= info.paramCount
        {
            return false
        }

        let param = .program.params[info.firstParam + index]
        if not writesTarget(.program, param.type)
        {
            return false
        }

        // The code of a type that was refused proves nothing.
        let element = .program.types.get(param.type).element
        completeType(.program, element)
        if .program.types.kindOf(element) == .Struct and .program.types.structOf(element).state == .Failed
        {
            return false
        }

        .states.add(key, .Reading)
        let unit   = .unit
        let type   = .type
        let dot    = .dot
        let first  = .first
        let count  = .names.count
        let target = Reached{type: .program.types.get(param.type).element, isInside: true, isSelf: true}
        let isMe   = info.isMethod and index == 0
        .unit  = info.unit
        .type  = isMe ? target.type : Native.Invalid
        .dot   = isMe ? Reached{type: target.type, isInside: true} : Reached{}
        .first = count
        .names.add({param.name, target})
        let result = .writes(.program.treeOf(info.unit).child(info.node, Slot.FunctionDecl.Body))
        .unit  = unit
        .type  = type
        .dot   = dot
        .first = first
        .names.resize(count)
        .states[key] = result ? WriteState.Writes : .Clear
        return result
    }

    // Returns whether the code under `root` writes there. The names it declares end with it.
    private mtd writes(root: NodeId)->bool
    {
        let count = .names.count
        var nodes: Array!{u32}
        nodes.add(root)
        while not nodes.isEmpty()
        {
            let node = nodes.back()
            nodes.removeBack()
            if node == 0
            {
                continue
            }

            if node != root and .program.treeOf(.unit).kindOf(node) == .EmbeddedBlock
            {
                if .writes(node)
                {
                    .names.resize(count)
                    return true
                }

                continue
            }

            let start = nodes.count
            if .writesNode(.program.treeOf(.unit), node, ref nodes)
            {
                .names.resize(count)
                return true
            }

            // What comes first is read first, for the names.
            Slice.reverse(nodes.toSlice()[start until])
        }

        .names.resize(count)
        return false
    }

    // Reads one node, and adds to `nodes` those under it that remain to be read.
    private mtd writesNode(tree: *const SyntaxTree, node: NodeId, nodes: *Array!{u32})->bool
    {
        switch tree.kindOf(node)
        {
        case .CompilerIf, .CompilerInject, .CompilerRunBlock, .FunctionExpr, .FunctionDecl:

            // Whether this code runs is not known.
            return false

        case .SingleVarDecl:
            let value = tree.child(node, Slot.SingleVarDecl.Init)
            .declare(tree.child(node, Slot.SingleVarDecl.Name), .addressIn(tree, node, value))
            nodes.add(value)
            return false

        case .MultiVarDecl:
            for token in tree.childList(node, Slot.MultiVarDecl.Names)
            {
                .declare(token, {})
            }

            nodes.add(tree.child(node, Slot.MultiVarDecl.Init))
            return false

        case .UnaryExpr:
            let inner = tree.slot(node, 0)
            if .program.tokenKind(.unit, tree.node(node).token) == .ModifierMove and .isPart(.reach(tree, inner))
            {
                return true
            }

            nodes.add(inner)
            return false

        case .AssignStmt:
            let left = tree.child(node, Slot.AssignStmt.Left)
            if tree.kindOf(left) == .AssignList
            {
                for item in tree.childList(left, Slot.AssignList.Children) where item != 0
                {
                    if .isPart(.reach(tree, item))
                    {
                        return true
                    }

                    nodes.add(item)
                }
            }
            else if .isPart(.reach(tree, left))
            {
                return true
            }
            else
            {
                nodes.add(left)
            }

            nodes.add(tree.child(node, Slot.AssignStmt.Right))
            return false

        case .ForeachStmt, .ForStmt:
            return .writesLoop(tree, node)

        case .ClosureExpr:
            return .writesClosure(tree, node)

        case .WithStmt, .WithVarDecl:

            // A dot stands for the value in the block.
            let value = tree.slot(node, 0)
            if .writes(value)
            {
                return true
            }

            let dot = .dot
            .dot        = tree.kindOf(node) == .WithStmt ? .reach(tree, value) : Reached{}
            .dot.isSelf = false
            let result = .writes(tree.slot(node, 1))
            .dot = dot
            return result

        case .CallExpr:
            return .writesCall(tree, node, nodes)

        default:
            tree.children(node, nodes)
            return false
        }
    }

    // The names of a loop belong to it.
    private mtd writesLoop(tree: *const SyntaxTree, node: NodeId)->bool
    {
        // Both have the same children.
        let what  = tree.child(node, Slot.ForeachStmt.What)
        let count = .names.count
        let isRef = tree.kindOf(node) == .ForeachStmt and tree.node(node).flags & NodeFlag.LoopByAddress != 0
        var item: Reached
        if isRef
        {
            let place = .reach(tree, what)
            if .isPart(place) and .isArray(place.type)
            {
                item = {type: .program.types.get(place.type).element, isInside: true, isSelf: true}
            }
        }

        if .writes(what)
        {
            return true
        }

        for token, i in tree.childList(node, Slot.ForeachStmt.Names)
        {
            .declare(token, i == 0 ? item : Reached{})
        }

        let result = .writes(tree.child(node, Slot.ForeachStmt.Where)) or .writes(tree.child(node, Slot.ForeachStmt.Body))
        .names.resize(count)
        return result
    }

    // Only what a closure captures can be used in it.
    private mtd writesClosure(tree: *const SyntaxTree, node: NodeId)->bool
    {
        let count = .names.count
        for child in tree.childList(node, Slot.ClosureExpr.Captures) where child != 0 and tree.kindOf(child) == .ClosureArgument
        {
            let value   = tree.child(child, Slot.ClosureArgument.Value)
            let renamed = tree.child(child, Slot.ClosureArgument.Alias)
            let token   = renamed != NoToken ? renamed : tree.node(value).token
            let place   = .reach(tree, value)
            if tree.node(child).flags & NodeFlag.CaptureMove != 0
            {
                if .isPart(place)
                {
                    .names.resize(count)
                    return true
                }

                .declare(token, Reached{})
                continue
            }

            let isKept = place.isSelf or tree.node(child).flags & NodeFlag.CaptureAddress != 0
            .declare(token, isKept ? place : Reached{})
        }

        let first = .first
        let dot   = .dot
        .first = count
        .dot   = {}
        let result = .writes(tree.child(node, Slot.ClosureExpr.Body))
        .first = first
        .dot   = dot
        .names.resize(count)
        return result
    }

    private mtd writesCall(tree: *const SyntaxTree, node: NodeId, nodes: *Array!{u32})->bool
    {
        var callee = tree.child(node, Slot.CallExpr.Callee)
        while tree.kindOf(callee) == .ParenExpr or tree.kindOf(callee) == .GenericArgListExpr
        {
            callee = tree.slot(callee, 0)
        }

        var word     = callee
        var receiver = Reached{}
        let isMember = tree.kindOf(callee) == .MemberAccessExpr
        let isAuto   = tree.kindOf(callee) == .AutoMemberAccessExpr
        if isMember
        {
            let left = tree.child(callee, Slot.MemberAccessExpr.Left)
            receiver = .reach(tree, left)
            word     = tree.child(callee, Slot.MemberAccessExpr.Name)
            nodes.add(left)
        }
        else if isAuto
        {
            receiver = .dot
            word     = tree.child(callee, Slot.AutoMemberAccessExpr.Name)
        }

        if tree.kindOf(word) == .GenericArgListExpr
        {
            word = tree.slot(word, 0)
        }

        let name = tree.kindOf(word) == .Identifier ? .program.nameOf(.unit, tree.node(word).token) : 0_u32
        let isOn = isMember or isAuto
        if name != 0
        {
            if receiver.isInside and
               not .hasField(receiver.type, name) and
               .callWrites(name, 0, receiver.type, false)
            {
                return true
            }

            if not isOn and .bareWrites(name)
            {
                return true
            }
        }
        else if not isOn
        {
            nodes.add(callee)
        }

        for argument, i in tree.childList(node, Slot.CallExpr.Arguments)
        {
            let isNamed = tree.kindOf(argument) == .NamedArgument
            let value   = isNamed ? tree.child(argument, Slot.NamedArgument.Value) : argument
            let place   = .addressOf(tree, value)
            if place.isInside and
               not isNamed and
               name != 0 and
               .callWrites(name, cast(u32, i), place.type, isOn)
            {
                return true
            }

            nodes.add(value)
        }

        return false
    }

    // Returns whether every function `name` that takes a value of type `type` as its parameter `index` is proven
    // to change it.
    //
    // The arguments do not tell which one is called. With `isOn`, a method takes its receiver before them.
    private mtd callWrites(name: NameId, index: u32, type: TypeId, isOn: bool)->bool
    {
        if type == Native.Invalid
        {
            return false
        }

        let program = .program
        var isKnown = false
        var link    = program.firstNamed(name)
        while link != 0
        {
            let function = program.symbols[program.named[link - 1].symbol].index
            link = program.named[link - 1].next
            resolveSignature(program, function)
            let info = deref program.function(function)
            let at   = index + (isOn and info.isMethod ? 1 : 0)
            if at >= info.paramCount or program.types.get(program.params[info.firstParam + at].type).element != type
            {
                continue
            }

            let known = .states.tryFind(cast(u64, function) << 32 | at)
            if known and known.value == .Reading
            {
                continue
            }

            if not .isWriter(function, at)
            {
                return false
            }

            isKnown = true
        }

        return isKnown
    }

    // Returns whether a function called without a receiver is a method proven to change the one around the call.
    private mtd bareWrites(name: NameId)->bool
    {
        if .type == Native.Invalid or .findName(name) or not .dot.isInside or .dot.type != .type
        {
            return false
        }

        // Another function of this name can be the one called.
        let program = .program
        var link    = program.firstNamed(name)
        while link != 0
        {
            let function = program.symbols[program.named[link - 1].symbol].index
            link = program.named[link - 1].next
            if not program.function(function).isMethod
            {
                return false
            }
        }

        return .callWrites(name, 0, .type, false)
    }

    private mtd const isPart(place: Reached)->bool => place.isInside and not place.isSelf

    private mtd const isArray(type: TypeId)->bool => type != Native.Invalid and .program.types.kindOf(type) == .Array

    // Returns whether a struct has a field `name`, which can hold a function.
    private mtd const hasField(type: TypeId, name: NameId)->bool
    {
        var place: WrittenPlace
        return type == Native.Invalid or addFields(.program, type, [name], ref place) != Native.Invalid
    }

    // Declares a name of the code. It hides those before it.
    private mtd declare(token: TokenId, place: Reached)
    {
        .names.add({.program.nameOf(.unit, token), place})
    }

    // Returns what a name of the code stands for, or null when it did not declare it.
    private mtd const findName(name: NameId)->maybe *const Reached
    {
        for i in reversed(.names.count) where i >= .first and .names[i].name == name
        {
            return ref .names[i].place
        }

        return null
    }

    // Returns what a variable keeps the address of. One that can change is not followed.
    private mtd addressIn(tree: *const SyntaxTree, node, value: NodeId)->Reached
    {
        let isLet = tree.node(node).flags & NodeFlag.VarLet != 0
        return isLet ? .addressOf(tree, value) : Reached{}
    }

    // Returns the place whose address an expression gives.
    private mtd addressOf(tree: *const SyntaxTree, node: NodeId)->Reached
    {
        if node != 0 and
           tree.kindOf(node) == .UnaryExpr and
           .program.tokenKind(.unit, tree.node(node).token) == .KwdRef
        {
            var place = .reach(tree, tree.slot(node, 0))
            place.isInside = .isPart(place)
            place.isSelf   = true
            return place
        }

        let place = .reach(tree, node)
        return place.isSelf ? place : Reached{}
    }

    // Returns what an expression names: only names, fields and the elements of arrays are followed.
    private mtd reach(tree: *const SyntaxTree, node: NodeId)->Reached
    {
        if node == 0
        {
            return {}
        }

        switch tree.kindOf(node)
        {
        case .ParenExpr:
            return .reach(tree, tree.slot(node, 0))

        case .Identifier:
            let known = .findName(.program.nameOf(.unit, tree.node(node).token))
            return known ? deref known : Reached{}

        case .UnaryExpr:
            var place = .reach(tree, tree.slot(node, 0))
            if not place.isSelf or .program.tokenKind(.unit, tree.node(node).token) != .KwdDeref
            {
                return {}
            }

            place.isSelf = false
            return place

        case .AutoMemberAccessExpr:
            return .fieldOf(tree, .dot, tree.child(node, Slot.AutoMemberAccessExpr.Name))

        case .MemberAccessExpr:
            let holder = .reach(tree, tree.child(node, Slot.MemberAccessExpr.Left))
            return .fieldOf(tree, holder, tree.child(node, Slot.MemberAccessExpr.Name))

        case .IndexExpr:

            // The operator of a struct can give what is not in it.
            let place   = .reach(tree, tree.slot(node, 0))
            let isRange = tree.kindOf(tree.slot(node, 1)) == .RangeExpr
            if not .isPart(place) or not .isArray(place.type) or isRange
            {
                return {}
            }

            return {type: .program.types.get(place.type).element, isInside: true}

        default:
            return {}
        }
    }

    // Returns the field of a place. One that is found through a pointer is not in it.
    private mtd const fieldOf(tree: *const SyntaxTree, holder: Reached, name: NodeId)->Reached
    {
        if not holder.isInside or holder.type == Native.Invalid or tree.kindOf(name) != .Identifier
        {
            return {}
        }

        let kind = .program.types.kindOf(holder.type)
        if kind != .Struct and kind != .Record
        {
            return {}
        }

        var place: WrittenPlace
        let type = addFields(.program, holder.type, [.program.nameOf(.unit, tree.node(name).token)], ref place)
        return type == Native.Invalid or place.names.count != 1 ? Reached{} : {type: type, isInside: true}
    }
}
