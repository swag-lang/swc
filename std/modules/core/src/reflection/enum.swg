#global #[Swag.StrictSafety]
#global public
#global namespace Reflection

using Swag

// Returns an enum's underlying native type, or the input type when it is not an enum.
#[ConstExpr]
func enumUnderlyingType(type: typeinfo)->typeinfo
    where result from type
{
    if not isEnum(type)
    {
        return type
    }

    let enumType = assume cast(*const TypeInfoEnum, type)
    return unwrap enumType.rawType
}

// Borrows the named value from an enum descriptor. Returns null when the type or name has no match.
#[ConstExpr]
func enumValue(type: maybe typeinfo, name: maybe string)->maybe *const TypeEnumValue
    where result from nothing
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
// `valueAddress` has to show a value of the underlying type of `type`.
#[Swag.NeedsTrust("nothing says that the address shows a value of the enum that the description states")]
func hasDeclaredValue(type: maybe typeinfo, valueAddress: maybe *const void)->bool
{
    return isEnum(type) and
           valueAddress and
           declaredValue(assume cast(*const TypeInfoEnum, type), valueAddress) != null
}

// Returns the first case of an enum holding the value at `valueAddress`, or null.
#[ConstExpr, Swag.Trusted("The public callers answer that the address shows a value of the enum, whose descriptor gives the type and the size of each case value")]
private func declaredValue(typeEnum: *const TypeInfoEnum, valueAddress: *const void)->maybe *const TypeEnumValue
{
    let rawType = unwrap typeEnum.rawType
    if rawType == string
    {
        let text = deref cast(*const maybe string, valueAddress)
        for ref caseInfo in typeEnum.values where caseInfo.value
        {
            if deref cast(*const maybe string, caseInfo.value) == text
            {
                return caseInfo
            }
        }

        return null
    }

    // An integer representation compares as one value, and an aggregate byte by byte.
    if rawType.kind == .Native and rawType.sizeof <= 8
    {
        let bits = enumBits(valueAddress, rawType.sizeof)
        for ref caseInfo in typeEnum.values where caseInfo.value
        {
            if enumBits(caseInfo.value, rawType.sizeof) == bits
            {
                return caseInfo
            }
        }

        return null
    }

    for ref caseInfo in typeEnum.values where caseInfo.value
    {
        if Swag.memcmp(cast([*] const void, valueAddress), cast([*] const void, caseInfo.value), rawType.sizeof) == 0
        {
            return caseInfo
        }
    }

    return null
}

// Reads the bits of a native enum value of `size` bytes.
#[ConstExpr, Swag.Trusted("The public callers answer that the address shows a value, and the size is the one of the type of the enum")]
private func enumBits(valueAddress: *const void, size: u32)->u64
{
    switch size
    {
    case 1:  return deref cast(*const u8, valueAddress)
    case 2:  return deref cast(*const u16, valueAddress)
    case 4:  return deref cast(*const u32, valueAddress)
    default: return deref cast(*const u64, valueAddress)
    }
}

// Returns the name of the case of enum `type` whose value is stored at `valueAddress`.
//
// For an enum marked `#[Swag.EnumFlags]`, returns the name of every case whose bits are all
// set in the value, separated by ` | `; a case adding no bit to the ones already named, such as
// an alias or a combination, is skipped, and zero is named only by a case whose value is zero.
// With `fullyQualified`, each name is prefixed by the enum type name, as in `Color.Red`. Returns an empty string when `type` is not an enum, `valueAddress` is null, or no
// case matches. `valueAddress` has to show a value of the underlying type of `type`.
#[ConstExpr, Swag.NeedsTrust("nothing says that the address shows a value of the enum that the description states")]
func enumName(type: maybe typeinfo, valueAddress: maybe *const void, fullyQualified = true)->String
    where never locks
{
    var result: #returntype
    if not isEnum(type) or not valueAddress
    {
        return result
    }

    let typeEnum = assume cast(*const TypeInfoEnum, type)
    if not hasAttribute(type, EnumFlags)
    {
        if let caseInfo = declaredValue(typeEnum, valueAddress)
        {
            appendCaseName(ref result, typeEnum, caseInfo, fullyQualified)
        }

        return result
    }

    // Name each case whose bits are all set and not yet covered by earlier names.
    let rawType     = unwrap typeEnum.rawType
    let inputBits   = enumBits(valueAddress, rawType.sizeof)
    var coveredBits = 0_u64
    for ref caseInfo in typeEnum.values where caseInfo.value
    {
        let caseBits  = enumBits(caseInfo.value, rawType.sizeof)
        let zeroMatch = inputBits == 0 and caseBits == 0 and result.isEmpty()
        let bitsMatch = (inputBits & caseBits) == caseBits and (caseBits & ~coveredBits) != 0
        if zeroMatch or bitsMatch
        {
            coveredBits |= caseBits
            if not result.isEmpty()
            {
                result += " | "
            }

            appendCaseName(ref result, typeEnum, caseInfo, fullyQualified)
        }
    }

    return result
}

#[ConstExpr]
private func appendCaseName(result: *String, typeEnum: *const TypeInfoEnum, caseInfo: *const TypeEnumValue, fullyQualified: bool)
    where never locks
{
    if fullyQualified
    {
        result.append(typeEnum.name)
        result.append(".")
    }

    result.append(caseInfo.name)
}
