#global namespace Hash
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag

// Returns whether `type` contains a string value whose bytes define equality.
#[ConstExpr, Safety(.Overflow, false)]
internal func containsContentString(type: typeinfo)->bool
{
    if Reflection.isString(type) or type == Core.String
    {
        return true
    }

    switch type.kind
    {
    case .Alias:
        let info = assume cast(*const TypeInfoAlias, type)
        return containsContentString(info.rawType)

    case .Array, .TypeListArray:
        let info = assume cast(*const TypeInfoArray, type)
        return containsContentString(info.pointedType)

    case .Struct, .TypeListTuple:
        let info = assume cast(*const TypeInfoStruct, type)
        for field in info.fields
        {
            let fieldType = field.pointedType()
            if fieldType and containsContentString(fieldType)
            {
                return true
            }
        }

    default:
        return false
    }

    return false
}

// Returns the bytes of a value, those that its type leaves unused too.
#[ConstExpr, Inline, Trusted("The value has the size of its type, and its bytes are only read")]
internal func valueBytes!{T}(value: *const T)->[..] const u8
    where result from value
{
    return Swag.makeSlice(cast([*] const u8, value), #sizeof(T))
}

// The first two Core.String fields form this non-owning view. Copying the header avoids
// treating an embedded String as an owned local whose drop would release the original buffer.
private struct NativeStringView
{
    #[View]
    buffer: maybe [*] const u8
    count:  u64
}

#assert(#sizeof(NativeStringView) == #sizeof(string))

// Returns the content of the string that `field` holds.
#[ConstExpr, Trusted("The field is a string or a String that its owner keeps during the call")]
private func stringContent(field: [..] const u8)->[..] const u8
    where result from field
{
    var value: NativeStringView = {buffer: null, count: 0}
    let header = field[until #sizeof(value)]
    Memory.copy(cast([*] void, ref value), cast([*] const void, header.buffer), header.count)
    return value.count ? Swag.makeSlice(unwrap value.buffer, value.count) : field[until 0]
}

// Hash dynamic identity fields and strings by their values instead of their storage addresses.
#[ConstExpr, Safety(.Overflow, false)]
internal func hashDynamicStorage(type: typeinfo, data: [..] const u8)->u64
{
    if type.kind == .Alias
    {
        let info = assume cast(*const TypeInfoAlias, type)
        return hashDynamicStorage(info.rawType, data)
    }

    if Reflection.isString(type) or type == Core.String
    {
        return murmur3(stringContent(data), 0)
    }

    if not Reflection.hasDynamicStorage(type) and not containsContentString(type)
    {
        return murmur3(data[until type.sizeof], 0)
    }

    switch type.kind
    {
    case .Array, .TypeListArray:
        let info   = assume cast(*const TypeInfoArray, type)
        var result = 0_u64
        for i in info.count
        {
            result = murmur3(result, hashDynamicStorage(info.pointedType, data[i * info.pointedType.sizeof until (i + 1) * info.pointedType.sizeof]))
        }

        return result

    case .Struct, .TypeListTuple:
        let info   = assume cast(*const TypeInfoStruct, type)
        var result = 0_u64
        for field in info.fields
        {
            result = murmur3(result, hashDynamicStorage(unwrap field.pointedType(), data[field.offset until]))
        }

        return result

    default:
        unreachable
    }
}

// Lets a type supply its own 64-bit hash to [[Core.Hash.hash64]].
public interface IHash64
{
    // Returns the 64-bit hash of this value.
    mtd const compute()->u64
}

// Returns a 64-bit hash of `value`.
//
// A string and string fields hash their contents. A struct that implements [[Core.Hash.IHash64]]
// or [[Core.Hash.IHash32]] supplies its own hash; another struct hashes its bytes, skipping the
// dynamic identity slots it contains. Other values hash their bits.
#[ConstExpr, Safety(.Overflow, false)]
public func hash64!{T}(value: T)->u64
{
    #static if Reflection.isString(T)
    {
        return murmur3(value, 0)
    }
    else if Reflection.isStruct(T) and #defined(T.IHash64)
    {
        return T.IHash64.compute(value)
    }
    else if Reflection.isStruct(T) and #defined(T.IHash32)
    {
        return T.IHash32.compute(value)
    }
    else if Reflection.hasDynamicStorage(T) or containsContentString(T)
    {
        return hashDynamicStorage(T, valueBytes(ref value))
    }
    else if Reflection.isStruct(T)
    {
        return Hash.murmur3(valueBytes(ref value), 0)
    }
    else if Reflection.isFloat(T)
    {
        // IEEE-754 positive and negative zero compare equal, so they must share a hash.
        if value == 0
        {
            return murmur3(0_u64)
        }

        #static if #sizeof(T) == 8
        {
            return murmur3(cast #bit (u64, value))
        }
        else
        {
            return murmur3(cast #bit (u32, value))
        }
    }
    else if #sizeof(T) == 8
    {
        return murmur3(cast #bit (u64, value))
    }
    else if #sizeof(T) == 4
    {
        return murmur3(cast #bit (u32, value))
    }
    else if Reflection.isInteger(T)
    {
        return murmur3(cast(u64, value))
    }
    else
    {
        return murmur3(valueBytes(ref value), 0)
    }
}
