#global internal
#global namespace Semantic

using Core

// Storage that no signature shows, such as the list that an object keeps for itself.
//
// Nobody outside the functions that name its field has a view of it, so that a function that ends a part of it owes no clause. In exchange, once
// one does so without saying it, a function that has such a view loses it at each call that can come back to the module, unless the callee says
// `never writes`.
//
// Nothing is believed: each function is first judged as if no signature showed the storage of any such field, and as if nothing ended it
// silently. What the functions let out and what they do not say is then known, and the sources that relied on the contrary are judged again.

// Tells that a function ends what a field owns without saying it, because a field around it hides it.
struct SilentEnd
{
    place: SelfPlace
    hider: SelfPlace
}

// Refers to a declaration whose code another module can write.
private struct NamedCode
{
    unit:    u32
    node:    NodeId
    isMixin: bool     // Its names can be the ones of the caller
}

// Holds what the functions of the module tell of the fields that hide storage.
struct HiddenViews
{
    private
    {
        shown:    MarkTable                  // Those that a function shows, by type and place
        silent:   MarkTable                  // What a function ends without saying it: a place with a field that hides it, or this field alone
        places:   HashTable!{u64, Array!{SelfPlace}}     // By field that hides them: these places
        hiders:   HashTable!{u64, Array!{SelfPlace}}     // By place: the fields that hide it
        all:      Array!{SelfPlace}                      // All these fields
        named:    HashTable!{NameId, bool}     // Names that the code of a generic, a macro or a mixin of the module has, which runs elsewhere
        outer:    MarkTable                  // Names that the generics of the other modules have, which run with the types of this one
        plain:    MarkTable                  // Structs with a method in a source that is not strict
        hasPlain: bool                       // The module has such a source
        hooks:    HashTable!{TypeId, Array!{u32}}     // By struct: its functions that a call of another module can run by itself
    }
}

impl HiddenViews
{
    // Reads what the declarations tell.
    mtd read(program: *Program)
        where ends me
    {
        .shown.clear()
        .silent.clear()
        .places.clear()
        .hiders.clear()
        .all.clear()
        .named.clear()
        .outer.clear()
        .plain.clear()
        .hooks.clear()
        .hasPlain = false

        .readOuterNames(program)

        // A source that a condition leaves out has no declaration, and names nothing.
        for ref symbol in program.symbols where symbol.node != 0 and isPlain(ref program.units[symbol.unit])
        {
            .hasPlain = true
            break
        }

        for ref info, i in program.functions
        {
            .hasPlain = .hasPlain or info.node != 0 and isPlain(ref program.units[info.unit])
            if not info.isMethod or info.receiver == Native.Invalid
            {
                continue
            }

            let type = program.types.plainOf(info.receiver)
            if program.units[info.unit].isOfModule() and not program.units[info.unit].isStrict
            {
                .plain.set(type, 1)
            }

            // A generic of another module can only name what is public.
            let symbol  = ref program.symbols[info.symbol]
            let isNamed = symbol.isPublic and .outer.contains(symbol.name)
            if info.symbol != 0 and (isNamed or isHook(program.names.get(symbol.name)))
            {
                .hooks.findOrAdd(type).value.add(cast(u32, i))
            }
        }

        // Those of an `impl Interface for Struct` too, whatever their names are.
        var blocks: MarkTable
        for ref item in program.interfaces.items where item.symbol != 0
        {
            blocks.set(item.symbol, 1)
        }

        for ref symbol in program.symbols where symbol.node != 0 and symbol.kind == .Function and blocks.contains(symbol.parent)
        {
            .hooks.findOrAdd(program.types.plainOf(program.functions[symbol.index].receiver)).value.add(symbol.index)
        }

        .readNames(program)
    }

    // Finds the names that the code written by another module can have: the one of the public generics, macros and mixins, and of what this code
    // calls and that nothing else tells, as the other generics or a private function.
    private mtd readNames(program: *const Program)
    {
        var known: HashTable!{NameId, Array!{NamedCode}}
        var ways:  Array!{NamedCode}
        for ref symbol, i in program.symbols where symbol.node != 0 and not program.units[symbol.unit].isLazy and program.units[symbol.unit].isStrict
        {
            let isCode = symbol.kind == .Generic or symbol.kind == .Function and isExpanded(program, cast(u32, i))
            if not isCode and not (symbol.kind == .Function and symbol.isPrivate)
            {
                continue
            }

            let isMet = isCode and isPublicSymbol(program, cast(u32, i))
            let list  = isMet ? ref ways : ref known.findOrAdd(symbol.name).value
            list.add(NamedCode{symbol.unit, symbol.node, isMixin(program, symbol)})
            if symbol.kind == .Generic
            {
                for ref block in program.generics[symbol.index].impls
                {
                    list.add(NamedCode{block.unit, block.node, false})
                }
            }
        }

        var met:             MarkTable
        var nodes, children: Array!{NodeId}
        var plain, fields:   Array!{NameId}
        while not ways.isEmpty()
        {
            let code = ways.popBack()
            if not met.add(cast(u64, code.unit) << 32 | code.node, 1)
            {
                continue
            }

            nodes.add(code.node)
            plain.clear()
            fields.clear()
            readCodeNames(program, code.unit, ref nodes, ref children, ref plain, ref fields, code.isMixin)
            for name in fields
            {
                .named[name] = true
            }

            for name in plain
            {
                let found = known.tryFind(name)
                if found != null
                {
                    ways.add(found.value.toSlice())
                }
            }
        }
    }

    // Finds the names that a generic of another module has, among those that this program uses with its own types. One that it calls has an
    // instance too.
    private mtd readOuterNames(program: *const Program)
    {
        var met:             MarkTable
        var nodes, children: Array!{NodeId}
        var plain, fields:   Array!{NameId}
        for ref instance in program.instances where met.add(instance.generic, 1)
        {
            let decl    = ref program.generics[instance.generic]
            let isMixin = decl.traits.attributes.flags & .Mixin != .Zero
            if program.units[decl.unit].isOfModule()
            {
                continue
            }

            nodes.add(decl.node)
            for ref block in decl.impls where block.unit == decl.unit
            {
                nodes.add(block.node)
            }

            plain.clear()
            fields.clear()
            readCodeNames(program, decl.unit, ref nodes, ref children, ref plain, ref fields, isMixin)
            for ref block in decl.impls where block.unit != decl.unit
            {
                nodes.add(block.node)
                readCodeNames(program, block.unit, ref nodes, ref children, ref plain, ref fields, isMixin)
            }

            for name in fields
            {
                .outer.set(name, 1)
            }
        }
    }

    // Returns whether a generic of another module can name a field or a method of a type that it receives.
    mtd const isNamedOutside(name: NameId)->bool => .outer.contains(name)

    // Adds what the functions of a source show.
    mtd add(types: *const TypeTable, shown: *const Array!{SelfPlace})
        where ends .shown
    {
        for ref place in shown
        {
            .shown.set(keyOf(types, place), 1)
        }
    }

    // Adds what they end without saying it, once all that is shown is known.
    mtd addEnds(types: *const TypeTable, ends: *const Array!{SilentEnd})
        where ends .silent
        where ends .places
        where ends .hiders
        where ends .all
    {
        for ref item in ends where not .isShown(types, ref item.hider)
        {
            let hider = keyOf(types, ref item.hider)
            let both  = mixed(keyOf(types, ref item.place), hider)
            if not .silent.contains(both)
            {
                .silent.set(both, 1)
                if .silent.add(hider, 1)
                {
                    .all.add(item.hider)
                }

                .places.findOrAdd(hider).value.add(item.place)
                .hiders.findOrAdd(keyOf(types, ref item.place)).value.add(item.hider)
            }
        }
    }

    // Returns whether a function ends silently something that a field hides.
    mtd const isSilent(types: *const TypeTable, hider: *const SelfPlace)->bool => .silent.contains(keyOf(types, hider))

    // Returns whether a function ends silently what a place owns, because a field hides it.
    mtd const endsPlace(types: *const TypeTable, place, hider: *const SelfPlace)->bool =>
        .silent.contains(mixed(keyOf(types, place), keyOf(types, hider)))

    private func placesAt(table: *const HashTable!{u64, Array!{SelfPlace}}, key: u64)->[..] const SelfPlace
    {
        let found = table.tryFind(key)
        return found != null ? found.value.toSlice() : []
    }

    mtd const placesOf(types: *const TypeTable, hider: *const SelfPlace)->[..] const SelfPlace
    {
        return placesAt(ref .places, keyOf(types, hider))
    }

    mtd const hidersOf(types: *const TypeTable, place: *const SelfPlace)->[..] const SelfPlace
    {
        return placesAt(ref .hiders, keyOf(types, place))
    }

    mtd const allHiders()->[..] const SelfPlace => .all.toSlice()

    mtd const isAnySilent()->bool => not .all.isEmpty()

    mtd const isShown(types: *const TypeTable, place: *const SelfPlace)->bool => .shown.contains(keyOf(types, place))

    // Returns the functions of a struct that a call of another module can run by itself.
    mtd const hooksOf(type: TypeId)->[..] const u32
    {
        let found = .hooks.tryFind(type)
        return found != null ? found.value.toSlice() : []
    }

    // Returns whether only strict code of this module can name a field. What the functions do tells the rest.
    mtd const canHide(program: *const Program, type: TypeId, index: u32)->bool
    {
        let layout = program.types.structOf(type)
        if layout.symbol == 0
        {
            return false
        }

        let symbol = ref program.symbols[layout.symbol]
        let unit   = ref program.units[symbol.unit]
        let field  = ref program.types.fields[index]
        return not unit.isLazy and
               unit.isStrict and
               field.name != 0 and
               not field.isPublic and
               not (.hasPlain and not field.isPrivate) and
               not .plain.contains(type) and
               not (symbol.index != 0 and isPublicSymbol(program, layout.symbol)) and
               not .named.contains(field.name)
    }
}

// Reads the names that some code has, and among them those that can be the one of a field. A name with nothing before it is one only where
// `using` opens an object, or in code that takes the names of its caller: `item` is a variable in `for ref item in list`.
private func readCodeNames(program: *const Program, unit: u32, nodes, children: *Array!{NodeId}, plain, fields: *Array!{NameId}, isMixin: bool)
    where ends nodes
    where ends children
    where ends plain
    where ends fields
{
    let tree   = program.treeOf(unit)
    let first  = plain.count
    let mixin  = program.names.find("Mixin")
    var isOpen = isMixin
    while not nodes.isEmpty()
    {
        let node  = nodes.popBack()
        let kind  = tree.kindOf(node)
        var token = NoToken
        switch kind
        {
        case .Identifier:           discard addName(program, unit, tree.node(node).token, plain)
        case .AutoMemberAccessExpr: token = nameOfMember(tree, tree.child(node, Slot.AutoMemberAccessExpr.Name))
        case .MemberAccessExpr:     token = nameOfMember(tree, tree.child(node, Slot.MemberAccessExpr.Name))
        case .NamedArgument:        token = tree.node(node).token
        case .UsingDecl:            isOpen = true
        case .AssignList:
            for field in tree.listOf(node, cast(u32, Slot.AssignList.FieldNames))
            {
                discard addName(program, unit, field, fields)
            }

        case .SingleVarDecl, .MultiVarDecl:
            isOpen = isOpen or tree.node(node).flags & NodeFlag.VarUsing != 0
        default:                    discard node
        }

        // The attribute of a mixin that this code declares opens it too.
        let name = addName(program, unit, token, fields)
        isOpen = isOpen or name != 0 and name == mixin
        children.clear()
        tree.children(node, children)
        nodes.add(children.toSlice())
    }

    if isOpen
    {
        for i in first until plain.count
        {
            fields.add(plain[i])
        }
    }
}

// Adds a name, if the program knows it, and returns it: another one is the one of no field.
private func addName(program: *const Program, unit: u32, token: TokenId, names: *Array!{NameId})->NameId
    where ends names
{
    if token == NoToken
    {
        return 0
    }

    let name = program.names.find(program.tokenText(unit, token))
    if name != 0
    {
        names.add(name)
    }

    return name
}

// Returns the name after a dot, which can have generic arguments.
private func nameOfMember(tree: *const SyntaxTree, member: NodeId)->TokenId
{
    let name = tree.kindOf(member) == .GenericArgListExpr ? tree.child(member, Slot.GenericArgListExpr.What) : member
    return tree.kindOf(name) == .Identifier ? tree.node(name).token : NoToken
}

// Tells whether a source of the module is not strict.
private func isPlain(unit: *const SourceUnit)->bool => unit.isOfModule() and not unit.isHost and not unit.isStrict

// Tells whether a name is the one of an operator, which a call to a collection or to an algorithm can run by itself.
private func isHook(name: string)->bool => name.count > 2 and Utf8.startsWith(name, "op") and Latin1.isUpper(name[2])

private func isMixin(program: *const Program, symbol: *const Symbol)->bool
{
    let attributes = symbol.kind == .Generic ? program.generics[symbol.index].traits.attributes : program.functions[symbol.index].attributes
    return attributes.flags & .Mixin != .Zero
}

// Tells whether another module can write the code of a function: a macro, a mixin or a generic.
private func isExpanded(program: *const Program, id: SymbolId)->bool
{
    const Expanded = AttributeFlags.Macro | .Mixin
    let symbol = ref program.symbols[id]
    return program.functions[symbol.index].attributes.flags & Expanded != .Zero or
           program.treeOf(symbol.unit).kindOf(symbol.node) == .FunctionDecl and
           program.treeOf(symbol.unit).child(symbol.node, Slot.FunctionDecl.GenericParams) != 0
}

// Returns whether a node is in the declaration of a generic, a macro or a mixin, whose code only exists where something asks for it.
private func isInPattern(program: *const Program, unit: u32, node: NodeId)->bool
{
    for ref decl in program.generics
    {
        if decl.unit == unit and node > decl.before and node <= decl.node
        {
            return true
        }

        for ref block in decl.impls where block.unit == unit and node > block.before and node <= block.node
        {
            return true
        }
    }

    for ref info in program.functions where info.unit == unit and
                                            info.attributes.flags & (AttributeFlags.Macro | .Mixin) != .Zero and
                                            node > info.before and
                                            node <= info.node
    {
        return true
    }

    return false
}

// Refers to a part of a region that a search still has to follow.
struct HiddenWay
{
    region: u32
    first:  u64
    size:   u64
}

// Tells whether a type has a field that can hide something.
enum HiddenInside: u8
{
    Unknown
    Has
    Lacks
}

// Holds an error about a clause that is owed when each of some fields is shown.
struct SilentFinding
{
    finding:    StrictFinding
    firstHider: u32     // In the list of these fields
    hiderCount: u32
}

// Adds a field to a list, once.
func addHidden(types: *const TypeTable, list: *Array!{SelfPlace}, known: *MarkTable, place: *const SelfPlace)
    where ends list
{
    let key = keyOf(types, place)
    if not known.contains(key)
    {
        known.set(key, 1)
        list.add(deref place)
    }
}

private func shownKey(region, owner: u32)->u64 => cast(u64, region) << 32 | owner

impl MemoryChecker
{
    // Returns the field that hides what a part of an object owns, or no type. The whole part has to be in this field.
    private mtd hiddenIn(type: TypeId, offset: u64, size = 1_u64)->SelfPlace
    {
        let types = ref .program!.types
        var step  = SelfPlace{types.plainOf(type), offset}
        if offset == AnyOffset or not .startStruct(ref step)
        {
            return {}
        }

        for
        {
            let index = fieldAt(types, ref step)
            if index == NoValue
            {
                return {}
            }

            let field = ref types.fields[index]
            let place = SelfPlace{step.type, field.offset}
            let width = types.sizeOf(field.type)
            if size > width or step.offset - field.offset > width - size
            {
                return {}
            }

            if .signatures!.hidden.canHide(.program, step.type, index) and not .signatures.hidden.isShown(types, ref place)
            {
                if .isInferred() or .program.checksClauses
                {
                    addHidden(types, ref .hiddenRelied, ref .hiddenKnown, ref place)
                }

                return place
            }

            if not enterField(types, ref step)
            {
                return {}
            }
        }

        return {}
    }

    // Goes to the struct that has an offset of a type. Returns false when there is none.
    private mtd startStruct(step: *SelfPlace)->bool
    {
        let types = ref .program!.types
        while types.kindOf(step.type) == .Array
        {
            step.type = types.plainOf(types.get(step.type).element)
            let size = types.sizeOf(step.type)
            step.offset = size == 0 ? 0_u64 : step.offset % size
        }

        return types.kindOf(step.type) == .Struct or types.kindOf(step.type) == .Record
    }

    // Returns whether nobody else can have a view of what a part of a region owns: each way to it goes through a hidden field.
    //
    // A way is met once, and one that comes back to itself says nothing, so that the work follows the number of links.
    private mtd isUnseen(start: u32, first, size: u64)->bool
    {
        var isFound: bool
        .hiddenWays.clear()
        .hiddenVisits.start(.graph.links.count)
        .hiddenWays.add(HiddenWay{start, first, size})
        var next: u64
        while next < .hiddenWays.count
        {
            let way  = .hiddenWays[next]
            let item = ref .graph.regions[way.region]
            next += 1
            if item.isVaried or item.type == Native.Invalid or .graph.isOver()
            {
                return false
            }

            if .hiddenIn(item.type, way.first, way.size).type != Native.Invalid
            {
                isFound = true
                continue
            }

            if item.flags != .Zero or
               item.isMixed or
               item.isLost or
               item.isLoose or
               item.isOutline or
               item.firstAlias != NoValue
            {
                return false
            }

            var isInside: bool
            var at = item.firstLink
            while at != NoValue
            {
                let link = .graph.links[at]
                .graph.steps += 1
                if link.kind == .Same
                {
                    return false
                }

                if link.kind == .Inside
                {
                    isInside = true
                    if .hiddenVisits.add(at)
                    {
                        .hiddenWays.add(HiddenWay{.graph.find(link.region), link.first, link.size})
                    }
                }

                at = link.next
            }

            if not isInside
            {
                return false
            }
        }

        return isFound
    }

    // Returns whether no function was judged yet with what the module shows and ends.
    private mtd const isFirstTime()->bool => not .signatures!.hidden.isAnySilent() and not .program!.checksClauses

    // Returns whether the function is one of another module, which told what it ends without a clause when it was checked. Only that module
    // knows the storage that it hides. An instance and an expansion are of the module that asked for them: their own module has none of them.
    private mtd isToldByOwner()->bool
    {
        let program = unwrap .program
        let info    = unwrap .info
        return program.units[info.unit].isLazy and
               instanceOf(program, info.container) == 0 and
               (not info.isLambda or not isInPattern(program, info.unit, info.node))
    }

    // Puts apart the last error, about a clause that is owed only when some function shows the storage. The fields that can hide this storage are
    // the last ones that were found.
    private mtd keepSilent(isSilent: bool, known: u64)
    {
        let findings = unwrap .findings
        if not isSilent or known == findings.count
        {
            return
        }

        .silentFindings.add(SilentFinding{findings.popBack(), cast(u32, .silentHiders.count), cast(u32, .endHiders.count)})
        .silentHiders.add(.endHiders.toSlice())
    }

    // Notes the fields that an event ends without a clause, when nobody else can have a view of them.
    private mtd endSilently(event: *const MemoryEvent)->bool
    {
        let isClass = event.kind == .Class
        let place   = ref event.place
        let region  = isClass ? NoValue : .graph.find(place.region)
        let type    = isClass ? place.type : .graph.regions[region].type
        if isClass
        {
            let hider = event.isStorage ? SelfPlace{} : .hiddenIn(type, place.first, place.size)
            if hider.type == Native.Invalid
            {
                return false
            }

        }
        else if not .isUnseen(region, place.first, place.size)
        {
            return false
        }

        // Each field around it counts: another one hides it when a signature shows the first.
        .endHiders.clear()
        .hidersMet.clear()
        .addPart(type, place.first, 1)
        discard isClass or .climbHiders(region)
        if not .isFirstTime() and not .program!.checksClauses
        {
            // The first judgment told what the module ends.
            return true
        }

        var hiders: u64
        for ref hider in .endHiders
        {
            hiders = mixed(hiders, keyOf(ref .program!.types, hider))
        }

        .addEnded(type, place.first, place.size, hiders)
        var at = event.isStorage and not isClass ? .graph.regions[region].firstLink : NoValue
        while at != NoValue
        {
            let link = .graph.links[at]
            at = link.next
            if link.kind == .Inside
            {
                .addEnded(.graph.regions[.graph.find(link.region)].type, link.first, link.size, hiders)
            }
        }

        return true
    }

    // Notes each field that a part of an object goes through or has. The number is the one of the fields that hide it: a type that many fields
    // have is read once for them.
    private mtd addEnded(type: TypeId, first, size, hiders: u64)
    {
        let types = ref .program!.types
        var step  = SelfPlace{types.plainOf(type), first == AnyOffset ? 0_u64 : first}
        let isAll = first == AnyOffset or size == WholeSize or types.kindOf(step.type) == .Array
        if not .startStruct(ref step) or isAll and not .silentKnown.add(mixed(mixed(hiders, step.type), WholeSize), 1)
        {
            return
        }

        let layout = types.structOf(step.type)
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let field = ref types.fields[i]
            let width = types.sizeOf(field.type)
            if not isAll and not meets(field.offset, width, step.offset, size)
            {
                continue
            }

            let place = SelfPlace{step.type, field.offset}
            for ref hider in .endHiders
            {
                let key = mixed(keyOf(types, ref place), keyOf(types, hider))
                if not .silentKnown.contains(key)
                {
                    .silentKnown.set(key, 1)
                    .hiddenSilent.add({place, deref hider})
                }
            }

            let start = isAll or step.offset < field.offset ? 0_u64 : step.offset - field.offset
            .addEnded(field.type, start, isAll ? WholeSize : size, hiders)
        }
    }

    // Adds the fields around a part of a type that can hide what is there. For a part that is not in one field, this is each one that it meets.
    private mtd addHiders(type: TypeId, offset, size: u64)
    {
        let types = ref .program!.types
        var step  = SelfPlace{types.plainOf(type), offset == AnyOffset ? 0_u64 : offset}
        let whole = offset == AnyOffset or types.kindOf(step.type) == .Array and size > 1 ? WholeSize : size
        if .startStruct(ref step)
        {
            .addHidersIn(step.type, whole == WholeSize ? 0_u64 : step.offset, whole)
        }
    }

    private mtd addHidersIn(type: TypeId, offset, size: u64)
    {
        let types  = ref .program!.types
        let layout = types.structOf(type)
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let field = ref types.fields[i]
            .graph.steps += 1
            if not meets(field.offset, types.sizeOf(field.type), offset, size)
            {
                continue
            }

            .addHider(type, i)
            var inner = SelfPlace{types.plainOf(field.type), offset > field.offset ? offset - field.offset : 0_u64}
            let whole = types.kindOf(inner.type) == .Array and size > 1 ? WholeSize : size
            if .startStruct(ref inner)
            {
                .addHidersIn(inner.type, whole == WholeSize ? 0_u64 : inner.offset, whole)
            }
        }
    }

    // Does the same for a part of a region, which can stand for objects of several types. Each field comes once in all.
    private mtd addHidersOf(region: u32, offset, size: u64)->bool
    {
        let item = ref .graph.regions[region]
        if not item.isVaried
        {
            .addPart(item.type, offset, size)
            return true
        }

        var at = item.firstType
        while at != NoValue
        {
            let known = .graph.regionTypes[at]
            .addPart(known.type, offset, size)
            at = known.next
        }

        return item.firstType != NoValue
    }

    private mtd addPart(type: TypeId, offset, size: u64)
    {
        let part = .hidersOfPart(type, offset, size)
        if part & Swag.U32.Max == 0 or not .hidersMet.add(mixed(part, 1), 1)
        {
            return
        }

        for ref hider in rangeOf(ref .partHiders, cast(u32, part >> 32), cast(u32, part & Swag.U32.Max))
        {
            if .hidersMet.add(keyOf(ref .program!.types, hider), 1)
            {
                .endHiders.add(hider)
            }
        }
    }

    private mtd addHider(type: TypeId, index: u32)
    {
        let place = SelfPlace{type, .program!.types.fields[index].offset}
        if .signatures!.hidden.canHide(.program, type, index) and not .hiders.contains(place)
        {
            .hiders.add(place)
        }
    }

    // Adds the fields that can hide a whole region, from the objects that it is inside. Returns false when the graph lost some of them,
    // which it does for the types of a region that stands for too many objects.
    //
    // What comes from elsewhere is no such region, whatever its place is: a parameter, what an address of an object shows, or the result of a
    // function that says what it does. Nobody gives a view of hidden storage, or this storage would be shown.
    private mtd climbHiders(start: u32)->bool
    {
        var isKnown = true
        .hiddenWays.clear()
        .hiddenVisits.start(.graph.regions.count)
        .hiddenWays.add(HiddenWay{start, 0, WholeSize})
        discard .hiddenVisits.add(start)
        var next: u64
        while next < .hiddenWays.count
        {
            if .graph.isOver()
            {
                return false
            }

            var at = .graph.regions[.hiddenWays[next].region].firstLink
            next += 1
            while at != NoValue
            {
                let link   = .graph.links[at]
                let holder = .graph.find(link.region)
                at = link.next
                .graph.steps += 1
                if link.kind == .Same and .hiddenVisits.add(holder)
                {
                    .hiddenWays.add(HiddenWay{holder, 0, WholeSize})
                }
                else if link.kind == .Inside
                {
                    isKnown = .addHidersOf(holder, link.first, link.size) and isKnown
                    if .hiddenVisits.add(holder)
                    {
                        .hiddenWays.add(HiddenWay{holder, 0, WholeSize})
                    }
                }
            }
        }

        return isKnown
    }

    // ------------------------------------------------------------------------------------------------
    // The calls that can come back to the module

    // Returns whether what a call receives, or a variable of the program, leads to one of the objects that hide a place.
    private mtd canFindAny(at: u32, held: *const HeldPlace)->bool
    {
        let callee  = .callees[at]
        if callee == NoValue or .isEnd[at]
        {
            return true
        }

        // One that it cannot reach from its arguments can still be in a variable of the program, unless it is one of the function.
        let isApart = not .isAllFound and not .foundBy.contains(held.place.region) and (.isOwnFound or .reachAtCall(held.place.region, at) == OnlyLocal)
        if isApart and .reachAtCall(held.place.region, at) == OnlyLocal
        {
            return false
        }

        let enders = .near.ends[held.owners - 1]
        for owner in rangeOf(ref .near.owners, enders.first, enders.count)
        {
            if isApart
            {
                if .canGlobalsGive(owner)
                {
                    return true
                }

                continue
            }

            // The answer is the same for each view of what such an object hides.
            var found = .ownersFound.find(cast(u64, owner))
            if found == Swag.U64.Max
            {
                found = .canFindOwner(callee, owner) ? 1_u64 : 0
                .ownersFound.set(cast(u64, owner), found)
            }

            if found == 1
            {
                return true
            }
        }

        return false
    }

    private mtd canFindOwner(callee: u32, owner: TypeId)->bool
    {
        let program = unwrap .program
        let info    = ref program.functions[callee]
        if .canGlobalsGive(owner)
        {
            return true
        }

        for i in info.paramCount
        {
            let type = program.params[info.firstParam + i].type
            if .hasCode(type) or .canFind(type, owner)
            {
                return true
            }
        }

        return false
    }

    private mtd canGlobalsGive(goal: TypeId)->bool
    {
        let known = .globalsGive.find(goal)
        if known != Swag.U64.Max
        {
            return known == 1
        }

        var result: bool
        for type in .signatures!.structs.globals where not result
        {
            result = .canGive(type, goal)
        }

        .globalsGive.set(goal, result ? 1_u64 : 0)
        return result
    }

    // Returns whether a parameter leads to an object of type `goal`, other than one that its type protects from any change.
    private mtd canFind(type, goal: TypeId)->bool
    {
        let key   = cast(u64, type) << 32 | goal
        let known = .typesGive.find(key)
        if known != Swag.U64.Max
        {
            return known == 1
        }

        let result = .readFind(type, goal)
        .typesGive.set(key, result ? 1_u64 : 0)
        return result
    }

    private mtd readFind(type, goal: TypeId)->bool
    {
        let types  = ref .program!.types
        let record = types.get(types.plainOf(type))
        if record.kind != .Pointer or not (types.get(type).flags & .Const) or not .isGuarded(goal)
        {
            return .canGive(type, goal)
        }

        // The object that a constant address shows does not change: only the addresses that it has lead to another one.
        var words: Array!{AddressWord}
        .listWords(types.plainOf(record.element), 0, ref words)
        for ref word in words where word.use != .None and (word.target == Native.Invalid or .canGive(word.target, goal))
        {
            return true
        }

        return false
    }

    // Returns whether a constant object of a type keeps all that it owns as it is. A pointer that a function can read there leads to
    // something that it can change; one that only the functions of a collection name does not.
    private mtd isGuarded(goal: TypeId)->bool
    {
        let types = ref .program!.types
        .startTypes(goal)
        var next: u64
        while next < .typeWays.count
        {
            let item   = .typeWays[next]
            let record = deref types.get(item)
            next += 1
            switch record.kind
            {
            case .Array:
                .addType(record.element)

            case .Pointer, .BlockPointer:
                if not staysAlways(types, item, .signatures!.structs.allocator)
                {
                    return false
                }

            case .Struct, .Record:
                let layout = types.structOf(item)
                let isOwn  = layout.symbol == 0 or .program.units[.program.symbols[layout.symbol].unit].isOfModule()
                for i in layout.firstField until layout.firstField + layout.fieldCount
                {
                    let field = ref types.fields[i]
                    let inner = deref types.get(types.plainOf(field.type))
                    let use   = .signatures!.structs.useOf(i)
                    .graph.steps += 1
                    if inner.kind == .Pointer or inner.kind == .BlockPointer
                    {
                        if use == .View or use == .None
                        {
                            continue
                        }

                        if isOwn and (item == types.plainOf(goal) or not field.isPrivate)
                        {
                            return false
                        }

                        .addType(inner.element)
                    }
                    else if TypeTable.isAggregate(inner.kind)
                    {
                        .addType(field.type)
                    }
                }

            default:
                break
            }
        }

        return true
    }

    // Returns whether a call can run a function of the module that ends hidden storage, and that no clause tells.
    private mtd runsModule(at: u32, inst: *const IrInst)->bool
    {
        let program = unwrap .program
        let args    = rangeOf(ref .code!.arguments, inst.b, inst.imm)
        let callee  = .callees[at]
        if .isEnd[at]
        {
            let type = callee != NoValue ? program.functions[callee].receiver : args.count != 0 and .isAddress(args[0]) ? .graph.regions[.graph.find(.regionOf[args[0]])].type : 0_u32
            return .runsHook(type, true)
        }

        if callee == NoValue
        {
            return inst.op == .CallIndirect and (args.count == 0 or not .areQuiet(args[args.count - 1], 8))
        }

        let info      = ref program.functions[callee]
        let signature = .signatures!.of(callee)
        if signature.isRuntime or info.kind == .View or signature.never & .Writes
        {
            return false
        }

        let isBody = info.kind != .Host and info.kind != .Foreign
        if isBody and signature.isInferred and signature.isFound and (info.unit == .info!.unit or program.checksClauses)
        {
            return signature.runsModule
        }

        if isBody and program.units[info.unit].isOfModule()
        {
            return true
        }

        // Another module does not know this one: it only runs what it receives.
        var place = returnsInMemory(program, info.returnType) ? 1_u64 : 0
        for i in info.paramCount
        {
            let type = program.params[info.firstParam + i].type
            if place < args.count and .isAddress(args[place]) and .hasCode(type) and not .areQuiet(args[place], 0)
            {
                return true
            }

            if .runsHook(type, false)
            {
                return true
            }

            place += TypeTable.isPair(program.types.storageKind(type)) ? 2_u64 : 1
        }

        return false
    }

    // Returns whether the closures that an address leads to are known, and none of them runs such a function.
    private mtd areQuiet(value: IrValue, shift: u64)->bool
    {
        if not .isAddress(value)
        {
            return false
        }

        let first = .shiftOf[value] == AnyOffset ? AnyOffset : .shiftOf[value] - #wrap shift
        let found = .closuresOf(.regionOf[value], first, ClosureCaptureSize + 8)
        for ref closure in rangeOf(ref .codeSearch.listed, found.first, found.count)
        {
            let word   = .codeAt(closure.region, closure.first)
            let target = word != NoValue ? .graph.find(.graph.words[word].target) : NoValue
            if target == NoValue or not .graph.isKnownCode(target)
            {
                return false
            }

            for function in .functionsOf(target) where not .isQuiet(function)
            {
                return false
            }
        }

        return found.count != 0
    }

    private mtd const isQuiet(function: u32)->bool
    {
        let signature = .signatures!.of(function)
        let isRead    = signature.isInferred and signature.isFound and .program!.functions[function].unit == .info!.unit
        return signature.never & .Writes != .Zero or isRead and not signature.runsModule
    }

    // Returns whether the end, a copy or a comparison of what a type has can run such a function.
    private mtd runsHook(type: TypeId, isEnd: bool)->bool
    {
        // The functions are the same each time. What is known of those of this source is not.
        let key   = cast(u64, type) << 1 | cast(u64, isEnd)
        var known = .hooksOfType.find(key)
        if known == Swag.U64.Max
        {
            let first = .hooksFound.count
            .readHooks(type, isEnd)
            known = (first << 32) | (.hooksFound.count - first)
            .hooksOfType.set(key, known)
        }

        for i in known & Swag.U32.Max where not .isQuiet(.hooksFound[(known >> 32) + i])
        {
            return true
        }

        return false
    }

    private mtd readHooks(type: TypeId, isEnd: bool)
    {
        let types = ref .program!.types
        .startTypes(type)
        var next: u64
        while next < .typeWays.count
        {
            let item = .typeWays[next]
            next += 1
            if item == Native.Invalid or staysAlways(types, item, .signatures!.structs.allocator)
            {
                continue
            }

            let record = deref types.get(item)
            switch record.kind
            {
            case .Array, .Pointer, .BlockPointer, .Slice, .Variadic:
                .addType(record.element)

            case .Struct, .Record:
                for function in .signatures!.hidden.hooksOf(item) where .program.units[.program.functions[function].unit].isOfModule()
                {
                    // The end of an object runs nothing else.
                    let info = ref .program.functions[function]
                    if not isEnd or info.symbol != 0 and .program.names.get(.program.symbols[info.symbol].name) == "opDrop"
                    {
                        .hooksFound.add(function)
                    }
                }

                let layout = types.structOf(item)
                .graph.steps += layout.fieldCount
                for i in layout.firstField until layout.firstField + layout.fieldCount
                {
                    // A generic can only follow a view by the name of its field.
                    let field = ref types.fields[i]
                    if .signatures.structs.useOf(i) != .View or not isEnd and .signatures.hidden.isNamedOutside(field.name)
                    {
                        .addType(field.type)
                    }
                }

            default:
                break
            }
        }
    }

    // Returns whether a value of a type can lead to code that its caller chose.
    mtd hasCode(type: TypeId)->bool
    {
        let known = .codeOfType.find(type)
        if known != Swag.U64.Max
        {
            return known == 1
        }

        let result = .readCode(type)
        .codeOfType.set(type, result ? 1_u64 : 0)
        return result
    }

    private mtd readCode(type: TypeId)->bool
    {
        let types = ref .program!.types
        .startTypes(type)
        var next: u64
        while next < .typeWays.count
        {
            let item = .typeWays[next]
            next += 1
            if item == Native.Invalid
            {
                continue
            }

            let record = deref types.get(item)
            if staysAlways(types, item, .signatures!.structs.allocator)
            {
                if record.kind == .Function
                {
                    return true
                }

                continue
            }

            switch record.kind
            {
            case .Function, .Closure, .Interface, .Any:
                return true

            case .Array, .Pointer, .BlockPointer, .Slice, .Variadic:
                .addType(record.element)

            case .Struct, .Record:
                let layout = types.structOf(item)
                .graph.steps += layout.fieldCount
                for i in layout.firstField until layout.firstField + layout.fieldCount
                {
                    .addType(types.fields[i].type)
                }

            default:
                break
            }
        }

        return false
    }

    // Starts a search of the types that a type leads to. Each one is met once.
    private mtd startTypes(type: TypeId)
    {
        .typeWays.clear()
        .typeVisits.start(.program!.types.records.count)
        .addType(type)
    }

    private mtd addType(type: TypeId)
    {
        let item = .program!.types.plainOf(type)
        if .typeVisits.add(cast(u32, item))
        {
            .typeWays.add(item)
        }
    }

    // ------------------------------------------------------------------------------------------------
    // What the function lets out

    // Notes the hidden storage that a call which can come back to the module receives a view of: the callee would not know that it ends.
    //
    // The end of what a lock guards needs this lock, which the function has during the call and which no thread takes twice. Only a callee that asks
    // for a lock, or that runs code of its caller, can do it.
    private mtd readShownByCalls()
    {
        // What runs at the end of a value receives it, but nobody has a view of it after this.
        for at in .moduleCalls where not .graph.isOver() and not .isEnd[at]
        {
            let inst   = ref .code!.code[at]
            let args   = rangeOf(ref .code.arguments, inst.b, inst.imm)
            let callee = .callees[at]
            let info   = callee != NoValue ? .program!.functions.opIndexPtr(callee) : null
            var place  = info and returnsInMemory(unwrap .program, info.returnType) ? 1_u64 : 0
            .keepsLocks = info and not .canUseLock(info)
            for i in info ? info.paramCount : cast(u32, args.count) where place < args.count
            {
                let given = info ? .program!.params[info.firstParam + i].type : .typeOf[args[place]]
                if .isAddress(args[place])
                {
                    .showFrom(.regionOf[args[place]], .shiftOf[args[place]], .types.targetOf(given))
                }

                place += info and TypeTable.isPair(.program!.types.storageKind(given)) ? 2_u64 : 1
            }
        }

        .keepsLocks = false
    }

    // Returns whether a function asks for a lock, or receives code, which its caller can have made with a lock.
    private mtd canUseLock(info: *const FunctionInfo)->bool
    {
        for ref clause in .program!.clauses.toSlice()[info.firstClause until info.firstClause + info.clauseCount] where clause.kind == .Holds
        {
            return true
        }

        for i in info.paramCount where .hasCode(.program.params[info.firstParam + i].type)
        {
            return true
        }

        return false
    }

    // Returns the key of a search, which is another one when guarded storage stays hidden.
    private mtd const shownKeyOf(key: u64)->u64 => .keepsLocks ? mixed(key, 1) : key

    // Notes the hidden storage that a view of a store shows, once it leaves the function.
    private mtd showStored(store: *const MemoryStore, goal: *const MemoryRoot)
    {
        let source = .graph.find(store.source)
        let isResult = goal.flags == .Result and goal.index == 0
        if isResult and .signatures!.of(.index).isInferred and not (.program!.checksClauses and isCalledOutside(.program, unwrap .info))
        {
            // The callers in the source know the place, unless the function does not.
            let item = ref .graph.regions[source]
            if store.first != AnyOffset and not item.isLoose and not item.isMixed and not item.isLost and not item.isOutline
            {
                return
            }
        }

        let into = .graph.regions[.graph.find(store.target.region)].type
        .showFrom(source, store.first, isResult ? .types.targetOf(.info!.returnType) : .targetIn(into, store.target.first))
    }

    // Returns what an address in an object shows, by its type. A struct with this address alone has the same size, so the place tells nothing.
    private mtd targetIn(type: TypeId, offset: u64)->TypeId =>
        type != Native.Invalid and offset != AnyOffset ? .types.wordAt(type, offset).target : cast(TypeId, Native.Invalid)

    // Returns the number of a place that a function of the module receives.
    private mtd toldOf(place: *const MemoryPlace)->u32
    {
        let key   = mixed(mixed(cast(u64, .graph.find(place.region)) << 32 | cast(u64, place.type), place.first), place.size)
        let known = .toldAt.find(key)
        if known != Swag.U64.Max
        {
            return cast(u32, known)
        }

        .tolds.add(deref place)
        .toldAt.set(key, .tolds.count)
        return cast(u32, .tolds.count)
    }

    // Notes the hidden storage that has a region, and the one that the views of a variable of the function lead to.
    private mtd showFrom(start: u32, first: u64, type: TypeId)
    {
        if .signatures!.hidden.isAnySilent()
        {
            // The first time that the function was judged told all of it.
            return
        }

        .showPlace(.graph.find(start), first, type)
        if not .shownFrom.add(.shownKeyOf(shownKey(.graph.find(start), NoValue)), 1)
        {
            return
        }

        var list:   Array!{u32}
        var owners: Array!{u32}     // Object that owns each one, or `NoValue`
        list.add(.graph.find(start))
        owners.add(NoValue)
        var k = 0_u64
        while k < list.count and not .graph.isOver()
        {
            let region = list[k]
            let owner  = owners[k]
            let item   = deref ref .graph.regions[region]
            k += 1
            .graph.steps += 1
            .showAround(region, owner, ref list, ref owners)

            // Nobody else has seen yet what a variable has, nor what is in new storage.
            let isOwn = item.flags == .Local or item.flags == .Zero and not .graph.hasPlace(region)
            var at    = isOwn or owner != NoValue ? item.firstWord : NoValue
            while at != NoValue
            {
                let word = .graph.words[at]
                let next = .graph.find(word.target)
                at = word.next
                let from = word.use == .Owned ? region : NoValue
                if word.use != .None and .shownFrom.add(.shownKeyOf(shownKey(next, from)), 1)
                {
                    // What an object owns goes with it: only a view of something else shows where this is.
                    if word.use != .Owned
                    {
                        .showPlace(next, word.shift, .targetIn(item.type, word.offset))
                    }

                    list.add(next)
                    owners.add(from)
                }
            }
        }
    }

    // Notes each hidden field on the ways to a region, without the one from the object that owns it when this goes with it.
    //
    // For a view that a function of the module made, only the place that it received counts: this function shows what else is hidden.
    private mtd showAround(region, owner: u32, list, owners: *Array!{u32})
        where ends list
        where ends owners
    {
        // A walk for a view of the same type noted all that is around a region that it met.
        let goal = .graph.regions[region].type
        let key  = .shownKeyOf(cast(u64, goal) << 32 | owner)
        var walk = .shownAround.find(key)
        if walk == Swag.U64.Max
        {
            walk = .aroundSeen.count
            .shownAround.set(key, walk)
            .aroundSeen.resize(walk + (.graph.regions.count + 63) / 64)
        }

        .queue.clear()
        if .seesFirst(walk, region)
        {
            .queue.add(region)
        }

        while not .queue.isEmpty()
        {
            var at = .graph.regions[.queue.popBack()].firstLink
            while at != NoValue
            {
                let link = .graph.links[at]
                let next = .graph.find(link.region)
                at = link.next
                .graph.steps += 1
                if link.kind != .Inside and link.kind != .Same or next == owner
                {
                    continue
                }

                if link.told
                {
                    let place = .tolds[link.told - 1]
                    let given = .graph.find(place.region)
                    .showPlace(given, place.first, place.type)
                    if .shownFrom.add(.shownKeyOf(shownKey(given, NoValue)), 1)
                    {
                        list.add(given)
                        owners.add(NoValue)
                    }

                    continue
                }

                if link.kind == .Inside and .hidesInside(next)
                {
                    .showFields(.graph.regions[next].type, link.first, link.size, goal, false)
                }

                if .seesFirst(walk, next)
                {
                    .queue.add(next)
                }
            }
        }
    }

    // Notes the hidden field that an address of an object shows, when it does not show the whole object.
    // Returns whether a walk meets a region for the first time.
    private mtd seesFirst(walk: u64, region: u32)->bool
    {
        let word = ref .aroundSeen[walk + region / 64]
        let bit  = 1_u64 << (region % 64)
        if deref word & bit != 0
        {
            return false
        }

        deref word |= bit
        return true
    }

    // Returns whether the type of a region has a field that can hide something.
    private mtd hidesInside(region: u32)->bool
    {
        if region >= .regionHides.count
        {
            .regionHides.resize(.graph.regions.count)
        }

        if .regionHides[region] == .Unknown
        {
            .regionHides[region] = .hasHidden(.graph.regions[region].type) ? .Has : .Lacks
        }

        return .regionHides[region] == .Has
    }

    private mtd showPlace(region: u32, first: u64, type: TypeId)
    {
        if .hidesInside(region) and not .graph.isFixed(region)
        {
            .showFields(.graph.regions[region].type, first, 1, type, true)
        }
    }

    // Notes the hidden fields around a part of an object, down to the value of type `goal` that is seen: `isPlace` tells that it is there, and
    // not behind what the part owns.
    private mtd showFields(type: TypeId, first, size: u64, goal: TypeId, isPlace: bool)
    {
        if .isShownWhole(.hidersOfPart(type, first, size)) or not .fieldsShown.add(.shownKeyOf(mixed(mixed(mixed(cast(u64, type) << 32 | goal, first), size), cast(u64, isPlace))), 1)
        {
            return
        }

        let types = ref .program!.types
        var step  = SelfPlace{types.plainOf(type), first == AnyOffset ? 0_u64 : first}
        let whole = first == AnyOffset ? WholeSize : size

        // A value never has another one of its type inside, so that an address of this type shows the whole object.
        if not .startStruct(ref step) or
           goal != Native.Invalid and
           types.plainOf(goal) == step.type and
           (isPlace or not .types.ownsInside(goal, goal))
        {
            return
        }

        let layout = types.structOf(step.type)
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            // Among several fields, only those that can have such a value.
            let field = ref types.fields[i]
            let width = types.sizeOf(field.type)
            let isOne = step.offset >= field.offset and whole <= width and step.offset - field.offset <= width - whole
            if meets(field.offset, width, step.offset, whole) and (isOne or goal == Native.Invalid or .hasInside(field.type, goal))
            {
                .showField(step.type, i)
                if not .hasHidden(field.type)
                {
                    continue
                }

                .showFields(field.type, step.offset > field.offset ? step.offset - field.offset : 0_u64, whole, goal, isPlace)
            }
        }
    }

    // Returns whether a type has a field that can hide something. The answer is the same for all the functions.
    private mtd hasHidden(type: TypeId)->bool
    {
        let types = ref .program!.types
        let item  = types.plainOf(type)
        if item >= .hiddenInside.count
        {
            .hiddenInside.resize(item + 1)
        }

        if .hiddenInside[item] == .Unknown
        {
            .hiddenInside[item] = .readHidden(item) ? .Has : .Lacks
        }

        return .hiddenInside[item] == .Has
    }

    private mtd readHidden(type: TypeId)->bool
    {
        let types = ref .program!.types
        var step  = SelfPlace{type, 0}
        if not .startStruct(ref step)
        {
            return false
        }

        let layout = types.structOf(step.type)
        for i in layout.firstField until layout.firstField + layout.fieldCount where .signatures!.hidden.canHide(.program, step.type, i) or .hasHidden(types.fields[i].type)
        {
            return true
        }

        return false
    }

    // Returns whether each field of a list of [[MemoryChecker.partHiders]] is already known to be shown. Shown fields stay shown, so that a list
    // is only read on from where the last question stopped.
    private mtd isShownWhole(part: u64)->bool
    {
        let count = part & Swag.U32.Max
        if count == 0
        {
            return true
        }

        let start = cast(u32, part >> 32)
        if start >= .partsShown.count
        {
            .partsShown.resize(.partHiders.count)
        }

        let at = ref .partsShown[start]
        while deref at < count and .shownKnown.contains(keyOf(ref .program!.types, ref .partHiders[start + deref at]))
        {
            deref at += 1
        }

        return deref at == count
    }

    private mtd showField(type: TypeId, index: u32)
    {
        let field     = ref .program!.types.fields[index]
        let place     = SelfPlace{type, field.offset}
        let isGuarded = .keepsLocks and .effects!.levels.guardOf(.program, field.uses) != 0
        if .signatures!.hidden.canHide(.program, type, index) and not isGuarded
        {
            addHidden(ref .program.types, ref .hiddenShown, ref .shownKnown, ref place)
        }
    }
}
