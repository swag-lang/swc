#global internal
#global namespace Doc

using Core

// Refers to a declaration of a [[Compiler.Doc.ScopeTable]]; zero refers to none, or to the outermost scope.
alias DeclId = u32

// Names what a declaration is.
enum DeclKind: u8
{
    Namespace
    Struct     // A struct or a union
    Interface
    Enum
    Constant
    Alias
    Attribute
    Function
    Field
    EnumValue
    Global     // A global variable
}

enum Access: u8
{
    Internal
    Public
    Private
}

// Holds one declaration of the sources, found by its name or from the scope that holds it.
struct Decl
{
    name:         NameId
    kind:         DeclKind
    access:       Access      // Who sees it
    memberAccess: Access      // Who sees it as a field
    isHidden:     bool        // `#[Swag.NoDoc]` applies to it
    isOpaque:     bool        // `#[Swag.Opaque]` hides its fields
    isStrict:     bool        // `#[Swag.Strict]` makes the alias a type of its own
    isGeneric:    bool        // It has generic parameters of its own
    isCaseOfImpl: bool        // It is written in the implementation of an interface
    isInBlock:    bool        // It is written in an `impl`
    parent:       DeclId      // Scope that gives its complete name
    next:         DeclId      // Next declaration of the same name in the same scope
    file:         u32         // Source that holds it
    node:         NodeId      // Its node
    root:         NodeId      // The outermost modifier or attribute list written before it
    token:        TokenId     // Its name in the source
}

// Holds a source whose declarations are known.
struct ScopeFile
{
    source: *const SourceFile
    unit:   *const SyntaxUnit
    module: u32     // Module it comes from; the documented one is the first
}

// Refers to a name of a [[Compiler.Doc.ScopeTable]]; zero is the empty name.
alias NameId = u32

// Holds a scope that `using` lends to another one.
private struct Lender
{
    place: DeclId
    next:  u32     // Next lender of the same scope, or zero
}

// Finds the declarations of a module and of those it imports by their names.
//
// It knows only what the sources write, which is enough to find the name of a type. The declarations that a
// `#run` block writes are not in it, nor the names that depend on the type of a value.
struct ScopeTable
{
    files:          Array!{ScopeFile}
    decls:          Array!{Decl}
    private names:  Array!{string}     // Text of each name, held by the sources
    private ids:    HashTable!{string, NameId}
    private lookup: HashTable!{u64, DeclId}     // First declaration of a name in a scope
    private lent:   Array!{Lender}
    private loans:  HashTable!{u64, u32}      // First lender of each scope
    private texts:  Array!{u8}                // Complete names, one after the other
    private starts: Array!{u32}               // Start of the complete name of each declaration, then the end of the last one
    private wait:   Array!{Waiting}           // Statements that need the names of the whole module
    semantics:      maybe ISemantics          // What a compilation knows of the first module
    runtime:        u32 = Swag.U32.Max        // Module that is the runtime
    os:             Swag.TargetOs   = #os     // What the conditions of the sources see
    arch:           Swag.TargetArch = #arch
}

// Describes what surrounds a declaration.
private struct Surroundings
{
    file:         u32
    parent:       DeclId
    root:         NodeId     // Outermost modifier around the declaration, or zero
    access:       Access
    memberAccess: Access
    isHidden:     bool
    isOpaque:     bool
    isStrict:     bool
    isInBlock:    bool
    isCaseOfImpl: bool
}

private struct Waiting
{
    node:   NodeId
    around: Surroundings
    isDone: bool
}

impl ScopeTable
{
    // Longest chain of names that is followed. An alias can name itself.
    private const MaxDepth = 32_u32

    mtd clear()
    {
        .files.clear()
        .decls.clear()
        .names.clear()
        .ids.clear()
        .lookup.clear()
        .lent.clear()
        .loans.clear()
        .texts.clear()
        .starts.clear()
        .wait.clear()
        .decls.add(Decl{})
        .lent.add(Lender{})
        .names.add("")
    }

    // Adds the declarations of a source. `namespaceName` is the scope that holds all of them.
    //
    // [[complete]] must follow the last one.
    mtd addFile(source: *const SourceFile, unit: *const SyntaxUnit, module: u32, namespaceName: string)
    {
        let file = cast(u32, .files.count)
        let tree = ref unit.tree
        .files.add(ScopeFile{source, unit, module})
        if tree.nodes.count == 0 or tree.kindOf(tree.root) != .File
        {
            return
        }

        var around = Surroundings{file: file}
        var start  = 0_u64
        for i in namespaceName.count + 1
        {
            if i == namespaceName.count or namespaceName[i] == '.'
            {
                around.parent = .openNamespace(ref around, cut(namespaceName, start, i), NoToken, 0)
                start         = i + 1
            }
        }

        var condition: NodeId
        for node in Semantic.childList(tree, tree.root, Slot.File.Globals)
        {
            let what = Semantic.child(tree, node, Slot.CompilerGlobal.What)
            switch GlobalModes[Semantic.child(tree, node, Slot.CompilerGlobal.Mode)]
            {
            case .Public, .Export: around.access = .Public
            case .Private:         around.access = .Private
            case .Internal:        around.access = .Internal
            case .Attributes:      .readAttributes(ref around, what)
            case .Using:           .addWaiting(what, ref around)
            case .If:              condition = what
            case .Namespace:       around.parent = .openNamespaces(ref around, Semantic.childList(tree, node, Slot.CompilerGlobal.Name), node)
            default:               break
            }
        }

        if condition
        {
            .addWaiting(tree.root, ref around)
        }
        else
        {
            .collectFile(tree, ref around)
        }
    }

    private mtd collectFile(tree: *const SyntaxTree, around: *const Surroundings)
    {
        for node in Semantic.childList(tree, tree.root, Slot.File.Usings)
        {
            .addWaiting(node, around)
        }

        .collectAll(Semantic.childList(tree, tree.root, Slot.File.Children), around)
    }

    // Reads the statements that need the declarations of every source.
    //
    // An `impl` or a condition can need what another one declares, so they are tried until nothing changes.
    mtd complete()
    {
        var hasChanged = true
        while hasChanged
        {
            hasChanged = false
            var i = 0_u64
            while i < .wait.count
            {
                if not .wait[i].isDone and .readWaiting(i)
                {
                    .wait[i].isDone = true
                    hasChanged      = true
                }

                i += 1
            }
        }

        // Every instance of a generic type evaluates its conditions again, so the pages show both sides.
        for i in .wait.count
        {
            if not .wait[i].isDone and .isInGeneric(.wait[i].around.parent) and .collectBothSides(i)
            {
                .wait[i].isDone = true
            }
        }

        .writeNames()
    }

    // Returns how many statements only a compilation can read.
    mtd const countUnread()->u64
    {
        var result = 0_u64
        for ref item in .wait where not item.isDone
        {
            result += 1
        }

        return result
    }

    mtd const tree(file: u32)->*const SyntaxTree => ref .files[file].unit.tree

    // Returns the text of a token.
    mtd const textOf(file: u32, token: TokenId)->string
    {
        if token == NoToken
        {
            return ""
        }

        let item = ref .files[file]
        return item.source.slice(item.unit.tokens.items[token].start, item.unit.tokens.lengthOf(token))
    }

    mtd const nameText(id: NameId)->string => .names[id]

    // Returns the first declaration of `name` in `place`, or zero.
    mtd const findIn(place: DeclId, name: string)->DeclId
    {
        let id = .ids.tryFind(name)
        return id ? .findIn(place, id.value) : 0
    }

    mtd const findIn(place: DeclId, name: NameId)->DeclId
    {
        let entry = .lookup.tryFind((cast(u64, place) << 32) | name)
        return entry ? entry.value : 0
    }

    // Returns the declaration that `file` calls `name` inside `place`, or zero.
    mtd const find(file: u32, place: DeclId, name: string)->DeclId
    {
        let known = .ids.tryFind(name)
        if known == null
        {
            return 0
        }

        // A `using` serves its whole namespace, whatever the file that writes it.
        let id   = known.value
        var from = place
        while true
        {
            var found = .visibleFrom(file, .findIn(from, id))
            found = found ? found : .findLent(file, .loanKey(file, from), id)
            if found or from == 0
            {
                return found ? found : .findInRuntime(file, id)
            }

            from = .decls[from].parent
        }
    }

    // Returns the declaration that a `using` gives to a scope, or zero.
    private mtd const findLent(file: u32, key: u64, name: NameId)->DeclId
    {
        let first  = .loans.tryFind(key)
        var lender = first ? first.value : 0_u32
        while lender
        {
            let found = .visibleFrom(file, .findIn(.lent[lender].place, name))
            if found
            {
                return found
            }

            lender = .lent[lender].next
        }

        return 0
    }

    private mtd const findInRuntime(file: u32, name: NameId)->DeclId
    {
        let runtime = .findIn(0, "Swag")
        let found   = runtime ? .visibleFrom(file, .findIn(runtime, name)) : 0_u32
        return found ? found : .findLent(file, 0, name)
    }

    // Returns the key of the loans of a scope. Outside of any namespace, only the file that writes them sees them,
    // but for the runtime, which gives its own to every module.
    private mtd const loanKey(file: u32, place: DeclId)->u64
    {
        return place ? place : .files[file].module == .runtime ? 0 : (cast(u64, file) << 32) | Swag.U32.Max
    }

    // Returns the first of the declarations of the same name that `file` can use.
    mtd const visibleFrom(file: u32, first: DeclId)->DeclId
    {
        var id = first
        while id != 0
        {
            let decl = ref .decls[id]
            if decl.kind == .Namespace or decl.access != .Private or decl.file == file
            {
                return id
            }

            id = decl.next
        }

        return 0
    }

    // Returns the declaration that a name of the syntax stands for, or zero.
    mtd const resolve(file: u32, place: DeclId, node: NodeId, depth = 0_u32)->DeclId
    {
        if depth > MaxDepth
        {
            return 0
        }

        let tree = .tree(file)
        switch tree.kindOf(node)
        {
        case .Identifier:
            return .find(file, place, .textOf(file, tree.node(node).token))

        case .NamedType, .GenericArgListExpr, .QualifiedType, .AutoMemberAccessExpr:
            return .resolve(file, place, tree.slot(node, 0), depth + 1)

        case .MemberAccessExpr:
            let left = .resolve(file, place, Semantic.child(tree, node, Slot.MemberAccessExpr.Left), depth + 1)
            let name = Semantic.child(tree, node, Slot.MemberAccessExpr.Name)
            let word = tree.kindOf(name) == .GenericArgListExpr ? tree.slot(name, 0) : name
            if left == 0 or tree.kindOf(word) != .Identifier
            {
                return 0
            }

            return .visibleFrom(file, .findIn(.scopeOf(left, depth + 1), .textOf(file, tree.node(word).token)))

        default:
            return 0
        }
    }

    // Returns the scope of the members of a declaration: its own, or the one of the type that an alias names.
    mtd const scopeOf(id: DeclId, depth = 0_u32)->DeclId
    {
        var result = id
        for 8
        {
            let decl = ref .decls[result]
            if decl.kind != .Alias
            {
                break
            }

            let target = .resolve(decl.file, decl.parent, Semantic.child(.tree(decl.file), decl.node, Slot.AliasDecl.Target), depth + 1)
            if target == 0 or target == result
            {
                break
            }

            result = target
        }

        return result
    }

    // Returns the name of a declaration in the pages, once [[complete]] has read them all. The table keeps it.
    //
    // It is the complete name, but for what a declaration written in an `impl` holds.
    mtd const nameOf(id: DeclId)->string
    {
        let owner = .ownerOf(id)
        return owner ? .nameFrom(id, .startOf(owner)) : .nameFrom(id, .startOf(id))
    }

    // Returns the name that a type has in the text of another one.
    //
    // It starts at the innermost `impl`, whose name is the last part of the name of its type.
    mtd const scopedNameOf(id: DeclId)->string => .nameFrom(id, .startOf(id))

    // Returns the name of the namespace of a declaration, empty when an `impl` holds its owner.
    mtd const spaceNameOf(id: DeclId)->string
    {
        let owner = .ownerOf(id)
        var scan  = owner ? owner : id
        while scan and not .isIntrinsic(scan)
        {
            if .decls[scan].isInBlock
            {
                return ""
            }

            scan = .decls[scan].parent
            if .decls[scan].kind == .Namespace
            {
                return .nameOf(scan)
            }
        }

        return ""
    }

    // Returns whether a declaration is a function of the language, which no table of a namespace lists.
    private mtd const isIntrinsic(id: DeclId)->bool
    {
        let decl = ref .decls[id]
        return decl.kind == .Function and
               .files[decl.file].module == .runtime and
               IntrinsicKind.fromName(.names[decl.name]) != .None
    }

    // Returns the type or the interface that holds a declaration, or zero.
    mtd const ownerOf(id: DeclId)->DeclId
    {
        let parent = .decls[id].parent
        return .decls[parent].kind == .Namespace ? 0 : parent
    }

    // Returns whether a walk through namespaces and bodies of types meets a declaration.
    //
    // The C++ compiler finds the declarations of the runtime and of the imported modules this way, and so
    // misses what an `impl` holds, but for the functions of a struct.
    mtd const isReached(id: DeclId)->bool
    {
        let decl  = ref .decls[id]
        let isMtd = decl.kind == .Function and .decls[decl.parent].kind == .Struct
        var scan  = isMtd ? decl.parent : id
        while scan
        {
            if .decls[scan].isInBlock or .decls[scan].access == .Private
            {
                return false
            }

            scan = .decls[scan].parent
        }

        return true
    }

    mtd const isType(id: DeclId)->bool
    {
        let kind = .decls[id].kind
        return id != 0 and (kind == .Struct or kind == .Interface or kind == .Enum or kind == .Alias)
    }

    // Returns whether a constant leaves only its value where it is named alone.
    //
    // The C++ compiler keeps the name of a constant only when another module could not read it.
    mtd const isFolded(id: DeclId)->bool
    {
        if .decls[id].kind != .Constant or .decls[id].access != .Public
        {
            return false
        }

        var scan = id
        while scan and not .decls[scan].isInBlock
        {
            scan = .decls[scan].parent
            if scan and .decls[scan].kind != .Namespace
            {
                return false
            }
        }

        return true
    }

    // Returns whether a scope is a generic type, or is in one.
    mtd const isInGeneric(place: DeclId)->bool
    {
        var scan = place
        while scan and not .decls[scan].isGeneric
        {
            scan = .decls[scan].parent
        }

        return scan != 0
    }

    // Returns whether `#[Swag.NoDoc]` applies to a declaration or to one of its owners.
    mtd const isHidden(id: DeclId)->bool
    {
        var scan = id
        while scan
        {
            if .decls[scan].isHidden
            {
                return true
            }

            scan = .decls[scan].parent
        }

        return false
    }
}

private func buildGlobalModes()->[16] GlobalMode
{
    var result: #returntype
    for mode in GlobalMode
    {
        result[cast(u8, mode)] = mode
    }

    return result
}

private const GlobalModes: [16] GlobalMode = #run buildGlobalModes()

private impl ScopeTable
{
    // Returns where the name of a declaration starts in its complete name.
    mtd const startOf(id: DeclId)->u32
    {
        var scan = id
        while scan and not .decls[scan].isInBlock
        {
            scan = .decls[scan].parent
        }

        let owner = .decls[scan].parent
        return scan and owner ? .starts[owner + 1] - .starts[owner] - cast(u32, .names[.decls[owner].name].count) : 0
    }

    mtd const nameFrom(id: DeclId, first: u32)->string
    {
        let start = .starts[id] + first
        return Swag.makeString(.texts.storage() + start, cast(u64, .starts[id + 1] - start))
    }

    mtd intern(name: string)->NameId
    {
        if name.count == 0
        {
            return 0
        }

        if let known = .ids.tryFind(name)
        {
            return known.value
        }

        let id = cast(u32, .names.count)
        .names.add(name)
        .ids.add(name, id)
        return id
    }

    mtd declare(decl: Decl)->DeclId
    {
        let id = cast(u32, .decls.count)
        .decls.add(decl)
        let key   = (cast(u64, decl.parent) << 32) | decl.name
        let entry = .lookup.tryFind(key)
        if entry == null
        {
            .lookup.add(key, id)
            return id
        }

        var last = entry.value
        while .decls[last].next
        {
            last = .decls[last].next
        }

        .decls[last].next = id
        return id
    }

    // Writes the complete names. A scope always comes before what it holds.
    mtd writeNames()
    {
        .texts.clear()
        .starts.clear()
        for ref decl in .decls
        {
            .starts.add(cast(u32, .texts.count))
            if decl.parent
            {
                let first = .starts[decl.parent]
                let last  = .starts[decl.parent + 1]
                .texts.reserve(.texts.count + last - first + 1)
                .texts.add(Swag.makeSlice(cast([*] const u8, .texts.storage() + first), cast(u64, last - first)))
                .texts.add('.')
            }

            .texts.add(cast([..] const u8, .names[decl.name]))
        }

        .starts.add(cast(u32, .texts.count))
    }

    mtd openNamespace(around: *const Surroundings, name: string, token: TokenId, node: NodeId)->DeclId
    {
        if name.count == 0
        {
            return around.parent
        }

        let id    = .intern(name)
        let known = .findIn(around.parent, id)
        if known and .decls[known].kind == .Namespace
        {
            return known
        }

        return .declare({name: id, kind: .Namespace, parent: around.parent, file: around.file, node: node, token: token})
    }

    mtd openNamespaces(around: *const Surroundings, names: [..] const u32, node: NodeId)->DeclId
    {
        var inner = deref around
        for token in names where .textOf(around.file, token) != "."
        {
            // The name of the module can be written again at the start.
            let name = .textOf(around.file, token)
            if .decls[inner.parent].parent == 0 and
               inner.parent and
               name == .nameText(.decls[inner.parent].name)
            {
                continue
            }

            inner.parent = .openNamespace(ref inner, name, token, node)
        }

        return inner.parent
    }

    mtd addWaiting(node: NodeId, around: *const Surroundings)
    {
        .wait.add({node, deref around, false})
    }

    // Reads what waited for the names of every source, and returns whether it could be.
    mtd readWaiting(index: u64)->bool
    {
        let item = .wait[index]
        let file = item.around.file
        let tree = .tree(file)
        switch tree.kindOf(item.node)
        {
        case .UsingDecl:
            var isDone = true
            for child in Semantic.childList(tree, item.node, Slot.UsingDecl.Children)
            {
                let lender = .resolve(file, item.around.parent, child)
                isDone = isDone and lender != 0
                if lender
                {
                    .lend(.loanKey(file, item.around.parent), lender)
                }
            }

            return isDone

        case .Impl:
            let isForType = Semantic.child(tree, item.node, Slot.Impl.For) != 0
            let named     = Semantic.child(tree, item.node, isForType ? Slot.Impl.For : Slot.Impl.Name)
            let owner     = .resolve(file, item.around.parent, named)
            if owner == 0
            {
                return false
            }

            var inner = item.around
            inner.parent       = owner
            inner.root         = 0
            inner.isOpaque     = false
            inner.isStrict     = false
            inner.isInBlock    = true
            inner.isCaseOfImpl = isForType
            .collectAll(Semantic.childList(tree, item.node, Slot.Impl.Children), ref inner)
            return true

        case .File:
            let isKept = .evaluateFile(ref item)
            if isKept == .Yes
            {
                .collectFile(tree, ref item.around)
            }

            return isKept != Answer.Unknown

        case .CompilerIf:
            let isTrue = evaluateCondition(me, file, item.around.parent, Semantic.child(tree, item.node, Slot.CompilerIf.Condition))
            if isTrue == .Unknown
            {
                return false
            }

            let block = Semantic.child(tree, item.node, isTrue == .Yes ? Slot.CompilerIf.Then : Slot.CompilerIf.Else)
            .collect(block, ref item.around)
            return true

        default:
            return true
        }
    }

    mtd collectBothSides(index: u64)->bool
    {
        let item = .wait[index]
        let tree = .tree(item.around.file)
        if tree.kindOf(item.node) != .CompilerIf
        {
            return false
        }

        .collect(Semantic.child(tree, item.node, Slot.CompilerIf.Then), ref item.around)
        .collect(Semantic.child(tree, item.node, Slot.CompilerIf.Else), ref item.around)
        return true
    }

    // Adds a scope after the other ones that `using` lends to the scope of a key.
    mtd lend(key: u64, place: DeclId)
    {
        let added = cast(u32, .lent.count)
        let first = .loans.tryFind(key)
        var last  = first ? first.value : 0_u32
        if last == 0
        {
            .loans.add(key, added)
        }

        while last
        {
            if .lent[last].place == place
            {
                return
            }

            let next = .lent[last].next
            if next == 0
            {
                .lent[last].next = added
            }

            last = next
        }

        .lent.add({place, 0})
    }

    mtd evaluateFile(item: *const Waiting)->Answer
    {
        let tree = .tree(item.around.file)
        for node in Semantic.childList(tree, tree.root, Slot.File.Globals)
        {
            if GlobalModes[Semantic.child(tree, node, Slot.CompilerGlobal.Mode)] != .If
            {
                continue
            }

            let isTrue = evaluateCondition(me, item.around.file, item.around.parent, Semantic.child(tree, node, Slot.CompilerGlobal.What))
            if isTrue != .Yes
            {
                return isTrue
            }
        }

        return .Yes
    }

    mtd readAttributes(around: *Surroundings, list: NodeId)
    {
        let tree = .tree(around.file)
        if tree.kindOf(list) != .AttributeList
        {
            return
        }

        for attribute in Semantic.childList(tree, list, Slot.AttributeList.Children)
        {
            let name = .attributeName(around.file, attribute)
            around.isHidden = around.isHidden or name == "NoDoc"
            around.isOpaque = around.isOpaque or name == "Opaque"
            around.isStrict = around.isStrict or name == "Strict"
        }
    }

    mtd const attributeName(file: u32, attribute: NodeId)->string
    {
        let tree = .tree(file)
        var node = attribute
        while true
        {
            switch tree.kindOf(node)
            {
            case .Attribute, .CallExpr: node = tree.slot(node, 0)
            case .MemberAccessExpr:     node = Semantic.child(tree, node, Slot.MemberAccessExpr.Name)
            case .Identifier:           return .textOf(file, tree.node(node).token)
            default: return ""
            }
        }
    }

    mtd collectAll(nodes: [..] const u32, around: *const Surroundings)
    {
        for node in nodes
        {
            var inner = deref around
            inner.root = 0
            .collect(node, ref inner)
        }
    }

    mtd collect(node: NodeId, around: *const Surroundings)
    {
        let tree  = .tree(around.file)
        var inner = deref around
        if inner.root == 0
        {
            inner.root = node
        }

        switch tree.kindOf(node)
        {
        case .TopLevelBlock, .AggregateBody, .InterfaceBody, .EnumBody:
            .collectAll(tree.listOf(node, 0), around)

        case .NamespaceDecl:
            inner.parent = .openNamespaces(around, Semantic.childList(tree, node, Slot.NamespaceDecl.Name), node)
            .collectAll(Semantic.childList(tree, node, Slot.NamespaceDecl.Children), ref inner)

        case .AccessModifier:
            .readAccess(ref inner, node)
            .collect(Semantic.child(tree, node, Slot.AccessModifier.What), ref inner)

        case .AttributeList:
            .readAttributes(ref inner, node)
            .collect(Semantic.child(tree, node, Slot.AttributeList.Body), ref inner)

        case .VarDeclList:
            for child in Semantic.childList(tree, node, Slot.VarDeclList.Children)
            {
                .collect(child, ref inner)
            }

        case .StructDecl:
            .collectType(node, ref inner, .Struct, Semantic.child(tree, node, Slot.StructDecl.Name), Semantic.child(tree, node, Slot.StructDecl.GenericParams) != 0, Semantic.child(tree, node, Slot.StructDecl.Body))

        case .UnionDecl:
            .collectType(node, ref inner, .Struct, Semantic.child(tree, node, Slot.UnionDecl.Name), Semantic.child(tree, node, Slot.UnionDecl.GenericParams) != 0, Semantic.child(tree, node, Slot.UnionDecl.Body))

        case .InterfaceDecl:
            .collectType(node,
                         ref inner,
                         .Interface,
                         Semantic.child(tree, node, Slot.InterfaceDecl.Name),
                         Semantic.child(tree, node, Slot.InterfaceDecl.GenericParams) != 0,
                         Semantic.child(tree, node, Slot.InterfaceDecl.Body))

        case .EnumDecl:
            .collectType(node, ref inner, .Enum, Semantic.child(tree, node, Slot.EnumDecl.Name), false, Semantic.child(tree, node, Slot.EnumDecl.Body))

        case .TaggedUnionCase:

            // The C++ compiler does not look for a comment before the case.
            inner.root = 0
            .collect(Semantic.child(tree, node, Slot.TaggedUnionCase.Member), ref inner)

        case .AliasDecl:
            discard .add(node, ref inner, .Alias, Semantic.child(tree, node, Slot.AliasDecl.Name))

        case .AttrDecl:
            discard .add(node, ref inner, .Attribute, Semantic.child(tree, node, Slot.AttrDecl.Name))

        case .FunctionDecl:

            // The runtime declares the functions of the language outside of any namespace.
            let name = .textOf(inner.file, Semantic.child(tree, node, Slot.FunctionDecl.Name))
            if inner.parent == 0 and
               .files[inner.file].module == .runtime and
               IntrinsicKind.fromName(name) != .None
            {
                inner.parent = .openNamespace(ref inner, "Swag", NoToken, 0)
            }

            let isGeneric = Semantic.child(tree, node, Slot.FunctionDecl.GenericParams) != 0
            let id        = .add(node, ref inner, .Function, Semantic.child(tree, node, Slot.FunctionDecl.Name))
            .decls[id].isGeneric = isGeneric

        case .EnumValue:
            discard .add(node, ref inner, .EnumValue, tree.node(node).token)

        case .SingleVarDecl:
            discard .add(node, ref inner, .variableKind(ref inner, node), Semantic.child(tree, node, Slot.SingleVarDecl.Name))

        case .MultiVarDecl:
            for name in Semantic.childList(tree, node, Slot.MultiVarDecl.Names)
            {
                discard .add(node, ref inner, .variableKind(ref inner, node), name)
            }

        case .Impl, .CompilerIf, .UsingDecl:
            .addWaiting(node, ref inner)

        default:
            break
        }
    }

    mtd const variableKind(around: *const Surroundings, node: NodeId)->DeclKind
    {
        if .tree(around.file).node(node).flags & NodeFlag.VarConst
        {
            return .Constant
        }

        return around.isInBlock or .decls[around.parent].kind == .Namespace ? .Global : .Field
    }

    mtd add(node: NodeId, around: *const Surroundings, kind: DeclKind, token: TokenId)->DeclId
    {
        return .declare({
            name: .intern(.textOf(around.file, token)),
            kind: kind,
            access: around.access,
            memberAccess: around.memberAccess,
            isHidden: around.isHidden,
            isOpaque: around.isOpaque,
            isStrict: around.isStrict,
            isInBlock: around.isInBlock,
            isCaseOfImpl: around.isCaseOfImpl,
            parent: around.parent,
            file: around.file,
            node: node,
            root: around.root,
            token: token})
    }

    mtd collectType(node: NodeId, around: *const Surroundings, kind: DeclKind, token: TokenId, isGeneric: bool, body: NodeId)
    {
        let id = .add(node, around, kind, token)
        .decls[id].isGeneric = isGeneric
        var inner = Surroundings{file: around.file, parent: id, access: around.access}
        if body
        {
            .collect(body, ref inner)
        }
    }

    // Applies `public`, `internal` or `private`. `readonly` alone names no level.
    mtd readAccess(around: *Surroundings, node: NodeId)
    {
        let item = .tree(around.file).node(node)
        let kind = item.token == NoToken ? TokenKind.KwdInternal : .files[around.file].unit.tokens.items[item.token].kind
        var access: Access
        switch kind
        {
        case .KwdPublic:   access = .Public
        case .KwdPrivate:  access = .Private
        case .KwdReadOnly: return
        default:           access = .Internal
        }

        around.access = access
        if item.flags & NodeFlag.AccessMember
        {
            around.memberAccess = access
        }
    }
}
