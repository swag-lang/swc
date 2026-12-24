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
//
// With `words`, which are those of [[Compiler.IrHostFunction]], the last argument is the address where
// the registers of the result are written.
func callNative(address: *const void, returnType: IrType, words: [2] const IrType, params: [..] const IrType, arguments: [*] const u64, result: *u64)->bool
{
    var done = false
    #static if #os == Swag.TargetOs.Windows
    {
        done = words[0] == .Void and callWindows(address, returnType, params, arguments, result)
    }
    else
    {
        done = callSystemV(address, returnType, words, params, arguments, result)
    }

    deref result &= maskOf(returnType)
    return done
}

// Calls a function that follows the System V convention.
//
// That convention assigns integer and float arguments to two independent sequences of registers and
// lets a caller pass more than the callee reads. One call with every register and some stack words
// is therefore valid for every signature that fits in them. The variable part of the signature makes
// the call state how many float registers it uses, for a function that has one too.
func callSystemV(address: *const void, returnType: IrType, words: [2] const IrType, params: [..] const IrType, arguments: [*] const u64, result: *u64)->bool
{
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

    func invoke!{R}(address: *const void, i: [*] const u64, f: [*] const f64, s: [*] const u64)->R
    {
        #[Swag.CallingConvention(.C)]
        alias Call = func(u64, u64, u64, u64, u64, u64, args: ...)->R

        return cast(Call, address)(i[0], i[1], i[2], i[3], i[4], i[5],
                                   f[0], f[1], f[2], f[3], f[4], f[5], f[6], f[7],
                                   s[0], s[1], s[2], s[3], s[4], s[5], s[6], s[7])
    }

    let i = ref integers[0]
    let f = ref floats[0]
    let s = ref stack[0]
    if words[0] == .Void
    {
        deref result = isFloat(returnType) ? cast #bit (u64, invoke!{f64}(address, i, f, s)) : invoke!{u64}(address, i, f, s)
        return true
    }

    // The registers of the result depend on what each half of it holds.
    struct Integers { a, b: u64 }
    struct Floats { a, b: f64 }
    struct IntegerFirst { a: u64, b: f64 }
    struct FloatFirst { a: f64, b: u64 }

    var place: [2] u64
    if words[0] == .F64
    {
        if words[1] == .F64
        {
            let value = invoke!{Floats}(address, i, f, s)
            place = [cast #bit (u64, value.a), cast #bit (u64, value.b)]
        }
        else
        {
            let value = invoke!{FloatFirst}(address, i, f, s)
            place = [cast #bit (u64, value.a), value.b]
        }
    }
    else if words[1] == .F64
    {
        let value = invoke!{IntegerFirst}(address, i, f, s)
        place = [value.a, cast #bit (u64, value.b)]
    }
    else
    {
        let value = invoke!{Integers}(address, i, f, s)
        place = [value.a, value.b]
    }

    let target = cast([*] u64, arguments[params.count - 1])
    target[0] = place[0]
    target[1] = place[1]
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
