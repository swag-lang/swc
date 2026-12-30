#global internal
#global namespace Semantic

using Core

// Holds the descriptions of the types that the program can look at while it runs.
//
// Each one is a record of the module data, laid out as the runtime declares it: its offsets come from the
// declarations this compiler is built with. An `any` holds the address of one beside the address of its value.
struct TypeInfoTable
{
    offsets: HashTable!{u64, u64}        // Place of the description of each type, whose key [[keyOf]] gives
    types:   HashTable!{u64, u64}        // Key of the type of each description
    hashes:  HashTable!{u32, TypeId}     // Type that has each hash
    order:   Array!{u64}                 // Keys of the described types, in the order they were met
    ranks:   HashTable!{u64, u64}        // What [[rankOf]] gives for these keys
    roots:   HashTable!{u32, TypeId}     // Type that stands for each generic struct
    waiting: Array!{u64}                 // Those whose size or fields were not known yet
    guessed: Array!{u64}                 // Those that depend on a condition being evaluated
    count:   u64                         // Number of types of `order` whose description was completed
    isBusy:  bool                        // A description is being completed
}

impl TypeInfoTable
{
    // Forgets every description.
    mtd clear()
    {
        .offsets.clear()
        .types.clear()
        .hashes.clear()
        .roots.clear()
        .ranks.clear()
        .order.clear()
        .waiting.clear()
        .guessed.clear()
        .count  = 0
        .isBusy = false
    }
}

// Marks the description that an `any` has when nothing can write the value it refers to.
const ReadOnlyKey = 1_u64 << 32

// What the program calls to look at types, once it uses them.
const InfoText = """

    namespace Swag
    {
    attr Using(what: typeinfo...)
    func infoOf(value: maybe const any)->maybe typeinfo
    {
    if value == null { return null }
    let words = cast([*] const u64, ref value)
    let slot  = deref cast(*const (*const DynamicStructInfo), words[1] + #offsetof(TypeInfo.unqualified) + 8)
    return slot.runtimeType
    }
    func completeOf(object: maybe *const void, place: u64)->maybe const any
    {
    if object == null { return null }
    let slot = deref cast(*const (maybe *const DynamicStructInfo), cast(u64, object) + place)
    if slot == null { return null }
    let words = [cast(u64, object) + place - slot.offset, cast(u64, slot.type)]
    return deref cast(*const maybe const any, ref words)
    }
    func holdsPart(type, part: typeinfo, place, goal: u64)->bool
    {
    if type == part and place == goal { return true }
    if type.kind != .Struct { return false }
    let lent = cast(*const TypeInfoStruct, cast(*const void, type)).usingFields
    if lent == null { return false }
    for i in lent.count
    {
    let inner = lent[i].pointedType()
    if inner == null or inner.kind != .Struct { continue }
    if holdsPart(inner, part, place + lent[i].offset, goal) { return true }
    }
    return false
    }
    func findOwner(type, goal, part: typeinfo, place, object: u64)->u64
    {
    if type == goal and holdsPart(type, part, place, object) { return place }
    if type.kind != .Struct { return 0 }
    let lent = cast(*const TypeInfoStruct, cast(*const void, type)).usingFields
    if lent == null { return 0 }
    for i in lent.count
    {
    let inner = lent[i].pointedType()
    if inner == null or inner.kind != .Struct { continue }
    let found = findOwner(inner, goal, part, place + lent[i].offset, object)
    if found != 0 { return found }
    }
    return 0
    }
    func ownerOf(object: maybe *const void, place: u64, part, goal: typeinfo)->u64
    {
    if object == null { return 0 }
    let slot = deref cast(*const (maybe *const DynamicStructInfo), cast(u64, object) + place)
    if slot == null { return 0 }
    return findOwner(slot.type, goal, part, cast(u64, object) + place - slot.offset, cast(u64, object))
    }
    func tableOf(type, goal: typeinfo)->maybe *const void
    {
    if type.kind != .Struct { return null }
    let known = cast(*const TypeInfoStruct, cast(*const void, type)).interfaces
    if known == null { return null }
    for i in known.count
    {
    if known[i].pointedType == goal { return known[i].value }
    }
    return null
    }
    func findInterface(object: u64, type, goal: typeinfo, view: [*] u64, depth = 0)
    {
    if type.kind != .Struct or depth > 8
    {
        return
    }
    let record = cast(*const TypeInfoStruct, cast(*const void, type))
    let known  = record.interfaces
    if known != null
    {
    for i in known.count
    {
    let table = known[i].value
    if known[i].pointedType == goal and table != null
    {
    view[0] = object
    view[1] = cast(u64, table)
    return
    }
    }
    }
    let lent = record.usingFields
    if lent == null or object == 0
    {
        return
    }
    for i in lent.count
    {
    let inner = lent[i].pointedType()
    if inner == null or view[1] != 0 { continue }
    var place = object + lent[i].offset
    var held  = inner
    if inner.kind == .Pointer
    {
    place = deref cast(*const u64, place)
    held  = cast(*const TypeInfoPointer, cast(*const void, inner)).pointedType
    if place == 0 { continue }
    }
    findInterface(place, held, goal, view, depth + 1)
    }
    }
    func plainOf(type: typeinfo)->typeinfo
    {
    if type.kind != .Alias or type.flags & .Strict != .Zero { return type }
    return plainOf(cast(*const TypeInfoAlias, cast(*const void, type)).rawType)
    }
    func lends(type, goal: typeinfo, isWritten: bool, depth = 0)->bool
    {
    if type == goal { return true }
    if type.kind != .Struct or depth > 8 { return false }
    let record = cast(*const TypeInfoStruct, cast(*const void, type))
    let known  = record.interfaces
    if known != null and goal.kind == .Interface
    {
    for i in known.count
    {
    if known[i].pointedType == goal { return true }
    }
    }
    let lent = record.usingFields
    if lent == null { return false }
    for i in lent.count
    {
    let inner = lent[i].pointedType()
    if inner == null { continue }
    var held = inner
    if inner.kind == .Pointer
    {
    if isWritten and inner.flags & .Const != .Zero { continue }
    held = cast(*const TypeInfoPointer, cast(*const void, inner)).pointedType
    }
    if lends(held, goal, isWritten, depth + 1) { return true }
    }
    return false
    }
    // Returns whether a description is the one of its type, and not a copy that a program made.
    func isGenuine(type: typeinfo)->bool
    {
    let slot = cast(u64, cast(*const void, type)) + #offsetof(TypeInfo.unqualified) + 8
    let info = deref cast(*const (*const DynamicStructInfo), slot)
    return cast(maybe *const void, info.runtimeType) == cast(*const void, type)
    }
    func fits(source, target: typeinfo)->bool
    {
    if not isGenuine(source) or not isGenuine(target) { return false }
    let type = plainOf(source)
    var goal = plainOf(target)
    if type == goal { return true }
    if goal.kind == .Alias
    {
    // The strict name of an interface looks for the interface.
    let raw = plainOf(cast(*const TypeInfoAlias, cast(*const void, goal)).rawType)
    if raw.kind == .Interface { goal = raw }
    }
    if type.flags & .Nullable != .Zero and goal.flags & .Nullable == .Zero { return false }
    let isWritten = goal.flags & .Const == .Zero
    let isRead    = isWritten and type.flags & .Const != .Zero
    if goal.kind == .Interface
    {
    let shape = goal.unqualified orelse goal
    if type.kind == .Interface { return not isRead and (type.unqualified orelse type) == shape }
    if type.kind != .Pointer { return lends(type, shape, isWritten) }
    return not isRead and lends(cast(*const TypeInfoPointer, cast(*const void, type)).pointedType, shape, isWritten)
    }
    if type.kind != goal.kind or isRead { return false }
    if type.kind == .Struct { return lends(type, goal, true) }
    if type.kind == .Slice
    {
    return cast(*const TypeInfoSlice, cast(*const void, type)).pointedType ==
    cast(*const TypeInfoSlice, cast(*const void, goal)).pointedType
    }
    if type.kind != .Pointer { return false }
    let part = cast(*const TypeInfoPointer, cast(*const void, type)).pointedType
    let whole = cast(*const TypeInfoPointer, cast(*const void, goal)).pointedType
    return part == whole or whole.kind == .Struct and lends(part, whole, isWritten)
    }
    func holdsType(value: maybe const any, target: typeinfo)->bool
    {
    let type = infoOf(value)
    if type == null { return false }
    if type.kind != .Pointer or type.flags & .PointerTypeInfo != .Zero or plainOf(target).kind == .Pointer { return fits(type, target) }
    let place = cast(u64, value.buffer)
    return deref cast(*const u64, place) != 0 and fits(cast(*const TypeInfoPointer, cast(*const void, type)).pointedType, target)
    }
    func compareTypes(typeA, typeB: maybe typeinfo, how: TypeCmpFlags)->bool
    {
    if typeA == null or typeB == null { return typeA == null and typeB == null }
    let type1 = plainOf(typeA)
    let type2 = plainOf(typeB)
    if type1.kind != type2.kind or type1.sizeof != type2.sizeof { return false }
    let ignored = TypeInfoFlags.Nullable | TypeInfoFlags.RequiresExplicitInit | TypeInfoFlags.ReadOnlyStorage
    if type1.flags & ~ignored != type2.flags & ~ignored { return false }
    if type1.kind == .Native
    {
    let native1 = cast(*const TypeInfoNative, cast(*const void, type1))
    let native2 = cast(*const TypeInfoNative, cast(*const void, type2))
    if native1.nativeKind != native2.nativeKind { return false }
    if native1.nativeKind == .String or native1.nativeKind == .Any { return true }
    }
    if type1.flags & (TypeInfoFlags.Tuple | TypeInfoFlags.Record) != .Zero
    {
    let fields1 = cast(*const TypeInfoStruct, cast(*const void, type1)).fields
    let fields2 = cast(*const TypeInfoStruct, cast(*const void, type2)).fields
    if fields1 == null or fields2 == null { return fields1 == null and fields2 == null }
    if fields1.count != fields2.count { return false }
    for i in fields1.count
    {
    if fields1[i].name() != fields2[i].name() { return false }
    if not compareTypes(fields1[i].pointedType(), fields2[i].pointedType(), how) { return false }
    }
    return true
    }
    return how & .Unscoped != .Strict ? type1.name == type2.name : type1.fullname == type2.fullname
    }
    func printAll(items: ...)
    {
    for item in items { printAny(item) }
    }

    func printAny(value: const any)
    {
    let type = infoOf(value)
    let data = cast(u64, value.buffer)
    if type == null
    {
        return
    }
    if type.flags & .PointerTypeInfo != .Zero
    {
    Swag.print((deref cast(*const typeinfo, data)).name orelse "?")
    return
    }
    if type.kind == .Pointer { Swag.print(deref cast(*const u64, data))
        return
    }
    if type.kind != .Native { Swag.print("?")
        return
    }
    switch cast(*const TypeInfoNative, cast(*const void, type)).nativeKind
    {
    case .S8:     Swag.print(deref cast(*const s8, data))
    case .S16:    Swag.print(deref cast(*const s16, data))
    case .S32:    Swag.print(deref cast(*const s32, data))
    case .S64:    Swag.print(deref cast(*const s64, data))
    case .U8:     Swag.print(deref cast(*const u8, data))
    case .U16:    Swag.print(deref cast(*const u16, data))
    case .U32:    Swag.print(deref cast(*const u32, data))
    case .U64:    Swag.print(deref cast(*const u64, data))
    case .F32:    Swag.print(deref cast(*const f32, data))
    case .F64:    Swag.print(deref cast(*const f64, data))
    case .Bool:   Swag.print(deref cast(*const bool, data))
    case .Rune:   Swag.print(deref cast(*const rune, data))
    case .String: Swag.print(deref cast(*const string, data))
    case .CString:
    let text = deref cast(*const maybe const cstring, data)
    if text != null { Swag.print(cast(string, text)) }
    default:      Swag.print("?")
    }
    }
    }

    """

// Returns whether a type is described by the runtime with a record of a kind.
private struct InfoShape
{
    kind:   Swag.TypeInfoKind     // Kind the record states
    size:   u64        // Size of the record
    record: string     // Struct of the runtime
}

// The first compiler in a bootstrap can still have the older reflection declarations.
#static if #defined(Swag.TypeUnionInfo)
{
    private const UnionInfoSize = #sizeof(Swag.TypeUnionInfo)
    private const UnionInfoFlag = Swag.TypeInfoFlags.TaggedUnion
}
else
{
    private const UnionInfoSize = 0_u64
    private const UnionInfoFlag = Swag.TypeInfoFlags.Zero
}

private func shapeOf(types: *const TypeTable, type: TypeId)->InfoShape
{
    let record = types.get(type)
    if record.strict != 0 and not (record.flags & .Attribute)
    {
        return {.Alias, #sizeof(Swag.TypeInfoAlias), "TypeInfoAlias"}
    }

    switch record.kind
    {
    case .Pointer, .BlockPointer:
        return {.Pointer, #sizeof(Swag.TypeInfoPointer), "TypeInfoPointer"}

    case .Slice:
        return {.Slice, #sizeof(Swag.TypeInfoSlice), "TypeInfoSlice"}

    case .Array where record.flags & .Simd:
        return {.Simd, #sizeof(Swag.TypeInfoSimd), "TypeInfoSimd"}

    case .Array:
        return {.Array, #sizeof(Swag.TypeInfoArray), "TypeInfoArray"}

    case .Struct where types.structOf(type).hasTag:
        // Keep the layout of the struct descriptor shared by all clients.
        return {.Struct, #sizeof(Swag.TypeInfoStruct) + UnionInfoSize, "TypeInfoStruct"}

    case .Struct, .Record:
        return {.Struct, #sizeof(Swag.TypeInfoStruct), "TypeInfoStruct"}

    case .Interface:
        return {.Interface, #sizeof(Swag.TypeInfo), "TypeInfo"}

    case .Variadic:
        let kind = record.flags & .Open ? Swag.TypeInfoKind.Variadic : .TypedVariadic
        return {kind, #sizeof(Swag.TypeInfoVariadic), "TypeInfoVariadic"}

    case .Enum:
        return {.Enum, #sizeof(Swag.TypeInfoEnum), "TypeInfoEnum"}

    case .Function, .Closure:
        return {.Func, #sizeof(Swag.TypeInfoFunc), "TypeInfoFunc"}

    default:
        return {.Native, #sizeof(Swag.TypeInfoNative), "TypeInfoNative"}
    }
}

private func nativeKindOf(kind: TypeKind)->Swag.TypeInfoNativeKind
{
    switch kind
    {
    case .Bool:    return .Bool
    case .Rune:    return .Rune
    case .S8:      return .S8
    case .S16:     return .S16
    case .S32:     return .S32
    case .S64:     return .S64
    case .U8:      return .U8
    case .U16:     return .U16
    case .U32:     return .U32
    case .U64:     return .U64
    case .F32:     return .F32
    case .F64:     return .F64
    case .String:  return .String
    case .CString: return .CString
    case .Any:     return .Any
    default:       return .Void
    }
}

// Returns the type that is described for `type`: a literal has the one it would be stored with.
private func describedType(types: *TypeTable, type: TypeId)->TypeId
{
    switch types.kindOf(type)
    {
    case .CharacterLiteral: return Native.Rune
    case .IntegerLiteral:   return Native.S32
    case .FloatLiteral:     return Native.F32
    case .Array:            return types.withoutFlags(type, .Unnamed)
    default:                return type
    }
}

// Returns whether the size or the fields of a type are being computed.
private func isOpen(program: *const Program, type: TypeId)->bool
{
    var record = program.types.get(type)
    while record.kind == .Array
    {
        record = program.types.get(record.element)
    }

    switch record.kind
    {
    case .Struct:
        let layout = program.types.structs[record.index]
        return layout.state == .Running or layout.isUnset

    case .Enum:
        return program.types.enums[record.index].state == .Running

    default:
        return false
    }
}

// Returns the place of the description of a type in the module data.
//
// Only its size and its hash are written until the program names what the runtime declares: before that,
// nothing can read the rest. An `any` has a description of its own for what nothing can write.
func describe(program: *Program, type: TypeId, isReadOnly = false)->u64
{
    let table = ref program.infos
    let goal  = describedType(ref program.types, type)
    let key   = isReadOnly ? goal | ReadOnlyKey : cast(u64, goal)
    let known = table.offsets.tryFind(key)
    if known != null
    {
        let offset = known.value

        // A condition can read one that another description only reserved.
        completeInfos(program)
        if not table.isBusy and
           not table.waiting.isEmpty() and
           program.library.infoType != Native.Invalid and
           not isOpen(program, goal)
        {
            // Its fields were being computed when it was first needed.
            for waiting, i in table.waiting where waiting == key
            {
                table.waiting.removeAtOrdered(i)
                table.order.add(key)
                program.writeData(offset + #offsetof(Swag.TypeInfo.sizeof), 4, program.types.sizeOf(goal))
                completeInfos(program)
                break
            }
        }

        if not table.isBusy and not table.guessed.isEmpty() and table.guessed.contains(key)
        {
            // More can be known by now.
            table.order.add(table.guessed.toSlice())
            table.guessed.clear()
            completeInfos(program)
        }

        return offset
    }

    if program.library.infoType != Native.Invalid
    {
        // The conditions of its declaration are applied first, and can ask for it.
        discard lifetimeOf(program, goal)
    }

    if not isOpen(program, goal)
    {
        completeType(program, goal)
        let made = table.offsets.tryFind(key)
        if made != null
        {
            return made.value
        }
    }

    if isReadOnly
    {
        // It is a copy of the other one, which must be written first.
        discard describe(program, goal)
        let made = table.offsets.tryFind(key)
        if made != null
        {
            return made.value
        }
    }

    let offset = program.addData(shapeOf(ref program.types, goal).size, 8)
    table.offsets.add(key, offset)
    table.types.add(offset, key)
    table.order.add(key)
    program.writeData(offset + #offsetof(Swag.TypeInfo.sizeof), 4, program.types.sizeOf(goal))
    program.writeData(offset + #offsetof(Swag.TypeInfo.crc), 4, hashOf(program, goal))
    if isOpen(program, goal)
    {
        table.waiting.add(key)
    }

    completeInfos(program)
    return offset
}

// Returns a number that places a described type among the others, whatever the order they were met in.
func rankOf(program: *Program, key: u64)->u64
{
    let known = program.infos.ranks.tryFind(key)
    if known != null
    {
        return known.value
    }

    let type   = cast #wrap (u32, key)
    let hash   = Hash.xxHash64(cast([..] const u8, fullTypeName(program, type).toString()))
    let result = cast(u64, hashOf(program, type)) << 32 | (hash & 0xFFFF_FFFE) | (key >= ReadOnlyKey ? 1 : 0)
    program.infos.ranks.add(key, result)
    return result
}

// Returns a number that no other type of the program has. Being nullable does not change it, so that comparing
// two of them is comparing the types.
private func hashOf(program: *Program, type: TypeId)->u32
{
    let table = ref program.infos
    let plain = program.types.unnamed(program.types.withoutFlags(type, .Maybe))
    var hash  = checksumOf(fullTypeName(program, plain).toString())
    for
    {
        let known = table.hashes.tryFind(hash)
        if known == null
        {
            table.hashes.add(hash, plain)
            return hash
        }

        if known.value == plain
        {
            return hash
        }

        hash += #wrap 1
    }
}

// Returns the CRC-32 of a text, which the runtime gives to names.
private func checksumOf(text: string)->u32
{
    var result = Swag.U32.Max
    for byte in text
    {
        result ^= byte
        for _ in 8
        {
            result = (result >> 1) ^ (result & 1 != 0 ? 0xEDB8_8320_u32 : 0)
        }
    }

    return ~result
}

// Completes the descriptions met so far, unless the program cannot read them.
func completeInfos(program: *Program)
{
    let table = ref program.infos
    if program.library.infoType == Native.Invalid or table.isBusy
    {
        return
    }

    table.isBusy = true
    while table.count < table.order.count
    {
        table.count += 1
        let key = table.order[table.count - 1]
        if isOpen(program, cast #wrap (u32, key))
        {
            table.waiting.add(key)
        }
        else
        {
            settleLifetime(program, key)
            completeInfo(program, key)
            if not hasLifetime(program, cast #wrap (u32, key)) and not table.guessed.contains(key)
            {
                table.guessed.add(key)
            }
        }
    }

    table.isBusy = false
}

// Applies the conditions that the lifetime of a type depends on, before its description is written.
//
// They can read other descriptions, and this one too: until they agree, it tells that a value can be copied.
private func settleLifetime(program: *Program, key: u64)
{
    let type = cast #wrap (u32, key)
    if key >= ReadOnlyKey or
       not TypeTable.isAggregate(program.types.kindOf(type)) or
       program.postponed.isEmpty()
    {
        return
    }

    program.writeData(describe(program, type) + #offsetof(Swag.TypeInfo.flags), 4, cast(u32, Swag.TypeInfoFlags.CanCopy))
    program.infos.isBusy = false
    discard lifetimeOf(program, type)
    program.infos.isBusy = true
}

// Completes the descriptions that waited for the fields of their type, once every type is known. Returns
// whether this gives the program functions to write.
func completeWaiting(program: *Program)->bool
    where ends program.infos.order
{
    let table = ref program.infos
    let count = program.functions.count + program.needed.count
    table.order.add(table.guessed.toSlice())
    table.guessed.clear()
    while not table.waiting.isEmpty()
    {
        // Completing one can complete others, which leave the list too.
        let key    = table.waiting.popBack()
        let type   = cast #wrap (u32, key)
        let offset = table.offsets.find(key).value
        program.writeData(offset + #offsetof(Swag.TypeInfo.sizeof), 4, program.types.sizeOf(type))
        if program.library.infoType != Native.Invalid
        {
            completeInfo(program, key)
        }
    }

    completeInfos(program)
    return program.functions.count + program.needed.count != count
}

// Writes the description of a type. Those it refers to are only reserved.
private func completeInfo(program: *Program, key: u64)
{
    let types = ref program.types
    let type  = cast #wrap (u32, key)
    if key >= ReadOnlyKey
    {
        // It is the one of the type, with one more flag and an identity of its own.
        const Flags = cast(u64, #offsetof(Swag.TypeInfo.flags))
        let plain = describe(program, type)
        let copy  = program.infos.offsets.find(key).value
        let shape = shapeOf(types, type)
        program.copyData(copy, plain, shape.size)
        writeIdentity(program, copy, shape.record)
        program.writeData(copy + Flags, 4, program.readData(plain + Flags, 4) | cast(u32, Swag.TypeInfoFlags.ReadOnlyStorage))
        return
    }

    completeType(program, type)
    let record    = deref types.get(type)
    var body      = Body.forConstants(program, 0, RootSymbol)
    let shape     = shapeOf(types, type)
    let offset    = describe(program, type)
    let name      = program.typeName(type)
    let full      = fullTypeName(program, type)
    let plain     = types.withoutFlags(type, .Const | .Maybe)
    let isInfo    = isInfoPointer(program, type)
    var flags     = Swag.TypeInfoFlags.CanCopy
    let isPointer = record.kind == .Pointer or record.kind == .BlockPointer
    let isStrict  = record.strict != 0 and not (record.flags & .Attribute)
    let isMade    = record.kind == .Function and record.owner != 0 and isInstance(program, record.owner - 1) or record.kind == .Struct and isInstanceOf(program, type)
    flags |= isMade or record.flags & .Generic != .Zero ? .Generic : .Zero
    flags |= record.flags & .Const and not isInfo ? .Const : .Zero
    flags |= record.flags & .Maybe ? .Nullable : .Zero
    flags |= isStrict ? .Strict : .Zero
    flags |= record.kind == .Record ? record.flags & .Tuple ? .Tuple : .Record : .Zero
    flags |= not isStrict and record.kind == .Struct and types.structOf(type).tag != Native.Invalid ? UnionInfoFlag : .Zero
    flags |= isInfo ? .PointerTypeInfo : .Zero
    flags |= needsValue(ref body, type) ? .RequiresExplicitInit : .Zero
    let lifetime = lifetimeOf(program, type)
    flags |= lifetime & .Drop ? .HasDrop : .Zero
    flags |= lifetime & .PostCopy ? .HasPostCopy : .Zero
    flags |= lifetime & .PostMove ? .HasPostMove : .Zero
    flags |= holdsIdentity(types, type) ? .HasDynamicStorage : .Zero
    flags &= lifetime & .Unique ? ~.CanCopy : ~.Zero
    if type == Native.Void or type == Native.Null
    {
        flags &= ~.CanCopy
    }

    if shape.kind == .Native
    {
        flags |= TypeTable.isInteger(record.kind) ? .Integer : .Zero
        flags |= TypeTable.isInteger(record.kind) and not TypeTable.isSigned(record.kind) ? .Unsigned : .Zero
        flags |= TypeTable.isFloat(record.kind) ? .Float : .Zero
        program.writeData(offset + #offsetof(Swag.TypeInfoNative.nativeKind), 1, cast(u8, nativeKindOf(record.kind)))
    }

    writeText(program, offset + #offsetof(Swag.TypeInfo.fullname), full.toString())
    writeText(program, offset + #offsetof(Swag.TypeInfo.name), name.toString())
    program.writeData(offset + #offsetof(Swag.TypeInfo.sizeof), 4, types.sizeOf(type))
    program.writeData(offset + #offsetof(Swag.TypeInfo.flags), 4, cast(u32, flags))
    program.writeData(offset + #offsetof(Swag.TypeInfo.kind), 1, cast(u8, shape.kind))
    program.relocate(offset + #offsetof(Swag.TypeInfo.unqualified), isInfo and not (record.flags & .Maybe) ? offset : describe(program, plain))
    writeIdentity(program, offset, shape.record)
    if isStrict
    {
        program.relocate(offset + #offsetof(Swag.TypeInfoAlias.rawType), describe(program, types.plainOf(type)))
        return
    }

    if isPointer
    {
        program.relocate(offset + #offsetof(Swag.TypeInfoPointer.pointedType), describe(program, record.element))
        return
    }

    switch record.kind
    {
    case .Slice:
        program.relocate(offset + #offsetof(Swag.TypeInfoSlice.pointedType), describe(program, record.element))

    case .Variadic:
        program.relocate(offset + #offsetof(Swag.TypeInfoVariadic.rawType), describe(program, record.element))

    case .Array where record.flags & .Simd:
        program.relocate(offset + #offsetof(Swag.TypeInfoSimd.laneType), describe(program, record.element))
        program.writeData(offset + #offsetof(Swag.TypeInfoSimd.count), 8, record.count)

    case .Array:
        let last = types.leafOf(type)
        program.relocate(offset + #offsetof(Swag.TypeInfoArray.pointedType), describe(program, record.element))
        program.relocate(offset + #offsetof(Swag.TypeInfoArray.finalType), describe(program, last))
        program.writeData(offset + #offsetof(Swag.TypeInfoArray.count), 8, record.count)
        program.writeData(offset + #offsetof(Swag.TypeInfoArray.totalCount), 8, record.size / Math.max(types.sizeOf(last), 1))

    case .Struct, .Record:
        writeStruct(program, offset, type, name.toString())

    case .Enum:
        writeEnum(program, offset, type)

    case .Function, .Closure:
        writeFunctionType(program, offset, type)

    default:
        break
    }
}

// Writes a text at `offset`, as an address and a count.
private func writeText(program: *Program, offset: u64, text: string)
{
    if text.count != 0
    {
        program.relocate(offset, program.addText(text))
        program.writeData(offset + 8, 8, text.count)
    }
}

// Reserves `count` records of `size` bytes and writes their slice at `offset`.
func reserveList(program: *Program, offset, count, size: u64)->u64
{
    if count == 0
    {
        return 0
    }

    let result = program.addData(count * size, 8)
    program.relocate(offset, result)
    program.writeData(offset + 8, 8, count)
    return result
}

// Tells at the end of a description which record of the runtime it is, and that the compiler made it.
private func writeIdentity(program: *Program, offset: u64, record: string)
{
    let identity = program.addData(#sizeof(Swag.DynamicStructInfo), 8)
    let place    = #sizeof(Swag.TypeInfo) - #sizeof(*void)
    program.relocate(identity + #offsetof(Swag.DynamicStructInfo.type), describe(program, runtimeType(program, record)))
    program.writeData(identity + #offsetof(Swag.DynamicStructInfo.offset), 8, place)
    program.relocate(identity + #offsetof(Swag.DynamicStructInfo.runtimeType), offset)
    program.relocate(offset + place, identity)
}

// Writes in a field the distance from its end to `target`, which stays right wherever the data is.
private func writeDistance(program: *Program, offset, target: u64)
{
    program.writeData(offset, 4, target - #wrap (offset + 4))
    program.module.distances.add(offset)
    program.dataMap.noteDistance(offset)
}

// Returns whether a value of a type must always be given.
private func needsDefault(program: *Program, type: TypeId)->bool
{
    var body = Body.forConstants(program, 0, RootSymbol)
    return needsValue(ref body, type)
}

// Returns whether a value can be copied as a whole in one register.
private func fitsRegister(body: *Body, type: TypeId)->bool
{
    return body.sizeOf(type) <= 8 and lifetimeOf(body.program, type) == .Zero
}

private func writeStruct(program: *Program, offset: u64, type: TypeId, name: string)
{
    const Size = cast(u64, #sizeof(Swag.TypeField))
    let types  = ref program.types
    let layout = deref types.structOf(type)
    writeText(program, offset + #offsetof(Swag.TypeInfoStruct.structName), name)
    let flags = layout.symbol != 0 ? program.symbols[layout.symbol].attributes.flags : AttributeFlags.Zero
    writeUses(program, offset + #offsetof(Swag.TypeInfoStruct.attributes), layout.symbol != 0 ? program.symbols[layout.symbol].attributes.uses : 0)
    let instance = layout.symbol != 0 and program.symbols[layout.symbol].kind == .Struct ? program.symbols[layout.symbol].index : 0_u32
    if instance != 0
    {
        writeArguments(program, offset, instance)
    }

    // Only the instances of a generic struct have methods.
    if flags & .Methods and program.symbols[layout.symbol].kind != .Generic
    {
        writeMethods(program, offset, layout.symbol)
    }

    if layout.symbol != 0 and
       not (types.get(type).flags & .Generic) and
       not needsDefault(program, type) and
       not (types.get(type).flags & .Union and layout.defaultValue == NoValue)
    {
        // It takes the address of the value to set.
        let index = addFunction(program, {kind: .Preset, signatureState: .Done, container: RootSymbol, receiver: type})
        program.relocate(offset + #offsetof(Swag.TypeInfoStruct.opInit), program.function(index).target, true)
    }

    if layout.symbol != 0
    {
        writeInterfaces(program, offset, type, layout.symbol)
    }

    var places: Array!{u64}
    addIdentities(types, type, 0, ref places)
    if not places.isEmpty()
    {
        program.relocate(offset + #offsetof(Swag.TypeInfoStruct.dynamicSlots), identityRecords(program, type, places.toSlice()))
        program.writeData(offset + #offsetof(Swag.TypeInfoStruct.dynamicSlots) + 8, 8, places.count)
    }

    const Hooks: [?] LifetimeFlags = [.Drop, .PostCopy, .PostMove]
    let isRecord = types.kindOf(type) == .Record
    let lifetime = not isRecord and hasLifetime(program, type) ? lifetimeOf(program, type) : .Zero

    // A record has no functions of its own: only its flags tell that those of its fields must run.
    for hook, i in Hooks where lifetime & hook
    {
        const Places = [#offsetof(Swag.TypeInfoStruct.opDrop), #offsetof(Swag.TypeInfoStruct.opPostCopy), #offsetof(Swag.TypeInfoStruct.opPostMove)]
        program.relocate(offset + Places[i], hookTarget(program, type, hook), true)
    }

    let isPublic  = flags & .Reflect != .Zero
    var lent, all = 0_u64
    for i in layout.fieldCount
    {
        let field = ref types.fields[layout.firstField + i]
        let isIn  = not isPublic or field.isPublic or field.isUsing
        lent += field.isUsing and isIn ? 1 : 0
        all  += isIn ? 1 : 0
    }

    #static if #defined(Swag.TypeInfoFlags.CompleteUnionCases)
    {
        if layout.tag != Native.Invalid and all == layout.fieldCount
        {
            const FlagsOffset = #offsetof(Swag.TypeInfo.flags)
            let current = program.readData(offset + FlagsOffset, 4)
            program.writeData(offset + FlagsOffset, 4, current | cast(u32, Swag.TypeInfoFlags.CompleteUnionCases))
        }
    }

    let fields = reserveList(program, offset + #offsetof(Swag.TypeInfoStruct.fields), all, Size)
    let usings = reserveList(program, offset + #offsetof(Swag.TypeInfoStruct.usingFields), lent, Size)
    var reflected: Array!{u32}
    if UnionInfoSize != 0 and layout.tag != Native.Invalid
    {
        reflected.resize(layout.fieldCount)
    }

    lent = 0
    all  = 0
    for i in layout.fieldCount
    {
        let field = deref ref types.fields[layout.firstField + i]
        if isPublic and not field.isPublic and not field.isUsing
        {
            continue
        }

        all += 1
        if not reflected.isEmpty()
        {
            reflected[i] = cast(u32, all)
        }

        writeField(program, fields + (all - 1) * Size, ref field, false, types.kindOf(type) == .Record)
        if field.isUsing
        {
            writeField(program, usings + lent * Size, ref field, true)
            lent += 1
        }
    }

    #static if #defined(Swag.TypeUnionInfo)
    {
        if layout.tag != Native.Invalid
        {
            writeUnionInfo(program, offset + #sizeof(Swag.TypeInfoStruct), ref layout, reflected.toSlice())
        }
    }
}

#static if #defined(Swag.TypeUnionInfo)
{
    // Writes a case for each distinct tag value whose field appears in reflection.
    private func writeUnionInfo(program: *Program, offset: u64, layout: *const StructLayout, reflected: [..] const u32)
    {
        const Size = #sizeof(Swag.TypeUnionCase)
        let types  = ref program.types
        let tag    = layout.tag
        let labels = deref types.enumOf(tag)
        let width  = types.sizeOf(tag)
        program.relocate(offset + #offsetof(Swag.TypeUnionInfo.tag), describe(program, tag))

        var count: u64
        for i in labels.memberCount
        {
            let field = types.cases[layout.firstCase + i]
            count += field != 0 and reflected[field - 1] != 0 ? 1 : 0
        }

        let list = reserveList(program, offset + #offsetof(Swag.TypeUnionInfo.cases), count, Size)
        var next = list
        for i in labels.memberCount
        {
            let field = types.cases[layout.firstCase + i]
            if field == 0 or reflected[field - 1] == 0
            {
                continue
            }

            let bits = types.members[labels.firstMember + i].bits
            program.writeData(next + #offsetof(Swag.TypeUnionCase.bits), width, bits)
            program.writeData(next + #offsetof(Swag.TypeUnionCase.fieldIndex), #sizeof(u32), reflected[field - 1] - 1)
            next += Size
        }
    }
}

// Writes the interfaces that a struct implements, with the table of each.
private func writeInterfaces(program: *Program, offset: u64, type: TypeId, symbol: SymbolId)
{
    const Size = cast(u64, #sizeof(Swag.TypeValue))
    let goals = implementedBy(program, symbol)
    let list  = reserveList(program, offset + #offsetof(Swag.TypeInfoStruct.interfaces), goals.count, Size)
    for goal, i in goals
    {
        let place = list + i * Size
        let table = tableOf(program, type, goal, true)
        writeText(program, place + #offsetof(Swag.TypeValue.name), program.typeName(goal).toString())
        program.relocate(place + #offsetof(Swag.TypeValue.pointedType), describe(program, goal))
        if table != 0
        {
            program.relocate(place + #offsetof(Swag.TypeValue.value), table)
        }
    }
}

// Places of the first fields of `Swag.TypeField`, which are private.
private const NameReference = 0_u64
private const TypeReference = 4_u64
private const NameLength    = 8_u64
#assert(#offsetof(Swag.TypeField.offset) == NameLength + 4)

// Place of its last field, which is private too.
private const DetailsPlace = cast(u64, #sizeof(Swag.TypeField)) - 8

private func writeField(program: *Program, offset: u64, field: *const Field, isBrief: bool, isOpenField = false)
{
    let name = program.names.get(field.name)
    if name.count != 0
    {
        writeDistance(program, offset + NameReference, program.addText(name))
        program.writeData(offset + NameLength, 4, name.count)
        program.writeData(offset + #offsetof(Swag.TypeField.crc), 4, checksumOf(name))
    }

    var flags = field.isUsing ? Swag.TypeValueFlags.HasUsing : .Zero
    flags |= field.isLate ? .LateInit : .Zero
    if not isBrief
    {
        flags |= field.isPrivate ? .Private : not field.isPublic and not isOpenField ? .Internal : .Zero
        flags |= field.isReadOnly ? .ReadOnly : .Zero
    }

    writeDistance(program, offset + TypeReference, describe(program, field.type))
    program.writeData(offset + #offsetof(Swag.TypeField.offset), 4, field.offset)
    program.writeData(offset + #offsetof(Swag.TypeField.flags), #sizeof(Swag.TypeValueFlags), cast(u64, cast(u32, flags)))
    if field.uses != 0
    {
        let details = program.addData(#sizeof(Swag.TypeFieldDetails), 8)
        writeUses(program, details + #offsetof(Swag.TypeFieldDetails.attributes), field.uses)
        program.relocate(offset + DetailsPlace, details)
    }
}

// Returns the type that stands for a generic struct itself.
private func rootOf(program: *Program, index: u32)->TypeId
{
    let types = ref program.types
    let known = program.infos.roots.tryFind(index)
    if known != null
    {
        return known.value
    }

    var root = types.addStruct(program.generics[index].name, program.generics[index].symbol)
    root = types.withFlags(root, .Generic)
    program.infos.roots.add(index, root)
    types.structs[types.get(root).index].state = .Done
    return root
}

// Writes the declaration that an instance comes from, and its arguments.
private func writeArguments(program: *Program, offset: u64, number: u32)
{
    let root = rootOf(program, program.instances[number - 1].generic)
    program.relocate(offset + #offsetof(Swag.TypeInfoStruct.fromGeneric), describe(program, root))
    writeGenericValues(program, offset + #offsetof(Swag.TypeInfoStruct.generics), number)
}

// Returns whether a struct was made by giving values to the parameters of a generic one.
private func isInstanceOf(program: *const Program, type: TypeId)->bool
{
    let symbol = program.types.structOf(type).symbol
    return symbol != 0 and program.symbols[symbol].kind == .Struct and program.symbols[symbol].index != 0
}

// Writes what an instance was made for, in the list of descriptions at `offset`.
private func writeGenericValues(program: *Program, offset: u64, number: u32)
{
    const Size = cast(u64, #sizeof(Swag.TypeValue))
    let types    = ref program.types
    let instance = program.instances[number - 1]
    let index    = instance.generic
    let count    = program.generics[index].paramCount
    let list     = reserveList(program, offset, count, Size)
    var body     = Body.forConstants(program, 0, RootSymbol)
    for i in count
    {
        let value = program.genericArgs[instance.firstArg + i]
        let name  = program.names.get(program.genericParams[program.generics[index].firstParam + i].name)
        let place = list + i * Size
        writeValue(program, place, name, value.type)
        if value.kind != .Type
        {
            let record = deref types.get(value.type)
            let stored = program.addData(Math.max(record.size, 1), Math.max(record.align, 1))
            body.storeData(stored, value)
            program.relocate(place + #offsetof(Swag.TypeValue.value), stored)
        }
    }
}

// Writes the name and the type of a `Swag.TypeValue`.
private func writeValue(program: *Program, place: u64, name: string, type: TypeId)
{
    writeText(program, place + #offsetof(Swag.TypeValue.name), name)
    program.writeData(place + #offsetof(Swag.TypeValue.crc), 4, checksumOf(name))
    program.relocate(place + #offsetof(Swag.TypeValue.pointedType), describe(program, type))
}

// Writes the functions that the implementation blocks of a struct declare.
private func writeMethods(program: *Program, offset: u64, symbol: SymbolId)
{
    const Size = cast(u64, #sizeof(Swag.TypeValue))
    var found: Array!{u32}
    var i = symbol + 1
    while i < program.symbols.count
    {
        let item     = ref program.symbols[i]
        let isOwn    = item.parent == symbol or program.symbols[item.parent].kind == .Implementation and program.symbols[item.parent].parent == symbol
        let isMethod = isOwn and item.kind == .Function
        let isWhole  = isMethod and program.function(item.index).generic == 0
        if isWhole and not (item.attributes.flags & (AttributeFlags.Macro | .Mixin | .Compiler))
        {
            // One that is written again in each caller has no address, and the program has none of the compiler.
            found.add(i)
        }

        i += 1
    }

    var types: Array!{TypeId}
    var body = Body.forConstants(program, program.symbols[symbol].unit, symbol)
    var kept:  Array!{u32}
    for item in found
    {
        // One that cannot be described was reported where it is declared.
        let type = typeOfFunction(ref body, program.symbols[item], program.symbols[item].node)
        if type != Native.Invalid
        {
            kept.add(item)
            types.add(type)
        }
    }

    let list = reserveList(program, offset + #offsetof(Swag.TypeInfoStruct.methods), kept.count, Size)
    for item, j in kept
    {
        let index = program.symbols[item].index
        let name  = program.simpleName(item)
        let place = list + j * Size
        writeValue(program, place, name, types[j])
        if not program.function(index).hasConstraints
        {
            // One with a `where` has no address, since the arguments of the struct can refuse it.
            program.relocate(place + #offsetof(Swag.TypeValue.value), targetOf(program, index), true)
        }

        writeUses(program, place + #offsetof(Swag.TypeValue.attributes), program.function(index).attributes.uses)
    }
}

private func writeEnum(program: *Program, offset: u64, type: TypeId)
{
    const Size = cast(u64, #sizeof(Swag.TypeEnumValue))
    let types  = ref program.types
    let layout = deref types.enumOf(type)
    let size   = types.sizeOf(layout.underlying)
    var body   = Body.forConstants(program, 0, RootSymbol)
    let list   = reserveList(program, offset + #offsetof(Swag.TypeInfoEnum.values), layout.memberCount, Size)
    writeUses(program, offset + #offsetof(Swag.TypeInfoEnum.attributes), program.symbols[layout.symbol].attributes.uses)
    if layout.underlying == Native.Invalid
    {
        return
    }

    program.relocate(offset + #offsetof(Swag.TypeInfoEnum.rawType), describe(program, layout.underlying))
    for i in layout.memberCount
    {
        let member = deref ref types.members[layout.firstMember + i]
        let name   = program.names.get(member.name)
        let value  = program.addData(size, types.get(layout.underlying).align)
        let place  = list + i * Size
        body.storeData(value, memberValue(layout.underlying, ref member))
        writeText(program, place + #offsetof(Swag.TypeEnumValue.name), name)
        program.relocate(place + #offsetof(Swag.TypeEnumValue.value), value)
        program.writeData(place + #offsetof(Swag.TypeEnumValue.crc), 4, checksumOf(name))
        writeUses(program, place + #offsetof(Swag.TypeEnumValue.attributes), member.uses)
    }
}

private func writeFunctionType(program: *Program, offset: u64, type: TypeId)
{
    const Size = cast(u64, #sizeof(Swag.TypeParameter))
    let record = deref program.types.get(type)
    let list   = reserveList(program, offset + #offsetof(Swag.TypeInfoFunc.parameters), record.count, Size)
    for i in record.count
    {
        if record.flags & .Named
        {
            let name = program.types.lists[record.index + record.count + i]
            writeText(program, list + i * Size + #offsetof(Swag.TypeParameter.name), program.names.get(name))
        }

        program.relocate(list + i * Size + #offsetof(Swag.TypeParameter.pointedType), describe(program, program.types.paramOf(type, i)))
        if record.owner != 0
        {
            let info = program.function(record.owner - 1)
            writeUses(program, list + i * Size + #offsetof(Swag.TypeParameter.attributes), program.params[info.firstParam + i].uses)
        }
    }

    if record.owner != 0
    {
        writeUses(program, offset + #offsetof(Swag.TypeInfoFunc.attributes), program.function(record.owner - 1).attributes.uses)
        if isInstance(program, record.owner - 1)
        {
            let place = offset + #offsetof(Swag.TypeInfoFunc.generics)
            writeGenericValues(program, place, program.function(record.owner - 1).bindings)
        }
    }

    if record.element != Native.Void
    {
        program.relocate(offset + #offsetof(Swag.TypeInfoFunc.returnType), describe(program, record.element))
    }
}

// Writes the function that gives a struct its default value.
func lowerPreset(program: *Program, index: u32)
{
    let info = deref program.function(index)
    var body = Body.forConstants(program, 0, RootSymbol)
    let name = Format.toString("%.opInit", program.typeName(info.receiver).toString())
    body.builder.start(name.toString(), .Void)
    let target = body.builder.newValue(.I64)
    body.builder.target.paramCount = 1
    initialize(ref body, Operand.place(info.receiver, target))
    body.builder.leave(NoValue)
    finishFunction(ref body, index)
}

// ------------------------------------------------------------------------------------------------
// Values

// Returns the name of a declaration with those of the scopes that hold it.
//
// It leaves out the module of what only its own source sees, as nothing reaches it through the module.
func scopedName(program: *const Program, symbol: SymbolId)->String => nameInside(program, symbol, isHidden(program, symbol))

private func nameInside(program: *const Program, symbol: SymbolId, hidesModule: bool)->String
{
    var parent = program.symbols[symbol].parent
    while parent != 0 and program.symbols[parent].name == 0
    {
        parent = program.symbols[parent].parent
    }

    var name: String = program.simpleName(symbol)
    if program.symbols[symbol].kind == .Struct and program.symbols[symbol].index != 0
    {
        // An instance is named by its arguments.
        name = nameOfInstance(program, program.symbols[symbol].index - 1, true)
    }

    let isLast = parent == 0 or hidesModule and isModuleSpace(program, parent)
    return isLast ? name : Format.toString("%.%", nameInside(program, parent, hidesModule).toString(), name.toString())
}

// Returns the name of a type with the scopes that hold what it is made of.
// Returns the type that a known pointer describes, or zero.
func typeOfInfo(program: *const Program, value: Operand)->TypeId
{
    if value.kind != .Data or not isInfoPointer(program, value.type)
    {
        return Native.Invalid
    }

    let known = program.infos.types.tryFind(value.bits)
    return known == null ? Native.Invalid : cast #wrap (u32, known.value)
}

// Returns whether a value is the known description of a type without parts.
func describesNative(program: *const Program, value: Operand)->bool
{
    let type = typeOfInfo(program, value)
    return type != Native.Invalid and shapeOf(ref program.types, type).kind == .Native
}

func fullTypeName(program: *const Program, type: TypeId)->String
{
    var result: String
    program.types.appendName(ref result, type, ref program.names, program)
    return result
}

// Returns the type `typeinfo`.
func infoPointer(program: *Program)->TypeId
{
    return program.types.pointerTo(runtimeType(program, "TypeInfo"), .Const)
}

// Returns whether a type is a pointer to one of the records that describe types.
func isInfoPointer(program: *const Program, type: TypeId)->bool
{
    let record = program.types.get(type)
    if program.library.infoType == Native.Invalid or record.kind != .Pointer
    {
        return false
    }

    var offset = 0_u64
    return record.element == program.library.infoType or findBase(program, record.element, program.library.infoType, ref offset)
}

// Returns whether a type can take one that is written as a value.
private func takesInfo(program: *const Program, type: TypeId)->bool
{
    return program.types.kindOf(type) == .Any or isInfoPointer(program, type)
}

// Returns whether a type can take one, once what describes types is known.
func acceptsInfo(program: *Program, type: TypeId)->bool
{
    let record = deref program.types.get(type)
    if record.kind == .Pointer and
       record.flags & .Const and
       program.types.kindOf(record.element) == .Struct
    {
        completeType(program, record.element)
    }

    return takesInfo(program, type)
}

// Returns the description of a type as a constant, a pointer to the record its kind has.
func infoOf(program: *Program, type: TypeId)->Operand
{
    let goal   = describedType(ref program.types, type)
    let record = runtimeType(program, shapeOf(ref program.types, goal).record)
    return Operand.data(program.types.pointerTo(record, .Const), describe(program, goal))
}

// Returns the value of an operand that names a type, and any other operand as it is.
func valueOfType(body: *Body, value: Operand)->Operand
{
    let named = genericType(body, value)
    return named.kind == .Type and named.type != Native.Invalid ? infoOf(body.program, named.type) : value
}

// Gives an address to the variable that a value in registers comes from.
//
// The function is written again with this name in memory.
func boxLocal(body: *Body, value: Operand)
    where ends body.boxed
{
    let isVariable = value.local != 0 and value.flags & (OperandFlags.Mutable | .Parameter) != .Zero
    let name       = isVariable ? body.locals[value.local - 1].name : 0_u32
    if isVariable and not body.boxed.contains(name)
    {
        body.boxed.add(name)
    }
}

// Returns the type that a generic struct named without arguments stands for where only a description is needed.
func genericType(body: *Body, value: Operand)->Operand
    where ends any Program.types
{
    let isGeneric = value.kind == .Generic and body.program.symbols[value.first].kind == .Generic
    return isGeneric ? Operand.typeName(rootOf(body.program, body.program.symbols[value.first].index)) : value
}

// Checks an expression whose value is needed, where a type stands for its description.
func evaluateItem(body: *Body, node: NodeId, expected: TypeId = 0)->Operand
{
    let value = valueOfType(body, evaluate(body, node, expected))
    return value.isValue() or value.isError() ? value : rejectNonValue(body, value, node)
}

// Checks an expression whose value is given away, where a type stands for its description.
func evaluateGivenItem(body: *Body, node: NodeId, expected: TypeId = 0)->Operand
{
    return isTransfer(body, node) ? evaluateGiven(body, node, expected) : evaluateItem(body, node, expected)
}

// Returns a member of the description of a type, as `#typeof(value).name` asks.
func memberOfInfo(body: *Body, type: TypeId, name, node: NodeId)->Operand
{
    let program = body.program
    let isKind  = program.names.get(body.nameOf(name)) == "kind"
    if not isKind and isOpen(program, type) and body.isConstant
    {
        return body.reject(.SemaErrCyclicDependency, node, {"sym", program.typeName(type)})
    }

    // The kind is known before the type is complete.
    if isKind
    {
        discard loadReflection(program)
        return Operand.constant(runtimeType(program, "TypeInfoKind"), cast(u64, shapeOf(ref program.types, describedType(ref program.types, type)).kind))
    }

    let info = infoOf(program, type)
    let text = program.names.get(body.nameOf(name))
    if text == "count" and program.types.kindOf(type) != .Array
    {
        let owner = Format.toString("typeinfo(%)", program.typeName(type).toString())
        return body.reject(.SemaErrInvalidCountofType, node != 0 ? node : name, {"type", owner})
    }

    return memberOf(body, info, name, node)
}

// Compares two descriptions, which can be null.
func compareInfos(body: *Body, left, right: Operand)->Operand
{
    const Place = cast(u64, #offsetof(Swag.TypeInfo.crc))
    if left.kind == .Data and right.kind == .Data
    {
        return Operand.boolean(body.program.readData(left.bits + Place, 4) == body.program.readData(right.bits + Place, 4))
    }

    // The same address is enough, and says it all when one of them is null.
    let builder  = ref body.builder
    let types    = ref body.program.types
    let first    = body.scalar(left)
    let second   = body.scalar(right)
    let result   = builder.compare(.Eq, .I64, first, second)
    let after    = builder.addBlock()
    let compared = builder.addBlock()
    var next     = builder.addBlock()
    builder.branch(result, after, next)
    for i in 2
    {
        let item = i == 0 ? left : right
        if item.kind != .Data and types.allowsNull(item.type)
        {
            let present = builder.addBlock()
            builder.begin(next)
            builder.branch(builder.compare(.Eq, .I64, i == 0 ? first : second, builder.constant(.I64, 0)), after, present)
            next = present
        }
    }

    builder.begin(next)
    builder.jump(compared)
    builder.begin(compared)
    builder.copyTo(result, builder.compare(.Eq, .I32, builder.load(.I32, first, Place), builder.load(.I32, second, Place)))
    builder.jump(after)
    builder.begin(after)
    return Operand.value(Native.Bool, result)
}

// ------------------------------------------------------------------------------------------------
// Dynamic values

// Returns whether a value is an address that is only there to read what it refers to, and that is never null.
func isLentAddress(body: *Body, value: Operand)->bool
{
    let record = body.typeOf(body.program.types.plainOf(value.type))
    return record.kind == .Pointer and
           record.flags & .Const != .Zero and
           (record.flags & .Maybe == .Zero or value.flags & .Checked != .Zero)
}

// Returns whether a `...` receives what an address refers to. The receiver of a method stays an address.
private func lendsValue(body: *Body, value: Operand, node: NodeId)->bool
{
    let tree   = body.tree()
    let source = insideParens(tree, node)
    return isLentAddress(body, value) and
           not (tree.kindOf(source) == .Identifier and body.nameOf(source) == body.program.names.intern("me"))
}

// Makes an `any` from a value: it refers to the place of a variable, and to a copy of any other value.
//
// With `isArgument`, it is one of the arguments of a `...`: the function can write in what it receives,
// which is a copy when the value fits in a register.
func boxValue(body: *Body, value: Operand, target: TypeId, node: NodeId, isArgument = false)->Operand
{
    let program = body.program
    var held    = settle(body, value, node)
    if held.isError()
    {
        return held
    }

    let described = typeOfInfo(program, held)
    if described != Native.Invalid
    {
        // The record of its kind is known.
        held.type = infoOf(program, described).type
    }
    else if isArgument and lendsValue(body, held, node)
    {
        if body.typeOf(program.types.plainOf(held.type)).element == Native.Void
        {
            // Nobody knows what is there: only the address goes with the type.
            return Operand.value(target, body.scalar(held), body.builder.compute(.GlobalAddress, .I64, imm: describe(program, Native.Void)))
        }

        held = pointedBy(body, held, node)
    }

    let isConst    = body.typeOf(target).flags & .Const != .Zero
    let isCopied   = isArgument and (held.isKnown() and not body.isConstant or fitsRegister(body, held.type))
    let isVariable = held.flags & (OperandFlags.Mutable | .Parameter) != .Zero and
                     held.flags & .Temporary == .Zero and
                     not isCopied
    let info = describe(program, held.type, not isConst and not isArgument and held.isKnown())
    if held.isKnown() and not isCopied
    {
        let record = deref body.typeOf(held.type)
        let place  = program.addData(Math.max(record.size, 1), Math.max(record.align, 1))
        body.storeData(place, held)
        return Operand.data(target, place, info)
    }

    var source = held
    if held.kind != .Place or isCopied
    {
        if isVariable
        {
            boxLocal(body, held)
        }

        source = body.addStorage(held.type)
        body.store(source, held)
    }

    keepInFrame(body, source)
    var result = Operand.value(target, body.addressOf(source), body.builder.compute(.GlobalAddress, .I64, imm: info))
    result.flags = program.types.allowsNull(target) ? .Checked : .Zero
    return result
}

// Returns the type of what a dynamic value known at compile time holds.
private func boxedType(program: *const Program, value: Operand)->TypeId
{
    let known = program.infos.types.tryFind(value.count)
    return known == null ? Native.Invalid : cast #wrap (u32, known.value)
}

// Returns whether the description of a type is what a pointer type points at.
func isDescribedAs(program: *Program, type, goal: TypeId)->bool
{
    let record = deref program.types.get(goal)
    completeType(program, record.element)
    if record.strict != 0 or not isDynamicPointer(program, goal)
    {
        return false
    }

    let shape = runtimeType(program, shapeOf(ref program.types, type).record)
    return record.element == shape or record.element == runtimeType(program, "TypeInfo")
}

// Returns whether a type is a pointer to a struct whose values tell the type of the whole they are in.
func isDynamicPointer(program: *const Program, type: TypeId)->bool
{
    let record = program.types.get(type)
    return record.kind == .Pointer and
           program.types.kindOf(record.element) == .Struct and
           program.types.structOf(record.element).isDynamic
}

// Makes an `any` of the whole that a pointer to one of its parts belongs to.
func boxWhole(body: *Body, value: Operand, node: NodeId)->Operand
{
    let program = body.program
    let record  = deref body.typeOf(value.type)
    let place   = Operand.constant(Native.U64, program.types.structOf(record.element).identity)
    discard loadReflection(program)
    if not isDynamicPointer(program, value.type)
    {
        let info = body.builder.compute(.GlobalAddress, .I64, imm: describe(program, record.element))
        let held = body.detach(value)
        return Operand.value(program.types.withFlags(Native.Any, record.flags & .Const | .Maybe), body.scalar(held), info)
    }

    var result = callLibrary(body, "completeOf", [value, place], node)
    result.type = program.types.withFlags(Native.Any, record.flags & .Const | .Maybe)
    return result
}

// Evaluates `Swag.kindOf(value)`.
func lowerKindOf(body: *Body, value: Operand, node, call: NodeId)->Operand
{
    let program = body.program
    if value.isError()
    {
        return value
    }

    if value.isValue() and isTaggedSubject(program, value.type)
    {
        let subject = followPointer(body, value, node)
        if not subject.isError()
        {
            noteCase(body, call, pathOf(body, node), subject.type, NoValue)
        }

        return subject.isError() ? subject : tagOf(body, subject)
    }

    if body.kindOf(value.type) == .Interface
    {
        let object = call == body.nullTested ? value : requireValue(body, value, node)
        return Operand.value(kindType(body, value, call), describeObject(body, object))
    }

    if body.kindOf(value.type) != .Any
    {
        return body.reject(.SemaErrExpectedTypeFam, node, {"type", program.typeName(value.type)}, {"a-requested-type-fam", "an any"})
    }

    let type = infoPointer(program)
    if value.kind == .Data
    {
        return Operand.data(type, describe(program, boxedType(program, value)))
    }

    // A null `any` has no type, which only a comparison receives: nothing would stop a read through the result.
    let given  = call == body.nullTested ? value : requireValue(body, value, node)
    var result = callLibrary(body, "infoOf", [given], node)
    result.type = kindType(body, value, call)
    return result
}

// Returns the type of what the call `Swag.kindOf(value)` gives.
private func kindType(body: *Body, value: Operand, call: NodeId)->TypeId
{
    let types  = ref body.program.types
    let type   = infoPointer(body.program)
    let isNull = call == body.nullTested and types.allowsNull(value.type) and not (value.flags & .Checked)
    return isNull ? types.withFlags(type, types.get(type).flags | .Maybe) : type
}

// Evaluates `Swag.makeAny(address, type)`.
func lowerMakeAny(body: *Body, value, type: Operand, node, typeNode: NodeId)->Operand
{
    let program = body.program
    var known   = type
    known.type = known.isValue() ? program.types.plainOf(known.type) : known.type
    if known.isValue() and isInfoPointer(program, known.type)
    {
        // The descriptions that others refer to are declared nullable.
        known       = requireValue(body, known, typeNode)
        known.flags |= .Checked
    }

    let info = convert(body, known, infoPointer(program), typeNode)
    if value.isError() or info.isError()
    {
        return Operand.error()
    }

    let record    = deref body.typeOf(value.type)
    let isPointer = record.kind == .Pointer or record.kind == .BlockPointer
    if not isPointer
    {
        return body.reject(.SemaErrExpectedTypeFam, node, {"type", program.typeName(value.type)}, {"a-requested-type-fam", "a pointer"})
    }

    let wanted = typeOfInfo(program, info)
    let given  = program.types.plainOf(record.element)
    if wanted != Native.Invalid and given != Native.Void and given != program.types.plainOf(wanted)
    {
        return body.reject(.SemaErrInvalidMkanyPtr, node, {"type", program.typeName(value.type)}, {"requested-type", program.typeName(wanted)})
    }

    if wanted == Native.Invalid or given != program.types.plainOf(wanted)
    {
        markRaw(body, .Type, node)
    }

    let result = program.types.withFlags(Native.Any, record.flags & (TypeFlags.Const | .Maybe))
    return value.kind == .Data and info.kind == .Data
           ? Operand.data(result, value.bits, info.bits)
           : Operand.value(result, body.scalar(value), body.scalar(info))
}
