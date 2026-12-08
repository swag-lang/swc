#global #[Swag.Proven(.BoundCheck | .Overflow)]
#global public
#global namespace Reflection

using Swag

// Returns an enum's underlying native type, or the input type when it is not an enum.
#[ConstExpr]
func enumUnderlyingType(type: typeinfo)->typeinfo
{
    if not isEnum(type)
    {
        return type
    }

    let enumType = assume cast(*const TypeInfoEnum, type)
    return unwrap enumType.rawType
}

// Returns reflected information for a named enum value, or null.
#[ConstExpr]
func enumValue(type: maybe typeinfo, name: maybe string)->maybe *const TypeValue
{
    if not isEnum(type)
    {
        return null
    }

    let typeEnum = assume cast(*const TypeInfoEnum, type)
    for ref caseInfo in typeEnum.values where caseInfo.name == name
    {
        return caseInfo
    }

    return null
}

// Returns whether an underlying enum value stored at `valueAddress` names a declared member.
func hasDeclaredValue(type: maybe typeinfo, valueAddress: maybe *const void)->bool
{
    if not isEnum(type) or not valueAddress
    {
        return false
    }

    let typeEnum = assume cast(*const TypeInfoEnum, type)
    let rawType  = unwrap typeEnum.rawType
    switch rawType.sizeof
    {
    case 1:
        let value = deref cast(*const u8, valueAddress)
        for ref caseInfo in typeEnum.values where caseInfo.value
        {
            if deref cast(*const u8, caseInfo.value) == value
            {
                return true
            }
        }

    case 2:
        let value = deref cast(*const u16, valueAddress)
        for ref caseInfo in typeEnum.values where caseInfo.value
        {
            if deref cast(*const u16, caseInfo.value) == value
            {
                return true
            }
        }

    case 4:
        let value = deref cast(*const u32, valueAddress)
        for ref caseInfo in typeEnum.values where caseInfo.value
        {
            if deref cast(*const u32, caseInfo.value) == value
            {
                return true
            }
        }

    case 8:
        let value = deref cast(*const u64, valueAddress)
        for ref caseInfo in typeEnum.values where caseInfo.value
        {
            if deref cast(*const u64, caseInfo.value) == value
            {
                return true
            }
        }

    case 16:
        if rawType == string
        {
            let value = deref cast(*const maybe string, valueAddress)
            for ref caseInfo in typeEnum.values where caseInfo.value
            {
                if deref cast(*const maybe string, caseInfo.value) == value
                {
                    return true
                }
            }

            return false
        }

        for ref caseInfo in typeEnum.values where caseInfo.value
        {
            if Swag.memcmp(cast([*] const void, valueAddress),
                           cast([*] const void, caseInfo.value),
                           cast(u64, rawType.sizeof)) == 0
            {
                return true
            }
        }

    default:
        for ref caseInfo in typeEnum.values where caseInfo.value
        {
            if Swag.memcmp(cast([*] const void, valueAddress),
                           cast([*] const void, caseInfo.value),
                           cast(u64, rawType.sizeof)) == 0
            {
                return true
            }
        }
    }

    return false
}

// Returns the name of the case of enum `type` whose value is stored at `valueAddress`.
//
// For an enum marked `#[Swag.EnumFlags]`, returns the name of every case whose bits are all
// set in the value, separated by ` | `; a case adding no bit to the ones already named, such as
// an alias or a combination, is skipped, and zero is named only by a case whose value is zero. With `fullyQualified`, each name is prefixed by the enum type name, as in
// `Color.Red`. Returns an empty string when `type` is not an enum, `valueAddress` is null, or no
// case matches.
#[ConstExpr]
func enumName(type: maybe typeinfo, valueAddress: maybe *const void, fullyQualified = true)->String
{
    var result: #returntype
    if not isEnum(type) or not valueAddress
    {
        return result
    }

    let enumTypeInfo      = unwrap type
    let inputValueAddress = valueAddress
    let typeEnum          = assume cast(*const TypeInfoEnum, enumTypeInfo)
    let rawType           = unwrap typeEnum.rawType
    let simpleName        = enumTypeInfo.name
    let isFlags           = hasAttribute(type, EnumFlags)

    // Aggregate enum values have no integer representation to inspect. Compare their stored
    // value directly, as hasDeclaredValue does for aggregate underlying types.
    if not isFlags and rawType.kind != .Native
    {
        for caseInfo in typeEnum.values
        {
            if not caseInfo.value
            {
                continue
            }

            if Swag.memcmp(cast([*] const void, inputValueAddress),
                           cast([*] const void, caseInfo.value),
                           cast(u64, rawType.sizeof)) == 0
            {
                if fullyQualified
                {
                    result += simpleName
                    result += "."
                }

                result += caseInfo.name
                return result
            }
        }

        return result
    }

    // Read the input using the enum's underlying representation.
    var inputBits: u64
    var inputText: maybe string
    switch rawType.sizeof
    {
    case 1:  inputBits = cast(u64, deref cast(*const u8, inputValueAddress))
    case 2:  inputBits = cast(u64, deref cast(*const u16, inputValueAddress))
    case 4:  inputBits = cast(u64, deref cast(*const u32, inputValueAddress))
    case 8:  inputBits = cast(u64, deref cast(*const u64, inputValueAddress))
    case 16: inputText = deref cast(*const maybe string, inputValueAddress)
    default: return result
    }

    var coveredBits = 0_u64

    for caseInfo in typeEnum.values
    {
        if not caseInfo.value
        {
            continue
        }

        let caseValueAddress = caseInfo.value

        // Read this case using the same representation.
        var caseBits: u64
        var caseText: maybe string
        switch rawType.sizeof
        {
        case 1:  caseBits = cast(u64, deref cast(*const u8, caseValueAddress))
        case 2:  caseBits = cast(u64, deref cast(*const u16, caseValueAddress))
        case 4:  caseBits = cast(u64, deref cast(*const u32, caseValueAddress))
        case 8:  caseBits = cast(u64, deref cast(*const u64, caseValueAddress))
        case 16: caseText = deref cast(*const maybe string, caseValueAddress)
        }

        // For a normal enum, stop if this is a match
        if not isFlags and inputBits == caseBits and inputText == caseText
        {
            if fullyQualified
            {
                result += simpleName
                result += "."
            }

            result += caseInfo.name
            return result
        }

        // For a flags enum, name a case whose bits are all set and not yet covered by earlier names.
        let zeroMatch = inputBits == 0 and caseBits == 0 and result.isEmpty()
        let bitsMatch = caseBits != 0 and (inputBits & caseBits) == caseBits and (caseBits & ~coveredBits) != 0
        if isFlags and (zeroMatch or bitsMatch)
        {
            coveredBits |= caseBits
            if not result.isEmpty()
            {
                result += " | "
            }

            if fullyQualified
            {
                result += simpleName
                result += "."
            }

            result += caseInfo.name
        }
    }

    return result
}
