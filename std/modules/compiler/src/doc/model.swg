#global public
#global namespace Doc

using Core

// Names what an item of an API is, in the order of the reference.
enum ItemKind: u8
{
    Struct     // A struct or a union
    Interface
    Enum
    Constant
    Alias
    Attribute
    Function
    Namespace     // Only in the runtime, whose namespaces have comments
}

// Locates a word of a signature that names a declaration.
struct CodeReference
{
    public offset: u32             // Where the word starts in the signature
    public length: u32             // Its length in bytes
    public name:   string = ""     // Complete name of the declaration
}

// Holds one declaration of an item. A function has one for each of its overloads.
//
// The lines of the comments and the names of the generic parameters are views of the sources.
struct Declaration
{
    public
    {
        source:     u32                       // Index of its source in [[Input.sources]]
        line:       u32                       // Line of its name, from one
        signature:  String                    // Its text without its body, its comments and its `public`
        references: Array!{CodeReference}     // Declarations that the signature names, in its order
        comment:    Array!{string}            // Lines of its documentation
        generics:   Array!{string}            // Generic parameters that it sees
    }

    decl: DeclId     // Declaration in the table of the model
}

// Holds a field of a type or a value of an enum.
struct Member
{
    public
    {
        name:       string = ""        // Complete name
        typeName:   String             // Type, empty for the value of an enum
        isResolved: bool               // The type has the complete names of its declarations, not the text of the source
        comment:    Array!{string}     // Lines of its documentation
    }
}

// Holds a public declaration, with all its overloads.
struct Item
{
    public
    {
        kind:         ItemKind                // What it is
        name:         string = ""             // Complete name, such as `Core.String.append`
        owner:        string = ""             // Complete name of the type that holds it, if any
        space:        string = ""             // Complete name of the namespace that holds it or its owner
        category:     string = ""             // Folder of its source under `src`
        declarations: Array!{Declaration}     // Its declarations, in the order of the sources
        members:      Array!{Member}          // Fields or values, in the order of their names
    }
}

// Holds the public API of a module, apart from any page.
//
// Its texts are views of itself and of the sources, which must live as long as it does.
#[Swag.NoCopy]
struct Model
{
    public
    {
        items:   Array!{Item}     // Declarations, ordered by kind, category and name
        unread:  u64     // Statements whose condition only a compilation can evaluate
        inexact: u64     // Types that only a compilation can name
        unknown: u64     // Names of the signatures whose declaration only a compilation can find
    }

    table: ScopeTable     // Declarations of the module, then those of the modules it imports
}

// Names what is known about a question on a source.
enum Answer: u8
{
    Unknown     // Only a compilation can tell
    Yes
    No
}

// Answers what the syntax of a module does not say by itself, which is all it is asked.
//
// A source is known by its index in [[Input.sources]], and a node by its place in the tree of that source. What
// stays [[Answer.Unknown]] keeps the text of the source.
interface ISemantics
{
    // Appends the type of the variable `name` that `node` declares, with the complete name of each declaration.
    //
    // Appending may reallocate `result`'s buffer and invalidates views into it.
    mtd const appendType(result: *String, source: u32, node: NodeId, name: string)->Answer
        where ends result.buffer

    // Finds the complete name of the declaration that `node` stands for, and keeps it as long as the model lives.
    //
    // [[Answer.No]] leaves the name without link.
    mtd const findName(source: u32, node: NodeId, name: *string)->Answer
        where name keeps me

    // Returns whether the condition at `node` holds.
    mtd const evaluate(source: u32, node: NodeId)->Answer
}

// Holds a source and what the front end read from it.
struct Source
{
    public text:   *const SourceFile     // Text and path
    public syntax: *const SyntaxUnit     // Tokens and tree
}

// Holds the sources of an imported module, or of the public API that a compilation wrote for it.
struct Import
{
    public name:    string                // First part of the names of its declarations, `Swag` for the runtime
    public space:   string = ""           // Namespace that holds its declarations, when its sources do not say it
    public sources: [..] const Source     // Its sources
}

// Holds what a model is made from.
struct Input
{
    public
    {
        sources:   [..] const Source             // Sources of the module, in any order
        space:     string            = ""        // Namespace that holds the declarations of the module
        directory: string            = ""        // Folder of the module, whose `src` gives the categories
        imports:   [..] const Import = []        // Modules whose declarations the comments can link to
        guides:    [..] const (*const SourceFile) = []     // Markdown texts to show before the reference, in their order
        header:    maybe *const SourceFile       // Source of the module configuration, whose first comment presents the module
        address:   string            = ""        // Address of the folder of the module, for the links to the sources
        semantics: maybe ISemantics              // What a compilation knows, if there was one
        isRuntime: bool     // The sources are those of the runtime, where everything but the private is shown
        os:        Swag.TargetOs     = #os       // Target of the conditions of the sources
        arch:      Swag.TargetArch   = #arch     // Target of the conditions of the sources
        tags:      [..] const string = ["Swag.AllocatorSafety", "Swag.AllocatorDiagnostics"]     // Tags that the conditions of the sources can ask for
    }
}

// Reads the public API of a module.
//
// The declarations of each source are read on their own, so the order of the sources only decides between two
// declarations that nothing else orders.
func makeModel(input: *const Input)->Model
{
    var model: #returntype
    let table = ref model.table
    table.clear()
    table.semantics = input.semantics
    table.os        = input.os
    table.arch      = input.arch
    table.tags      = input.tags
    table.runtime   = input.isRuntime ? 0 : Swag.U32.Max
    for ref import, i in input.imports where import.name == "Swag"
    {
        table.runtime = cast(u32, i + 1)
    }

    for ref source in input.sources
    {
        table.addFile(source.text, source.syntax, 0, input.space)
    }

    for ref import, i in input.imports
    {
        for ref source in import.sources
        {
            table.addFile(source.text, source.syntax, cast(u32, i + 1), import.space)
        }
    }

    table.complete()
    model.unread = table.countUnread()
    model.readDeclarations(input)
    model.sortItems()
    model.readMembers(input)
    return model
}

private impl Model
{
    // Reads every declaration of the module that a page shows.
    mtd readDeclarations(input: *const Input)
    {
        var indices: HashTable!{string, u32}     // Item of each name, then the others of the same name by their `next`
        var next:    Array!{u32}
        var lines:   LineCounter
        for i in 1 until cast(u32, .table.decls.count)
        {
            let decl = ref .table.decls[i]
            if .table.files.isEmpty() or
               .table.files[decl.file].module or
               not isDocumented(ref .table, i, input.isRuntime)
            {
                continue
            }

            let kind  = itemKindOf(decl.kind)
            let name  = .table.nameOf(i)
            let known = indices.tryFind(name)
            var index = known ? known.value : 0_u32
            var last  = 0_u32
            while index and .items[index - 1].kind != kind
            {
                last  = index
                index = next[index - 1]
            }

            let reader = DeclReader.of(ref .table, decl.file)
            var added  = .readDeclaration(ref reader, i)
            added.line = lines.lineAt(decl.file, reader.text, reader.startOf(decl.token))
            if index and .holds(ref .items[index - 1], ref added)
            {
                continue
            }

            if index == 0
            {
                index = cast(u32, .items.count + 1)
                next.add(0)
                if last
                {
                    next[last - 1] = index
                }
                else
                {
                    indices.add(name, index)
                }

                let owner = .table.ownerOf(i)
                var item  = Item{kind: kind, name: name}
                item.owner    = owner ? .table.nameOf(owner) : ""
                item.space    = .table.spaceNameOf(i)
                item.category = input.isRuntime ? "" : categoryOf(input.directory, .table.files[decl.file].source.path)
                .items.add(#move item)
            }

            .items[index - 1].declarations.add(#move added)
        }
    }

    // Returns whether an item already has a declaration. The parser reads some of them twice.
    mtd const holds(item: *const Item, added: *const Declaration)->bool
    {
        for ref declaration in item.declarations
        {
            if declaration.source == added.source and
               declaration.line == added.line and
               declaration.signature == added.signature
            {
                return true
            }
        }

        return false
    }

    mtd readDeclaration(reader: *const DeclReader, id: DeclId)->Declaration
    {
        let decl = ref .table.decls[id]
        var result: #returntype
        result.source = decl.file
        result.decl   = id
        reader.appendComment(ref result.comment, decl)

        var scan = id
        while scan
        {
            appendGenerics(ref result.generics, ref .table, scan)
            scan = .table.decls[scan].parent
        }

        if decl.kind != .Namespace
        {
            var own = deref reader
            own.generics     = result.generics.toSlice()
            result.signature = own.signatureOf(decl, ref result.references, ref .unknown)
        }

        return result
    }

    mtd sortItems()
    {
        for ref item in .items
        {
            let files = ref .table.files
            item.declarations.sort(func|files|(left, right)->s32
            {
                if left.source != right.source
                {
                    return compareBytes(files[left.source].source.path, files[right.source].source.path)
                }

                return left.line == right.line ? compareBytes(left.signature, right.signature) : left.line < right.line ? -1 : 1
            })
        }

        .items.sort(func(left, right)->s32
        {
            if left.kind != right.kind
            {
                return cast(u8, left.kind) < cast(u8, right.kind) ? -1 : 1
            }

            return left.category == right.category ? compareNames(left.name, right.name) : compareNames(left.category, right.category)
        })
    }

    // Reads the fields of the structs and the values of the enums.
    mtd readMembers(input: *const Input)
    {
        var owners: Array!{u32}     // Item of each type, plus one
        owners.resize(.table.decls.count)
        for ref item, i in .items
        {
            let decl = ref .table.decls[item.declarations[0].decl]
            if (item.kind == .Struct and not decl.isOpaque) or
               item.kind == .Enum or
               item.kind == .Interface
            {
                owners[item.declarations[0].decl] = cast(u32, i + 1)
            }
        }

        for i in 1 until cast(u32, .table.decls.count)
        {
            let decl  = ref .table.decls[i]
            let owner = owners[decl.parent]
            if owner and isDocumentedMember(ref .table, i, input.isRuntime)
            {
                .readMember(ref .items[owner - 1], i)
            }
        }

        for ref item in .items
        {
            item.members.sort(func(left, right)->s32 => compareNames(left.name, right.name))
        }
    }

    mtd readMember(item: *Item, id: DeclId)
    {
        let decl   = ref .table.decls[id]
        let name   = .table.nameOf(id)
        let reader = DeclReader.of(ref .table, decl.file)
        for ref member in item.members where member.name == name
        {
            return
        }

        var member = Member{name: name}
        reader.appendComment(ref member.comment, decl)
        if member.comment.isEmpty()
        {
            appendTrailingComment(ref member.comment, reader.text, reader.endOf(decl.token))
        }

        if decl.kind == .EnumValue
        {
            item.members.add(#move member)
            return
        }

        // A generic type has no other types than those it writes.
        if .table.decls[decl.parent].isGeneric
        {
            let type = reader.typeOf(decl.node)
            member.typeName = type ? reader.textOf(type) : ""
            item.members.add(#move member)
            return
        }

        member.isResolved = true
        var writer = TypeWriter{ref member.typeName, ref reader, decl.parent, true, 0}
        writer.writeTypeOf(decl)
        if not writer.isExact
        {
            var known:  String
            var answer: Answer
            if .table.semantics
            {
                answer = .table.semantics.appendType(ref known, decl.file, decl.node, lastName(name))
            }

            if answer == .Yes
            {
                member.typeName = known
            }

            .inexact += answer == .Unknown ? 1 : 0
        }

        item.members.add(#move member)
    }
}

private func itemKindOf(kind: DeclKind)->ItemKind
{
    switch kind
    {
    case .Struct:    return .Struct
    case .Interface: return .Interface
    case .Enum:      return .Enum
    case .Constant:  return .Constant
    case .Alias:     return .Alias
    case .Attribute: return .Attribute
    case .Namespace: return .Namespace
    default:         return .Function
    }
}

// Returns whether a page has a section for a declaration of the module.
private func isDocumented(table: *const ScopeTable, id: DeclId, isRuntime: bool)->bool
{
    let decl = ref table.decls[id]
    if (decl.kind == .Namespace and not isRuntime) or
       decl.kind == .Field or
       decl.kind == .EnumValue or
       decl.kind == .Global
    {
        return false
    }

    if (decl.kind == .Function and decl.isCaseOfImpl) or table.isHidden(id) or isGenerated(table, id)
    {
        return false
    }

    let isNested = not decl.isInBlock and table.ownerOf(id) != 0
    var owner    = table.ownerOf(id)
    if isRuntime ? table.isPrivate(id) : decl.access != .Public
    {
        return false
    }

    // What a generic type declares in its body belongs to each of its instances.
    while isNested and owner
    {
        let holder = ref table.decls[owner]
        if holder.isGeneric or (not isRuntime and holder.access != .Public)
        {
            return false
        }

        owner = table.ownerOf(owner)
    }

    return true
}

// Returns whether the compiler gave its name to a declaration or to one of its owners.
internal func isGenerated(table: *const ScopeTable, id: DeclId)->bool
{
    var scan = id
    while scan
    {
        let name = table.nameText(table.decls[scan].name)
        if name.count == 0 or hasAt(name, 0, "__")
        {
            return true
        }

        scan = table.decls[scan].parent
    }

    return false
}

private func isDocumentedMember(table: *const ScopeTable, id: DeclId, isRuntime: bool)->bool
{
    let decl = ref table.decls[id]
    if decl.isInBlock or decl.isHidden
    {
        return false
    }

    switch decl.kind
    {
    case .EnumValue: return true
    case .Field:     return decl.memberAccess == .Public
    case .Constant:  return (isRuntime or decl.access == .Public) and not table.decls[decl.parent].isGeneric
    default:         return false
    }
}

// Appends the names of the generic parameters of a declaration.
private func appendGenerics(names: *Array!{string}, table: *const ScopeTable, id: DeclId)
{
    let decl = ref table.decls[id]
    for param in genericsOf(table, decl)
    {
        names.add(table.textOf(decl.file, table.tree(decl.file).node(param).token))
    }
}

// Returns the generic parameters of a declaration.
internal func genericsOf(table: *const ScopeTable, decl: *const Decl)->[..] const u32
    where result from table
{
    if not decl.isGeneric
    {
        return []
    }

    let tree = table.tree(decl.file)
    switch tree.kindOf(decl.node)
    {
    case .FunctionDecl:  return Semantic.childList(tree, decl.node, Slot.FunctionDecl.GenericParams)
    case .StructDecl:    return Semantic.childList(tree, decl.node, Slot.StructDecl.GenericParams)
    case .UnionDecl:     return Semantic.childList(tree, decl.node, Slot.UnionDecl.GenericParams)
    case .InterfaceDecl: return Semantic.childList(tree, decl.node, Slot.InterfaceDecl.GenericParams)
    default:             return []
    }
}

// Returns the folder of a source under the `src` folder of its module.
private func categoryOf(directory, path: string)->string
{
    let inside = relativePath(directory, path)
    let stop   = findLast(inside, '/')
    return hasAt(inside, 0, "src/") and stop != Swag.U64.Max and stop > 4 ? cut(inside, 4, stop) : ""
}

// Returns a path from a folder, or the name of the file when it is elsewhere.
internal func relativePath(directory, path: string)->string
    where result from path
{
    let isInside = directory.count and hasAt(path, 0, directory) and hasAt(path, directory.count, "/")
    return isInside ? cut(path, directory.count + 1) : fileName(path)
}

// Counts the lines of a file from one position to the next.
private struct LineCounter
{
    file: u32 = Swag.U32.Max
    at:   u64
    line: u32
}

private impl LineCounter
{
    mtd lineAt(file: u32, text: string, offset: u32)->u32
    {
        if .file != file or offset < .at
        {
            deref me = {file, 0, 1}
        }

        while .at < offset
        {
            let c = text[.at]
            .line += c == '\n' or (c == '\r' and not hasAt(text, .at, "\r\n")) ? 1 : 0
            .at   += 1
        }

        return .line
    }
}
