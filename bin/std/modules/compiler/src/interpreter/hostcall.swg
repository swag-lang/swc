#global internal

using Core

// Integer and float registers of the System V convention, then the stack words a call can use.
private const IntegerRegisters = 6
private const FloatRegisters   = 8
private const PositionalWords  = 4
private const StackWords       = 8

// Runs the native function at `address`, which follows the C convention of the target.
//
// `arguments` holds one zero-extended bit pattern for each of `params`. Returns false when the
// signature needs more stack words than a call can pass.
func callNative(address: *const void, returnType: IrType, params: [..] const IrType, arguments: [*] const u64, result: *u64)->bool
{
    var done = false
    #static if #os == Swag.TargetOs.Windows
    {
        done = callWindows(address, returnType, params, arguments, result)
    }
    else
    {
        done = callSystemV(address, returnType, params, arguments, result)
    }

    deref result &= maskOf(returnType)
    return done
}

// Calls a function that follows the System V convention.
//
// That convention assigns integer and float arguments to two independent sequences of registers and
// lets a caller pass more than the callee reads. One call with every register and some stack words
// is therefore valid for every signature that fits in them.
func callSystemV(address: *const void, returnType: IrType, params: [..] const IrType, arguments: [*] const u64, result: *u64)->bool
{
    #[Swag.CallingConvention(.C)]
    alias IntegerCall = func(u64, u64, u64, u64, u64, u64,
                             f64, f64, f64, f64, f64, f64, f64, f64,
                             u64, u64, u64, u64, u64, u64, u64, u64)->u64

    #[Swag.CallingConvention(.C)]
    alias FloatCall = func(u64, u64, u64, u64, u64, u64,
                           f64, f64, f64, f64, f64, f64, f64, f64,
                           u64, u64, u64, u64, u64, u64, u64, u64)->f64

    var integers: [IntegerRegisters] u64
    var floats:   [FloatRegisters] f64
    var stack:    [StackWords] u64
    var integerCount = 0
    var floatCount   = 0
    var stackCount   = 0

    for type, i in params
    {
        if isFloat(type) and floatCount < FloatRegisters
        {
            floats[floatCount] = cast #bit (f64, arguments[i])
            floatCount         += 1
        }
        else if not isFloat(type) and integerCount < IntegerRegisters
        {
            integers[integerCount] = arguments[i]
            integerCount += 1
        }
        else if stackCount < StackWords
        {
            stack[stackCount] = arguments[i]
            stackCount        += 1
        }
        else
        {
            return false
        }
    }

    if isFloat(returnType)
    {
        let value = cast(FloatCall, address)(integers[0], integers[1], integers[2], integers[3], integers[4], integers[5],
                                             floats[0], floats[1], floats[2], floats[3],
                                             floats[4], floats[5], floats[6], floats[7],
                                             stack[0], stack[1], stack[2], stack[3],
                                             stack[4], stack[5], stack[6], stack[7])
        deref result = cast #bit (u64, value)
    }
    else
    {
        deref result = cast(IntegerCall, address)(integers[0], integers[1], integers[2], integers[3], integers[4], integers[5],
                                                  floats[0], floats[1], floats[2], floats[3],
                                                  floats[4], floats[5], floats[6], floats[7],
                                                  stack[0], stack[1], stack[2], stack[3],
                                                  stack[4], stack[5], stack[6], stack[7])
    }

    return true
}

// Calls a function that follows the x64 convention of Windows.
//
// Each of the first four arguments goes to the integer or to the float register of its position, so
// the call must have the right type at these positions. The others are stack words.
func callWindows(address: *const void, returnType: IrType, params: [..] const IrType, arguments: [*] const u64, result: *u64)->bool
{
    var words: [PositionalWords + StackWords] u64
    if params.count > words.count
    {
        return false
    }

    var floatMask = 0_u32
    for type, i in params
    {
        words[i] = arguments[i]
        if isFloat(type) and i < PositionalWords
        {
            floatMask |= 1_u32 << i
        }
    }

    func invoke!{R, A, B, C, D}(address: *const void, words: [*] const u64)->u64
    {
        #[Swag.CallingConvention(.WindowsX64)]
        alias Call = func(A, B, C, D, u64, u64, u64, u64, u64, u64, u64, u64)->R

        let value = cast(Call, address)(cast #bit (A, words[0]), cast #bit (B, words[1]),
                                        cast #bit (C, words[2]), cast #bit (D, words[3]),
                                        words[4], words[5], words[6], words[7],
                                        words[8], words[9], words[10], words[11])
        return cast #bit (u64, value)
    }

    func selectLast!{R, A, B}(address: *const void, words: [*] const u64, mask: u32)->u64
    {
        switch mask >> 2
        {
        case 0:  return invoke!{R, A, B, u64, u64}(address, words)
        case 1:  return invoke!{R, A, B, f64, u64}(address, words)
        case 2:  return invoke!{R, A, B, u64, f64}(address, words)
        default: return invoke!{R, A, B, f64, f64}(address, words)
        }
    }

    func selectFirst!{R}(address: *const void, words: [*] const u64, mask: u32)->u64
    {
        switch mask & 3
        {
        case 0:  return selectLast!{R, u64, u64}(address, words, mask)
        case 1:  return selectLast!{R, f64, u64}(address, words, mask)
        case 2:  return selectLast!{R, u64, f64}(address, words, mask)
        default: return selectLast!{R, f64, f64}(address, words, mask)
        }
    }

    let first = ref words[0]
    deref result = isFloat(returnType) ? selectFirst!{f64}(address, first, floatMask) : selectFirst!{u64}(address, first, floatMask)
    return true
}
