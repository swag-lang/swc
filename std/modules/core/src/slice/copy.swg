#global export
#global namespace Slice
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Returns whether a type holds only numbers, booleans, runes and enumerations of them, in structs, arrays and vectors too: no address of any
// kind, whose owner or whose end a copy of bytes would hide.
#[Swag.ConstExpr]
internal func isPlainValue(type: maybe typeinfo)->bool
{
    return type and Reflection.isPod(type) and Reflection.canCopy(type) and holdsOnlyNumbers(type)
}

// Returns whether a type holds only numbers, booleans, runes and enumerations of them, whatever its copies and its end do: writing zeros over
// a value then loses nothing that it owns.
#[Swag.ConstExpr]
internal func holdsOnlyNumbers(type: maybe typeinfo)->bool
{
    if not type
    {
        return false
    }

    let concrete = Reflection.resolveAliases(type)
    switch concrete.kind
    {
    case .Native:
        return Reflection.isInteger(concrete) or
               Reflection.isFloat(concrete) or
               Reflection.isBool(concrete) or
               Reflection.isRune(concrete)

    case .Simd:
        return true

    case .Enum:
        return holdsOnlyNumbers((assume cast(*const Swag.TypeInfoEnum, concrete)).rawType)

    case .Array:
        return holdsOnlyNumbers((assume cast(*const Swag.TypeInfoArray, concrete)).finalType)

    case .Struct, .TypeListTuple:
        for ref field in (assume cast(*const Swag.TypeInfoStruct, concrete)).fields where not holdsOnlyNumbers(field.pointedType())
        {
            return false
        }

        return true

    default:
        return false
    }
}

// Returns whether a value whose bytes are all zero is one of the type: a pointer that is never null is not.
#[Swag.ConstExpr]
internal func canBeZero(type: maybe typeinfo)->bool => type and not (type.flags & Swag.TypeInfoFlags.RequiresExplicitInit)

// Copies all the values of `source` to `target`, which must not overlap it.
//
// Panics when the two slices do not have the same count: cut the longer one first. The values must hold only numbers: a type that owns
// something or that shows something is refused. Use [[Core.Slice.copyOverlapping]] for two parts of the same storage.
#[Swag.Inline]
func copy!{T}(target: [..] T, source: [..] const T, loc = #callerlocation)
    where isPlainValue(T)
{
    if target.count != source.count
    {
        Swag.panic("the two slices do not have the same count", loc)
    }

    #[Swag.Trusted("The two slices have the same count, and their values are numbers")]
    {
        Memory.copy(target.buffer, source.buffer, target.count * #sizeof(T))
    }
}

// Copies all the values of `source` to `target`, which can be another part of the same storage.
//
// Panics when the two slices do not have the same count. The values must hold only numbers.
#[Swag.Inline]
func copyOverlapping!{T}(target: [..] T, source: [..] const T, loc = #callerlocation)
    where isPlainValue(T)
{
    if target.count != source.count
    {
        Swag.panic("the two slices do not have the same count", loc)
    }

    #[Swag.Trusted("The two slices have the same count, and their values are numbers")]
    {
        Memory.copyOverlapping(target.buffer, source.buffer, target.count * #sizeof(T))
    }
}

// Gives `value` to all the elements of `target`.
//
// The values must hold only numbers.
#[Swag.Inline]
func fill!{T}(target: [..] T, value: T)
    where isPlainValue(T)
{
    #static if #sizeof(T) == 1
    {
        var byte = value
        #[Swag.Trusted("The slice has this count of values of one byte, and the byte is one of them")]
        {
            Memory.set(target.buffer, deref cast(*u8, ref byte), target.count)
        }
    }
    else
    {
        for i in target.count
        {
            target[i] = value
        }
    }
}

// Sets all the bytes of `target` to zero.
//
// The values must hold only numbers, for which zero is valid. Use
// [[Core.Crypto.secureClear]] for a secret, which stays wiped when nothing reads it after.
#[Swag.Inline]
func clear!{T}(target: [..] T)
    where isPlainValue(T) and canBeZero(T)
{
    #[Swag.Trusted("The slice has this count of values, for which zero is valid")]
    {
        Memory.clear(target.buffer, target.count * #sizeof(T))
    }
}
