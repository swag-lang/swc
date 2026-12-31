#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Refers to a type of a [[Compiler.Semantic.TypeTable]]. Two equal types have the same number.
alias TypeId = u32

// Names the families of types. The value of a native kind is also its [[Compiler.Semantic.TypeId]].
enum TypeKind: u8
{
    Invalid              // Unknown because of an error already reported
    Void                 // No value
    Bool                 // `bool`
    Rune                 // `rune`
    S8                   // `s8`
    S16                  // `s16`
    S32                  // `s32`
    S64                  // `s64`
    U8                   // `u8`
    U16                  // `u16`
    U32                  // `u32`
    U64                  // `u64`
    F32                  // `f32`
    F64                  // `f64`
    CharacterLiteral     // A character constant that still adapts to its context
    IntegerLiteral       // An integer constant that still adapts to its context
    FloatLiteral         // A float constant that still adapts to its context
    String               // `string`, an address and a byte count
    Null                 // The type of `null`
    Any                  // `any`, the address of a value and a word that tells its type
    Pointer              // `*T`
    BlockPointer         // `[*] T`
    CString              // `cstring`, the address of bytes that a zero ends
    Slice                // `[..] T`, an address and a count
    Array                // `[N] T`
    Struct               // A declared struct
    Record               // A tuple or a record without a name
    Closure              // `func||(A)->B`, the address of a function and the values it captured
    Enum                 // A declared enum
    Function             // `func(A)->B`
    Code                 // `#code->T`, which only a macro can receive
    Variadic             // `T...`, an address and a count; the elements of `...` are any values
    Interface            // A declared interface, the address of an object and that of a table of methods
}

// Numbers of the types that need no other type.
namespace Native
{
    const Invalid          = 0_u32
    const Void             = 1_u32
    const Bool             = 2_u32
    const Rune             = 3_u32
    const S8               = 4_u32
    const S16              = 5_u32
    const S32              = 6_u32
    const S64              = 7_u32
    const U8               = 8_u32
    const U16              = 9_u32
    const U32              = 10_u32
    const U64              = 11_u32
    const F32              = 12_u32
    const F64              = 13_u32
    const CharacterLiteral = 14_u32
    const IntegerLiteral   = 15_u32
    const FloatLiteral     = 16_u32
    const String           = 17_u32
    const Null             = 18_u32
    const Any              = 19_u32
    const MaybeString      = 20_u32
}

// States what is particular to a type.
#[Swag.EnumFlags]
enum TypeFlags: u16
{
    Zero      = 0x00
    Const     = 0x01       // The pointed values or the elements are read-only
    Maybe     = 0x02       // Can be `null`
    Joined    = 0x04       // Array whose elements are arrays indexed in the same brackets
    Tuple     = 0x08       // Record whose fields have a position rather than a name
    Method    = 0x10       // Function type declared with `mtd`
    Listed    = 0x10       // Tuple that an array literal makes when its elements have different types
    Unnamed   = 0x20       // Array literal whose elements still adapt to their context
    Open      = 0x40       // Remaining arguments of any type, written `...`
    Simd      = 0x200      // Array that is one value, written `#simd [N] T`
    Generic   = 0x100      // Struct that waits for its generic arguments, which only has a description
    Named     = 0x80       // Type of a declared function, with the names of its parameters
    Native    = 0x200      // Function type that follows the C convention
    Union     = 0x400      // Struct or record whose fields all start at the same place
    Fail      = 0x800      // Function type whose calls can fail
    Default   = 0x1000     // Function type with the default values of its parameters
    Windows   = 0x4000     // Function type that follows the convention of Windows, for a program of another system
    Attribute = 0x2000     // Function type that stands for an attribute, which is also its strict declaration
    Unsized   = 0x8000     // Array of one element, written `[?] T` without a value that tells its size
}

// Bytes that a closure can capture.
const ClosureCaptureSize = 64_u64

// Place of these bytes in a closure, after the address of its code, and size of the whole.
const ClosureCaptureStart = #sizeof(u64)
const ClosureSize         = ClosureCaptureStart + ClosureCaptureSize

// Added to the type of a parameter, in the list of a function type, when its argument is handed over.
const MovedParam = 0x8000_0000_u32

// Holds one type.
struct TypeRecord
{
    kind:       TypeKind      // Family
    flags:      TypeFlags     // Particularities
    align:      u16           // Alignment in bytes
    element:    TypeId        // Pointed type, element type, underlying type or return type
    index:      u32           // Place of the struct or of the enum in its table, of the parameters, or enum that indexes an array
    size:       u64           // Size in bytes
    count:      u64           // Number of elements, of parameters or of record fields
    strict:     u32           // Declaration of the strict alias that makes the type distinct, or zero
    strictName: NameId        // Its name
    owner:      u32           // Function plus one that a function type belongs to because of its attributes, or zero
}

// Holds one field of a struct.
struct Field
{
    name:       NameId            // Name, or zero for a tuple field
    type:       TypeId            // Type
    offset:     u64               // Byte offset in the struct
    token:      TokenId           // Name in the source
    init:       NodeId            // Default value, or zero
    isUsing:    bool              // Lends its own fields to the struct
    isPrivate:  bool              // Only its type can use it
    isPublic:   bool              // The other modules can use it
    isReadOnly: bool              // Only its type can write it
    uses:       u32               // Its attributes, as in [[Compiler.Semantic.Attributes]]
    isLate:     bool              // Starts without a value, and is checked when it is read
    align:      u32               // Least alignment asked for, or zero
    shares:     u32               // Field of the struct whose place it takes plus one, or zero
    labels:     NodeId            // The `case` that names the tag values which select it, or zero
    start:      u32 = NoValue     // Offset in the module data of its default value, or of the one a `case` without braces gives it, or `NoValue`
}

// States how far the resolution of a declaration went.
enum ResolveState: u8
{
    Waiting     // Not looked at yet
    Running     // Being resolved; meeting it again is a cycle
    Done        // Resolved
    Failed      // An error was reported
}

// Holds the layout of a struct.
struct StructLayout
{
    name:          NameId            // Name, or zero for a record
    symbol:        u32               // Declaration, or zero for a record
    type:          TypeId            // Its type
    firstField:    u32               // First field in [[Compiler.Semantic.TypeTable.fields]]
    fieldCount:    u32               // Number of fields
    isLending:     bool              // One of them is lent with `using`
    align:         u32               // Least alignment asked for, or zero
    pack:          u32               // Largest alignment of the fields, or zero
    defaultValue:  u32 = NoValue     // Offset of the default value in the module data, or `NoValue` for zeros
    waits:         bool              // Its default value is not all zeros, and is only written when something needs it
    partSize:      u32               // Then what setting only its fields that are not costs, counted in bytes to copy
    state:         ResolveState      // Whether the fields are known
    isUnset:       bool              // Its default value is being computed
    isDynamic:     bool              // Its values tell the type of the whole they are in
    ownsIdentity:  bool              // It holds the word that tells it, and not one of its parts
    holdsIdentity: bool              // A value inside it tells such a type, or itself
    hasTag:        bool              // Its declaration names a tag, even while the layout is waiting
    identity:      u32               // Offset of the first word that tells it
    tag:           TypeId            // Enum that tells which field a tagged union holds, or `Invalid`
    firstCase:     u32               // First of its cases in [[Compiler.Semantic.TypeTable.cases]], one for each value of the tag
}

// Holds one value of an enum.
struct EnumMember
{
    name:   NameId      // Name
    token:  TokenId     // Name in the source
    bits:   u64         // Value, or offset of a string in the module data
    count:  u64         // Byte count of a string value
    isData: bool        // Its value is in the data of the module
    uses:   u32         // Its attributes, as in [[Compiler.Semantic.Attributes]]
}

// Holds the values of an enum.
struct EnumLayout
{
    name:        NameId           // Name
    symbol:      u32              // Declaration
    type:        TypeId           // Its type
    underlying:  TypeId           // Type that stores it
    firstMember: u32              // First value in [[Compiler.Semantic.TypeTable.members]]
    memberCount: u32              // Number of values
    isFlags:     bool             // Its values combine
    isOpen:      bool             // Other values than its own are expected
    state:       ResolveState     // Whether the values are known
}

// Holds an interface.
struct InterfaceLayout
{
    name:        NameId           // Name
    symbol:      u32              // Declaration
    type:        TypeId           // Its type
    base:        TypeId           // Struct that starts what implements it, or `Invalid`
    firstMethod: u32              // First of its methods in the functions of the program
    methodCount: u32              // Number of methods
    state:       ResolveState     // Whether the base is known
}

// Holds every type of a compilation, each one once.
struct TypeTable
{
    records:         Array!{TypeRecord}          // Types
    lists:           Array!{u32}                 // Parameters of function types, and names and types of records
    structs:         Array!{StructLayout}        // Structs, records included
    fields:          Array!{Field}               // Fields of every struct
    cases:           Array!{u32}                 // Field plus one that each value of the tag of a union selects, or zero
    enums:           Array!{EnumLayout}          // Enums
    members:         Array!{EnumMember}          // Values of every enum
    interfaces:      Array!{InterfaceLayout}     // Interfaces
    infoType:        TypeId                      // Struct `Swag.TypeInfo`, or `Invalid` before it is known
    private buckets: Array!{u32}                 // Open-addressed table of types, whose count is a power of two
    private named:   HashTable!{u64, u32}        // Place in its enum of the first value of each name, for the large enums
}

private struct NativeType
{
    kind:  TypeKind
    size:  u64
    align: u16
}

// Number of elements of an array type written `[?]`, until its initial value tells it.
const OpenCount = Swag.U64.Max

// Added to the name of a field that lends its own ones, in the list of a type without a name.
const LendingName = 0x8000_0000_u32

private const NativeTypes: [20] NativeType =
    [
        {.Invalid,          0,  1},
        {.Void,             0,  1},
        {.Bool,             1,  1},
        {.Rune,             4,  4},
        {.S8,               1,  1},
        {.S16,              2,  2},
        {.S32,              4,  4},
        {.S64,              8,  8},
        {.U8,               1,  1},
        {.U16,              2,  2},
        {.U32,              4,  4},
        {.U64,              8,  8},
        {.F32,              4,  4},
        {.F64,              8,  8},
        {.CharacterLiteral, 4,  4},
        {.IntegerLiteral,   8,  8},
        {.FloatLiteral,     8,  8},
        {.String,           16, 8},
        {.Null,             8,  8},
        {.Any,              16, 8}]

private const NativeNames: [20] string =
    [
        "<error>", "void", "bool", "rune", "s8", "s16", "s32", "s64", "u8", "u16", "u32", "u64", "f32",
        "f64", "rune", "integer", "float", "string", "null", "any"]

impl TypeTable
{
    private const InitialBuckets = 256_u64

    // Forgets every type but the native ones, and keeps the storage.
    mtd clear()
        where ends .buckets
        where ends .records
        where ends .interfaces
        where ends .named
        where ends .members
        where ends .enums
        where ends .fields
        where ends .structs
        where ends .lists
    {
        .records.clear()
        .lists.clear()
        .structs.clear()
        .fields.clear()
        .enums.clear()
        .members.clear()
        .named.clear()
        .interfaces.clear()
        .infoType = Native.Invalid
        .buckets.resize(InitialBuckets)
        .buckets.fill(0)
        for native in NativeTypes
        {
            .records.add(TypeRecord{kind: native.kind, size: native.size, align: native.align})
        }

        .records.add(TypeRecord{kind: .String, flags: .Maybe, size: 16, align: 8})
    }

    // Returns a type.
    #[Swag.Inline]
    mtd const get(type: TypeId)->*const TypeRecord
        where never writes => ref .records[type]

    // Returns the family of a type.
    #[Swag.Inline]
    mtd const kindOf(type: TypeId)->TypeKind
        where never writes => .records[type].kind

    // Returns the size of a type in bytes.
    #[Swag.Inline]
    mtd const sizeOf(type: TypeId)->u64
        where never writes => .records[type].size

    // Returns the type that points at `element`.
    mtd pointerTo(element: TypeId, flags: TypeFlags = .Zero)->TypeId
        where ends .buckets
        where ends .records
    {
        return .intern({kind: .Pointer, flags: flags, element: element, size: 8, align: 8})
    }

    // Returns the block pointer type over `element`.
    mtd blockPointerTo(element: TypeId, flags: TypeFlags = .Zero)->TypeId
        where ends .buckets
        where ends .records
    {
        return .intern({kind: .BlockPointer, flags: flags, element: element, size: 8, align: 8})
    }

    // Returns the type `cstring`.
    mtd byteText()->TypeId
        where ends .buckets
        where ends .records => .intern({kind: .CString, element: Native.U8, size: 8, align: 8})

    // Returns the slice type over `element`.
    mtd sliceOf(element: TypeId, flags: TypeFlags = .Zero)->TypeId
        where ends .buckets
        where ends .records
    {
        return .intern({kind: .Slice, flags: flags, element: element, size: 16, align: 8})
    }

    // Returns the type of the code that gives a value of type `result`, or that gives nothing.
    mtd codeOf(result: TypeId)->TypeId
        where ends .buckets
        where ends .records => .intern({kind: .Code, element: result})

    // Returns the type of the remaining arguments of a function.
    mtd variadicOf(element: TypeId, flags: TypeFlags = .Zero)->TypeId
        where ends .buckets
        where ends .records
    {
        return .intern({kind: .Variadic, flags: flags, element: element, size: 16, align: 8})
    }

    // Returns the type of `count` values of type `element`, whose size must be known.
    //
    // `indexer` is the enum whose values index the array, or zero.
    mtd arrayOf(element: TypeId, count: u64, flags: TypeFlags = .Zero, indexer: TypeId = 0)->TypeId
        where ends .buckets
        where ends .records
    {
        let item = deref .get(element)
        return .intern({
            kind: .Array,
            flags: flags,
            element: element,
            index: indexer,
            count: count,
            size: item.size * #wrap count,
            align: flags & .Simd and item.size * count >= 16 ? 16 : item.align})
    }

    // Returns the type of the elements of an array, past the dimensions written together.
    //
    // The dimensions of `[2, 3] s32` are walked and viewed as one, unlike those of `[2] [3] s32`.
    mtd const leafOf(type: TypeId)->TypeId
    {
        var record = .get(type)
        while record.kind == .Array and record.flags & .Joined
        {
            record = .get(record.element)
        }

        return record.element
    }

    // Returns the type of an array with the same elements in one dimension.
    mtd flatten(type: TypeId)->TypeId
        where ends .buckets
        where ends .records
    {
        let leaf  = .leafOf(type)
        let flags = .get(type).flags & .Const
        return .arrayOf(leaf, .get(type).size / Math.max(.sizeOf(leaf), 1), flags)
    }

    // Returns the type of the functions that take `params` and return `result`.
    //
    // `names` are those of the parameters: this type only describes a function, and [[TypeTable.unnamed]]
    // gives the one of its value.
    //
    // `defaults` holds the default value of each parameter, or zero, then the source and the scope of these.
    mtd functionOf(params: [..] const TypeId, result: TypeId, flags: TypeFlags = .Zero, names: [..] const NameId = [], defaults: [..] const u32 = [], owner = 0_u32)->TypeId
        where ends .buckets
        where ends .lists
        where ends .records
    {
        let first  = cast(u32, .lists.count)
        let record = TypeRecord{
            kind: .Function,
            flags: flags | (names.count != 0 ? .Named : .Zero) | (defaults.count != 0 ? .Default : .Zero),
            element: result,
            index: first,
            count: params.count,
            size: 8,
            align: 8,
            owner: owner}

        .lists.add(params)
        .lists.add(names)
        .lists.add(defaults)
        return .internList(record)
    }

    // Returns the type of the closures that a function type describes.
    mtd closureOf(type: TypeId)->TypeId
        where ends .buckets
        where ends .lists
        where ends .records
    {
        var record = deref .get(type)
        var list: Array!{u32}
        list.add(.lists.toSlice()[record.index until record.index + listCount(ref record)])
        record.kind  = .Closure
        record.size  = ClosureSize
        record.index = cast(u32, .lists.count)
        .lists.add(list.toSlice())
        return .internList(record)
    }

    // Returns the type of the values of a function type, without the names of the parameters.
    mtd unnamed(type: TypeId)->TypeId
        where ends .buckets
        where ends .lists
        where ends .records
    {
        let record = deref .get(type)
        if not (record.flags & (TypeFlags.Named | .Default)) and record.owner == 0
        {
            return type
        }

        var params: Array!{TypeId}
        params.add(.lists.toSlice()[record.index until record.index + record.count])
        let plain = .functionOf(params.toSlice(), record.element, record.flags & ~(TypeFlags.Named | .Default))
        return record.kind == .Closure ? .closureOf(plain) : plain
    }

    // Returns the type of a tuple or of a record.
    //
    // `namesAndTypes` holds the name and the type of each field in turn. The sizes of the types
    // must be known. The name of a field with `using` has `LendingName` too.
    //
    // `starts` holds the offset in the module data of the default value of each field, or `NoValue`, when one has any.
    // Such a type is a new one.
    mtd recordOf(namesAndTypes: [..] const u32, flags: TypeFlags = .Zero, starts: [..] const u32 = [])->TypeId
        where ends .structs
        where ends .fields
        where ends .records
        where ends .buckets
        where ends .lists
    {
        let first = cast(u32, .lists.count)
        let count = namesAndTypes.count / 2
        .lists.add(namesAndTypes)
        let shape  = TypeRecord{kind: .Record, flags: flags, index: first, count: count, align: 1}
        let result = starts.count != 0 ? cast(u32, .records.count) : .internList(shape)
        if starts.count != 0
        {
            .records.add(shape)
        }

        if .records[result].element != 0
        {
            return result
        }

        // The element of a record is its layout plus one, zero while it is new.
        var layout: StructLayout
        layout.type       = result
        layout.firstField = cast(u32, .fields.count)
        layout.fieldCount = cast(u32, count)
        layout.state      = .Done
        for i in count
        {
            let shares = i != 0 and flags & .Union != .Zero ? 1_u32 : 0
            let name   = .lists[first + i * 2]
            .fields.add(Field{name: name & ~LendingName, isUsing: cast(bool, name & LendingName), type: .lists[first + i * 2 + 1], shares: shares, start: starts.count != 0 ? starts[i] : NoValue})
        }

        .structs.add(layout)
        .records[result].element = cast(u32, .structs.count)
        .computeLayout(cast(u32, .structs.count - 1))
        return result
    }

    // Adds a declared struct, whose fields come later.
    mtd addStruct(name: NameId, symbol: u32)->TypeId
        where ends .records
        where ends .structs
    {
        let type  = cast(u32, .records.count)
        let index = cast(u32, .structs.count)
        .records.add(TypeRecord{kind: .Struct, index: index, align: 1})
        .structs.add(StructLayout{name: name, symbol: symbol, type: type})
        return type
    }

    // Adds a declared enum, whose values come later.
    mtd addEnum(name: NameId, symbol: u32)->TypeId
        where ends .enums
        where ends .records
    {
        let type  = cast(u32, .records.count)
        let index = cast(u32, .enums.count)
        .records.add(TypeRecord{kind: .Enum, index: index, align: 1})
        .enums.add(EnumLayout{name: name, symbol: symbol, type: type})
        return type
    }

    // Adds a declared interface, whose methods come later.
    mtd addInterface(name: NameId, symbol: u32)->TypeId
        where ends .interfaces
        where ends .records
    {
        let type  = cast(u32, .records.count)
        let index = cast(u32, .interfaces.count)
        .records.add(TypeRecord{kind: .Interface, index: index, size: 16, align: 8})
        .interfaces.add(InterfaceLayout{name: name, symbol: symbol, type: type})
        return type
    }

    // Returns the layout of an interface.
    mtd const interfaceOf(type: TypeId)->*const InterfaceLayout
        where never writes => ref .interfaces[.get(type).index]

    // Places the fields of a struct one after the other and sets the size of its type.
    mtd computeLayout(index: u32)
    {
        let layout  = deref ref .structs[index]
        let isUnion = .records[layout.type].flags & .Union
        let base    = isUnion ? .unionBase(ref layout) : 0_u64
        var size    = 0_u64
        var align   = Math.max(layout.align, 1)
        if layout.tag != Native.Invalid
        {
            size  = .sizeOf(layout.tag)
            align = Math.max(align, .get(layout.tag).align)
        }

        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let record    = deref .get(.fields[i].type)
            var alignment = Math.max(cast(u32, record.align), 1)
            if layout.pack != 0
            {
                alignment = Math.min(alignment, layout.pack)
            }

            alignment = Math.max(alignment, .fields[i].align)
            let shares = .fields[i].shares
            let offset = shares != 0
                         ? .fields[layout.firstField + shares - 1].offset
                         : isUnion ? base : Memory.align(size, alignment)
            .fields[i].offset = offset
            size  = Math.max(size, offset + record.size)
            align = Math.max(align, alignment)
        }

        var hasIdentity: bool
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            // What a struct lends brings the word that tells the whole.
            let field = ref .fields[i]
            let isIt  = field.isUsing and .kindOf(field.type) == .Struct
            .structs[index].holdsIdentity = .structs[index].holdsIdentity or holdsIdentity(me, field.type)
            if isIt and not hasIdentity and .structOf(field.type).isDynamic
            {
                hasIdentity = true
                .structs[index].isDynamic = true
                .structs[index].identity  = cast(u32, field.offset) + .structOf(field.type).identity
            }
        }

        if layout.isDynamic and not hasIdentity
        {
            let least = layout.pack != 0 ? Math.min(layout.pack, 8) : 8_u32
            size                         = Memory.align(size, least)
            .structs[index].identity     = cast(u32, size)
            .structs[index].ownsIdentity = true
            size                         += 8
            align                        = Math.max(align, least)
        }

        .structs[index].holdsIdentity = .structs[index].holdsIdentity or .structs[index].isDynamic

        // Two structs without fields still have two addresses.
        let least = .records[layout.type].kind == .Struct ? 1_u64 : 0
        with .records[layout.type]
        {
            .align = cast(u16, align)
            .size  = Math.max(Memory.align(size, align), least)
        }
    }

    // Returns the fields of a struct.
    mtd const fieldsOf(layout: *const StructLayout)->[..] const Field => rangeOf(ref .fields, layout.firstField, layout.fieldCount)

    // Returns the values of an enum.
    mtd const membersOf(layout: *const EnumLayout)->[..] const EnumMember => rangeOf(ref .members, layout.firstMember, layout.memberCount)

    // Returns the offset of the fields of a union, which come after its tag.
    private mtd const unionBase(layout: *const StructLayout)->u64
    {
        if layout.tag == Native.Invalid
        {
            return 0
        }

        var align = 1_u32
        for ref field in .fieldsOf(layout)
        {
            let own = Math.max(cast(u32, .get(field.type).align), 1)
            align = Math.max(align, Math.max(layout.pack != 0 ? Math.min(own, layout.pack) : own, field.align))
        }

        return Memory.align(.sizeOf(layout.tag), align)
    }

    // Returns the index of the layout of a struct or of a record.
    mtd const structIndex(type: TypeId)->u32
        where never writes
    {
        let record = .get(type)
        return record.kind == .Record ? record.element - 1 : record.index
    }

    // Returns the first field of a struct that holds the byte at `offset`, or `NoValue`.
    internal mtd const fieldHolding(type: TypeId, offset: u64)->u32
    {
        let layout = .structOf(type)
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let field = ref .fields[i]
            if field.offset <= offset and offset < field.offset + .sizeOf(field.type)
            {
                return i
            }
        }

        return NoValue
    }

    // Returns the layout of a struct or of a record.
    mtd const structOf(type: TypeId)->*const StructLayout
        where never writes => ref .structs[.structIndex(type)]

    // Returns the layout of an enum.
    mtd const enumOf(type: TypeId)->*const EnumLayout => ref .enums[.get(type).index]

    // Returns the type of a parameter of a function type.
    mtd const paramOf(function: TypeId, index: u64)->TypeId => .lists[.get(function).index + index] & ~MovedParam

    // Returns the type of a parameter with [[MovedParam]] when its argument is handed over, as `functionOf` takes it.
    mtd const statedParamOf(function: TypeId, index: u64)->TypeId => .lists[.get(function).index + index]

    // Returns whether the argument of a parameter is handed over.
    mtd const movesParam(function: TypeId, index: u64)->bool => .statedParamOf(function, index) & MovedParam != 0

    // Returns `type` with `flags` added.
    mtd withFlags(type: TypeId, flags: TypeFlags)->TypeId
        where ends .buckets
        where ends .records
    {
        // Most types have them already.
        if .get(type).flags & flags == flags
        {
            return type
        }

        var record = deref .get(type)
        record.flags |= flags
        return .derived(type, record)
    }

    // Returns `type` with `flags` removed.
    mtd withoutFlags(type: TypeId, flags: TypeFlags)->TypeId
        where ends .buckets
        where ends .records
    {
        if .get(type).flags & flags == .Zero
        {
            return type
        }

        var record = deref .get(type)
        record.flags &= ~flags
        return .derived(type, record)
    }

    // Returns the distinct type that a strict alias makes from `type`, whose size must be known.
    mtd strictOf(type: TypeId, symbol: u32, name: NameId)->TypeId
        where ends .buckets
        where ends .records
    {
        var record = deref .get(type)
        record.strict     = symbol
        record.strictName = name
        return .intern(record)
    }

    // Returns the type of the same pointers to another type.
    mtd pointingAt(type, element: TypeId)->TypeId
        where ends .buckets
        where ends .records
    {
        var record = deref .get(type)
        record.element = element
        return .intern(record)
    }

    // Returns the type that a strict alias stands for, or `type` when it is not one.
    mtd const plainOf(type: TypeId)->TypeId
        where never writes
    {
        var record = deref .get(type)
        if record.strict == 0
        {
            return type
        }

        record.strict     = 0
        record.strictName = 0
        switch record.kind
        {
        case .Struct:
            return .structs[record.index].type

        case .Enum:
            return .enums[record.index].type

        case .String:
            return record.flags & .Maybe ? Native.MaybeString : Native.String

        case .Interface:
            return record.flags == .Zero ? .interfaces[record.index].type : .search(ref record)

        case .Any:
            return record.flags == .Zero ? Native.Any : .search(ref record)

        case .Pointer, .BlockPointer, .CString, .Slice, .Array, .Record, .Function, .Closure:

            // It was made with the strict one.
            return .search(ref record)

        default:
            return cast(u32, .nativeIndex(record.kind))
        }
    }

    private mtd derived(type: TypeId, record: TypeRecord)->TypeId
        where ends .buckets
        where ends .records
    {
        if record.flags == .get(type).flags
        {
            return type
        }

        if record.strict != 0
        {
            var plain = record
            plain.strict     = 0
            plain.strictName = 0
            discard .derived(.plainOf(type), plain)
            return .intern(record)
        }

        if record.kind == .String
        {
            return record.flags & .Maybe ? Native.MaybeString : Native.String
        }

        if record.flags == .Zero and (record.kind == .Any or record.kind == .Interface)
        {
            return record.kind == .Any ? Native.Any : .interfaces[record.index].type
        }

        return .intern(record)
    }

    #[Swag.Inline]
    {
        // Returns whether a kind is an integer with a size.
        func isInteger(kind: TypeKind)->bool => kind >= .S8 and kind <= .U64

        // Returns whether a kind is an integer, a constant that adapts to its context included.
        func isAnyInteger(kind: TypeKind)->bool => isInteger(kind) or kind == .IntegerLiteral

        // Returns whether a kind is a signed integer with a size.
        func isSigned(kind: TypeKind)->bool => kind >= .S8 and kind <= .S64

        // Returns whether a kind is a float with a size.
        func isFloat(kind: TypeKind)->bool => kind == .F32 or kind == .F64

        // Returns whether a kind is a constant that adapts to its context.
        func isLiteral(kind: TypeKind)->bool => kind >= .CharacterLiteral and kind <= .FloatLiteral

        // Returns whether a kind is a number, runes and adaptable constants included.
        func isNumeric(kind: TypeKind)->bool => kind >= .Rune and kind <= .FloatLiteral

        // Returns whether a kind is stored as an address and a count.
        func isPair(kind: TypeKind)->bool => kind == .String or kind == .Slice or kind == .Variadic or isDynamic(kind)

        // Returns whether a kind is stored as the address of a value and that of what tells its type.
        func isDynamic(kind: TypeKind)->bool => kind == .Any or kind == .Interface

        // Returns whether a kind lives in memory rather than in values.
        func isAggregate(kind: TypeKind)->bool => kind >= .Array and kind <= .Closure

        // Returns whether a kind is made of fields: a struct, a tuple or a record without a name.
        func hasFields(kind: TypeKind)->bool => kind == .Struct or kind == .Record

        // Returns whether a kind is the address of a value, or that of several ones.
        func isPointer(kind: TypeKind)->bool => kind == .Pointer or kind == .BlockPointer

        // Returns whether a kind is a single address.
        func isAddress(kind: TypeKind)->bool
        {
            return isPointer(kind) or
                   kind == .CString or
                   kind == .Function or
                   kind == .Null
        }
    }

    // Returns the kind of the values that store a type: the underlying one for an enum.
    mtd const storageKind(type: TypeId)->TypeKind
    {
        let record = .get(type)
        return record.kind == .Enum ? .kindOf(record.element) : record.kind
    }

    // Returns the number of arguments of the code that a parameter of a type takes.
    mtd const argumentCount(type: TypeId)->u32 => TypeTable.isPair(.storageKind(type)) ? 2 : 1

    // Returns the width in bits of a scalar type.
    mtd const bitsOf(type: TypeId)->u32 => cast(u32, .sizeOf(type) * 8)

    // Returns whether a type has a value of zero: one that is all zero bytes.
    mtd const allowsNull(type: TypeId)->bool
    {
        let record = .get(type)
        return record.flags & .Maybe or record.kind == .Null
    }

    // Returns whether `maybe` applies to a kind.
    func acceptsMaybe(kind: TypeKind)->bool
    {
        return kind == .Pointer or
               kind == .BlockPointer or
               kind == .CString or
               kind == .Function or
               kind == .Closure or
               isPair(kind)
    }

    // Returns whether a type is the address of a `Swag.TypeInfo`.
    private mtd const isInfo(type: TypeId)->bool
    {
        let record = .get(type)
        return record.kind == .Pointer and record.element == .infoType and .infoType != Native.Invalid
    }

    // Adds the name of `type`, as the source would write it, to `text`.
    //
    // With `owner`, a declared type is named with the scopes that hold it.
    mtd const appendName(text: *String, type: TypeId, names: *const NameTable, owner: maybe *const Program = null, inReturnType = false)
        where ends text.buffer
    {
        let record = .get(type)
        if record.flags & .Maybe
        {
            text.append("maybe ")
        }

        if record.strict != 0
        {
            appendDeclared(text, record.strictName, record.strict, names, owner)
            return
        }

        switch record.kind
        {
        case .Code:
            text.append(record.element == Native.Void ? "#code" : "#code->")
            if record.element != Native.Void
            {
                .appendName(text, record.element, names, owner, inReturnType)
            }

            return

        case .Pointer:
            if record.element == .infoType and .infoType != Native.Invalid and record.flags & .Const
            {
                text.append("typeinfo")
                return
            }

            text.append("*")

        case .BlockPointer:
            text.append("[*] ")

        case .Slice:
            text.append("[..] ")

        case .Variadic:
            if not (record.flags & .Open)
            {
                .appendName(text, record.element, names, owner, inReturnType)
            }

            text.append("...")
            return

        case .Array:
            text.append(record.flags & .Simd ? "#simd " : "")
            .appendDimensions(text, type, names, owner)
            var element = record.element
            if record.flags & .Joined
            {
                element = .leafOf(type)
            }

            let next     = .get(element)
            let isNested = next.kind == .Array and next.strict == 0 and not (next.flags & .Simd)
            text.append(record.flags & .Const ? " const " : isNested ? "" : " ")
            .appendName(text, element, names, owner, inReturnType)
            return

        case .Struct:
            appendDeclared(text, .structs[record.index].name, .structs[record.index].symbol, names, owner)
            return

        case .Enum:
            appendDeclared(text, .enums[record.index].name, .enums[record.index].symbol, names, owner)
            return

        case .Interface:
            text.append(record.flags & .Const ? "const " : "")
            appendDeclared(text, .interfaces[record.index].name, .interfaces[record.index].symbol, names, owner)
            return

        case .Record:
            .appendRecord(text, type, names, owner)
            return

        case .Function, .Closure:
            text.append(inReturnType ? "(" : "")
            .appendFunction(text, type, names, owner)
            text.append(inReturnType ? ")" : "")
            return

        case .Any:
            text.append(record.flags & .Const ? "const any" : "any")
            return

        case .CString:
            text.append(record.flags & .Const ? "const cstring" : "cstring")
            return

        default:
            text.append(NativeNames[.nativeIndex(record.kind)])
            return
        }

        if record.flags & .Const
        {
            text.append("const ")
        }

        // Without these, `const` would also seem to be about what the inner type points at.
        let inner   = .get(record.element)
        let isPlain = inner.strict == 0 and
                      not (inner.flags & .Maybe) and
                      not .isInfo(record.element)
        let isWrapped = record.flags & .Const and
                        isPlain and
                        (inner.kind == .Pointer or
                         inner.kind == .BlockPointer or
                         inner.kind == .Slice or
                         inner.kind == .Array)
        text.append(isWrapped ? "(" : "")
        .appendName(text, record.element, names, owner, inReturnType and not isWrapped)
        text.append(isWrapped ? ")" : "")
    }

    private func appendDeclared(text: *String, name: NameId, symbol: u32, names: *const NameTable, owner: maybe *const Program)
    {
        text.append(owner == null or symbol == 0 ? names.get(name) : scopedName(owner, symbol).toString())
    }

    private mtd const nativeIndex(kind: TypeKind)->u64 => cast(u64, cast(u8, kind))

    private mtd const appendDimension(text: *String, record: *const TypeRecord, names: *const NameTable, owner: maybe *const Program)
    {
        if record.index != 0
        {
            .appendName(text, record.index, names, owner)
            return
        }

        text.append(Format.toString("%", record.count))
    }

    private mtd const appendDimensions(text: *String, type: TypeId, names: *const NameTable, owner: maybe *const Program)
    {
        let record = .get(type)
        if record.flags & .Unsized or record.count == OpenCount
        {
            text.append("[?]")
            return
        }

        text.append("[")
        .appendDimension(text, record, names, owner)
        var next = record
        while next.flags & .Joined
        {
            next = .get(next.element)
            text.append(", ")
            .appendDimension(text, next, names, owner)
        }

        text.append("]")
    }

    private mtd const appendRecord(text: *String, type: TypeId, names: *const NameTable, owner: maybe *const Program)
    {
        let record  = .get(type)
        let isTuple = record.flags & .Tuple
        text.append(isTuple ? record.flags & .Listed ? "[" : "(" : record.flags & .Union ? "union {" : "{")
        for i in record.count
        {
            if i != 0
            {
                text.append(", ")
            }

            let name = .lists[record.index + i * 2] & ~LendingName
            if not isTuple
            {
                text.append(names.get(name))
                text.append(": ")
            }

            .appendName(text, .lists[record.index + i * 2 + 1], names, owner)
        }

        text.append(isTuple ? record.flags & .Listed ? "]" : ")" : "}")
    }

    private mtd const appendFunction(text: *String, type: TypeId, names: *const NameTable, owner: maybe *const Program)
    {
        let record = .get(type)
        text.append(record.flags & .Method ? "mtd" : "func")
        text.append(record.kind == .Closure ? "||(" : "(")
        for i in record.count
        {
            if i != 0
            {
                text.append(", ")
            }

            if record.flags & .Named and .lists[record.index + record.count + i] != 0
            {
                text.append(names.get(.lists[record.index + record.count + i]))
                text.append(": ")
            }

            text.append(.movesParam(type, i) ? "#move " : "")
            .appendName(text, .paramOf(type, i), names, owner)
        }

        text.append(")")
        if record.element != Native.Void
        {
            text.append("->")
            .appendName(text, record.element, names, owner, inReturnType: true)
        }

        text.append(record.flags & .Fail ? " fail" : "")
    }

    // Returns the number of items a record owns in `lists`.
    private func listCount(record: *const TypeRecord)->u64
    {
        if record.kind == .Function or record.kind == .Closure
        {
            let hasDefaults = record.flags & .Default != .Zero
            return record.count * (record.flags & .Named ? 2_u64 : 1_u64) + (hasDefaults ? record.count + 2 : 0)
        }

        return record.kind == .Record ? record.count * 2 : 0
    }

    // Keeps the list just added to `lists` only when it makes a new type.
    private mtd internList(record: TypeRecord)->TypeId
    {
        let known  = .records.count
        let result = .intern(record)
        if .records.count == known
        {
            .lists.resize(record.index)
        }

        return result
    }

    // Returns the type that has these particularities, or `Invalid`.
    private mtd const search(record: *const TypeRecord)->TypeId
    {
        let mask = .buckets.count - 1
        var slot = .hashOf(record) & mask
        while .buckets[slot] != 0
        {
            if .isSame(.get(.buckets[slot]), record)
            {
                return .buckets[slot]
            }

            slot = (slot + 1) & mask
        }

        return Native.Invalid
    }

    private mtd intern(record: TypeRecord)->TypeId
    {
        let hash = .hashOf(ref record)
        let mask = .buckets.count - 1
        var slot = hash & mask
        while .buckets[slot] != 0
        {
            let id = .buckets[slot]
            if .isSame(.get(id), ref record)
            {
                return id
            }

            slot = (slot + 1) & mask
        }

        let id = cast(u32, .records.count)
        .records.add(record)
        .buckets[slot] = id
        if .records.count * 2 > .buckets.count
        {
            .grow()
        }

        return id
    }

    private mtd const hashOf(record: *const TypeRecord)->u32
    {
        const Prime = 0x9E37_79B1_u32
        var hash = cast(u32, cast(u8, record.kind)) * 65536 + cast(u16, record.flags)
        hash = (hash * #wrap Prime) ^
               cast #wrap (u32, record.count) ^
               record.strict ^
               (record.owner * #wrap 31)
        if record.kind != .Record
        {
            hash = (hash * #wrap Prime) ^ record.element
        }

        for i in listCount(record)
        {
            hash = (hash * #wrap Prime) ^ .lists[record.index + i]
        }

        hash = hash * #wrap Prime
        return hash ^ (hash >> 15)
    }

    private mtd const isSame(left, right: *const TypeRecord)->bool
    {
        if left.strict != right.strict or
           left.owner != right.owner or
           left.kind != right.kind or
           left.flags != right.flags or
           left.count != right.count
        {
            return false
        }

        if left.kind != .Record and left.element != right.element
        {
            return false
        }

        let isNamed = left.kind == .Struct or left.kind == .Enum or left.kind == .Array or left.kind == .Interface
        if isNamed and left.index != right.index
        {
            return false
        }

        for i in listCount(left)
        {
            if .lists[left.index + i] != .lists[right.index + i]
            {
                return false
            }
        }

        return true
    }

    private mtd grow()
    {
        let count = .buckets.count * 2
        .buckets.resize(count)
        .buckets.fill(0)
        for id in cast(u32, NativeTypes.count) + 1 until cast(u32, .records.count)
        {
            // A declared type is never searched for.
            let record  = .get(id)
            let isPlain = record.kind == .Struct or record.kind == .Enum or record.kind == .Interface and record.flags == .Zero
            if record.strict == 0 and isPlain
            {
                continue
            }

            var slot = .hashOf(record) & (count - 1)
            while .buckets[slot] != 0
            {
                slot = (slot + 1) & (count - 1)
            }

            .buckets[slot] = id
        }
    }
}
