#global private
const Cfg = #run deref unwrap Swag.compiler().getBuildCfg()

func pureAdd(a: s32, b: s32)->s32
{
    var sum: s32 = a + b
    return sum
}

var RuntimeBias = 2

func impureAdd(a: s32, b: s32)->s32
{
    return a + b + RuntimeBias
}

func conditionalImpureAdd(cond: bool, a: s32, b: s32)->s32
{
    if cond
    {
        return impureAdd(a, b)
    }

    return a + b
}

namespace ImpureNs
{
    var RuntimeBias = 3

    func add(a: s32, b: s32)->s32
    {
        return a + b + RuntimeBias
    }
}

namespace WrapperNs
{
    func impureAdd(a: s32, b: s32)->s32
    {
        return ImpureNs.add(a, b)
    }

    func conditionalImpureAdd(cond: bool, a: s32, b: s32)->s32
    {
        if cond
        {
            return ImpureNs.add(a, b)
        }

        return a + b
    }
}

#[Swag.Inline]
func inlineTypedVariadicCount(values: s32...)->s32 => cast(s32, values.count)

#[Swag.Macro]
func macroAdd(a: s32, b: s32)->s32 => a + b

func defaultPureArg(value: s32 = pureAdd(40, 2))->s32
{
    return value
}

#static if pureAdd(20, 22) == 42
{
    const CompilerIfConstexpr = true
}
else
{
    const CompilerIfConstexpr = false
}

const PureConstexpr = pureAdd(40, 2)

alias FixedArray = [pureAdd(20, 22)] s32

#assert(CompilerIfConstexpr)
#assert(PureConstexpr == 42)
#assert(#sizeof(FixedArray) == 42 * #sizeof(s32))

// Pure functions are constexpr when optimized
#test
{
    Swag.require(defaultPureArg() == 42)
    Swag.require(#isconstexpr(macroAdd(20, 22)))
    Swag.require(not #isconstexpr(impureAdd(20, 22)))
    Swag.require(not #isconstexpr(conditionalImpureAdd(true, 20, 22)))
    Swag.require(not #isconstexpr(conditionalImpureAdd(false, 20, 22)))
    Swag.require(not #isconstexpr(ImpureNs.add(20, 22)))
    Swag.require(not #isconstexpr(WrapperNs.impureAdd(20, 22)))
    Swag.require(not #isconstexpr(WrapperNs.conditionalImpureAdd(true, 20, 22)))
    Swag.require(not #isconstexpr(WrapperNs.conditionalImpureAdd(false, 20, 22)))

    if Cfg.backend.optimLevel != .O0
    {
        Swag.require(#isconstexpr(pureAdd(20, 22)))
        Swag.require(#isconstexpr(inlineTypedVariadicCount(20, 20, 2)))
    }
    else
    {
        Swag.require(not #isconstexpr(pureAdd(20, 22)))
        Swag.require(not #isconstexpr(inlineTypedVariadicCount(20, 20, 2)))
    }
}
