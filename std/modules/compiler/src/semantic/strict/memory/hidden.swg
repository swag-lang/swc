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

// Holds a part of an object that a function has a view of, and the types whose objects hide it: another function ends it from one of them.
struct HeldPlace
{
    place:  MemoryPlace
    owners: Array!{TypeId}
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
        ends:     Array!{SilentEnd}                      // All of them
        named:    HashTable!{NameId, bool}     // Names that the code of a generic, a macro or a mixin of the module has, which runs elsewhere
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
        .ends.clear()
        .named.clear()
        .plain.clear()
        .hooks.clear()
        .hasPlain = false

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

            if info.symbol != 0 and isHook(program.names.get(program.symbols[info.symbol].name))
            {
                .hooks.findOrAdd(type).value.add(cast(u32, i))
            }
        }

        for ref symbol, i in program.symbols where symbol.node != 0 and
                                                   symbol.kind == .Function and
                                                   not program.units[symbol.unit].isLazy and
                                                   program.units[symbol.unit].isStrict and
                                                   isExpanded(program, cast(u32, i)) and
                                                   isPublicSymbol(program, cast(u32, i))
        {
            .addNames(program, symbol)
        }

        for ref symbol, i in program.symbols where symbol.node != 0 and
                                                   symbol.kind == .Generic and
                                                   not program.units[symbol.unit].isLazy and
                                                   program.units[symbol.unit].isStrict and
                                                   isPublicSymbol(program, cast(u32, i))
        {
            .addNames(program, symbol)
        }
    }

    // Adds the names that the code of a declaration has.
    private mtd addNames(program: *Program, symbol: *const Symbol)
    {
        let tree = program.treeOf(symbol.unit)
        var nodes, children: Array!{NodeId}
        nodes.add(symbol.node)
        while not nodes.isEmpty()
        {
            let node = nodes.popBack()
            if tree.kindOf(node) == .Identifier
            {
                // A name that the program does not know is the one of no field.
                let name = program.names.find(program.tokenText(symbol.unit, tree.node(node).token))
                if name != 0
                {
                    .named[name] = true
                }
            }

            children.clear()
            tree.children(node, ref children)
            nodes.add(children.toSlice())
        }
    }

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
        where ends .ends
    {
        for ref item in ends where not .isShown(types, ref item.hider)
        {
            let hider = keyOf(types, ref item.hider)
            let both  = mixed(keyOf(types, ref item.place), hider)
            if not .silent.contains(both)
            {
                .silent.set(both, 1)
                .silent.set(hider, 1)
                .places.findOrAdd(hider).value.add(item.place)
                .hiders.findOrAdd(keyOf(types, ref item.place)).value.add(item.hider)
                .ends.add(item)
            }
        }
    }

    // Returns whether a function ends silently something that a field hides.
    mtd const isSilent(types: *const TypeTable, hider: *const SelfPlace)->bool => .silent.contains(keyOf(types, hider))

    // Returns whether a function ends silently what a place owns, because a field hides it.
    mtd const endsPlace(types: *const TypeTable, place, hider: *const SelfPlace)->bool =>
        .silent.contains(mixed(keyOf(types, place), keyOf(types, hider)))

    mtd const placesOf(types: *const TypeTable, hider: *const SelfPlace)->[..] const SelfPlace
    {
        let found = .places.tryFind(keyOf(types, hider))
        return found != null ? found.value.toSlice() : []
    }

    mtd const hidersOf(types: *const TypeTable, place: *const SelfPlace)->[..] const SelfPlace
    {
        let found = .hiders.tryFind(keyOf(types, place))
        return found != null ? found.value.toSlice() : []
    }

    mtd const allEnds()->[..] const SilentEnd => .ends.toSlice()

    mtd const isAnySilent()->bool => not .ends.isEmpty()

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

// Tells whether a source of the module is not strict.
private func isPlain(unit: *const SourceUnit)->bool => unit.isOfModule() and not unit.isHost and not unit.isStrict

// Tells whether a call to a collection or to an algorithm can run a function of a type by itself.
private func isHook(name: string)->bool
{
    switch name
    {
    case "opDrop", "opPostCopy", "opPostMove", "opCmp", "opEquals", "opCast", "opSet", "opVisit", "opIndex", "opHash", "hash": return true
    default: return false
    }
}

private func isExpanded(program: *const Program, id: SymbolId)->bool
{
    const Expanded = AttributeFlags.Macro | .Mixin
    return program.functions[program.symbols[id].index].attributes.flags & Expanded != .Zero
}

private const NoType = Swag.U32.Max     // For a view of one place that is known

// Refers to a part of a region that a search still has to follow.
struct HiddenWay
{
    region: u32
    first:  u64
    size:   u64
}

// Has the fields that can hide an object, among the ones of [[MemoryChecker.hidersKept]].
struct ClimbedHiders
{
    first:   u64
    count:   u64
    isKnown: bool     // The objects around it are all known
}

// Adds a field to a list, once.
private func addPlace(types: *const TypeTable, list: *Array!{SelfPlace}, known: *MarkTable, place: *const SelfPlace)
    where ends list
{
    let key = keyOf(types, place)
    if not known.contains(key)
    {
        known.set(key, 1)
        list.add(deref place)
    }
}

// Adds a part of an object to a list, once, with the types of those that hide it.
private func addHeldPart(held: *Array!{HeldPlace}, part: *const MemoryPlace, owners: #move Array!{TypeId})
    where ends held
{
    for ref other in held where other.place.region == part.region and other.place.first == part.first and other.place.size == part.size
    {
        for owner in owners where not other.owners.contains(owner)
        {
            other.owners.add(owner)
        }

        return
    }

    held.add(HeldPlace{deref part, #move owners})
}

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

        while true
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
                addPlace(types, ref .hiddenRelied, ref .hiddenKnown, ref place)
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
        .hiders.clear()
        .addHiders(type, place.first, 1)
        discard isClass or .climbHiders(region)
        .addEnded(type, place.first, place.size)
        var at = event.isStorage and not isClass ? .graph.regions[region].firstLink : NoValue
        while at != NoValue
        {
            let link = .graph.links[at]
            at = link.next
            if link.kind == .Inside
            {
                .addEnded(.graph.regions[.graph.find(link.region)].type, link.first, link.size)
            }
        }

        return true
    }

    // Notes each field that a part of an object goes through or has.
    private mtd addEnded(type: TypeId, first, size: u64)
    {
        let types = ref .program!.types
        var step  = SelfPlace{types.plainOf(type), first == AnyOffset ? 0_u64 : first}
        let isAll = first == AnyOffset or size == WholeSize or types.kindOf(step.type) == .Array
        if not .startStruct(ref step)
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
            for ref hider in .hiders
            {
                let key = mixed(keyOf(types, ref place), keyOf(types, hider))
                if not .silentKnown.contains(key)
                {
                    .silentKnown.set(key, 1)
                    .hiddenSilent.add({place, deref hider})
                }
            }

            let start = isAll or step.offset < field.offset ? 0_u64 : step.offset - field.offset
            .addEnded(field.type, start, isAll ? WholeSize : size)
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

    // Does the same for a part of a region, which can stand for objects of several types.
    private mtd addHidersOf(region: u32, offset, size: u64)->bool
    {
        let item = ref .graph.regions[region]
        if not item.isVaried
        {
            .addHiders(item.type, offset, size)
            return true
        }

        var result = item.firstType != NoValue
        var at     = item.firstType
        while at != NoValue
        {
            let known = .graph.regionTypes[at]
            .addHiders(known.type, offset, size)
            result = result and known.type != Native.Invalid
            at     = known.next
        }

        return result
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

    // Does what [[climbHiders]] does, and keeps the answer for the views that the function has in the same object.
    private mtd climbOnce(holder: u32)->bool
    {
        let known = .hidersAt.find(holder)
        if known != Swag.U64.Max
        {
            let climbed = .hidersOfKept[known]
            .hiders.add(.hidersKept.toSlice()[climbed.first until climbed.first + climbed.count])
            return climbed.isKnown
        }

        let result = .climbHiders(holder)
        .hidersAt.set(holder, .hidersOfKept.count)
        .hidersOfKept.add(ClimbedHiders{.hidersKept.count, .hiders.count, result})
        .hidersKept.add(.hiders.toSlice())
        return result
    }

    // Adds the parts of an object that a region is inside, or belongs to, and that a function ends silently.
    private mtd addHeld(region: u32, link: *const RegionLink, held: *Array!{HeldPlace})
        where ends held
    {
        let holder = .graph.find(link.region)
        let types  = ref .program!.types
        let type   = .graph.regions[holder].type
        let place  = MemoryPlace{region: holder, first: link.first, size: link.size, type: .typeAt(type, link.first, link.size)}
        let item   = ref .graph.regions[region]
        var step   = SelfPlace{types.plainOf(type), link.first == AnyOffset ? 0_u64 : link.first}
        .hiders.clear()
        .isFar = not .climbOnce(holder)
        if type == Native.Invalid
        {
            // Nothing tells which field the view is in, but only what it shows.
            var owners: Array!{TypeId}
            .isFar = .isFar or .graph.regions[holder].isVaried
            if .isEndedSilently(ref step, item.type, ref owners)
            {
                held.add(HeldPlace{place, #move owners})
            }

            return
        }

        if not .startStruct(ref step)
        {
            return
        }

        let isPart = types.plainOf(type) == step.type and link.first != AnyOffset
        discard .addHeldFields(ref place, step.type, isPart ? 0_u64 : Swag.U64.Max, step.offset, link.first == AnyOffset ? WholeSize : link.size,
                               item.isLoose ? item.type : NoType, held)
    }

    // Adds the fields of a struct that a function ends silently, or the ones inside them. `goal` is the type of a view that can show anything
    // in the part of the object, or `NoType`.
    private mtd addHeldFields(place: *const MemoryPlace, type: TypeId, base, first, size: u64, goal: TypeId, held: *Array!{HeldPlace})->bool
        where ends held
    {
        let types  = ref .program!.types
        let layout = types.structOf(type)
        var result: bool
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let field = ref types.fields[i]
            let width = types.sizeOf(field.type)
            .graph.steps += 1
            if not meets(field.offset, width, first, size)
            {
                continue
            }

            let count = .hiders.count
            let here  = SelfPlace{type, field.offset}
            .addHider(type, i)
            var inner   = SelfPlace{types.plainOf(field.type), first > field.offset ? first - field.offset : 0_u64}
            let isArray = types.kindOf(inner.type) == .Array
            var owners:  Array!{TypeId}
            var isAdded = .startStruct(ref inner) and
                          .addHeldFields(place, inner.type, isArray or base == Swag.U64.Max ? Swag.U64.Max : base + field.offset, inner.offset, size, goal, held)
            if not isAdded and .isEndedSilently(ref here, goal, ref owners)
            {
                var part = deref place
                if base != Swag.U64.Max
                {
                    part.first = base + field.offset
                    part.size  = width
                    part.type  = field.type
                }

                addHeldPart(held, ref part, #move owners)
                isAdded = true
            }

            result = result or isAdded
            .hiders.resize(count)
        }

        return result
    }

    // Adds the fields with a union inside that a function ends silently. `base` is where the struct is in the region, or the greatest number.
    private mtd addHeldUnions(region: u32, type: TypeId, base: u64, held: *Array!{HeldPlace})
        where ends held
    {
        let types  = ref .program!.types
        let layout = types.structOf(type)
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let field = ref types.fields[i]
            .graph.steps += 1
            if not .types.hasUnion(field.type)
            {
                continue
            }

            let count = .hiders.count
            let here  = SelfPlace{type, field.offset}
            .addHider(type, i)
            var owners: Array!{TypeId}
            if .isEndedSilently(ref here, NoType, ref owners)
            {
                let part = MemoryPlace{region: region, first: base == Swag.U64.Max ? AnyOffset : base + field.offset, size: types.sizeOf(field.type), type: field.type}
                addHeldPart(held, ref part, #move owners)
            }
            else
            {
                var inner    = SelfPlace{types.plainOf(field.type), 0}
                let isInList = base == Swag.U64.Max or types.kindOf(inner.type) == .Array
                if .startStruct(ref inner)
                {
                    .addHeldUnions(region, inner.type, isInList ? Swag.U64.Max : base + field.offset, held)
                }
            }

            .hiders.resize(count)
        }
    }

    // Returns whether a function ends silently what a field owns, or what a view that shows anything in it can show. The function relies on
    // what is not known yet.
    private mtd isEndedSilently(place: *const SelfPlace, goal: TypeId, owners: *Array!{TypeId})->bool
        where ends owners
    {
        let types  = ref .program!.types
        let hidden = ref .signatures!.hidden
        if .isFar
        {
            // Which fields are around it is not known: each one that hides such a place counts.
            .isHeldFar = true
            for ref hider in hidden.hidersOf(types, place) where goal == NoType and not owners.contains(hider.type)
            {
                owners.add(hider.type)
            }

            for ref other in hidden.allEnds() where goal != NoType and not owners.contains(other.hider.type)
            {
                let index = fieldAt(types, ref other.place)
                if index == NoValue or .hasInside(types.fields[index].type, goal)
                {
                    owners.add(other.hider.type)
                }
            }

            return not owners.isEmpty()
        }

        for ref hider in .hiders
        {
            addPlace(types, ref .hiddenHeld, ref .heldKnown, hider)
            var isEnded = goal == NoType and hidden.endsPlace(types, place, hider)
            for ref other in hidden.placesOf(types, hider) where goal != NoType and not isEnded
            {
                let index = fieldAt(types, other)
                isEnded = isEnded or index == NoValue or .hasInside(types.fields[index].type, goal)
            }

            if isEnded and not owners.contains(hider.type)
            {
                owners.add(hider.type)
            }
        }

        return not owners.isEmpty()
    }

    // Returns whether what a field owns has a value of type `goal`.
    private mtd hasInside(type, goal: TypeId)->bool
    {
        let types  = ref .program!.types
        let item   = types.plainOf(type)
        let record = types.get(item)
        let isView = record.kind == .Pointer or record.kind == .BlockPointer or record.kind == .Slice
        return .types.holds(isView ? record.element : item, goal)
    }

    // ------------------------------------------------------------------------------------------------
    // The calls that can come back to the module

    // Finds these calls, and ends at each one the views of hidden storage that the function has.
    private mtd readModuleCalls()
    {
        .hasSilentEnd = false
        .hidersAt.clear()
        .hidersOfKept.clear()
        .hidersKept.clear()
        .shownFrom.start(.graph.regions.count)
        .moduleCalls.clear()
        for ref inst, i in .code!.code where inst.op == .Call or inst.op == .CallHost or inst.op == .CallIndirect
        {
            if .runsModule(cast(u32, i), inst)
            {
                .moduleCalls.add(cast(u32, i))
            }
        }

        if .moduleCalls.isEmpty() or .program!.checksClauses
        {
            return
        }

        var held: Array!{HeldPlace}
        for i in .graph.regions.count where .graph.regions[i].up == i and not .graph.regions[i].isEmpty
        {
            var at = .graph.regions[i].firstLink
            while at != NoValue
            {
                let link = .graph.links[at]
                at = link.next
                .graph.steps += 1
                if link.kind == .Inside and not .isToldWhole(ref link)
                {
                    .addHeld(cast(u32, i), ref link, ref held)
                }
            }
        }

        // The value of a union is in the object itself: no link tells that an address leads there.
        for i in .graph.regions.count where .graph.regions[i].up == i and .graph.regions[i].type != Native.Invalid and .types.hasUnion(.graph.regions[i].type)
        {
            var step = SelfPlace{.program!.types.plainOf(.graph.regions[i].type), 0}
            let base = .program.types.kindOf(step.type) == .Array ? Swag.U64.Max : 0_u64
            if .startStruct(ref step)
            {
                .hiders.clear()
                .isFar = not .climbOnce(cast(u32, i))
                .addHeldUnions(cast(u32, i), step.type, base, ref held)
            }
        }

        for at in .moduleCalls where not held.isEmpty() and not .isTrusted[at]
        {
            .ownersFound.clear()
            for ref item in held where .canFindAny(at, item)
            {
                .events.add(MemoryEvent{at: at, kind: .Ends, place: item.place, callee: .callees[at], isHidden: true})
            }
        }
    }

    // Returns whether a function of the module made a view from a whole object. It is no view of what a field hides there: this function
    // would show it, and then a clause is owed. Where the object is itself, its own links tell.
    private mtd isToldWhole(link: *const RegionLink)->bool
    {
        if link.told == 0
        {
            return false
        }

        let types = ref .program!.types
        let place = .tolds[link.told - 1]
        let type  = .graph.regions[.graph.find(place.region)].type
        return place.first == 0 and type != Native.Invalid and place.type != Native.Invalid and types.plainOf(place.type) == types.plainOf(type)
    }

    // Returns whether what a call receives, or a variable of the program, leads to one of the objects that hide a place.
    private mtd canFindAny(at: u32, held: *const HeldPlace)->bool
    {
        let callee  = .callees[at]
        if callee == NoValue or .isEnd[at]
        {
            return true
        }

        for owner in held.owners
        {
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
        for type in .signatures!.structs.globals where .canGive(type, owner)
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

    // Returns whether a parameter leads to an object of type `goal`, other than one that its type protects from any change.
    private mtd canFind(type, goal: TypeId)->bool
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
            return .runsHook(type)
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

            if .runsHook(type)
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
        var found: Array!{MemoryClosure}
        .findClosures(.regionOf[value], first, ClosureCaptureSize + 8, ref found)
        for ref closure in found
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

        return not found.isEmpty()
    }

    private mtd const isQuiet(function: u32)->bool
    {
        let signature = .signatures!.of(function)
        let isRead    = signature.isInferred and signature.isFound and .program!.functions[function].unit == .info!.unit
        return signature.never & .Writes != .Zero or isRead and not signature.runsModule
    }

    // Returns whether the end, a copy or a comparison of what a type has can run such a function.
    private mtd runsHook(type: TypeId)->bool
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
                for function in .signatures!.hidden.hooksOf(item)
                {
                    if .program.units[.program.functions[function].unit].isOfModule() and not .isQuiet(function)
                    {
                        return true
                    }
                }

                let layout = types.structOf(item)
                .graph.steps += layout.fieldCount
                for i in layout.firstField until layout.firstField + layout.fieldCount where .signatures.structs.useOf(i) != .View
                {
                    .addType(types.fields[i].type)
                }

            default:
                break
            }
        }

        return false
    }

    // Returns whether a value of a type can lead to code that its caller chose.
    private mtd hasCode(type: TypeId)->bool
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
    private mtd readShownByCalls()
    {
        for at in .moduleCalls where not .graph.isOver()
        {
            let inst   = ref .code!.code[at]
            let args   = rangeOf(ref .code.arguments, inst.b, inst.imm)
            let callee = .callees[at]
            let info   = callee != NoValue and not .isEnd[at] ? .program!.functions.opIndexPtr(callee) : null
            var place  = info and returnsInMemory(unwrap .program, info.returnType) ? 1_u64 : 0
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
    }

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
        .showPlace(.graph.find(start), first, type)
        if not .shownFrom.add(.graph.find(start))
        {
            return
        }

        .hiddenSeen.start(.graph.regions.count)
        var list:   Array!{u32}
        var owners: Array!{u32}     // Object that owns each one, or `NoValue`
        discard .hiddenSeen.add(.graph.find(start))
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
                if word.use != .None and .hiddenSeen.add(next)
                {
                    // What an object owns goes with it: only a view of something else shows where this is.
                    if word.use != .Owned
                    {
                        .showPlace(next, word.shift, .targetIn(item.type, word.offset))
                    }

                    list.add(next)
                    owners.add(word.use == .Owned ? region : NoValue)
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
        .visits.start(.graph.regions.count)
        .queue.clear()
        discard .visits.add(region)
        .queue.add(region)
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
                    if .hiddenSeen.add(given)
                    {
                        list.add(given)
                        owners.add(NoValue)
                    }

                    continue
                }

                if link.kind == .Inside
                {
                    .showFields(.graph.regions[next].type, link.first, link.size, .graph.regions[region].type, false)
                }

                if .visits.add(next)
                {
                    .queue.add(next)
                }
            }
        }
    }

    // Notes the hidden field that an address of an object shows, when it does not show the whole object.
    private mtd showPlace(region: u32, first: u64, type: TypeId)
    {
        if not .graph.isFixed(region)
        {
            .showFields(.graph.regions[region].type, first, 1, type, true)
        }
    }

    // Notes the hidden fields around a part of an object, down to the value of type `goal` that is seen: `isPlace` tells that it is there, and
    // not behind what the part owns.
    private mtd showFields(type: TypeId, first, size: u64, goal: TypeId, isPlace: bool)
    {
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
                .showFields(field.type, step.offset > field.offset ? step.offset - field.offset : 0_u64, whole, goal, isPlace)
            }
        }
    }

    private mtd showField(type: TypeId, index: u32)
    {
        let place = SelfPlace{type, .program!.types.fields[index].offset}
        if .signatures!.hidden.canHide(.program, type, index)
        {
            addPlace(ref .program.types, ref .hiddenShown, ref .shownKnown, ref place)
        }
    }
}
