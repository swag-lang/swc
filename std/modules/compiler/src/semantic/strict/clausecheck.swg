#global internal
#global namespace Semantic

using Core

// Finds the public functions that do more than what their signature says, for `sema --check-clauses`.
//
// A strict caller believes the clauses of a module that is not strict. The memory checker reads the functions of the module as if
// they were strict, and what it finds in a body beside its clauses is compared here with what an importer can reach.

// Something that no clause of a function says.
private struct UnsaidEffect
{
    function: u32        // Function of the program that does it
    owner:    u32        // Method of the interface that has to say it, or the function itself
    clause:   String     // The clause, without its `where`
}

// Compares the bodies with the signatures.
struct ClauseCheck
{
    program:    *Program
    signatures: *const StrictSignatures

    private
    {
        types:    MemoryTypes
        shown:    HashTable!{u64, bool}     // Fields and global variables that the result of a public function shows, by their place in the sources
        ended:    HashTable!{u64, bool}     // Global variables that a public function ends
        items:    Array!{UnsaidEffect}
        namesAll: bool     // The fields that a caller cannot reach have a name too
    }
}

// Returns whether somebody read the function instead of the compiler, so that its clauses are believed.
func isTrustedWhole(info: *const FunctionInfo)->bool => info.attributes.flags & .Trusted != .Zero

// Tells whether a function runs its own code, that a call from another module can reach.
func isCalledOutside(program: *const Program, info: *const FunctionInfo)->bool
{
    const Expanded = AttributeFlags.Macro | .Mixin
    if info.kind != .Normal or
       info.isLambda or
       info.symbol == 0 or
       isLifetimeName(program.names.get(program.symbols[info.symbol].name)) or
       info.attributes.flags & Expanded
    {
        return false
    }

    return isPublicSymbol(program, info.symbol)
}

// Returns whether another module can name a type. A type that is no struct belongs to no module.
private func isPublicType(program: *const Program, type: TypeId)->bool
{
    let types  = ref program.types
    let symbol = types.kindOf(type) == .Struct ? types.structOf(type).symbol : 0_u32
    return symbol == 0 or isPublicSymbol(program, symbol)
}

// Tells whether another module can name a declaration, or reach it with the type that holds it.
func isPublicSymbol(program: *const Program, id: SymbolId)->bool
{
    var at = id
    while at != 0
    {
        // The methods of an interface are those of the type that implements it.
        let symbol     = ref program.symbols[at]
        let isInstance = symbol.kind == .Block and symbol.index != 0
        let isMethod   = symbol.kind == .Implementation or program.symbols[symbol.parent].kind == .Implementation
        if symbol.isPrivate or
           symbol.kind == .Block and
           not isInstance or
           symbol.kind != .Namespace and
           not isInstance and
           not isMethod and
           not symbol.isPublic
        {
            return false
        }

        at = symbol.parent
    }

    return true
}

impl ClauseCheck
{
    // Reports what the functions of `list` do and their signatures do not say, once for each declaration.
    mtd run(list: *const Array!{u32})
        where ends me
    {
        .types.start(.program, ref .signatures.structs)
        for index in list where isCalledOutside(.program, ref .program.functions[index])
        {
            .readEnded(index)
            for ref fact in .signatures.of(index).found where fact.kind == .Result and not fact.isView and not .isObjectOf(index, ref fact.place)
            {
                .show(index, ref fact.place)
            }
        }

        for index in list where isCalledOutside(.program, ref .program.functions[index]) and
                                not isTrustedWhole(ref .program.functions[index])
        {
            .compare(index)
        }

        .report()
    }
}

private impl ClauseCheck
{
    // Notes the global variables that a function ends: a result can show the others without a clause, since nothing ends them.
    mtd readEnded(function: u32)
    {
        let signature = .signatures.of(function)
        for ref fact in signature.found where fact.kind == .Ends and fact.place.root == .Global
        {
            .ended[symbolKey(.program, fact.place.index)] = true
        }

        for ref clause in signature.clauses where clause.kind == .Ends
        {
            let place = ref .program.clausePlaces[clause.firstPlace]
            if place.root == .Global
            {
                .ended[symbolKey(.program, place.index)] = true
            }
        }
    }

    // Returns whether a result shows the objects of a list that owns them, and not the storage of the list. A list that grows ends the
    // second only, and nobody outside then has a view of it.
    mtd isObjectOf(function: u32, place: *const StrictPlace)->bool
        where ends .types
    {
        if place.root != .Param or place.count != 1
        {
            return false
        }

        let types = ref .program.types
        let info  = ref .program.functions[function]
        let step  = place.steps[0]
        var words: Array!{AddressWord}
        .types.addWords(.rootOf(.program.params[info.firstParam + place.index].type), 0, ref words)
        var hasList: bool
        for ref word in words where step.first <= word.offset and word.offset < step.first + step.size
        {
            if not word.isList
            {
                return false
            }

            hasList = true
        }

        var shown: Array!{AddressWord}
        .types.addWords(info.returnType, 0, ref shown)
        for ref word in shown where .types.isOpaque(word.target) or types.kindOf(word.target) != .Struct
        {
            return false
        }

        return hasList and not shown.isEmpty()
    }

    // Notes the fields that a result leads to.
    mtd show(function: u32, place: *const StrictPlace)
    {
        if place.root == .Global
        {
            .shown[symbolKey(.program, place.index)] = true
            return
        }

        if place.count != 0
        {
            discard .walk(.program.params[.program.functions[function].firstParam + place.index].type, place.steps[0], null, false, true)
        }
    }

    // Follows the fields that hold a part of a type, down to the first one that a caller cannot reach, and returns whether it can
    // reach them all. `text` receives their names.
    mtd walk(type: TypeId, step: StrictStep, text: maybe *String, isEnd, isShown: bool)->bool
        where ends .shown
    {
        let types = ref .program.types
        var item  = .rootOf(type)
        var rest  = step.first
        var isOwn = true
        if not isEnd and step.first == 0 and step.size == types.sizeOf(item)
        {
            return true
        }

        while item != Native.Invalid and step.first != AnyOffset and step.size != WholeSize
        {
            let kind = types.kindOf(item)
            if kind != .Struct and kind != .Record or not isOwn and types.sizeOf(item) == step.size and rest == 0
            {
                break
            }

            // Its functions show what a type of another module has inside.
            let layout  = types.structOf(item)
            let isOther = layout.symbol == 0 or .program.units[.program.symbols[layout.symbol].unit].isLazy
            if isOther and not isOwn
            {
                break
            }

            var next = Native.Invalid
            for i in layout.firstField until layout.firstField + layout.fieldCount
            {
                let field = ref types.fields[i]
                if field.offset > rest or
                   rest + step.size > field.offset + types.sizeOf(field.type) or
                   field.name == 0
                {
                    continue
                }

                let key = layout.symbol != 0 ? cast(u64, .program.symbols[layout.symbol].unit) << 32 | cast(u64, field.token) : 0_u64
                if isShown and key
                {
                    .shown[key] = true
                }

                if not .namesAll and
                   not isShown and
                   not field.isPublic and
                   key and
                   not .shown.contains(key)
                {
                    return false
                }

                // The fields of a struct that lends its own are written without its name.
                if text != null and not field.isUsing
                {
                    text.append(".")
                    text.append(.program.names.get(field.name))
                }

                rest -= field.offset
                next = types.plainOf(field.type)
                break
            }

            item  = next
            isOwn = false
        }

        // Bytes inside an object only end with it.
        var words: Array!{AddressWord}
        .types.addWords(item, 0, ref words)
        return item == Native.Invalid or not words.isEmpty()
    }

    // Returns the type of the object that a value of a signature is, or leads to.
    mtd const rootOf(type: TypeId)->TypeId
    {
        let types = ref .program.types
        let item  = types.plainOf(type)
        return TypeTable.isAddress(types.kindOf(item)) or TypeTable.isPair(types.kindOf(item)) ? types.plainOf(types.get(item).element) : item
    }

    mtd compare(function: u32)
    {
        // Values that only change places owe nothing beside saying so. What the hook of a moved value makes it show of itself goes
        // with it.
        if .signatures.of(function).isExchange and saysExchange(.program, .signatures.of(function).clauses)
        {
            return
        }

        let info      = ref .program.functions[function]
        let signature = .signatures.of(function)
        if not signature.isFound
        {
            let place = .program.placeOf(info.unit, info.node)
            .program.reportAt(info.unit, .StrictErrFunctionTooLarge, place.start, place.length, {"sym", .program.fullName(info.symbol)})
            return
        }

        for ref fact in signature.found where not .isHandedOver(info, signature, fact) and
                                              not .isKeptWhole(info, signature, fact) and
                                              fact.kind != .Apart and
                                              not .isSaidAround(info, signature, fact) and
                                              (fact.kind != .Result or not .isResultSaid(function, fact))
        {
            var text: String
            if .write(info, fact, ref text) and not .isWritten(info, signature, fact, text)
            {
                .add(function, function, text)
            }
        }

        for ref fact in signature.found where fact.kind == .Apart
        {
            .addApart(function, fact)
        }

        // The calls through an interface follow the clauses of its method.
        let method = .signatures.prototypeOf(function)
        if method == NoValue
        {
            return
        }

        for ref clause in signature.clauses where clause.kind == .Ends or clause.kind == .Keeps
        {
            var fact = StrictFact{kind: clause.kind}
            fact.place = placeOf(.program, info, clause.kind == .Ends ? ref .program.clausePlaces[clause.firstPlace] : ref clause.subject)
            if clause.kind == .Keeps
            {
                fact.source = placeOf(.program, info, ref .program.clausePlaces[clause.firstPlace])
            }

            .addMethod(function, method, ref fact)
        }

        for ref fact in signature.found where fact.kind == .Ends or fact.kind == .Keeps and not .isOfProgram(fact)
        {
            let known = .knownOf(info, fact)
            .addMethod(function, method, ref known)
        }
    }

    // Adds a clause `apart from` for each part of a parameter that a function ends, when its body needs another parameter to be apart from it.
    mtd addApart(function: u32, need: *const StrictFact)
    {
        let info      = ref .program.functions[function]
        let signature = .signatures.of(function)
        var said, texts: Array!{String}
        for ref clause in signature.clauses where clause.kind == .Apart and .keepsSame(clause, need.source.index)
        {
            .addWrittenText(info, ref clause.subject, need.place.index, ref said)
        }

        // What a clause already names needs no other reason, and its module can name it.
        for ref clause in signature.clauses where clause.kind == .Ends
        {
            .addWrittenText(info, ref .program.clausePlaces[clause.firstPlace], need.place.index, ref texts)
        }

        for ref fact in signature.found where fact.kind == .Ends
        {
            .addEndText(info, fact, need.place.index, ref texts, true)
        }

        for ref text in texts where not said.contains(text)
        {
            text.append(" apart from ")
            text.append(.nameOf(info, need.source.index))
            .add(function, function, text)
        }
    }

    mtd addWrittenText(info: *const FunctionInfo, written: *const ClausePlace, param: u32, texts: *Array!{String})
        where ends texts
    {
        let fact     = StrictFact{kind: .Ends, place: placeOf(.program, info, written)}
        let namesAll = .namesAll
        .namesAll = true
        .addEndText(info, ref fact, param, texts, false)
        .namesAll = namesAll
    }

    // Adds the name of a part that ends, when it is one of a parameter. A clause that is written needs no other reason with `isFound` false.
    mtd addEndText(info: *const FunctionInfo, fact: *const StrictFact, param: u32, texts: *Array!{String}, isFound: bool)
        where ends texts
    {
        var text: String
        if fact.place.root == .Param and
           fact.place.index == param and
           .writePlace(info, ref fact.place, ref text, isFound) and
           not texts.contains(text)
        {
            texts.add(text)
        }
    }

    // Adds what a function of an interface does and its method does not say.
    mtd addMethod(function, method: u32, fact: *const StrictFact)
    {
        let info   = ref .program.functions[method]
        let stated = .signatures.of(method)
        var ended: String
        discard .write(info, fact, ref ended)
        for ref clause in stated.clauses where clause.kind == fact.kind
        {
            let place  = placeOf(.program, info, clause.kind == .Ends ? ref .program.clausePlaces[clause.firstPlace] : ref clause.subject)
            let isSame = place.root == fact.place.root and
                         place.index == fact.place.index and
                         (place.root != .Class or place.type == fact.place.type) and
                         (place.count == 0 or place.count == fact.place.count and startsPlace(ref place, ref fact.place))
            if isSame and (fact.kind == .Ends or .keepsSame(clause, fact.source.index))
            {
                return
            }

            // A handle without a type leads to an object that only its own name can say.
            if fact.kind == .Ends
            {
                var said: String
                let other = StrictFact{kind: .Ends, place: place}
                discard .write(info, ref other, ref said)
                if said == ended
                {
                    return
                }
            }
        }

        // An object behind an interface has no field that its callers can name.
        var text: String
        let isMe = fact.place.root == .Param and .program.params[info.firstParam + fact.place.index].isMe
        if .write(ref .program.functions[function], fact, ref text)
        {
            if isMe
            {
                text = fact.kind == .Ends ? String.from("ends me") : Format.toString("me keeps %", fact.source.root == .Global ? .program.names.get(.program.symbols[fact.source.index].name) : .nameOf(info, fact.source.index))
            }

            .add(function, method, text)
        }
    }

    // Returns whether a place keeps a variable of the program that nothing ends, or what this one shows.
    mtd const isOfProgram(fact: *const StrictFact)->bool
    {
        return fact.source.root == .Global and (fact.isView or not .ended.contains(symbolKey(.program, fact.source.index)))
    }

    // Returns whether what a value keeps does not matter, because the function received this value for itself, or only to read it, or because
    // nothing ends the variable of the program that it shows.
    mtd isHandedOver(info: *const FunctionInfo, signature: *const StrictSignature, fact: *const StrictFact)->bool
    {
        if fact.kind != .Keeps or fact.place.root != .Param or fact.place.index >= info.paramCount
        {
            return false
        }

        if .isOfProgram(fact) or isMoveKnown(.program, ref .types, info, signature, ref fact.place, ref fact.source)
        {
            return true
        }

        let param = ref .program.params[info.firstParam + fact.place.index]
        if param.isMove or param.isForward
        {
            return true
        }

        // The object of a '*const T' only changes by another parameter that leads to it, whose clause tells it.
        let types = ref .program.types
        return fact.place.count < 2 and
               TypeTable.isAddress(types.kindOf(param.type)) and
               types.get(param.type).flags & .Const != .Zero
    }

    // Returns whether a signature says that the whole parameter keeps what one of its fields keeps, and no caller can name this field.
    mtd isKeptWhole(info: *const FunctionInfo, signature: *const StrictSignature, fact: *const StrictFact)->bool
    {
        var name: String
        if fact.kind != .Keeps or
           fact.place.root != .Param or
           fact.source.root != .Param or
           .writePlace(info, ref fact.place, ref name, true)
        {
            return false
        }

        for ref clause in signature.clauses where clause.kind == .Keeps
        {
            let subject = placeOf(.program, info, ref clause.subject)
            if subject.root == .Param and
               subject.index == fact.place.index and
               subject.count == 0 and
               .keepsSame(clause, fact.source.index)
            {
                return true
            }
        }

        return false
    }

    // Returns whether a signature names what leads to something that is kept too far for a clause to say it: it says all that it can.
    mtd const isSaidAround(info: *const FunctionInfo, signature: *const StrictSignature, fact: *const StrictFact)->bool
    {
        if fact.kind != .Keeps or not fact.isFar
        {
            return false
        }

        // The other place only shows this far thing by what the function takes from the first one and puts there.
        for ref other in signature.found where other.kind == .Keeps and
                                               other.place.root == fact.source.root and
                                               other.place.index == fact.source.index and
                                               fact.source.count != 0 and
                                               other.place.count != 0 and
                                               startsPlace(ref fact.source, ref other.place) and
                                               other.source.root == fact.place.root and
                                               other.source.index == fact.place.index
        {
            return true
        }

        for ref clause in signature.clauses where clause.kind == .Keeps
        {
            let subject = placeOf(.program, info, ref clause.subject)
            if not isAroundPlace(ref subject, ref fact.place)
            {
                continue
            }

            for ref written in rangeOf(ref .program.clausePlaces, clause.firstPlace, clause.placeCount)
            {
                let known = placeOf(.program, info, written)
                if isAroundPlace(ref known, ref fact.source)
                {
                    return true
                }
            }
        }

        return false
    }

    // Returns whether a signature already has the clause that says something: no other one can tell more.
    mtd isWritten(info: *const FunctionInfo, signature: *const StrictSignature, fact: *const StrictFact, text: string)->bool
    {
        if fact.kind == .Drops
        {
            return false
        }

        for ref clause in signature.clauses where clause.kind == fact.kind
        {
            for ref written in rangeOf(ref .program.clausePlaces, clause.firstPlace, clause.placeCount)
            {
                let place = placeOf(.program, info, written)
                let known = clause.kind == .Keeps ? StrictFact{kind: .Keeps, place: placeOf(.program, info, ref clause.subject), source: place} :
                            StrictFact{kind: clause.kind, place: place, isMade: clause.isNew}
                var said: String
                discard .write(info, ref known, ref said)
                if said == text
                {
                    return true
                }

                // The field that shows an object stands for all of it.
                if fact.kind == .Ends and
                   place.root == .Param and
                   place.root == fact.place.root and
                   place.index == fact.place.index and
                   place.count != 0 and
                   place.count < fact.place.count and
                   startsPlace(ref place, ref fact.place)
                {
                    return true
                }
            }
        }

        return false
    }

    mtd const keepsSame(clause: *const Clause, index: u32)->bool
    {
        for ref written in rangeOf(ref .program.clausePlaces, clause.firstPlace, clause.placeCount)
        {
            if written.root == .Param and written.index == index
            {
                return true
            }
        }

        return false
    }

    // Returns whether a signature says that its result shows a place, or has nothing to say of it.
    mtd isResultSaid(function: u32, fact: *const StrictFact)->bool
    {
        let place = ref fact.place
        if place.root == .Global and (fact.isView or not .ended.contains(symbolKey(.program, place.index)))
        {
            return true
        }

        // The types of the program last as long as it.
        let info = ref .program.functions[function]
        if place.root == .Param and staysAlways(ref .program.types, .program.params[info.firstParam + place.index].type, .signatures.structs.allocator)
        {
            return true
        }

        // What a value that was handed over shows comes back with it.
        let param = ref .program.params[info.firstParam + place.index]
        if place.root == .Param and (param.isMove or param.isForward)
        {
            return true
        }

        let signature = .signatures.of(function)
        if not signature.hasResult
        {
            return place.root == .Param and signature.result & 1_u64 << Math.min(place.index, 63) != 0
        }

        for ref clause in signature.clauses where clause.kind == .Result
        {
            for ref written in rangeOf(ref .program.clausePlaces, clause.firstPlace, clause.placeCount)
            {
                let known = placeOf(.program, ref .program.functions[function], written)
                if known.root == place.root and
                   known.index == place.index and
                   (known.count == 0 or place.count != 0 and startsPlace(ref known, place)) and
                   (not clause.isNew or (fact.isMade or fact.isNew) and .isNextTo(info, known.count, place))
                {
                    return true
                }
            }
        }

        return false
    }

    // Returns whether a place is the object that a clause `result keeps` names, or a part of it: what this one owns or shows has its own name.
    // `count` is the number of steps of the name.
    mtd isNextTo(info: *const FunctionInfo, count: u32, place: *const StrictPlace)->bool
        where ends .types
    {
        if place.count <= count
        {
            return true
        }

        if count != 0 or place.count != 1 or place.root != .Param
        {
            return false
        }

        var words: Array!{AddressWord}
        let step = place.steps[0]
        .types.addWords(.rootOf(.program.params[info.firstParam + place.index].type), 0, ref words)
        for word in words where step.first <= word.offset and word.offset < step.first + step.size
        {
            return false
        }

        return true
    }

    // Writes the clause that says something, and returns whether it is about something that a caller can reach.
    mtd write(info: *const FunctionInfo, fact: *const StrictFact, text: *String)->bool
        where ends text
    {
        switch fact.kind
        {
        case .Keeps:

            // Who releases the source has to know it, whatever the field.
            .namesAll = true
            discard .writePlace(info, ref fact.place, text, true)
            text.append(" keeps ")
            discard .writePlace(info, ref fact.source, text, false)
            .namesAll = false
            return .isShownOutside(info, ref fact.source)

        case .Result:

            // `result keeps` is about an object that has a name. What a hidden field of it leads to only goes with the object.
            var name: String
            let isNamed = .writePlace(info, ref fact.place, ref name, false)
            text.append((fact.isMade or fact.isNew) and (isNamed or .isNextTo(info, 0, ref fact.place)) ? "result keeps " : "result from ")

        case .Drops:
            text.append("drops ")
            text.append(.argumentName(info, fact.place.type))
            return isPublicType(.program, fact.place.type)

        default:
            text.append("ends ")
            if .shownBy(info, ref fact.place) != Native.Invalid
            {
                return .writeShown(info, fact, text)
            }
        }

        return .writePlace(info, ref fact.place, text, fact.kind == .Ends)
    }

    // Returns whether another module can have what a function keeps. What a field that it cannot reach shows, without owning it, is
    // not there to be released, and a handle without a type is no storage.
    mtd isShownOutside(info: *const FunctionInfo, place: *const StrictPlace)->bool
    {
        if place.root != .Param or place.index >= info.paramCount or place.count == 0
        {
            return true
        }

        let type = .program.params[info.firstParam + place.index].type
        let word = .types.wordAt(.rootOf(type), place.steps[0].first)
        return .walk(type, place.steps[0], null, true, false) or word.use == .Owned and word.target != Native.Void and word.target != Native.Invalid
    }

    // Writes the field that shows the object, then the part of it that ends, or any object of its type without such a field, and returns whether
    // a caller can reach it.
    mtd writeShown(info: *const FunctionInfo, fact: *const StrictFact, text: *String)->bool
        where ends text
    {
        var place = fact.place
        var path, name: String
        place.count = 1
        .namesAll   = true
        discard .walk(.program.params[info.firstParam + place.index].type, place.steps[0], ref path, true, false)
        discard .writePlace(info, ref place, ref name, true)
        .namesAll = false
        let known  = .knownOf(info, fact)
        var held: String
        let isSeen = .writePlace(info, ref known.place, ref held, true)
        text.append(path.isEmpty() ? held.toString() : name.toString())
        if isSeen and not path.isEmpty()
        {
            discard .walk(known.place.type, known.place.steps[0], text, true, false)
        }

        return isSeen
    }

    // Returns what a clause can say of a fact: what a value only shows is no part of it, and ends as any object of its type.
    mtd knownOf(info: *const FunctionInfo, fact: *const StrictFact)->StrictFact
    {
        var result: #returntype = deref fact
        let shown = fact.kind == .Ends ? .shownBy(info, ref fact.place) : 0_u32
        if shown != Native.Invalid
        {
            result.place = {root: .Class, type: shown, count: 1}
            result.place.steps[0] = fact.place.steps[1]
        }

        return result
    }

    // Returns the type of the object that the first part of a place shows, when the place goes on there.
    mtd shownBy(info: *const FunctionInfo, place: *const StrictPlace)->TypeId
    {
        if place.root != .Param or place.index >= info.paramCount or place.count < 2 or place.isDeep
        {
            return Native.Invalid
        }

        let word = .types.wordAt(.rootOf(.program.params[info.firstParam + place.index].type), place.steps[0].first)
        return word.use == .Owned or word.use == .None ? Native.Invalid : .program.types.plainOf(word.target)
    }

    // Writes a place, and returns whether a caller can reach it.
    mtd writePlace(info: *const FunctionInfo, place: *const StrictPlace, text: *String, isEnd: bool)->bool
        where ends text
    {
        let program = .program
        switch place.root
        {
        case .Class:
            text.append("any ")
            text.append(program.typeName(place.type))
            let isSeen = isPublicType(program, place.type)
            return (place.count == 0 or .walk(place.type, place.steps[0], text, isEnd, false)) and isSeen

        case .Global:
            text.append(program.names.get(program.symbols[place.index].name))
            return place.index == 0 or
                   isPublicSymbol(program, place.index) or
                   .shown.contains(symbolKey(program, place.index))

        case .Param where place.index < info.paramCount:
            let param  = ref program.params[info.firstParam + place.index]
            var path: String
            var isSeen = place.count == 0 or .walk(param.type, place.steps[0], ref path, isEnd, false)
            if isSeen and place.count == 3 and place.steps[1].first == AnyOffset
            {
                // A field of the objects of a list.
                let word = .types.wordAt(.rootOf(param.type), place.steps[0].first)
                let item = .program.types.get(.program.types.plainOf(word.target)).element
                if isEnd
                {
                    // A clause names a field of the list itself, and those of its objects by their type.
                    text.append("any ")
                    text.append(program.typeName(item))
                    return .walk(item, place.steps[2], text, isEnd, false) and isPublicType(program, item)
                }

                isSeen = .walk(item, place.steps[2], ref path, isEnd, false)
            }

            if not param.isMe or path.isEmpty()
            {
                text.append(.nameOf(info, place.index))
            }

            text.append(path)
            return isSeen

        default:
            return false
        }
    }

    // Returns the name that a function gives to a generic argument.
    mtd const argumentName(info: *const FunctionInfo, type: TypeId)->String
    {
        let program = .program
        let isIn    = info.receiver != Native.Invalid and program.types.kindOf(info.receiver) == .Struct
        let owner   = isIn ? program.symbols[program.types.structOf(info.receiver).symbol].index : 0_u32
        for number in [info.bindings, owner] where number != 0
        {
            let instance = ref program.instances[number - 1]
            let generic  = ref program.generics[instance.generic]
            for i in generic.paramCount where program.genericArgs[instance.firstArg + i].type == type
            {
                return String.from(program.names.get(program.genericParams[generic.firstParam + i].name))
            }
        }

        return program.typeName(type)
    }

    mtd const nameOf(info: *const FunctionInfo, index: u32)->string
    {
        let param = ref .program.params[info.firstParam + index]
        return param.isMe ? "me" : .program.names.get(param.name)
    }

    mtd add(function, owner: u32, text: String)
    {
        .items.add(UnsaidEffect{function, owner, text})
    }

    // Reports in the order of the sources. The instances of a generic function are one declaration.
    mtd report()
    {
        let program = .program
        .items.sort(func|program|(left, right)
        {
            let first  = ref program.functions[left.function]
            let second = ref program.functions[right.function]
            let byUnit = first.unit <=> second.unit
            let byNode = byUnit != 0 ? byUnit : first.node <=> second.node
            if byNode != 0
            {
                return byNode
            }

            // What its interface does not say comes after.
            let byOwner = cast(u32, left.owner != left.function) <=> cast(u32, right.owner != right.function)
            return byOwner != 0 ? byOwner : Utf8.compare(left.clause.toString(), right.clause.toString())
        })

        var groups: GroupTexts
        var at = 0_u64
        while at < .items.count
        {
            let first = ref .items[at]
            let info  = ref program.functions[first.function]
            var clauses, wheres: String
            var last  = at
            var said  = ""
            var lacking:         Array!{String}
            while last < .items.count and .isSame(first, ref .items[last])
            {
                let clause = .items[last].clause.toString()
                let isIn   = said.count != 0 and
                             Utf8.startsWith(clause, said) and
                             (clause.count == said.count or cast([..] const u8, clause)[said.count] == '.')
                if not isIn
                {
                    // A part of what is said needs no other clause.
                    said = clause
                    lacking.add(clause)
                }

                last += 1
            }

            groups.fold(program, first.owner, ref lacking)
            for ref clause in lacking
            {
                clauses += clauses.isEmpty() ? "'" : " and '"
                clauses += clause.toString()
                clauses += "'"
                wheres  += wheres.isEmpty() ? "'where " : " and 'where "
                wheres  += clause.toString()
                wheres  += "'"
            }

            at = last
            let place = program.placeOf(info.unit, info.node)
            let name  = program.fullName(info.symbol)
            if first.owner == first.function
            {
                program.reportAt(info.unit, .StrictErrUnsaidEffect, place.start, place.length, {"sym", name}, {"what", clauses}, {"values", wheres})
                continue
            }

            // The error about the interface is on the word `impl` before the name: a place has one error.
            let tokens = ref program.units[info.unit].syntax.tokens
            let token  = program.treeOf(info.unit).node(info.node).token - 1
            let method = program.fullName(program.functions[first.owner].symbol)
            program.reportAt(info.unit, .StrictErrUnsaidEffect, tokens.items[token].start, tokens.lengthOf(token), {"sym", name}, {"what", clauses}, {"values", wheres}, {"value", method})
        }
    }

    // Tells whether two clauses are missing in the same signature.
    mtd const isSame(left, right: *const UnsaidEffect)->bool
    {
        let first  = ref .program.functions[left.function]
        let second = ref .program.functions[right.function]
        return first.unit == second.unit and
               first.node == second.node and
               (left.owner == left.function) == (right.owner == right.function)
    }
}

// Returns whether a place of a clause is another one, or what leads to it.
private func isAroundPlace(known, place: *const StrictPlace)->bool
{
    return known.root == place.root and
           known.index == place.index and
           (known.count == 0 or place.count != 0 and startsPlace(known, place))
}

// Returns the place of a declaration in the sources, the same for all the instances of a generic type.
private func symbolKey(program: *const Program, id: SymbolId)->u64
{
    let symbol = ref program.symbols[id]
    return cast(u64, symbol.unit) << 32 | cast(u64, symbol.token)
}
