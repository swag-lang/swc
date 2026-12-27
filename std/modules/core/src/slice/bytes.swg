#global export
#global namespace Slice
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Returns whether a type is a number, a vector of numbers or an array of them: any bytes are then a valid value, and no byte is left unused.
#[Swag.ConstExpr]
internal func isNumberValue(type: maybe typeinfo)->bool
{
    if not type
    {
        return false
    }

    let concrete = Reflection.resolveAliases(type)
    switch concrete.kind
    {
    case .Native: return Reflection.isInteger(concrete) or Reflection.isFloat(concrete)
    case .Simd:   return true
    case .Array:  return isNumberValue((assume cast(*const Swag.TypeInfoArray, concrete)).finalType)
    default:      return false
    }
}

// Returns whether any bytes are a valid value of a type: a number, an array or a struct of them. A struct with a field that only its own type
// can write is refused, since the bytes could break what this type promises.
#[Swag.ConstExpr]
internal func isRecordValue(type: maybe typeinfo)->bool
{
    if isNumberValue(type)
    {
        return true
    }

    if not type or not Reflection.isPod(type) or not Reflection.canCopy(type)
    {
        return false
    }

    let concrete = Reflection.resolveAliases(type)
    switch concrete.kind
    {
    case .Array:
        return isRecordValue((assume cast(*const Swag.TypeInfoArray, concrete)).finalType)

    case .Struct, .TypeListTuple:
        for ref field in (assume cast(*const Swag.TypeInfoStruct, concrete)).fields
        {
            if field.flags & (Swag.TypeValueFlags.Private | Swag.TypeValueFlags.ReadOnly) or not isRecordValue(field.pointedType())
            {
                return false
            }
        }

        return true

    default:
        return false
    }
}

// Returns whether a type is a number, a vector, or an array or a struct of them that has no byte between its parts: its values are then
// their bytes, and the other way around.
#[Swag.ConstExpr]
internal func isPackedValue(type: maybe typeinfo)->bool
{
    if isNumberValue(type)
    {
        return true
    }

    if not type or not isRecordValue(type)
    {
        return false
    }

    let concrete = Reflection.resolveAliases(type)
    if concrete.kind == .Array
    {
        return isPackedValue((assume cast(*const Swag.TypeInfoArray, concrete)).finalType)
    }

    var size = 0_u64
    for ref field in (assume cast(*const Swag.TypeInfoStruct, concrete)).fields
    {
        let part = field.pointedType()
        if not part or field.offset != size or not isPackedValue(part)
        {
            return false
        }

        size += part.sizeof
    }

    return size == concrete.sizeof
}

// Returns the slice of one element that shows `value`.
//
// ```swag
// try Ico.save("favicon.ico", Slice.ofValue(ref image))
// ```
#[Swag.Inline]
func ofValue!{T}(value: *const T)->[..] const T
    where result from value
    where never writes
{
    #[Swag.Trusted("A pointer shows one value")]
    {
        return Swag.makeSlice(value, 1)
    }
}

// Returns the bytes of the numbers of `values`, in the byte order of the target.
//
// `T` is a number, a vector, or an array or a struct of them that has no unused byte.
#[Swag.Inline]
func asBytes!{T}(values: [..] const T)->[..] const u8
    where isPackedValue(T)
    where result from values
    where never writes
{
    #[Swag.Trusted("Each number has this size, and any byte of it can be read")]
    {
        return Swag.makeSlice(cast([*] const u8, values.buffer), values.count * #sizeof(T))
    }
}

// Returns the bytes of the numbers of `values` for modification, in the byte order of the target.
//
// `T` is a number, a vector, or an array or a struct of them that has no unused byte.
#[Swag.Inline]
func asMutableBytes!{T}(values: [..] T)->[..] u8
    where isPackedValue(T)
    where result from values
    where never writes
{
    #[Swag.Trusted("Each number has this size, and any bytes make a valid number")]
    {
        return Swag.makeSlice(cast([*] u8, values.buffer), values.count * #sizeof(T))
    }
}

// Returns the place of a value of type `V`, a number, a vector or a struct of numbers, that starts at the element `index` of `values`.
//
// The place needs no particular alignment, so it is only for an intrinsic that accepts one without. Use [[loadAt]] for the value.
#[Swag.Inline]
internal func viewAt!{V, T}(values: [..] const T, index: u64 = 0)->*const V
    where isRecordValue(V) and isPackedValue(T)
    where result from values
    where never writes
{
    const Count = (#sizeof(V) + #sizeof(T) - 1) / #sizeof(T)
    let source = values[index until index + Count].buffer
    #[Swag.Trusted("The slice above has the bytes of the value, and any bytes make a valid one")]
    {
        return cast(*const V, source)
    }
}

// Reads a value of type `V`, a number, a vector or a struct of numbers, that starts at the element `index` of `values`, which must hold all of it.
//
// The place needs no particular alignment, and the bytes keep the order of the target. Use
// [[Core.Math.readLittleEndian]] or [[Core.Math.readBigEndian]] for a stored format.
//
// ```swag
// let lanes = Slice.loadAt!{Math.Simd.U8x16}(bytes, 32)
// ```
#[Swag.Inline]
func loadAt!{V, T}(values: [..] const T, index: u64 = 0)->V
    where isRecordValue(V) and isPackedValue(T)
    where never writes
{
    const Count = (#sizeof(V) + #sizeof(T) - 1) / #sizeof(T)
    let source = values[index until index + Count].buffer
    #[Swag.Trusted("The slice above has the bytes of the value, and any bytes make a valid one")]
    {
        return cast([*] const V, source)[0]
    }
}

// Writes a number, a vector or a struct of numbers at the element `index` of `values`, which must have room for all of it.
//
// The place needs no particular alignment, and the bytes keep the order of the target. Use
// [[Core.Math.writeLittleEndian]] or [[Core.Math.writeBigEndian]] for a stored format.
#[Swag.Inline]
func storeAt!{T, V}(values: [..] T, index: u64, value: V)
    where isRecordValue(V) and isPackedValue(T)
{
    const Count = (#sizeof(V) + #sizeof(T) - 1) / #sizeof(T)
    let target = values[index until index + Count].buffer
    #[Swag.Trusted("The slice above has room for the bytes of the value, and any bytes make valid numbers")]
    {
        cast([*] V, target)[0] = value
    }
}

// Returns the four elements of `values` whose indexes are the lanes of `indices`, all of them in range.
#[Swag.Inline]
func gather(values: [..] const u32, indices: Math.Simd.U32x4)->Math.Simd.U32x4
    where never writes
{
    let used = values[0 to Swag.vecReduceMax(indices)].buffer
    #[Swag.Trusted("The slice above ends with the largest index, and a lane of 32 bits has any bits")]
    {
        return cast #bit(Math.Simd.U32x4, Swag.vecGather(cast([*] const s32, used), indices))
    }
}

// Returns the eight elements of `values` whose indexes are the lanes of `indices`, all of them in range.
#[Swag.Inline]
func gather(values: [..] const s32, indices: Math.Simd.U32x8)->Math.Simd.S32x8
    where never writes
{
    let used = values[0 to Swag.vecReduceMax(indices)].buffer
    #[Swag.Trusted("The slice above ends with the largest index")]
    {
        return Swag.vecGather(used, indices)
    }
}

// Returns the eight elements of `values` whose indexes are the lanes of `indices`, all of them in range.
#[Swag.Inline]
func gather(values: [..] const f32, indices: Math.Simd.U32x8)->Math.Simd.F32x8
    where never writes
{
    let used = values[0 to Swag.vecReduceMax(indices)].buffer
    #[Swag.Trusted("The slice above ends with the largest index, and any bits make a valid number")]
    {
        return cast #bit(Math.Simd.F32x8, Swag.vecGather(cast([*] const s32, used), indices))
    }
}
