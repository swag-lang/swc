#global namespace Usd

using Core, Core.Math

// A prim index that names no prim.
const NoPrim = Swag.U32.Max

// The C++ type of a USD value. The numbers are the type codes of the crate format, version 0.13.
enum ValueType: u8
{
    Invalid            = 0
    Bool               = 1
    UChar              = 2
    Int                = 3
    UInt               = 4
    Int64              = 5
    UInt64             = 6
    Half               = 7
    Float              = 8
    Double             = 9
    String             = 10
    Token              = 11
    AssetPath          = 12
    Matrix2d           = 13
    Matrix3d           = 14
    Matrix4d           = 15
    Quatd              = 16
    Quatf              = 17
    Quath              = 18
    Vec2d              = 19
    Vec2f              = 20
    Vec2h              = 21
    Vec2i              = 22
    Vec3d              = 23
    Vec3f              = 24
    Vec3h              = 25
    Vec3i              = 26
    Vec4d              = 27
    Vec4f              = 28
    Vec4h              = 29
    Vec4i              = 30
    Dictionary         = 31
    TokenListOp        = 32
    StringListOp       = 33
    PathListOp         = 34
    ReferenceListOp    = 35
    IntListOp          = 36
    Int64ListOp        = 37
    UIntListOp         = 38
    UInt64ListOp       = 39
    PathVector         = 40
    TokenVector        = 41
    Specifier          = 42
    Permission         = 43
    Variability        = 44
    VariantSelections  = 45
    TimeSamples        = 46
    Payload            = 47
    DoubleVector       = 48
    LayerOffsetVector  = 49
    StringVector       = 50
    ValueBlock         = 51
    Value              = 52
    Unregistered       = 53
    UnregisteredListOp = 54
    PayloadListOp      = 55
    TimeCode           = 56
    PathExpression     = 57
    Relocates          = 58
    Spline             = 59
    AnimationBlock     = 60
}

// The scalar a numeric [[Prism.Usd.ValueType]] is made of.
enum ComponentKind: u8 { None, Bool, UChar, Int, UInt, Int64, UInt64, Half, Float, Double }

// Memory shape of one element of a numeric type: `count` scalars of `kind`.
struct ElementLayout
{
    kind:  ComponentKind
    count: u32
}

// One named entry of a dictionary value.
struct DictionaryEntry
{
    name:     String
    typeName: String     // USDA type name, such as `double3` or `string[]`; empty when the source gives none.
    value:    Value
}

// One USD value: a scalar or an array of one type.
//
// Numeric elements are packed in `bytes`, little-endian, in the order the crate format stores
// them: vectors by component, matrices row by row (USD multiplies row vectors, like
// [[Core.Math.Matrix4x4]]), and quaternions as x, y, z then w. Mind that USDA text writes w first.
//
// Strings, tokens, asset paths (without `@`) and path expressions are in `strings`. A dictionary
// is in `entries`. A list-op metadata of the token, string or integer kinds is a dictionary-like
// value too: its `entries` are named `explicit`, `add`, `prepend`, `append`, `delete` and
// `reorder`, each an array value, and only the ones present exist (an explicit empty list has an
// empty `explicit` entry). `Unregistered` keeps the source text in `strings`.
//
// An edit of an array has its literals in place of the elements, and its instructions in the only
// entry; [[Prism.Usd.applyArrayEdit]] applies it. A composed stage has none.
//
// `ValueBlock` is the authored `None`, which hides weaker opinions. `Invalid` means no value.
struct Value
{
    type:    ValueType
    isArray: bool
    isEdit:  bool
    bytes:   Array!{u8}
    strings: Array!{String}
    entries: Array!{DictionaryEntry}
}

// One named metadata field of a layer, a prim or a property.
struct Field
{
    name:  String
    value: Value
}

// Values of an attribute over time codes, strictly increasing. A sample can be a `ValueBlock`.
struct TimeSamples
{
    times:  Array!{f64}
    values: Array!{Value}
}

func elementLayout(type: ValueType)->ElementLayout
{
    switch type
    {
    case .Bool:          return {.Bool, 1}
    case .UChar:         return {.UChar, 1}
    case .Int:           return {.Int, 1}
    case .UInt:          return {.UInt, 1}
    case .Int64:         return {.Int64, 1}
    case .UInt64:        return {.UInt64, 1}
    case .Half:          return {.Half, 1}
    case .Float:         return {.Float, 1}
    case .Double, .TimeCode, .DoubleVector: return {.Double, 1}
    case .Matrix2d:      return {.Double, 4}
    case .Matrix3d:      return {.Double, 9}
    case .Matrix4d:      return {.Double, 16}
    case .Quatd, .Vec4d: return {.Double, 4}
    case .Quatf, .Vec4f: return {.Float, 4}
    case .Quath, .Vec4h: return {.Half, 4}
    case .Vec2d:         return {.Double, 2}
    case .Vec2f:         return {.Float, 2}
    case .Vec2h:         return {.Half, 2}
    case .Vec2i:         return {.Int, 2}
    case .Vec3d:         return {.Double, 3}
    case .Vec3f:         return {.Float, 3}
    case .Vec3h:         return {.Half, 3}
    case .Vec3i:         return {.Int, 3}
    case .Vec4i:         return {.Int, 4}
    default:             return {.None, 0}
    }
}

func componentSize(kind: ComponentKind)->u32
{
    switch kind
    {
    case .None:                    return 0
    case .Bool, .UChar:            return 1
    case .Half:                    return 2
    case .Int, .UInt, .Float:      return 4
    case .Int64, .UInt64, .Double: return 8
    }
}

// Views packed bytes as the scalars of type `T` they hold. A plain slice cast would keep the count.
#[Swag.Inline]
func scalarsOf!{T}(bytes: [..] const u8)->[..] const T
{
    return Swag.makeSlice(cast([*] const T, bytes.buffer), bytes.count / #sizeof(T))
}

// Views packed bytes as scalars of type `T` to write.
#[Swag.Inline]
func writableScalarsOf!{T}(bytes: [..] u8)->[..] T
{
    return Swag.makeSlice(cast([*] T, bytes.buffer), bytes.count / #sizeof(T))
}

// Returns where the `count` values from `start` are, for a loop too hot to make a slice of them.
// They have to be there; the builds with bounds checks verify it.
#[Swag.Inline]
func pointerAt!{T}(values: [..] const T, start, count: u64)->[*] const T
{
    #static if #safety(Swag.SafetyWhat.BoundCheck)
    {
        return values[start until start + count].buffer
    }
    else
    {
        discard count
        return values.buffer + start
    }
}

impl Value
{
    // Makes a scalar token, string, asset path or path expression.
    func ofString(type: ValueType, text: string)->Value
    {
        var result: #returntype
        result.type = type
        result.strings.add(text)
        return result
    }

    func ofToken(text: string)->Value => ofString(.Token, text)

    // Makes a numeric value from its packed elements, a scalar of `T` or an array.
    func ofElements!{T}(type: ValueType, elements: [..] const T, isArray: bool)->Value
    {
        let layout = elementLayout(type)
        Swag.assert(#sizeof(T) * elements.count % (layout.count * componentSize(layout.kind)) == 0)
        var result: #returntype
        result.type    = type
        result.isArray = isArray
        result.bytes.add(Swag.makeSlice(cast([*] const u8, elements.buffer), elements.count * #sizeof(T)))
        return result
    }

    mtd const isValid()->bool => .type != .Invalid and .type != .ValueBlock

    // Returns the number of elements: one for a scalar.
    mtd const count()->u64
    {
        let layout = elementLayout(.type)
        if layout.count
        {
            return .bytes.count / (layout.count * componentSize(layout.kind))
        }

        return .strings.count
    }

    // Returns scalar `index` of the packed numbers as a double, whatever its stored type.
    mtd const number(index: u64)->f64
    {
        let layout = elementLayout(.type)
        let at     = index * componentSize(layout.kind)
        if layout.kind == .None or at + componentSize(layout.kind) > .bytes.count
        {
            return 0
        }

        let source = .bytes.toSlice().buffer + at

        func read!{T}(from: [*] const u8)->T
        {
            var result: T
            Memory.copy(cast([*] u8, ref result), from, #sizeof(T))
            return result
        }

        switch layout.kind
        {
        case .None:         return 0
        case .Bool, .UChar: return cast(f64, source[0])
        case .Int:          return cast(f64, read!{s32}(source))
        case .UInt:         return cast(f64, read!{u32}(source))
        case .Int64:        return cast(f64, read!{s64}(source))
        case .UInt64:       return cast(f64, read!{u64}(source))
        case .Half:         return cast(f64, halfToFloat(read!{u16}(source)))
        case .Float:        return cast(f64, read!{f32}(source))
        case .Double:       return read!{f64}(source)
        }
    }

    // Returns the first string, empty when the value holds none.
    mtd const text()->string => .strings.isEmpty() ? "" : .strings[0].toString()

    // Returns every packed number as `f32`, empty for a value that is not numeric.
    mtd const floats()->Array!{f32}
    {
        var result: #returntype
        let layout = elementLayout(.type)
        if not layout.count
        {
            return result
        }

        result.resize(.bytes.count / componentSize(layout.kind))
        if layout.kind == .Float
        {
            Memory.copy(cast([*] u8, result.toSlice().buffer), .bytes.toSlice().buffer, result.count * #sizeof(f32))
            return result
        }

        for ref value, index in result
        {
            deref value = cast(f32, .number(index))
        }

        return result
    }
}

// Expands an IEEE 754 half-precision number.
func halfToFloat(half: u16)->f32
{
    let sign     = cast(u32, half & 0x8000) << 16
    let exponent = cast(u32, half >> 10) & 31
    let mantissa = cast(u32, half & 1023)
    if exponent == 0
    {
        let magnitude = cast(f32, mantissa) * (1.0 / 16777216.0)
        return sign ? -magnitude : magnitude
    }

    let bits = exponent == 31 ? 0x7F80_0000 | (mantissa << 13) : ((exponent + 112) << 23) | (mantissa << 13)
    return cast #bit(f32, sign | bits)
}
