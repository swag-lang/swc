#global #[Swag.StrictSafety]
#global internal
#global namespace Driver

using Core

private struct AuditFileCount
{
    files, strict: u32
}

// Counts what the sources of a module leave to trust, and what they already say for the strict safety rules.
//
// Only the syntax is read: a name decides for an attribute, and nothing is looked for in the imports.
struct SafetyAudit
{
    files:    u32     // Sources
    strict:   u32     // Those with `Swag.StrictSafety`
    trusted:  u32     // Functions and blocks with `Swag.Trusted`
    danger:   u32     // Functions with `Swag.NeedsTrust`
    calls:    u32     // Calls of a name that one of these functions has, in the sources with `Swag.StrictSafety`
    clauses:  u32     // Clauses of the signatures
    marked:   u32     // Fields with `Swag.Owns`, `Swag.View` or `Swag.Up`
    unmarked: u32     // Fields whose type is written as a pointer, without one of these
    setup, production, tests: AuditFileCount
}

impl SafetyAudit
{
    // Writes a line for each trusted block of the sources and for each function that is dangerous to call, and adds everything to the counts.
    //
    // An allocator of a source that is not strict has a line too: nothing checks that it takes only locks above all the others.
    mtd read(set: *SourceSet, writer: *RecordWriter, moduleDirectory: string)
        where ends set.files
    {
        let testDirectory = Path.combine(moduleDirectory, "tests")
        var strict: Array!{bool}
        for ref unit, i in set.units
        {
            if unit.tokens.skipped
            {
                strict.add(false)
                continue
            }

            .files += 1
            let isStrict = hasFileStrictSafety(ref set.files[i], unit)
            if moduleDirectory.count
            {
                // A module audit reads its setup first, including a setup supplied by --module-file.
                let path  = set.files[i].path.toString()
                var count = ref .production
                if i == 0
                {
                    count = ref .setup
                }
                else if displayPath(testDirectory, path) != path
                {
                    count = ref .tests
                }

                count.files  += 1
                count.strict += isStrict ? 1 : 0
            }

            var allocators: Array!{NodeId}
            for ref node, number in unit.tree.nodes
            {
                switch node.kind
                {
                case .ClauseDecl:
                    .clauses += 1

                case .StructDecl:
                    .readFields(ref set.files[i], unit, unit.tree.slot(cast(u32, number), cast(u32, Slot.StructDecl.Body)))

                case .UnionDecl:
                    .readFields(ref set.files[i], unit, unit.tree.slot(cast(u32, number), cast(u32, Slot.UnionDecl.Body)))

                case .AnonymousStructDecl:
                    .readFields(ref set.files[i], unit, unit.tree.slot(cast(u32, number), cast(u32, Slot.AnonymousStructDecl.Body)))

                case .AnonymousUnionDecl:
                    .readFields(ref set.files[i], unit, unit.tree.slot(cast(u32, number), cast(u32, Slot.AnonymousUnionDecl.Body)))

                case .Impl where unit.tree.slot(cast(u32, number), cast(u32, Slot.Impl.For)) != 0 and
                                 nameAt(ref set.files[i], unit, unit.tree.slot(cast(u32, number), cast(u32, Slot.Impl.Name))) == "IAllocator":
                    allocators.add(cast(u32, number))

                case .Attribute:
                    let name = nameOfAttribute(ref set.files[i], unit, cast(u32, number))
                    if name == "Trusted"
                    {
                        .trusted += 1
                        writeReason(ref set.files[i], unit, cast(u32, number), "trusted block", writer)
                    }
                    else if name == "NeedsTrust"
                    {
                        .danger += 1
                        writeReason(ref set.files[i], unit, cast(u32, number), "needs trust", writer)
                    }

                default:
                    break
                }
            }

            .strict += isStrict ? 1 : 0
            for node in allocators where not isStrict
            {
                writeAllocator(ref set.files[i], unit, node, writer)
            }

            strict.add(isStrict)
        }

        if .danger != 0
        {
            .countCalls(set, strict.toSlice())
        }
    }

    // Counts the calls of the strict sources by the name that they write: another function can have the same one.
    private mtd countCalls(set: *const SourceSet, strict: [..] const bool)
    {
        var names: HashSet!{String}
        for ref unit, i in set.units
        {
            for ref node, number in unit.tree.nodes where node.kind == .AttributeList
            {
                var isNeeded = false
                var what     = cast(u32, number)
                while unit.tree.kindOf(what) == .AttributeList or unit.tree.kindOf(what) == .AccessModifier
                {
                    for item in unit.tree.kindOf(what) == .AttributeList ? unit.tree.listOf(what, cast(u32, Slot.AttributeList.Children)) : []
                    {
                        isNeeded = isNeeded or nameOfAttribute(ref set.files[i], unit, item) == "NeedsTrust"
                    }

                    let slot = unit.tree.kindOf(what) == .AttributeList ? cast(u32, Slot.AttributeList.Body) : cast(u32, Slot.AccessModifier.What)
                    what = unit.tree.slot(what, slot)
                }

                if isNeeded and unit.tree.kindOf(what) == .FunctionDecl
                {
                    let token = unit.tree.slot(what, cast(u32, Slot.FunctionDecl.Name))
                    names.add(String.from(set.files[i].slice(unit.tokens.items[token].start, unit.tokens.lengthOf(token))))
                }
            }
        }

        for ref unit, i in set.units where strict[i]
        {
            for ref node, number in unit.tree.nodes where node.kind == .CallExpr
            {
                .calls += names.contains(String.from(nameOfAttribute(ref set.files[i], unit, cast(u32, number)))) ? 1 : 0
            }
        }
    }

    // Writes the audit summaries.
    mtd const write(writer: *RecordWriter, elapsed: u64, isModule: bool)
    {
        if isModule
        {
            writer.stage("audit files",
                         .Ok,
                         [Format.toString("setup %/% strict", .setup.strict, .setup.files),
                          Format.toString("production %/% strict", .production.strict, .production.files),
                          Format.toString("tests %/% strict", .tests.strict, .tests.files)],
                         elapsed)
        }

        writer.stage("audit",
                     .Ok,
                     [countText(.files, "file"),
                      Format.toString("% strict", .strict),
                      countText(.trusted, "trusted block"),
                      countText(.clauses, "clause"),
                      countText(.marked, "marked field"),
                      countText(.unmarked, "unmarked pointer field"),
                      Format.toString("% to call only in trusted code", countText(.danger, "function")),
                      Format.toString("% by name in strict sources", countText(.calls, "call"))],
                     elapsed)
    }

    // Counts the fields under a node, whatever the attributes, the access and the conditions around them.
    private mtd readFields(file: *const SourceFile, unit: *const SyntaxUnit, node: NodeId, isMarked = false)
    {
        let tree = ref unit.tree
        var mark = isMarked
        switch tree.kindOf(node)
        {
        case .Invalid, .StructDecl, .UnionDecl, .FunctionDecl:
            return

        case .SingleVarDecl, .MultiVarDecl:
            let type = tree.slot(node, cast(u32, Slot.SingleVarDecl.Type))
            .marked   += isMarked ? 1 : 0
            .unmarked += not isMarked and isPointer(tree, type) ? 1 : 0
            return

        case .AttributeList:
            for item in tree.listOf(node, cast(u32, Slot.AttributeList.Children))
            {
                let name = nameOfAttribute(file, unit, item)
                mark = mark or name == "Owns" or name == "View" or name == "Up"
            }

        default:
            break
        }

        var inside: Array!{NodeId}
        tree.children(node, ref inside)
        for child in inside
        {
            .readFields(file, unit, child, mark)
        }
    }
}

// Returns whether the file asks for strict safety in its global attributes.
private func hasFileStrictSafety(file: *const SourceFile, unit: *const SyntaxUnit)->bool
{
    let tree = ref unit.tree
    for directive in tree.listOf(tree.root, cast(u32, Slot.File.Globals))
    {
        if tree.kindOf(directive) != .CompilerGlobal or
           tree.slot(directive, cast(u32, Slot.CompilerGlobal.Mode)) != cast(u32, cast(u8, GlobalMode.Attributes))
        {
            continue
        }

        let list = tree.slot(directive, cast(u32, Slot.CompilerGlobal.What))
        for attribute in tree.listOf(list, cast(u32, Slot.AttributeList.Children))
        {
            let call = callOfAttribute(tree, attribute)
            let name = call != 0 ? tree.slot(call, cast(u32, Slot.CallExpr.Callee)) : tree.slot(attribute, 0)
            if nameAt(file, unit, name) != "StrictSafety"
            {
                continue
            }

            if tree.kindOf(name) == .Identifier
            {
                return true
            }

            if tree.kindOf(name) == .MemberAccessExpr
            {
                let owner = tree.slot(name, cast(u32, Slot.MemberAccessExpr.Left))
                if tree.kindOf(owner) == .Identifier and nameAt(file, unit, owner) == "Swag"
                {
                    return true
                }
            }
        }
    }

    return false
}

// Returns whether a type is written as a pointer.
private func isPointer(tree: *const SyntaxTree, type: NodeId)->bool
{
    var item = type
    while tree.kindOf(item) == .QualifiedType
    {
        item = tree.slot(item, cast(u32, Slot.QualifiedType.Type))
    }

    return tree.kindOf(item) == .ValuePointerType or tree.kindOf(item) == .BlockPointerType
}

// Returns the call of an attribute, or zero when it has no argument.
private func callOfAttribute(tree: *const SyntaxTree, node: NodeId)->NodeId
{
    let item = tree.kindOf(node) == .Attribute ? tree.slot(node, 0) : node
    return tree.kindOf(item) == .CallExpr ? item : 0
}

// Returns the last name of an attribute, without the namespace before it.
private func nameOfAttribute(file: *const SourceFile, unit: *const SyntaxUnit, node: NodeId)->string
{
    let tree = ref unit.tree
    let call = callOfAttribute(tree, node)
    return nameAt(file, unit, call != 0 ? tree.slot(call, cast(u32, Slot.CallExpr.Callee)) : tree.kindOf(node) == .Attribute ? tree.slot(node, 0) : node)
}

// Returns the last name of a path, without the namespace before it.
private func nameAt(file: *const SourceFile, unit: *const SyntaxUnit, node: NodeId)->string
{
    let tree = ref unit.tree
    var name = node
    if tree.kindOf(name) == .MemberAccessExpr
    {
        name = tree.slot(name, cast(u32, Slot.MemberAccessExpr.Name))
    }
    else if tree.kindOf(name) == .AutoMemberAccessExpr
    {
        name = tree.slot(name, cast(u32, Slot.AutoMemberAccessExpr.Name))
    }

    let token = tree.node(name).token
    return token == NoToken ? "" : file.slice(unit.tokens.items[token].start, unit.tokens.lengthOf(token))
}

private func writeAllocator(file: *SourceFile, unit: *const SyntaxUnit, node: NodeId, writer: *RecordWriter)
{
    let tree  = ref unit.tree
    let token = tree.node(node).token
    let place = file.locationOf(unit.tokens.items[token].start)
    var text  = Format.toString("unchecked allocator: %:%:%: ", displayPath(writer.root.toString(), file.path), place.line, place.column)
    appendAscii(ref text, nameAt(file, unit, tree.slot(node, cast(u32, Slot.Impl.For))))
    text.append("\n")
    writer.write(text)
}

private func writeReason(file: *SourceFile, unit: *const SyntaxUnit, node: NodeId, what: string, writer: *RecordWriter)
{
    let tree  = ref unit.tree
    let token = tree.node(node).token
    let place = file.locationOf(unit.tokens.items[token].start)
    var text  = Format.toString("%: %:%:%: ", what, displayPath(writer.root.toString(), file.path), place.line, place.column)
    let call  = callOfAttribute(tree, node)
    for argument in call != 0 ? tree.listOf(call, cast(u32, Slot.CallExpr.Arguments)) : [] where tree.kindOf(argument) == .StringLiteral
    {
        let reason = tree.node(argument).token
        appendAscii(ref text, file.slice(unit.tokens.items[reason].start, unit.tokens.lengthOf(reason)))
    }

    text.append("\n")
    writer.write(text)
}
