#global namespace StrConv
#global #[Swag.StrictSafety]

using Swag, Core.Errors

// Reject overflow before touching the destination, and return the consumed byte count.
#[Swag.Trusted("The address shows a value of the type that comes with it: strict code answers for it where it gives an address without a type")]
private func storeParsedNumber!{T}(destination: *void, parsed: struct {value: T, eat: u32, ovf: bool})->u32 fail
{
    if parsed.ovf
    {
        fail OverflowError{}
    }

    deref cast(*T, destination) = parsed.value
    return parsed.eat
}

// Reads the value of an enum from its `size` bytes, whatever its underlying type.
#[Swag.Trusted("The address shows a value of the type that comes with it: strict code answers for it where it gives an address without a type")]
private func loadEnumBits(source: *const void, size: u32)->u64
{
    switch size
    {
    case 1:  return cast(u64, deref cast(*const u8, source))
    case 2:  return cast(u64, deref cast(*const u16, source))
    case 4:  return cast(u64, deref cast(*const u32, source))
    case 8:  return deref cast(*const u64, source)
    default: unreachable
    }
}

#[Swag.Trusted("The address shows a value of the type that comes with it: strict code answers for it where it gives an address without a type")]
private func storeEnumBits(destination: *void, size: u32, bits: u64)
{
    switch size
    {
    case 1:  deref cast(*u8, destination) = cast(u8, bits)
    case 2:  deref cast(*u16, destination) = cast(u16, bits)
    case 4:  deref cast(*u32, destination) = cast(u32, bits)
    case 8:  deref cast(*u64, destination) = bits
    default: unreachable
    }
}

// Parses one array element into `slot`, and returns the text after it and its trailing blanks.
#[Swag.Trusted("The address shows a value of the type that comes with it: strict code answers for it where it gives an address without a type")]
private func parseArrayElement(slot: *void, elementType: typeinfo, text: string)->string fail
{
    let rest = try parseValue(slot, elementType, text)
    if rest.count >= text.count
    {
        fail InvalidFormatError{"array value parser did not consume input"}
    }

    return Tokenize.eatSpaces(rest)
}

// Parses an enum value, or '|'-separated flags for an enum with `Swag.EnumFlags`.
#[Swag.Trusted("The address shows a value of the type that comes with it: strict code answers for it where it gives an address without a type")]
private func parseEnumValue(addr: *void, enumType: *const TypeInfoEnum, text: string)->string fail
{
    let rawType = unwrap enumType.rawType
    if rawType != string and enumType.sizeof > 8
    {
        fail UnsupportedFormatError{Errors.mkString(Format.toString("unsupported enum type [[%]]", rawType.name))}
    }

    let enumFlags = Reflection.hasAttribute(enumType, EnumFlags)
    var rest      = text
    var bits      = 0_u64
    for
    {
        rest = Tokenize.eatSpaces(rest)
        let id    = try parseIdentifier(rest)
        let value = Reflection.enumValue(enumType, id)
        if not value
        {
            fail InvalidFormatError{Errors.mkString(Format.toString("unknown enum value [[%]]", id))}
        }

        let enumValue = unwrap value.value
        rest = Tokenize.eatCount(rest, id.count)
        if rawType == string
        {
            deref cast(*string, addr) = deref cast(*const string, enumValue)
            return rest
        }

        bits |= loadEnumBits(enumValue, enumType.sizeof)
        if not enumFlags
        {
            break
        }

        rest = Tokenize.eatSpaces(rest)
        if not rest.count or rest[0] == '#'
        {
            break
        }

        if rest[0] != '|'
        {
            fail InvalidFormatError{"invalid enum flags format"}
        }

        rest = Tokenize.eatCount(rest, 1)
    }

    storeEnumBits(addr, enumType.sizeof, bits)
    return rest
}

// Parses a brace-enclosed list of field values in declaration order.
#[Swag.Trusted("The address shows a value of the type that comes with it: strict code answers for it where it gives an address without a type")]
private func parseStruct(addr: *void, structType: *const TypeInfoStruct, text: string)->string fail
{
    if not text.count or text[0] != '{'
    {
        fail InvalidFormatError{Errors.mkString(Format.toString("missing [[{]] for struct [[%]]", structType.name))}
    }

    var rest = Tokenize.eatSpaces(text[1 to])
    for field in structType.fields
    {
        if not rest.count or rest[0] == '}'
        {
            break
        }

        rest = try parseValue(cast([*] u8, addr) + field.offset, unwrap field.pointedType(), rest)
        rest = Tokenize.eatSpaces(rest)
        if rest.count and rest[0] == ','
        {
            rest = Tokenize.eatSpaces(rest[1 to])
        }
    }

    if not rest.count or rest[0] != '}'
    {
        fail InvalidFormatError{Errors.mkString(Format.toString("missing [[}]] for struct [[%]]", structType.name))}
    }

    return rest[1 to]
}

// Parses a value of type `type` from the start of `buf` into `addr`, and returns the rest of `buf`.
//
// `addr` must point to initialized storage that can hold a `type`. Accepted types are:
// - `s8`, `s16`, `s32`, `s64`, `u8`, `u16`, `u32`, `u64`, `rune`, `bool`, `f32` and `f64`;
// - [[Core.String]], but not `string`, which would borrow the transient `buf`;
// - an enum, with or without `Swag.EnumFlags`, whose flags are separated by '|';
// - a type that implements [[Core.StrConv.IPokeValue]], which parses its own text;
// - a struct, as a brace-enclosed list of field values in declaration order, such as
//   `{{1 29 27 27} 0}`: a `}` before the last field leaves the remaining fields untouched,
//   and `,` between two values is accepted.
//
// When `type` is a static array or a [[Core.Array]] of those types, `buf` holds several values
// separated with blanks, up to its end or a '#'. Each array element parser must consume input.
#[Swag.NeedsTrust("nothing says that the address shows a value of the type that the description states"), Swag.Trusted("The address shows a value of the type that comes with it: strict code answers for it where it gives an address without a type")]
public func parseValue(addr: *void, type: typeinfo, buf: string)->string fail
    where result from buf
    where ends addr
{
    var text = Tokenize.eatSpaces(buf)

    // Dynamic Core.Array
    let elementType = Reflection.dynamicArrayElementType(type)
    if elementType
    {
        while text.count and text[0] != '#'
        {
            let slot = Reflection.appendDynamicArrayElement(addr, elementType)
            text = try parseArrayElement(slot, elementType, text)
        }

        return text
    }

    // Static array
    if Reflection.isStaticArray(type)
    {
        let arrayType = assume cast(*const TypeInfoArray, type)
        var slot      = cast([*] u8, addr)
        var count     = 0_u64
        while text.count and text[0] != '#'
        {
            if count == arrayType.totalCount
            {
                fail InvalidFormatError{"too many static array values"}
            }

            text  = try parseArrayElement(slot, arrayType.finalType, text)
            slot  += arrayType.finalType.sizeof
            count += 1
        }

        return text
    }

    if Reflection.isEnum(type)
    {
        return try parseEnumValue(addr, assume cast(*const TypeInfoEnum, type), text)
    }

    // Decode interface
    if let itf = Swag.makeInterface(addr, type, IPokeValue)
    {
        return try itf.poke(text)
    }

    // 'Core.String' decodes as a quoted literal below.
    if Reflection.isStruct(type) and type != String
    {
        return try parseStruct(addr, assume cast(*const TypeInfoStruct, type), text)
    }

    // Basic types. A native type reaching this function from another module is a
    // different typeinfo instance, so the disaddr reads the native kind instead of
    // switching on typeinfo identity.
    var eat = 0_u32
    if type == String
    {
        eat = try parseString(cast(*String, addr), text)
        return Tokenize.eatCount(text, cast(u64, eat))
    }

    if not Reflection.isNative(type)
    {
        fail UnsupportedFormatError{Errors.mkString(Format.toString("unsupported type [[%]]", type.name))}
    }

    let nativeType = assume cast(*const TypeInfoNative, type)
    switch nativeType.nativeKind
    {
    case .S8:
        eat = try storeParsedNumber(addr, try parseS8(text))

    case .S16:
        eat = try storeParsedNumber(addr, try parseS16(text))

    case .S32:
        eat = try storeParsedNumber(addr, try parseS32(text))

    case .S64:
        eat = try storeParsedNumber(addr, try parseS64(text))

    case .U8:
        eat = try storeParsedNumber(addr, try parseU8(text))

    case .U16:
        eat = try storeParsedNumber(addr, try parseU16(text))

    case .U32:
        eat = try storeParsedNumber(addr, try parseU32(text))

    case .U64:
        eat = try storeParsedNumber(addr, try parseU64(text))

    case .F32:
        eat = try storeParsedNumber(addr, try parseF32(text))

    case .F64:
        eat = try storeParsedNumber(addr, try parseF64(text))

    case .Bool:
        let parsed = try parseBool(text)
        deref cast(*bool, addr) = parsed.value
        eat = parsed.eat

    case .Rune:
        let parsed = try parseRune(text)
        deref cast(*rune, addr) = parsed.value
        eat = parsed.eat

    default:
        fail UnsupportedFormatError{Errors.mkString(Format.toString("unsupported type [[%]]", type.name))}
    }

    return Tokenize.eatCount(text, cast(u64, eat))
}
