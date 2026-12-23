#global internal
#global namespace Semantic

using Core

// What a method that is not `const` does to its receiver, which tells whether a `let` accepts it.
//
// The code is only read, without the types of its variables: what cannot be followed counts as a write.

// A place that the code of a function names, seen from its first parameters.
private struct Reached
{
    type:     TypeId     // Its type, or `Invalid` when it is not known
    isInside: bool       // It is a part of what the parameter points to
    isSelf:   bool       // It is the parameter itself
}

// What is being followed: the functions already read, and the one read now.
private struct ReceiverReader
{
    program: *Program
    seen:    Array!{u64}     // Functions, each with the number of a parameter
    unit:    u32             // Source of the function
    self:    NameId          // Name of the parameter
    type:    TypeId          // What it points to
}

// Returns whether the code of a function can change what its first parameter points to, by itself or through the
// functions it calls.
func writesReceiver(program: *Program, function: u32)->bool
{
    var reader = ReceiverReader{program: program}
    return reader.isWriter(function, 0)
}

impl ReceiverReader
{
    // Returns whether a function can change what its parameter `index` points to.
    //
    // A function met again while it is read adds nothing.
    private mtd isWriter(function, index: u32)->bool
    {
        let key = cast(u64, function) << 32 | index
        if .seen.contains(key)
        {
            return false
        }

        .seen.add(key)
        resolveSignature(.program, function)
        let info = deref .program.function(function)
        if info.kind != .Normal or info.node == 0 or index >= info.paramCount
        {
            return true
        }

        let param = .program.params[info.firstParam + index]
        if not writesTarget(.program, param.type)
        {
            return false
        }

        let unit = .unit
        let self = .self
        let type = .type
        .unit = info.unit
        .self = param.name
        .type = .program.types.get(param.type).element
        let result = .writes(info.node)
        .unit = unit
        .self = self
        .type = type
        return result
    }

    // Returns whether the code under `root` writes the receiver.
    private mtd writes(root: NodeId)->bool
    {
        let tree = .program.treeOf(.unit)
        var nodes: Array!{u32}
        nodes.add(root)
        while not nodes.isEmpty()
        {
            let node = nodes.back()
            nodes.removeBack()
            if node != 0 and .writesNode(tree, node, ref nodes)
            {
                return true
            }
        }

        return false
    }

    // Reads one node, and adds to `nodes` those under it that remain to be read.
    private mtd writesNode(tree: *const SyntaxTree, node: NodeId, nodes: *Array!{u32})->bool
    {
        switch tree.kindOf(node)
        {
        case .CompilerInject, .CompilerRunBlock:
            return true

        case .Identifier, .AutoMemberAccessExpr, .MemberAccessExpr, .IndexExpr, .IndexListExpr:
            let place = .reach(tree, node)
            if place.isSelf or place.isInside and (.isArray(place.type) or .hasOperator(place.type))
            {
                // Its address, a slice of it, or what an operator does with it.
                return true
            }

            .addParts(tree, node, nodes)
            return false

        case .UnaryExpr:
            let inner = tree.slot(node, 0)
            let place = .reach(tree, inner)
            switch .program.tokenKind(.unit, tree.node(node).token)
            {
            case .KwdRef, .ModifierMove, .ModifierFwd:
                if place.isInside
                {
                    return true
                }

            case .KwdDeref where place.isSelf:
                return false

            default:
                break
            }

            nodes.add(inner)
            return false

        case .AssignStmt:
            let left = tree.child(node, Slot.AssignStmt.Left)
            nodes.add(tree.child(node, Slot.AssignStmt.Right))
            if tree.kindOf(left) == .AssignList
            {
                for item in tree.childList(left, Slot.AssignList.Children)
                {
                    if .writesPlace(tree, item, nodes)
                    {
                        return true
                    }
                }

                return false
            }

            return .writesPlace(tree, left, nodes)

        case .ForeachStmt, .ForStmt:

            // Both have the same children.
            let what  = tree.child(node, Slot.ForeachStmt.What)
            let place = .reach(tree, what)
            if place.isInside
            {
                let isRef  = tree.kindOf(node) == .ForeachStmt and tree.node(node).flags & NodeFlag.LoopByAddress != 0
                let isRead = .isArray(place.type) and not isRef
                if not isRead and .isHolder(place.type)
                {
                    return true
                }

                .addParts(tree, what, nodes)
            }
            else
            {
                nodes.add(what)
            }

            nodes.add(tree.child(node, Slot.ForeachStmt.Where))
            nodes.add(tree.child(node, Slot.ForeachStmt.Body))
            return false

        case .ClosureArgument:
            let value = tree.child(node, Slot.ClosureArgument.Value)
            if tree.node(node).flags & NodeFlag.CaptureAddress and .reach(tree, value).isInside
            {
                return true
            }

            nodes.add(value)
            return false

        case .WithStmt, .WithVarDecl:

            // A name after a dot belongs to the value in there.
            let value = tree.slot(node, 0)
            let start = tree.kindOf(node) == .WithStmt ? value : tree.slot(value, 2)
            if .reach(tree, start).isInside
            {
                return true
            }

            tree.children(node, nodes)
            return false

        case .CallExpr:
            return .writesCall(tree, node, nodes)

        default:
            tree.children(node, nodes)
            return false
        }
    }

    private mtd writesPlace(tree: *const SyntaxTree, node: NodeId, nodes: *Array!{u32})->bool
    {
        if .reach(tree, node).isInside
        {
            return true
        }

        .addParts(tree, node, nodes)
        return false
    }

    private mtd writesCall(tree: *const SyntaxTree, node: NodeId, nodes: *Array!{u32})->bool
    {
        var callee = tree.child(node, Slot.CallExpr.Callee)
        while tree.kindOf(callee) == .ParenExpr or tree.kindOf(callee) == .GenericArgListExpr
        {
            callee = tree.slot(callee, 0)
        }

        var word     = callee
        var receiver = Reached{type: Native.Invalid}
        let isMember = tree.kindOf(callee) == .MemberAccessExpr
        let isAuto   = tree.kindOf(callee) == .AutoMemberAccessExpr
        if isMember
        {
            let left = tree.child(callee, Slot.MemberAccessExpr.Left)
            receiver = .reach(tree, left)
            word     = tree.child(callee, Slot.MemberAccessExpr.Name)
            .addParts(tree, left, nodes)
        }
        else if isAuto
        {
            receiver = {type: .type, isInside: true}
            word     = tree.child(callee, Slot.AutoMemberAccessExpr.Name)
        }

        if tree.kindOf(word) == .GenericArgListExpr
        {
            word = tree.slot(word, 0)
        }

        let name = tree.kindOf(word) == .Identifier ? .program.nameOf(.unit, tree.node(word).token) : 0_u32
        if not isMember and not isAuto and name == 0
        {
            nodes.add(callee)
        }

        if receiver.isInside and (name == 0 or .callWrites(name, 0, receiver.type, true))
        {
            return true
        }

        if not isMember and not isAuto and name != 0 and .bareWrites(name)
        {
            return true
        }

        for argument, i in tree.childList(node, Slot.CallExpr.Arguments)
        {
            let isNamed = tree.kindOf(argument) == .NamedArgument
            let value   = isNamed ? tree.child(argument, Slot.NamedArgument.Value) : argument
            if not .reach(tree, value).isSelf
            {
                nodes.add(value)
                continue
            }

            if isNamed or name == 0 or .callWrites(name, cast(u32, i), .type, false, isMember or isAuto)
            {
                return true
            }
        }

        return false
    }

    // Returns whether one of the functions `name` can change a value of type `type` given to its parameter `index`.
    //
    // The arguments do not tell which one is called, so each counts. With `isOn`, a method takes its receiver
    // before these arguments.
    private mtd callWrites(name: NameId, index: u32, type: TypeId, isReceiver: bool, isOn = false)->bool
    {
        let program = .program
        if isReceiver and type != Native.Invalid
        {
            if not .isHolder(type) and TypeTable.isAddress(program.types.kindOf(type))
            {
                return false
            }

            var place: WrittenPlace
            if addFields(program, type, [name], ref place) != Native.Invalid
            {
                // A function that a field holds.
                return false
            }
        }

        var isKnown = false
        var next    = program.firstFunction(name)
        let count   = program.functions.count
        while next != 0 and next <= count
        {
            let i = next - 1
            next = program.nextFunction(i)
            resolveSignature(program, i)
            let info = deref program.function(i)
            let at   = index + (isOn and info.isMethod ? 1 : 0)
            if at >= info.paramCount
            {
                continue
            }

            let given = program.params[info.firstParam + at].type
            if not writesTarget(program, given)
            {
                isKnown = true
                continue
            }

            if type != Native.Invalid and program.types.get(given).element != type
            {
                continue
            }

            isKnown = true
            if .isWriter(i, at)
            {
                return true
            }
        }

        return not isKnown
    }

    // Returns whether a function called without a receiver can change the one of the method around the call.
    private mtd bareWrites(name: NameId)->bool
    {
        let program = .program
        var next    = program.firstFunction(name)
        let count   = program.functions.count
        while next != 0 and next <= count
        {
            let i    = next - 1
            let info = deref program.function(i)
            next = program.nextFunction(i)

            // The code of a macro or of a mixin can name what is around the call, but few do: it is not followed.
            if info.attributes.flags & (AttributeFlags.Macro | .Mixin) != .Zero
            {
                continue
            }

            resolveSignature(program, i)
            let isOurs = info.isMethod and
                         info.paramCount != 0 and
                         program.types.get(program.params[program.function(i).firstParam].type).element == .type
            if isOurs and .isWriter(i, 0)
            {
                return true
            }
        }

        return false
    }

    // Returns whether an operator of a struct, which its use can call, changes it.
    private mtd hasOperator(type: TypeId)->bool
    {
        let program = .program
        if type == Native.Invalid or not .isHolder(type) or program.types.kindOf(type) != .Struct
        {
            return false
        }

        for name in ["opCast", "opBinary", "opEquals", "opCompare", "opUnary", "opCount", "opData", "opSlice", "opIndex",
                     "opIndexPtr", "opIndexRef"]
        {
            var symbol = program.find(program.types.structOf(type).symbol, program.names.intern(name))
            while symbol != 0
            {
                let item = deref ref program.symbols[symbol]
                symbol = item.next
                if item.kind == .Function and .isWriter(item.index, 0)
                {
                    return true
                }
            }
        }

        return false
    }

    private mtd const isArray(type: TypeId)->bool => type != Native.Invalid and .program.types.kindOf(type) == .Array

    // Returns whether a value of type `type` has its parts in it.
    private mtd const isHolder(type: TypeId)->bool
    {
        if type == Native.Invalid
        {
            return true
        }

        let kind = .program.types.kindOf(type)
        return kind == .Struct or kind == .Record or kind == .Array
    }

    // Returns what an expression names. Anything but a way through the fields and the elements is outside.
    private mtd reach(tree: *const SyntaxTree, node: NodeId)->Reached
    {
        if node == 0
        {
            return {type: Native.Invalid}
        }

        switch tree.kindOf(node)
        {
        case .ParenExpr:
            return .reach(tree, tree.slot(node, 0))

        case .Identifier:
            let isSelf = .program.nameOf(.unit, tree.node(node).token) == .self
            return {type: isSelf ? .type : Native.Invalid, isInside: isSelf, isSelf: isSelf}

        case .CastExpr, .AsCastExpr, .ErrorManagementExpr:

            // Another type on the same address.
            var place = .reach(tree, tree.kindOf(node) == .CastExpr ? tree.child(node, Slot.CastExpr.Value) : tree.slot(node, 0))
            place.type = Native.Invalid
            return place

        case .UnaryExpr:
            let place  = .reach(tree, tree.slot(node, 0))
            let isSame = place.isSelf and .program.tokenKind(.unit, tree.node(node).token) == .KwdDeref
            return isSame ? {type: place.type, isInside: true} : {type: Native.Invalid}

        case .AutoMemberAccessExpr:
            return .fieldOf(tree, {type: .type, isInside: true}, tree.child(node, Slot.AutoMemberAccessExpr.Name))

        case .MemberAccessExpr:
            return .fieldOf(tree, .reach(tree, tree.child(node, Slot.MemberAccessExpr.Left)), tree.child(node, Slot.MemberAccessExpr.Name))

        case .IndexExpr, .IndexListExpr:
            var place = .reach(tree, tree.slot(node, 0))
            if not place.isInside or not .isHolder(place.type)
            {
                return {type: Native.Invalid}
            }

            place.isSelf = false
            let isRange = tree.kindOf(node) == .IndexExpr and tree.kindOf(tree.slot(node, 1)) == .RangeExpr
            if not isRange
            {
                place.type = .isArray(place.type) ? .program.types.get(place.type).element : Native.Invalid
            }

            return place

        default:
            return {type: Native.Invalid}
        }
    }

    private mtd fieldOf(tree: *const SyntaxTree, holder: Reached, name: NodeId)->Reached
    {
        if not holder.isInside or holder.type != Native.Invalid and not .isHolder(holder.type)
        {
            return {type: Native.Invalid}
        }

        if holder.type == Native.Invalid or tree.kindOf(name) != .Identifier
        {
            return {type: Native.Invalid, isInside: true}
        }

        var place: WrittenPlace
        let type = addFields(.program, holder.type, [.program.nameOf(.unit, tree.node(name).token)], ref place)
        return {type: type, isInside: true}
    }

    // Adds what a place computes on the way: the indices, and what comes before that is no place.
    private mtd addParts(tree: *const SyntaxTree, root: NodeId, nodes: *Array!{u32})
    {
        var node = root
        while node != 0
        {
            switch tree.kindOf(node)
            {
            case .ParenExpr:
                node = tree.slot(node, 0)

            case .MemberAccessExpr:
                node = tree.child(node, Slot.MemberAccessExpr.Left)

            case .IndexExpr:
                nodes.add(tree.slot(node, 1))
                node = tree.slot(node, 0)

            case .IndexListExpr:
                var parts: Array!{u32}
                tree.children(node, ref parts)
                for part in parts where part != tree.slot(node, 0)
                {
                    nodes.add(part)
                }

                node = tree.slot(node, 0)

            case .Identifier, .AutoMemberAccessExpr:
                return

            default:
                nodes.add(node)
                return
            }
        }
    }
}
