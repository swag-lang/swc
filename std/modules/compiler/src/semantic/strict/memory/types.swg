#global internal
#global namespace Semantic

using Core

// What the memory checker asks about types: which addresses a value owns, and which types it can lead to.

// Tells what an address means for the value that holds it.
enum AddressUse: u8
{
    None        // A number, or the address of something that never ends
    Owned       // What it shows ends with the value
    View        // What it shows belongs to something else
    Up          // It shows the owner of the value, as `Swag.Up` says
    Unknown     // It can be owned as well as shown
}

// Holds an address that is in a value.
struct AddressWord
{
    offset: u64        // From the start of the value
    size:   u64        // With the count or the type that follows it
    type:   TypeId     // Its type
    target: TypeId     // Type of what it shows, or `Invalid` when it can be anything
    use:    AddressUse
    isList: bool     // It shows the elements of a list that owns the objects of its pointers
    isItem: bool     // It is a pointer of such a list, and its object ends with the list
}

// Holds a struct that a cast can find from the address of one of its parts.
private struct StructHeir
{
    item: u32
    next: u32     // Next one with the same part
}

// Holds what is known of each struct, once for the whole program.
struct StructFacts
{
    private
    {
        uses:      Array!{AddressUse}     // By the number of the field
        isHandled: Array!{bool}           // By the number of the field: a table of handles finds an object there
        heirs:     Array!{StructHeir}     // The structs that lend a part which tells their type
        firstHeir: Array!{u32}            // By struct: the first of them that has it as a part, or `NoValue`
        isReset:   Array!{bool}           // By struct: one gets its default value when it is moved, since something runs at its end
    }

    sealed:    HashTable!{TypeId, TypeId}     // By type: an interface marked `Swag.SelfContained` that it implements
    hasAnyUp:  bool               // One of them shows its owner
    hasLists:  bool               // One of them owns the objects of a list of pointers
    allocator: TypeId             // The interface `Swag.IAllocator`, or zero
    globals:   Array!{TypeId}     // Types of the variables of the program, without those of the runtime, which keep none of its objects
    error:     TypeId             // Type of what an error leaves in, or `Invalid`
}

impl StructFacts
{
    mtd read(program: *Program, owners: *const Array!{bool})
    {
        let types     = ref program.types
        let allocator = findAllocator(program)
        .allocator = allocator
        .uses.resize(types.fields.count)
        reset(ref .isHandled, types.fields.count, false)
        .error    = knownErrorType(program)
        .hasAnyUp = false
        .hasLists = false
        .sealed.clear()
        for ref implementation in program.interfaces.items
        {
            let layout = program.types.interfaceOf(implementation.goal)
            if hasAttribute(program, ref program.symbols[layout.symbol].attributes, "SelfContained")
            {
                let owner = program.types.plainOf(program.symbols[implementation.owner].type)
                if .sealed.tryFind(owner) == null
                {
                    .sealed.add(owner, implementation.goal)
                }
            }
        }

        .globals.clear()
        for ref symbol in program.symbols where symbol.kind == .Global and
                                                symbol.state == .Done and
                                                symbol.type != Native.Invalid and
                                                moduleOf(program, symbol.unit) != RuntimeModule
        {
            let type = types.plainOf(symbol.type)
            if not .globals.contains(type)
            {
                .globals.add(type)
            }
        }

        reset(ref .firstHeir, types.structs.count, NoValue)
        .heirs.clear()
        reset(ref .isReset, types.structs.count, false)
        for ref layout, i in types.structs
        {
            .isReset[i] = layout.state == .Done and
                          layout.type != Native.Invalid and
                          lifetimeOf(program, layout.type) & .Drop != .Zero

            // A table of handles finds an object, and does not keep it: what `Handle` finds is asked for again each time.
            let name    = layout.symbol != 0 ? program.names.get(program.symbols[layout.symbol].name) : ""
            let isTable = name == "HandleSlot"

            // The address in a lock is what the system keeps of it.
            let isLock = (Utf8.startsWith(name, "Mutex") or name == "RWLock" or name == "Condition") and moduleOf(program, program.symbols[layout.symbol].unit) == RuntimeModule

            // Strict code makes nothing of an address without a type. A field of other code still tells what it is given.
            let isStrict = layout.symbol != 0 and program.units[program.symbols[layout.symbol].unit].isStrict
            for k in layout.firstField until layout.firstField + layout.fieldCount
            {
                .isHandled[k] = isTable
                .uses[k]      = isTable or isLock ? AddressUse.None : useOf(program, ref types.fields[k], owners[i], isStrict, allocator)
                .hasAnyUp     = .hasAnyUp or .uses[k] == .Up
                .hasLists     = .hasLists or .uses[k] == .Owned and TypeTable.isAggregate(types.kindOf(types.plainOf(types.fields[k].type)))
            }

            if layout.state != .Done
            {
                continue
            }

            // Only a cast goes from a part to its whole struct, and only from a part that tells the type of the whole.
            for k in layout.firstField until layout.firstField + layout.fieldCount
            {
                let base = types.plainOf(types.fields[k].type)
                if not types.fields[k].isUsing or types.kindOf(base) != .Struct
                {
                    continue
                }

                let part = types.structIndex(base)
                .heirs.add({cast(u32, i), .firstHeir[part]})
                .firstHeir[part] = cast(u32, .heirs.count) - 1
            }
        }
    }

    // Returns whether the facts are about all the structs of the program.
    mtd const isComplete(program: *const Program)->bool => .uses.count == program.types.fields.count and .isReset.count == program.types.structs.count

    // Returns whether the objects of a type show their owner.
    mtd const hasUp(program: *const Program, type: TypeId)->bool
        where never writes
    {
        let types = ref program.types
        let item  = types.plainOf(type)
        let kind  = types.kindOf(item)
        if kind != .Struct and kind != .Record
        {
            return false
        }

        let layout = types.structOf(item)
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            if .uses[i] == .Up or types.fields[i].isUsing and .hasUp(program, types.fields[i].type)
            {
                return true
            }
        }

        return false
    }

    // Returns whether a value of a type has its default value once it is moved. Another one keeps what is left there, and nobody reads it.
    mtd const isResetByMove(types: *const TypeTable, type: TypeId)->bool
    {
        let item = types.plainOf(type)
        let kind = types.kindOf(item)
        return kind == .Array ? .isResetByMove(types, types.get(item).element) : (kind == .Struct or kind == .Record) and .isReset[types.structIndex(item)]
    }

    // Returns what the address in a field means for its struct.
    mtd const useOf(field: u32)->AddressUse => .uses[field]

    #[Swag.Inline]
    mtd const finds(field: u32)->bool => .isHandled[field]
}

// Returns the interface `Swag.IAllocator`, whose objects stay as long as what they gave.
func findAllocator(program: *Program)->TypeId
    where ends program.names
{
    let space = program.find(RootSymbol, program.names.intern("Swag"))
    let id    = space != 0 ? program.find(space, program.names.intern("IAllocator")) : 0_u32
    return id != 0 ? program.symbols[id].type : 0
}

// Returns whether nothing ends what an address of a type shows: code, the description of a type, which is there for the whole program,
// and an allocator, which stays as long as what it gave.
func staysAlways(types: *const TypeTable, type, allocator: TypeId)->bool
{
    let record = types.get(types.plainOf(type))
    switch record.kind
    {
    case .Function:
        return true

    case .Interface:
        return allocator != 0 and record.index == types.get(allocator).index     // Whether it is `maybe` or not

    case .Pointer:
        return types.infoType != Native.Invalid and startsWith(types, record.element, types.infoType)

    default:
        return false
    }
}

private func useOf(program: *Program, field: *const Field, isInOwner, isStrict: bool, allocator: TypeId)->AddressUse
{
    let types = ref program.types
    let type  = types.plainOf(field.type)
    let kind  = types.kindOf(type)
    var item  = field.uses
    while item != 0
    {
        let use = ref program.attributeUses[item - 1]
        switch use.known != 0 ? program.names.get(use.known) : ""
        {
        case "Owns": return .Owned
        case "View": return .View
        case "Up":   return .Up
        default:     item = use.previous
        }
    }

    if staysAlways(types, type, allocator) or isStrict and isBareAddress(types, type)
    {
        return .None
    }

    switch kind
    {
    case .Pointer, .BlockPointer: return isInOwner ? .Owned : .View

    case .Slice, .CString, .String,
         .Any, .Interface:
        return .View

    default: return .None
    }
}

// Returns whether a field says if it owns, shows or points back.
func hasMark(program: *const Program, field: *const Field)->bool
{
    var item = field.uses
    while item != 0
    {
        let use = ref program.attributeUses[item - 1]
        if use.known != 0 and Slice.contains(["Owns", "View", "Up"], program.names.get(use.known))
        {
            return true
        }

        item = use.previous
    }

    return false
}

// Returns whether a value of a type starts with one of another type, or is one.
func startsWith(types: *const TypeTable, type, base: TypeId)->bool
{
    let goal = types.plainOf(base)
    var item = types.plainOf(type)
    for
    {
        if item == goal
        {
            return true
        }

        let kind = types.kindOf(item)
        if kind != .Struct and kind != .Record
        {
            return false
        }

        let layout = types.structOf(item)
        if layout.fieldCount == 0 or types.fields[layout.firstField].offset != 0
        {
            return false
        }

        item = types.plainOf(types.fields[layout.firstField].type)
    }

    return false
}

// Stands for an offset that nothing tells.
const AnyOffset = Swag.U64.Max

// Stands for the bytes of a text, among the types that an address can show. A field that is one number of 8 bits is none: only trusted
// code makes a text from its address.
const TextBytes = Swag.U32.Max - 1

internal struct TypeStep
{
    type:      TypeId
    isContent: bool     // It is behind an address
    isOwner:   bool     // It is in a list that owns the objects of its pointers
}

// Holds an address of a type that can lead to an object of another one.
struct TypeWay
{
    word:     AddressWord
    isShown:  bool     // It can show the object, or something that has it
    isPassed: bool     // The addresses behind it can lead there
    isExact:  bool     // What it shows is the object, and nothing else in it can be
}

// Tells what all the addresses of a type have in common, and what they show.
private struct WholeWord
{
    word:         AddressWord
    first, count: u32     // The types that they show, in the list of all of them
}

// Tells where a part of a value is once the elements of its long arrays are not told apart.
struct SharedPlace
{
    first: u64     // Where it is, or the same place in the first element
    start: u64     // Where the first element of the outermost of these arrays is
    size:  u64     // Size of this element
    end:   u64     // Where this array ends, or zero when there is none
}

// Holds what values have inside. All of what a type has is found once, whatever is asked of it first.
// Added to the module of an interface: the modules that have its methods are not known.
const OpenModule = 0x40000000_u32

private const UnseenPart = 0xFFFFFFFF_u64

private struct TypeFinds
{
    known: MarkTable     // By type: 1 once what it has is in `items`, and 2 when it can have anything
    items: MarkTable     // By type and type inside
    blocks: MarkTable    // By type and type inside, when it comes as the elements of a block or of an array
}

impl TypeFinds
{
    mtd clear()
    {
        .known.clear()
        .blocks.clear()
        .items.clear()
    }
}

// Answers the questions about types of one thread, each one once.
struct MemoryTypes
{
    private
    {
        program:   maybe *const Program
        facts:     maybe *const StructFacts
        owned:     TypeFinds     // What a value has inside, itself included
        content:   TypeFinds     // The same, behind the addresses that it owns
        reached:   TypeFinds     // The same, behind every address
        met:       TypeFinds     // The same, and what the tables of handles find
        ended:     TypeFinds     // The same as `owned`, for an object that can only start with the type
        seen1:     TypeFinds     // As `content` and `ended`, with only what the module `seenBy` can name
        seen2:     TypeFinds
        seenBy:    u32 = NoModule
        viewer:    u32 = NoModule     // Module whose code is judged, unless it can name each larger struct
        viewedBy:  u32 = NoModule     // The same, whatever it can name
        isSeen:    bool          // The search leaves out what `seenBy` cannot name, in place of what `viewer` cannot
        hasUnseen: bool          // It left out something
        viewing:   HashTable!{u32, bool}
        unions:    HashTable!{u32, bool}     // Whether a value of a type has a tagged union
        longs:     Array!{u8}     // By type: 1 when a value has a long array, 2 when it has none, and 0 as long as this is not known
        shares:    MarkTable      // By type and offset: the place in `shared`
        shared:    Array!{SharedPlace}
        whole:     MarkTable     // By type: the place in `wholes`
        wholes:    Array!{WholeWord}
        targets:   Array!{TypeId}
        seen:      MarkTable     // Types of a search, twice their number, with one more for the content
        waiting:   Array!{TypeStep}
        listed:    MarkTable     // By type: the place of its addresses in `words`
        hiding:    MarkTable     // By type: whether it has a closure in a field without a mark
        having:    MarkTable     // By type: whether it has a closure
        hidingAll: MarkTable     // By type: whether it has one, or leads to one
        words:     Array!{AddressWord}
        placed:    MarkTable     // By type and offset: the place of the address in `facts`
        found:     Array!{AddressWord}
        alike:     MarkTable     // By type: 1 when its regions can share the list of their words
    }
}

impl MemoryTypes
{
    mtd start(program: *const Program, facts: *const StructFacts)
        where .facts keeps facts
        where .program keeps program
    {
        if .program != program
        {
            .owned.clear()
            .content.clear()
            .reached.clear()
            .met.clear()
            .ended.clear()
            .seen1.clear()
            .seen2.clear()
            .seenBy = NoModule
            .viewer   = NoModule
            .viewedBy = NoModule
            .viewing.clear()
            .unions.clear()
            .longs.clear()
            .shares.clear()
            .shared.clear()
            .whole.clear()
            .wholes.clear()
            .targets.clear()
            .listed.clear()
            .hiding.clear()
            .hidingAll.clear()
            .having.clear()
            .words.clear()
            .placed.clear()
            .found.clear()
            .alike.clear()
        }

        .program = program
        .facts   = facts
    }

    // Tells whose code is judged. What a module cannot name is judged where it is known: at the calls of the function.
    mtd view(module: u32)
    {
        if module == .viewedBy
        {
            return
        }

        .viewedBy = module
        var viewer = NoModule
        for ref heir in .facts!.heirs where viewer == NoModule and .isHiddenFrom(module, heir.item)
        {
            viewer = module
        }

        if viewer != .viewer
        {
            .owned.clear()
            .content.clear()
            .reached.clear()
            .met.clear()
            .ended.clear()
            .viewer = viewer
        }
    }

    // Returns what the mark of a field, or its type, says.
    mtd const useOf(field: u32)->AddressUse => .facts!.useOf(field)

    // Returns whether some type implements an interface marked `Swag.SelfContained`.
    mtd const hasSealedTypes()->bool => .facts!.sealed.count != 0

    // Returns an interface marked `Swag.SelfContained` that a type implements, or `Invalid`.
    mtd const sealedInterfaceOf(type: TypeId)->TypeId
    {
        let found = .facts!.sealed.tryFind(type)
        return found == null ? Native.Invalid : found.value
    }

    // Returns whether a type is an interface whose implementations show nothing that their holder owns.
    mtd const isSealed(type: TypeId)->bool
    {
        if type == Native.Invalid
        {
            return false
        }

        let program = unwrap .program
        let plain   = program.types.plainOf(type)
        if program.types.kindOf(plain) != .Interface
        {
            return false
        }

        let layout = program.types.interfaceOf(plain)
        return hasAttribute(program, ref program.symbols[layout.symbol].attributes, "SelfContained")
    }

    // Returns whether a value of `type` has one of type `item` inside, by itself or through what it owns.
    //
    // A type that is not known has everything inside, and is everywhere.
    mtd holds(type, item: TypeId)->bool
        where ends .waiting => .find(ref .owned, type, item, false, false, false)

    // Returns whether a value of `type` is one of type `item`, or has one in its own bytes.
    mtd const hasInline(type, item: TypeId)->bool
    {
        let types  = ref .program!.types
        let first  = types.plainOf(type)
        let record = types.get(first)
        if first == types.plainOf(item)
        {
            return true
        }

        switch record.kind
        {
        case .Array:
            return .hasInline(record.element, item)

        case .Struct, .Record:
            let layout = types.structOf(first)
            for i in layout.firstField until layout.firstField + layout.fieldCount
            {
                if .hasInline(types.fields[i].type, item)
                {
                    return true
                }
            }

            return false

        default:
            return false
        }
    }

    // Returns the same for what a value owns behind an address, the value itself left out.
    mtd ownsInside(type, item: TypeId)->bool
        where ends .waiting => .find(ref .content, type, item, true, false, false)

    // Returns the same for several values of type `item` in a row, which is what a slice shows.
    mtd ownsBlock(type, item: TypeId)->bool
        where ends .waiting
    {
        if .isOpaque(type) or .isOpaque(item)
        {
            return true
        }

        discard .ownsInside(type, item)
        let types = ref .program!.types
        let first = types.plainOf(type)
        return .content.known.find(first) == 2 or .content.blocks.contains(cast(u64, first) << 32 | types.plainOf(item))
    }

    // Returns whether a value owns a block of whole numbers, in which trusted code can put any object.
    mtd ownsNumbers(type: TypeId)->bool
        where ends .waiting => .ownsInside(type, Native.U8) or
                               .ownsInside(type, Native.U16) or
                               .ownsInside(type, Native.U32) or
                               .ownsInside(type, Native.U64)

    // Returns whether a function that has a value of `type` can find one of type `item`, by a handle too.
    mtd reaches(type, item: TypeId)->bool
        where ends .waiting => .find(ref .met, type, item, true, true, true)

    // Returns whether the addresses of a value can lead to one of type `item`, whoever owns it.
    mtd leadsTo(type, item: TypeId)->bool
        where ends .waiting => .find(ref .reached, type, item, true, true, false)

    // Returns whether the addresses of a value can lead to one without a type, behind which anything can be.
    mtd leadsToUnknown(type: TypeId)->bool
        where ends .waiting
    {
        discard .leadsTo(type, type)
        return .isOpaque(type) or .reached.known.find(.program!.types.plainOf(type)) == 2
    }

    // Returns whether an object that starts with a value of `type` has one of type `item` inside, or is one.
    mtd endsWith(type, item: TypeId)->bool
        where ends .waiting => .find(ref .ended, type, item, false, false, true)

    // Returns whether something runs at the end of the values of a type.
    mtd const hasRelease(type: TypeId)->bool => .facts!.isResetByMove(ref .program!.types, type)

    // Returns whether a value of a type cannot be read once it is moved.
    mtd const isLost(type: TypeId)->bool => .hasObject(type) or not .facts!.isResetByMove(ref .program!.types, type)

    // Returns whether a type has an object of its own, which it does not have any more once it moves. A collection that moves is
    // empty, and one can still use it.
    mtd const hasObject(type: TypeId)->bool
    {
        let program = unwrap .program
        let types   = ref program.types
        let first   = types.plainOf(type)
        let record  = types.get(first)
        switch record.kind
        {
        case .Array:
            return .hasObject(record.element)

        case .Struct, .Record:
            let layout = types.structOf(first)
            for i in layout.firstField until layout.firstField + layout.fieldCount
            {
                let kind    = types.kindOf(types.fields[i].type)
                let isOwned = kind == .Pointer and .facts!.useOf(i) == .Owned
                if isOwned or TypeTable.isAggregate(kind) and .hasObject(types.fields[i].type)
                {
                    return true
                }
            }

            return false

        default:
            return false
        }
    }

    // Returns whether a value of a type has a tagged union inside, by itself.
    mtd hasUnion(type: TypeId)->bool
    {
        let types  = ref .program!.types
        let first  = types.plainOf(type)
        let record = types.get(first)
        if record.kind == .Array
        {
            return .hasUnion(record.element)
        }

        if record.kind != .Struct and record.kind != .Record
        {
            return false
        }

        let answer = .unions.tryFind(first)
        if answer != null
        {
            return answer.value
        }

        let layout = types.structOf(first)
        var result = record.flags & .Union and layout.tag != Native.Invalid
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            result = result or .hasUnion(types.fields[i].type)
        }

        .unions.add(first, result)
        return result
    }

    // Returns whether a value of a type shows something, by itself or in what it owns.
    mtd hasView(type: TypeId)->bool
    {
        if .isOpaque(type)
        {
            return true
        }

        let types  = ref .program!.types
        let first  = types.plainOf(type)
        let answer = .viewing.tryFind(first)
        if answer != null
        {
            return answer.value
        }

        let result = .searchView(first)
        .viewing.add(first, result)
        return result
    }

    // Looks at each type inside once. A type that leads to itself says nothing of those met on the way: only the answer of the first is kept.
    private mtd searchView(type: TypeId)->bool
        where ends .seen
        where ends .waiting
    {
        let types = ref .program!.types
        .seen.clear()
        .waiting.clear()
        .waiting.add({type, true})
        while not .waiting.isEmpty()
        {
            let first = .waiting.popBack().type
            if .isOpaque(first)
            {
                return true
            }

            let record = types.get(first)
            switch record.kind
            {
            case .Array:
                .waiting.add({types.plainOf(record.element), true})

            case .Struct, .Record:
                if .seen.contains(first)
                {
                    continue
                }

                .seen.set(first, 0)
                let layout = types.structOf(first)
                for i in layout.firstField until layout.firstField + layout.fieldCount
                {
                    let item = types.plainOf(types.fields[i].type)
                    let use  = .facts!.useOf(i)
                    switch types.kindOf(item)
                    {
                    case .Struct, .Record, .Array, .Closure:
                        .waiting.add({item, true})

                    default:

                        // Only trusted code can put a view behind an owned address that has no type.
                        let target = .targetOf(item)
                        if use == .View
                        {
                            return true
                        }
                        else if use == .Owned and not .isOpaque(target)
                        {
                            .waiting.add({types.plainOf(target), true})
                        }
                    }
                }

            case .Pointer, .BlockPointer, .Slice, .CString,
                 .String, .Any, .Interface, .Variadic, .Closure:
                return true

            default:
                break
            }
        }

        return false
    }

    private mtd find(finds: *TypeFinds, type, item: TypeId, isContent, isAny, isOpen: bool)->bool
    {
        if .isOpaque(type) or .isOpaque(item)
        {
            return true
        }

        let types  = ref .program!.types
        let first  = types.plainOf(type)
        let goal   = item == TextBytes ? TextBytes : types.plainOf(item)
        var answer = finds.known.find(first)
        if answer == Swag.U64.Max
        {
            .hasUnseen = false
            answer = .search(ref finds.items, ref finds.blocks, first, isContent, isAny, isOpen) ? 2_u64 : 1
            if .hasUnseen
            {
                finds.items.set(cast(u64, first) << 32 | UnseenPart, 1)
            }

            finds.known.set(first, answer)
        }

        return answer == 2 or finds.items.contains(cast(u64, first) << 32 | goal)
    }

    private mtd search(items, blocks: *MarkTable, type: TypeId, isContent, isAny, isOpen: bool)->bool
    {
        let program = unwrap .program
        let types   = ref program.types
        let facts   = unwrap .facts
        let row     = cast(u64, type) << 32
        .seen.clear()
        .waiting.clear()
        .waiting.add({type, not isContent})
        if isOpen and (types.kindOf(type) == .Struct or types.kindOf(type) == .Record)
        {
            .addHeirs(types.structIndex(type))
        }

        while not .waiting.isEmpty()
        {
            let step   = .waiting.popBack()
            let record = types.get(step.type)
            if step.isContent
            {
                items.set(row | step.type, 1)
                if step.type == Native.U8
                {
                    items.set(row | TextBytes, 1)
                }
            }

            switch record.kind
            {
            case .Array:
                if step.isContent
                {
                    blocks.set(row | types.plainOf(record.element), 1)
                }

                .waiting.add({types.plainOf(record.element), step.isContent, step.isOwner})

            case .Struct, .Record:
                let mark = cast(u64, step.type) << 2 | (step.isContent ? 1_u64 : 0) | (step.isOwner ? 2_u64 : 0)
                if .seen.contains(mark)
                {
                    continue
                }

                .seen.set(mark, 0)
                let layout = types.structOf(step.type)
                for i in layout.firstField until layout.firstField + layout.fieldCount
                {
                    let use  = facts.useOf(i)
                    let kind = types.kindOf(types.plainOf(types.fields[i].type))
                    if kind == .Struct or kind == .Record or kind == .Array
                    {
                        .waiting.add({types.plainOf(types.fields[i].type), step.isContent, step.isOwner or use == .Owned})
                    }
                    else if use == .None
                    {
                        if step.isContent
                        {
                            items.set(row | types.plainOf(types.fields[i].type), 1)
                        }

                        if isAny and isOpen and facts.finds(i) and .follow(types.fields[i].type)
                        {
                            return true
                        }
                    }
                    else
                    {
                        if step.isContent
                        {
                            items.set(row | types.plainOf(types.fields[i].type), 1)
                        }

                        if (isAny or use == .Owned or use == .Unknown) and .followBlock(blocks, row, types.fields[i].type, step.isOwner)
                        {
                            return true
                        }
                    }
                }

            case .Pointer, .BlockPointer, .Slice, .CString,
                 .String, .Any, .Interface, .Variadic, .Closure:

                // The place itself is the address: what a clause names, or an element of a block.
                if (isAny or step.isOwner or step.type == type and isContent) and .followBlock(blocks, row, step.type)
                {
                    return true
                }

            default:
                break
            }
        }

        return false
    }

    // Does the same as `follow`, and notes a type whose values come in a row.
    private mtd followBlock(blocks: *MarkTable, row: u64, type: TypeId, isOwner = false)->bool
    {
        let types  = ref .program!.types
        let target = .targetOf(type)
        if not .isOpaque(target) and types.kindOf(types.plainOf(type)) != .Pointer
        {
            blocks.set(row | types.plainOf(target), 1)
        }

        return .follow(type, isOwner)
    }

    // Goes on with what an address of a type shows. Returns whether this can be anything.
    private mtd follow(type: TypeId, isOwner = false)->bool
    {
        let types  = ref .program!.types
        let target = .targetOf(type)
        if .isOpaque(target)
        {
            return true
        }

        .waiting.add({types.plainOf(target), true, isOwner})
        let kind = types.kindOf(types.plainOf(target))
        if kind == .Struct or kind == .Record
        {
            .addHeirs(types.structIndex(types.plainOf(target)))
        }

        return false
    }

    // Returns whether a value, or what it owns, has an object that the code of a module cannot expect there: only a struct that it cannot name
    // makes the object a part of it.
    mtd hidesFrom(module: u32, type, item: TypeId, isStorage: bool)->bool
        where ends .waiting
    {
        return .hasUnseenPart(module, type, isStorage) and
               not .isOpaque(item) and
               (isStorage ? .endsWith(type, item) : .ownsInside(type, item)) and
               not .findSeen(type, item, isStorage)
    }

    // Returns whether a value, or what it owns, can have an object of a struct that the code of a module cannot name.
    mtd hasUnseenPart(module: u32, type: TypeId, isStorage: bool)->bool
        where ends .waiting
    {
        if .facts!.heirs.isEmpty() or (module & ~OpenModule) >= .program!.modules.count or .isOpaque(type)
        {
            return false
        }

        if .seenBy != module
        {
            .seen1.clear()
            .seen2.clear()
            .seenBy = module
        }

        discard .findSeen(type, type, isStorage)
        return (isStorage ? .seen2 : .seen1).items.contains(cast(u64, .program!.types.plainOf(type)) << 32 | UnseenPart)
    }

    // Returns whether the code of the module knows that a value, or what it owns, has one of type `item`.
    private mtd findSeen(type, item: TypeId, isStorage: bool)->bool
        where ends .waiting
    {
        .isSeen = true
        defer .isSeen = false
        return isStorage ? .find(ref .seen2, type, item, false, false, true) : .find(ref .seen1, type, item, true, false, false)
    }

    // Returns whether a struct is one that a module cannot name, or that another module with an interface of it perhaps cannot.
    private mtd const isHiddenFrom(from, heir: u32)->bool
    {
        let program = unwrap .program
        let isOpen  = from != NoModule and from & OpenModule and (from & ~OpenModule) < program.modules.count
        let module  = isOpen ? from & ~OpenModule : from
        let symbol  = program.types.structs[heir].symbol
        if module >= program.modules.count or symbol == 0
        {
            return false
        }

        let other = moduleOf(program, program.symbols[symbol].unit)
        return other != module and other != NoModule and (isOpen or not Slice.contains(program.modules[module].needs, other))
    }

    // Adds the structs that a cast finds from an address of one of their parts.
    private mtd addHeirs(base: u32)
    {
        let types = ref .program!.types
        let facts = unwrap .facts
        var at    = facts.firstHeir[base]
        while at != NoValue
        {
            let heir = facts.heirs[at].item
            let type = types.structs[heir].type
            if .isHiddenFrom(.isSeen ? .seenBy : .viewer, heir)
            {
                .hasUnseen = true
            }
            else if not .seen.contains(cast(u64, type) << 2 | 1)
            {
                .waiting.add({type, true})
                .addHeirs(heir)
            }

            at = facts.heirs[at].next
        }
    }

    // Returns what an address of a type shows, for the search of a place that has it: a text only shows bytes of texts.
    mtd const goalOf(type, target: TypeId)->TypeId
    {
        let types  = ref .program!.types
        let kind   = types.kindOf(types.plainOf(type))
        let isText = kind == .String or kind == .CString or kind == .Slice and types.plainOf(target) == Native.U8
        return isText ? TextBytes : target
    }

    // Returns whether nothing is known of the values of a type.
    mtd const isOpaque(type: TypeId)->bool => type == Native.Invalid or type == Native.Void

    // Returns the type of what an address of a type shows, or `Invalid`.
    mtd const targetOf(type: TypeId)->TypeId
    {
        let types  = ref .program!.types
        let record = types.get(types.plainOf(type))
        switch record.kind
        {
        case .Pointer, .BlockPointer, .Slice: return record.element == Native.Void ? 0_u32 : types.plainOf(record.element)
        case .Variadic:         return types.plainOf(record.element)
        case .String, .CString: return Native.U8
        default:                return Native.Invalid
        }
    }

    mtd const sizeOf(type: TypeId)->u64 => .isOpaque(type) ? 0_u64 : .program!.types.sizeOf(type)

    // Returns what is common to all the addresses that a value of `type` has.
    mtd anyWord(type: TypeId)->AddressWord
        where ends .targets
        where ends .wholes
        where ends .words
    {
        return .isOpaque(type) ? AddressWord{use: .Unknown} : .wholeOf(type).word
    }

    // Returns whether a value of a type has an address by itself, whoever owns what it shows.
    mtd hasWord(type: TypeId)->bool => .isOpaque(type) or .anyWord(type).use != .None

    // Returns the types that the addresses of a value show, without those that have none.
    mtd targetsOf(type: TypeId)->[..] const TypeId
        where ends .targets
        where ends .wholes
        where ends .words
    {
        if .isOpaque(type)
        {
            return []
        }

        let whole = .wholeOf(type)
        return .targets.toSlice()[whole.first until whole.first + whole.count]
    }

    private mtd wholeOf(type: TypeId)->WholeWord
        where ends .targets
        where ends .wholes
        where ends .words
    {
        let known = .whole.find(type)
        if known != Swag.U64.Max
        {
            return .wholes[known]
        }

        var words: Array!{AddressWord}
        .addWords(type, 0, ref words)
        var result = WholeWord{word: words.isEmpty() ? AddressWord{use: .None} : words[0], first: cast(u32, .targets.count)}
        for word in words
        {
            result.word.use    = result.word.use == word.use ? word.use : .Unknown
            result.word.target = result.word.target == word.target ? word.target : Native.Invalid
            result.word.size   = Math.max(result.word.size, word.size)
            result.word.isList = result.word.isList or word.isList
            result.word.isItem = result.word.isItem or word.isItem
            if word.target != Native.Invalid and not Slice.contains(.targets.toSlice()[result.first until .targets.count], word.target)
            {
                .targets.add(word.target)
            }
        }

        result.count = cast(u32, .targets.count) - result.first
        .whole.set(type, .wholes.count)
        .wholes.add(result)
        return result
    }

    // Returns the address that a value of `type` has at an offset, whose use is `None` when there is a number.
    mtd wordAt(type: TypeId, offset: u64)->AddressWord
        where ends .found
    {
        if offset > Swag.U32.Max
        {
            return .readWord(type, offset)
        }

        let key   = cast(u64, type) << 32 | offset
        let known = .placed.find(key)
        if known != Swag.U64.Max
        {
            return .found[known]
        }

        .placed.set(key, .found.count)
        .found.add(.readWord(type, offset))
        return .found.back()
    }

    private mtd const readWord(type: TypeId, offset: u64, initialUse = AddressUse.View)->AddressWord
    {
        if .isOpaque(type)
        {
            return {offset, 8, Native.Invalid, Native.Invalid, .Unknown}
        }

        let types = ref .program!.types
        var item  = types.plainOf(type)
        var rest  = offset
        var use   = initialUse
        var isList, isItem: bool
        for
        {
            let record = types.get(item)
            let size   = types.sizeOf(record.kind == .Array ? record.element : item)
            rest = size == 0 ? 0_u64 : rest % size
            if record.kind == .Array
            {
                item = types.plainOf(record.element)
                continue
            }

            if record.kind != .Struct and record.kind != .Record
            {
                break
            }

            let layout = types.structOf(item)
            var found  = NoValue
            for i in layout.firstField until layout.firstField + layout.fieldCount
            {
                let field = ref types.fields[i]
                if field.offset <= rest and rest < field.offset + types.sizeOf(field.type)
                {
                    if found != NoValue
                    {
                        // The fields of a union are at the same place.
                        return .readUnionWord(item, offset, rest)
                    }

                    found = i
                }
            }

            if found == NoValue
            {
                return {offset, 8, Native.Invalid, Native.Invalid, .None}
            }

            use    = .facts!.useOf(found)
            rest   -= types.fields[found].offset
            item   = types.plainOf(types.fields[found].type)
            isList = isList or use == .Owned and types.kindOf(item) == .Struct
            isItem = use == .Owned and types.kindOf(item) == .Array
            if use == .None and types.kindOf(item) == .Array and not .facts.finds(found)
            {
                // The field has no address itself, and its elements can.
                use = .View
            }
        }

        let kind = types.storageKind(item)
        if kind == .Closure
        {
            return {offset, 8, Native.Invalid, Native.Invalid, .View}
        }

        let isAddress = TypeTable.isAddress(kind) or TypeTable.isPair(kind)
        let isSecond  = rest != 0 and not TypeTable.isDynamic(kind)
        if not isAddress or kind == .Function or isSecond
        {
            return {offset, 8, item, Native.Invalid, .None}
        }

        return {offset, types.sizeOf(item), item, .targetOf(item), rest != 0 ? AddressUse.None : use, isList and use == .Owned, isItem}
    }

    // Returns the address that the cases of a union have at `rest` in it. There is none when no case has one, as for the two ways to read a
    // number. With a tag, it is a view when each case has a view or no address there: a number owns nothing, and the end of what holds
    // the union ends nothing that such a place shows. Any other mix is unknown.
    private mtd const readUnionWord(item: TypeId, offset, rest: u64)->AddressWord
    {
        let types  = ref .program!.types
        let layout = types.structOf(item)
        let unsure = AddressWord{offset, 8, Native.Invalid, Native.Invalid, .Unknown}
        var result = AddressWord{offset, 8, Native.Invalid, Native.Invalid, .None}
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let field = ref types.fields[i]
            if rest < field.offset or rest >= field.offset + types.sizeOf(field.type)
            {
                continue
            }

            let word = .readWord(field.type, rest - field.offset, .facts!.useOf(i))
            if word.use == .None
            {
                continue
            }

            if word.use != .View or layout.tag == Native.Invalid
            {
                return unsure
            }

            if result.use == .View
            {
                result.target = result.target == word.target ? word.target : Native.Invalid
                result.type   = result.type == word.type ? word.type : Native.Invalid
                result.size   = Math.max(result.size, word.size)
            }
            else
            {
                result        = word
                result.offset = offset
            }
        }

        return result
    }

    // Returns whether the elements of an array are not told apart. An index can then only lead from one of them to another. In a short array of
    // structures that hold a structure, such as a list, an element with an unknown index would else be any part of any of them.
    private mtd const isLongArray(record: *const TypeRecord)->bool
        => record.count > 4 or record.count > 1 and .holdsStruct(record.element)

    // Returns whether a value of a type is a structure with a structure in it, as one that owns a list.
    private mtd const holdsStruct(type: TypeId)->bool
    {
        let types = ref .program!.types
        let item  = types.plainOf(type)
        if types.kindOf(item) != .Struct
        {
            return false
        }

        let layout = types.structOf(item)
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            if types.kindOf(types.plainOf(types.fields[i].type)) == .Struct
            {
                return true
            }
        }

        return false
    }

    // Returns whether a value of a type has an array whose elements are not told apart, outside of a union.
    private mtd hasLongArray(type: TypeId)->bool
        where ends .longs
    {
        if type < .longs.count and .longs[type] != 0
        {
            return .longs[type] == 1
        }

        let types  = ref .program!.types
        let item   = types.plainOf(type)
        let record = deref types.get(item)
        var result: bool
        if record.kind == .Array
        {
            result = .isLongArray(ref record) or .hasLongArray(record.element)
        }
        else if (record.kind == .Struct or record.kind == .Record) and not (record.flags & .Union)
        {
            let layout = types.structOf(item)
            for i in layout.firstField until layout.firstField + layout.fieldCount
            {
                let kind = types.kindOf(types.plainOf(types.fields[i].type))
                result = result or (kind == .Struct or kind == .Record or kind == .Array) and .hasLongArray(types.fields[i].type)
            }
        }

        if type >= .longs.count
        {
            .longs.resize(2 * (cast(u64, type) + 1))
        }

        .longs[type] = result ? 1_u8 : 2_u8
        return result
    }

    // Returns where the part of a value at an offset is. All the elements of a long array have the place of the first one.
    mtd sharedPlace(type: TypeId, offset: u64)->SharedPlace
        where ends .longs
        where ends .shared
    {
        let plain = SharedPlace{first: offset}
        if type == Native.Invalid or offset == AnyOffset or .isOpaque(type) or not .hasLongArray(type)
        {
            return plain
        }

        let key   = cast(u64, type) << 32 ^ offset
        let known = offset <= Swag.U32.Max ? .shares.find(key) : Swag.U64.Max
        if known != Swag.U64.Max
        {
            return .shared[known]
        }

        let result = .readShared(type, offset)
        if offset <= Swag.U32.Max
        {
            .shares.set(key, .shared.count)
            .shared.add(result)
        }

        return result
    }

    private mtd readShared(type: TypeId, offset: u64)->SharedPlace
    {
        let plain = SharedPlace{first: offset}
        let types = ref .program!.types
        var item  = types.plainOf(type)
        let width = types.sizeOf(item)
        if width == 0
        {
            return plain
        }

        var rest   = offset % width
        var base   = offset - rest
        var result = plain
        for
        {
            let record = types.get(item)
            if record.kind == .Array
            {
                let size = types.sizeOf(record.element)
                if size == 0
                {
                    break
                }

                if .isLongArray(record)
                {
                    if result.end == 0
                    {
                        result.start = base
                        result.size  = size
                        result.end   = base + record.count * size
                    }
                }
                else
                {
                    base += rest - rest % size
                }

                rest %= size
                item = types.plainOf(record.element)
                continue
            }

            if record.kind != .Struct and record.kind != .Record or record.flags & .Union
            {
                break
            }

            let layout = types.structOf(item)
            var found  = NoValue
            for i in layout.firstField until layout.firstField + layout.fieldCount
            {
                let field = ref types.fields[i]
                if field.offset <= rest and rest < field.offset + types.sizeOf(field.type)
                {
                    found = i
                    break
                }
            }

            if found == NoValue
            {
                break
            }

            base += types.fields[found].offset
            rest -= types.fields[found].offset
            item = types.plainOf(types.fields[found].type)
        }

        result.first = base + rest
        return result
    }

    // Returns whether a number of steps of some size leads, from an offset of a value, to another element of a long array.
    mtd isIndex(type: TypeId, offset, step: u64)->bool
        where ends .longs
    {
        if type == Native.Invalid or
           offset == AnyOffset or
           step == 0 or
           .isOpaque(type) or
           not .hasLongArray(type)
        {
            return false
        }

        let types = ref .program!.types
        var item  = types.plainOf(type)
        let width = types.sizeOf(item)
        var rest  = width != 0 ? offset % width : 0_u64
        for
        {
            let record = types.get(item)
            if record.kind == .Array
            {
                let size = types.sizeOf(record.element)
                if .isLongArray(record) and size != 0 and step % size == 0
                {
                    return true
                }

                rest = size != 0 ? rest % size : 0_u64
                item = types.plainOf(record.element)
                continue
            }

            if record.kind != .Struct and record.kind != .Record or record.flags & .Union
            {
                return false
            }

            let layout = types.structOf(item)
            var found  = NoValue
            for i in layout.firstField until layout.firstField + layout.fieldCount
            {
                let field = ref types.fields[i]
                if field.offset <= rest and rest < field.offset + types.sizeOf(field.type)
                {
                    found = i
                    break
                }
            }

            if found == NoValue
            {
                return false
            }

            rest -= types.fields[found].offset
            item = types.plainOf(types.fields[found].type)
        }
    }

    // Returns whether a type is an array of elements of another one, or an array of such arrays.
    mtd const isArrayOf(type, element: TypeId)->bool
    {
        let types = ref .program!.types
        let goal  = types.plainOf(element)
        var item  = types.plainOf(type)
        while types.kindOf(item) == .Array
        {
            item = types.plainOf(types.get(item).element)
            if item == goal
            {
                return true
            }
        }

        return false
    }

    // Returns whether a value of a type has a closure in a field without a mark: nothing in the type says that it shows something.
    mtd hidesClosure(type: TypeId)->bool
        where ends .hiding
    {
        if .isOpaque(type)
        {
            return false
        }

        var known = .hiding.find(type)
        if known == Swag.U64.Max
        {
            var places: Array!{u64}
            .listHidden(type, 0, ref places)
            known = places.isEmpty() ? 0_u64 : 1
            .hiding.set(type, known)
        }

        return known != 0
    }

    // Returns whether a value of a type has, or leads to, a closure in a field without a mark.
    mtd leadsToHidden(type: TypeId)->bool
        where ends .hidingAll
        where ends .hiding
    {
        if .isOpaque(type)
        {
            return false
        }

        let types = ref .program!.types
        let first = types.plainOf(type)
        let known = .hidingAll.find(first)
        if known != Swag.U64.Max
        {
            return known != 0
        }

        var seen:    MarkTable
        var waiting: Array!{TypeId}
        var isFound: bool
        waiting.add(first)
        while not waiting.isEmpty() and not isFound
        {
            let item = types.plainOf(waiting.popBack())
            if .isOpaque(item) or not seen.add(item, 1)
            {
                continue
            }

            isFound = .hidesClosure(item)
            let record = types.get(item)
            switch record.kind
            {
            case .Struct, .Record:
                let layout = types.structOf(item)
                for i in layout.firstField until layout.firstField + layout.fieldCount
                {
                    waiting.add(types.fields[i].type)
                }

            case .Array:
                waiting.add(record.element)

            default:
                if TypeTable.isAddress(record.kind)
                {
                    waiting.add(record.element)
                }
            }
        }

        .hidingAll.set(first, isFound ? 1_u64 : 0)
        return isFound
    }

    // Returns whether a type is a closure, or a value of the runtime that has one, as `Swag.MovedFunc`.
    mtd const isClosure(type: TypeId)->bool
    {
        let types  = ref .program!.types
        let record = types.get(types.plainOf(type))
        if record.kind != .Struct
        {
            return record.kind == .Closure
        }

        let layout = types.structOf(types.plainOf(type))
        if layout.symbol == 0 or
           layout.fieldCount == 0 or
           moduleOf(.program, .program.symbols[layout.symbol].unit) != RuntimeModule
        {
            return false
        }

        return types.kindOf(types.plainOf(types.fields[layout.firstField].type)) == .Closure
    }

    // Returns whether a value of a type has a closure, with a mark or not. An unknown type can have one.
    mtd hasClosure(type: TypeId)->bool
        where ends .having
    {
        if type == Native.Invalid or .isClosure(type)
        {
            return true
        }

        let types  = ref .program!.types
        let item   = types.plainOf(type)
        let record = types.get(item)
        if record.kind == .Array
        {
            return .hasClosure(record.element)
        }

        if record.kind != .Struct and record.kind != .Record
        {
            return false
        }

        let known = .having.find(item)
        if known != Swag.U64.Max
        {
            return known != 0
        }

        let layout = types.structOf(item)
        var isFound: bool
        for i in layout.firstField until layout.firstField + layout.fieldCount where not isFound
        {
            isFound = .hasClosure(types.fields[i].type)
        }

        .having.set(item, isFound ? 1_u64 : 0)
        return isFound
    }

    // Returns whether a field has a closure, and no mark.
    mtd const isUnmarked(field: u32)->bool
    {
        return .isClosure(.program!.types.fields[field].type) and .facts!.useOf(field) == .None
    }

    // Adds the places of these closures. Those of an array are not told apart.
    mtd const listHidden(type: TypeId, offset: u64, places: *Array!{u64})
        where ends places
    {
        let types  = ref .program!.types
        let item   = types.plainOf(type)
        let record = types.get(item)
        switch record.kind
        {
        case .Array:
            if record.count
            {
                .listHidden(record.element, AnyOffset, places)
            }

        case .Struct, .Record:
            if .isClosure(type)
            {
                return
            }

            let layout = types.structOf(item)
            for i in layout.firstField until layout.firstField + layout.fieldCount
            {
                let field = ref types.fields[i]
                let place = shifted(offset, field.offset)
                let kind  = types.kindOf(types.plainOf(field.type))
                if .isUnmarked(i)
                {
                    places.add(place)
                }
                else if kind == .Struct or kind == .Record or kind == .Array
                {
                    .listHidden(field.type, place, places)
                }
            }

        default:
            break
        }
    }

    // Finds the addresses of a type, each one once. Returns where they start in `words`, in the high half, and how many there are.
    mtd placeWords(type: TypeId)->u64
        where ends .words
    {
        let known = .listed.find(type)
        if known != Swag.U64.Max
        {
            return known
        }

        let first = .words.count
        .listWords(type, 0, ref .words)
        let result = first << 32 | (.words.count - first)
        .listed.set(type, result)
        return result
    }

    // Returns whether a type has no address, and nothing that is unknown.
    mtd isWordless(type: TypeId)->bool
        where ends .words
    {
        return not .isOpaque(type) and .placeWords(type) & 0xFFFFFFFF == 0
    }

    // Returns one of the addresses that `placeWords` found.
    #[Swag.Inline]
    mtd const wordOf(index: u64)->AddressWord => .words[index]

    // Adds the addresses that a value of `type` has at `offset`. Those of a long array are not told apart.
    mtd addWords(type: TypeId, offset: u64, words: *Array!{AddressWord})
        where ends .words
        where ends words
    {
        let known = .placeWords(type)
        let first = known >> 32
        for i in first until first + (known & 0xFFFFFFFF)
        {
            var word = .words[i]
            word.offset = shifted(word.offset, offset)
            words.add(word)
        }
    }

    // Tells whether an address can lead to an object of type `goal`.
    mtd wayOf(word: AddressWord, goal: TypeId)->TypeWay
        where ends .waiting
    {
        let isAny  = goal == Native.Invalid or word.target == Native.Invalid
        let isGoal = word.target == (goal == TextBytes ? Native.U8 : goal)
        return {
            word,
            word.use != .Owned and
            (isAny or
             isGoal or
             .holds(word.target, goal) or
             .ownsInside(word.target, goal)),
            isAny or .leadsTo(word.target, goal),
            isGoal and goal != Native.Invalid and not .ownsInside(word.target, goal)}
    }

    // Tells whether the regions of a type can share the list of their words. An address without a type shows not the same thing from one
    // region to the next.
    mtd isShareable(type: TypeId)->bool
        where ends .words
    {
        let known = .alike.find(type)
        if known != Swag.U64.Max
        {
            return known != 0
        }

        let words   = .placeWords(type)
        var isTold  = true
        var isSome  = false
        var isFixed = (words & 0xFFFFFFFF) <= MaxWords
        for i in words >> 32 until (words >> 32) + (words & 0xFFFFFFFF) where .words[i].use != .None
        {
            isTold  = isTold and .words[i].target != Native.Invalid
            isSome  = isSome or .words[i].target != Native.Invalid
            isFixed = isFixed and .words[i].offset != AnyOffset
        }

        let result = isTold or isSome and isFixed
        .alike.set(type, result ? 1_u64 : 0)
        return result
    }

    private mtd const listWords(type: TypeId, offset: u64, words: *Array!{AddressWord}, isUnion = false)
        where ends words
    {
        const MaxElements = 8_u64
        const MaxWords    = 64_u64
        let types  = ref .program!.types
        let item   = types.plainOf(type)
        let record = types.get(item)
        switch record.kind
        {
        case .Array:
            if not record.count
            {
                return
            }

            // One element tells what they all have when their places are not told apart.
            let first = words.count
            let isAny = offset == AnyOffset or isUnion and record.count > MaxElements
            .listWords(record.element, isAny ? AnyOffset : offset, words, isUnion)
            if not isUnion and .isLongArray(record)
            {
                return
            }

            if isAny
            {
                return
            }

            if (words.count - first) * record.count > MaxWords
            {
                for i in first until words.count
                {
                    words[i].offset = AnyOffset
                }

                return
            }

            let size = types.sizeOf(record.element)
            for i in 1 until record.count
            {
                .listWords(record.element, offset + i * size, words, isUnion)
            }

        case .Struct, .Record:
            let layout = types.structOf(item)
            for i in layout.firstField until layout.firstField + layout.fieldCount
            {
                let field = ref types.fields[i]
                let place = offset == AnyOffset ? AnyOffset : offset + field.offset
                let kind  = types.kindOf(types.plainOf(field.type))
                if kind == .Struct or kind == .Record or kind == .Array or kind == .Closure and .facts!.useOf(i) != .None
                {
                    let start = words.count
                    .listWords(field.type, place, words, isUnion or record.flags & .Union)
                    if kind != .Closure and .facts!.useOf(i) == .Owned
                    {
                        markList(words, start, kind == .Array)
                    }
                }
                else if .facts!.useOf(i) != .None
                {
                    words.add({place, types.sizeOf(field.type), field.type, .targetOf(field.type), .facts.useOf(i)})
                }
            }

        case .Closure:

            // What it captured has no type here: each address of it can be anywhere.
            for i in types.sizeOf(item) / 8
            {
                words.add({offset == AnyOffset ? AnyOffset : offset + i * 8, 8, Native.Invalid, Native.Invalid, .View})
            }

        default:
            let kind = types.storageKind(item)
            if (TypeTable.isAddress(kind) or TypeTable.isPair(kind)) and kind != .Function
            {
                words.add({offset, types.sizeOf(item), item, .targetOf(item), .View})
            }
        }
    }
}

// Tells that the addresses from `start` on are the ones of a list, or the pointers of an array, that owns its objects.
private func markList(words: *Array!{AddressWord}, start: u64, isArray: bool)
{
    for i in start until words.count
    {
        let word = ref words[i]
        word.isList = word.isList or not isArray and word.use == .Owned
        if isArray and word.use == .View
        {
            word.use    = .Owned
            word.isItem = true
        }
    }
}
