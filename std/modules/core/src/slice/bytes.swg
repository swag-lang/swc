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

// Returns the bytes of the numbers of `values`, in the byte order of the target.
//
// `T` is a number, a vector or an array of them.
#[Swag.Inline]
func asBytes!{T}(values: [..] const T)->[..] const u8
    where isNumberValue(T)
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
// `T` is a number, a vector or an array of them.
#[Swag.Inline]
func asMutableBytes!{T}(values: [..] T)->[..] u8
    where isNumberValue(T)
    where result from values
    where never writes
{
    #[Swag.Trusted("Each number has this size, and any bytes make a valid number")]
    {
        return Swag.makeSlice(cast([*] u8, values.buffer), values.count * #sizeof(T))
    }
}

// Reads a number or a vector of type `V` that starts at the element `index` of `values`, which must hold all of it.
//
// The place needs no particular alignment, and the bytes keep the order of the target. Use
// [[Core.Math.readLittleEndian]] or [[Core.Math.readBigEndian]] for a stored format.
//
// ```swag
// let lanes = Slice.loadAt!{Math.Simd.U8x16}(bytes, 32)
// ```
#[Swag.Inline]
func loadAt!{V, T}(values: [..] const T, index: u64 = 0)->V
    where isNumberValue(V) and isNumberValue(T)
{
    const Count = (#sizeof(V) + #sizeof(T) - 1) / #sizeof(T)
    let source = values[index until index + Count].buffer
    #[Swag.Trusted("The slice above has the bytes of the value, and any bytes make a valid number")]
    {
        return cast([*] const V, source)[0]
    }
}

// Writes a number or a vector at the element `index` of `values`, which must have room for all of it.
//
// The place needs no particular alignment, and the bytes keep the order of the target. Use
// [[Core.Math.writeLittleEndian]] or [[Core.Math.writeBigEndian]] for a stored format.
#[Swag.Inline]
func storeAt!{T, V}(values: [..] T, index: u64, value: V)
    where isNumberValue(V) and isNumberValue(T)
{
    const Count = (#sizeof(V) + #sizeof(T) - 1) / #sizeof(T)
    let target = values[index until index + Count].buffer
    #[Swag.Trusted("The slice above has room for the bytes of the value, and any bytes make a valid number")]
    {
        cast([*] V, target)[0] = value
    }
}
