#global private

alias ProductLanes = #simd [4] u64

func carrylessReference(left, right: u64)->[2] u64
{
    var result: #returntype
    for bit in 64
    {
        if right & (1_u64 << bit)
        {
            result[0] ^= left << bit
            if bit
            {
                result[1] ^= left >> (64 - bit)
            }
        }
    }
    return result
}

#[Swag.NoInline]
func selectedProduct!{Selector: u8}(left, right: ProductLanes)->ProductLanes
    => Swag.vecCarrylessMul(left, right, Selector)

#[Swag.NoInline, Swag.CallingConvention(.C)]
func systemProduct(left, right, carry: ProductLanes)->ProductLanes
    => Swag.vecCarrylessMul(left, right, 0x11) ^ carry

#[Swag.NoInline, Swag.CallingConvention(.WindowsX64)]
func windowsProduct(left, right, carry: ProductLanes)->ProductLanes
    => Swag.vecCarrylessMul(left, right, 0x10) ^ carry

func verify!{Selector: u8}(actual: ProductLanes, left, right, carry: [4] u64)
{
    let words = cast #bit([4] u64, actual)
    for lane in 2
    {
        let first = 2 * lane
        let gold  = carrylessReference(left[first + (Selector & 1)], right[first + ((Selector >> 4) & 1)])
        Swag.require(words[first] == (gold[0] ^ carry[first]))
        Swag.require(words[first + 1] == (gold[1] ^ carry[first + 1]))
    }
}

#test
{
    #static if #hastag("WideCarrylessDisabled")
    {
        Swag.require(not Swag.hasCpuFeature(.WideCarrylessMultiply))
    }
    else if #hastag("WideCarrylessRequired")
    {
        Swag.require(Swag.hasCpuFeature(.WideCarrylessMultiply))
    }

    if not Swag.hasCpuFeature(.WideCarrylessMultiply)
    {
        return
    }

    var left:  [4] u64 = [0x8000_0000_0000_0001, 0x3128_FB65_91D1_530C, 0xDD41_FAAE_7653_1017, 0xAAC2_FEDC_4D1B_942E]
    var right: [4] u64 = [0x2001_412D_2241_0103, 0xE9A0_B793_6531_1112, 0xF123_1289_5710_0FE1, 0x7DEA_B232_F779_458A]
    let carry: [4] u64 = [0x11A2_14F2_0000_531A, 0x8220_1222_3213_0BAA, 0x8931_143A_D7CF_2791, 0xB056_1423_D02A_83CD]
    const Zero: [4] u64 = [0, 0, 0, 0]
    for corner in 16
    {
        let a = cast #bit(ProductLanes, left)
        let b = cast #bit(ProductLanes, right)
        let c = cast #bit(ProductLanes, carry)
        verify!{0x00}(selectedProduct!{0x00}(a, b), left, right, Zero)
        verify!{0x01}(selectedProduct!{0x01}(a, b), left, right, Zero)
        verify!{0x10}(selectedProduct!{0x10}(a, b), left, right, Zero)
        verify!{0x11}(selectedProduct!{0x11}(a, b), left, right, Zero)
        verify!{0x11}(systemProduct(a, b, c), left, right, carry)
        verify!{0x10}(windowsProduct(a, b, c), left, right, carry)
        left[corner % 4]        ^= 0xA155_2123_49ED_FF2C
        right[(corner + 1) % 4] ^= 0xFC12_64BC_B221_FF7A
    }
}
