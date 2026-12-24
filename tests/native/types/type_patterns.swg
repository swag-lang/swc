#global private

interface IPatternValue { mtd value()->s32 }
interface IPatternOther { mtd other()->s32 }

#[Swag.DynCast]
struct PatternBase { number: s32 = 42 }

struct PatternValue
{
    prefix:     u64 = 99
    using base: PatternBase
}

struct PatternOther {}

impl IPatternValue for PatternValue
{
    mtd value()->s32 => .number
}

impl IPatternOther for PatternValue
{
    mtd other()->s32 => .number + 1
}

func patternRead!{T}(value: *T)->s32
    where T is IPatternValue
{
    let view: IPatternValue = value
    return view.value()
}

func patternSource(value: IPatternValue, calls: *s32)->IPatternValue
{
    deref calls += 1
    return value
}

#test
{
    #assert(PatternValue is IPatternValue)
    #assert(IPatternValue is IPatternValue)
    #assert(not (PatternOther is IPatternValue))
    #assert(s32 is s32)
    #assert(not (s32 is s64))
    var value: PatternValue
    Swag.require(patternRead(ref value) == 42)
    let view: IPatternValue = ref value
    Swag.require(view is PatternValue)
    Swag.require(not (view is PatternOther))
    Swag.require(view is PatternValue and view is IPatternOther)
    Swag.require(view is PatternOther or view is PatternValue)
    Swag.require((view is PatternValue) == true)
    if view is IPatternOther as other
    {
        Swag.require(other.other() == 43)
    }
    else
    {
        Swag.require(false)
    }
}

#test
{
    var value: PatternValue
    let view:  IPatternValue = ref value
    var calls  = 0
    var result = 0
    if patternSource(view, ref calls) is PatternValue as item where item.number < 0
    {
        result = -1
    }
    else if patternSource(view, ref calls) is PatternOther
    {
        result = -2
    }
    else if patternSource(view, ref calls) is PatternValue as item where item.number == 42
    {
        #assert(#typeof(item) == #type *PatternValue)
        Swag.require(item == ref value)
        result = item.number
    }
    else
    {
        result = -3
    }
    Swag.require(calls == 3 and result == 42)
}

#test
{
    var value: PatternValue
    let view:  IPatternValue = ref value
    var calls  = 0
    var result = 0
    switch patternSource(view, ref calls)
    {
    case PatternOther where calls > 0: result = -1
    case PatternValue as item where item.number < 0: result = -2
    case PatternValue as item where item.number == 42:
        #assert(#typeof(item) == #type *PatternValue)
        Swag.require(item == ref value)
        result = item.number
        fallthrough
    case PatternOther:         result = -3
    case PatternValue as item where item.number > 50: result = -4
    case PatternValue as item: result += item.number
    default: result = -5
    }
    Swag.require(calls == 1 and result == 84)
    switch view
    {
    case IPatternOther as other: Swag.require(other.other() == 43)
    default: Swag.require(false)
    }
}

#test
{
    var value: PatternValue
    let base:  *PatternBase = ref value
    Swag.require(base is PatternValue)
    Swag.require(not (base is PatternOther))
    if base is PatternValue as item
    {
        Swag.require(item == ref value)
    }
    else
    {
        Swag.require(false)
    }
    switch base
    {
    case PatternOther:         Swag.require(false)
    case PatternValue as item: Swag.require(item == ref value)
    default: Swag.require(false)
    }
    let readOnly: *const PatternBase = base
    if readOnly is PatternValue as item
    {
        #assert(#typeof(item) == #type *const PatternValue)
        Swag.require(item.number == 42)
    }
    else
    {
        Swag.require(false)
    }
    switch readOnly
    {
    case PatternValue as item:
        #assert(#typeof(item) == #type *const PatternValue)
        Swag.require(item.number == 42)
    default: Swag.require(false)
    }
}

func patternAbsent(value: maybe any)->bool
{
    if value is s32
    {
        return true
    }
    switch value
    {
    case s32: return true
    default:  return false
    }
}

#test
{
    var storage: s32 = 42
    let boxed:   any = ref storage
    Swag.require(boxed is s32)
    Swag.require(not (boxed is s64))
    if boxed is s32 as number
    {
        #assert(#typeof(number) == #type *s32)
        deref number += 1
    }
    switch boxed
    {
    case s32 as number: Swag.require(deref number == 43)
    default: Swag.require(false)
    }
    Swag.require(not patternAbsent(null))
    let missing: maybe IPatternValue = null
    Swag.require(not (missing is PatternValue))
    switch missing
    {
    case PatternValue: Swag.require(false)
    default: break
    }
    let noBase: maybe *PatternBase = null
    Swag.require(not (noBase is PatternValue))
    switch noBase
    {
    case PatternValue: Swag.require(false)
    default: break
    }
}

func patternType(source: typeinfo)->bool => source is IPatternValue

#test
{
    Swag.require(patternType(PatternValue))
    Swag.require(not patternType(PatternOther))
    let metadata: typeinfo = PatternValue
    if metadata is Swag.TypeInfoStruct as info
    {
        Swag.require(info.fields.count != 0)
    }
    else
    {
        Swag.require(false)
    }
}

func patternOverload!{T}(value: T)->s32 where T is IPatternValue and T is IPatternOther => 1
func patternOverload!{T}(value: T)->s32 where not (T is IPatternValue) => 2

#test
{
    var value: PatternValue
    Swag.require(patternOverload(value) == 1)
    Swag.require(patternOverload(42) == 2)
    var calls = 0
    Swag.require(patternSource(ref value, ref calls) is PatternValue)
    Swag.require(calls == 1)
    let boxed: any = ref value
    switch boxed
    {
    case PatternOther, s64: Swag.require(false)
    case PatternValue:      break
    default: Swag.require(false)
    }
}

#test
{
    // An interface can expose static methods without an object. Presence follows
    // its table, as it does for the equivalent 'catch cast' interface conversion.
    let view = Swag.makeInterface(null, PatternValue, IPatternValue)
    Swag.require(view is IPatternOther)
    Swag.require(not (view is PatternValue))
    switch view
    {
    case PatternValue: Swag.require(false)
    case IPatternOther as other: Swag.require(other != null)
    default: Swag.require(false)
    }
}

func patternPointerMatch(value: maybe *PatternBase)->s32
{
    switch value
    {
    case null: return 0
    case PatternValue as item: return item.number
    default:   return -1
    }
}

func patternPointerOnly(value: maybe *PatternBase)->bool
{
    switch value
    {
    case null: return true
    default:   return false
    }
}

#test
{
    var value: PatternValue
    Swag.require(patternPointerMatch(null) == 0)
    Swag.require(patternPointerMatch(ref value) == 42)
    Swag.require(patternPointerOnly(null))
    Swag.require(not patternPointerOnly(ref value))
    let empty: maybe *PatternBase = null
    switch empty
    {
    case PatternValue: Swag.require(false)
    case null:         break
    default:           Swag.require(false)
    }
    let base: *PatternBase = ref value
    switch base
    {
    case null, PatternValue: break
    default: Swag.require(false)
    }
    switch base
    {
    case PatternOther, null: Swag.require(false)
    case PatternValue:       break
    default: Swag.require(false)
    }
}

func patternGenericSwitch!{T}(value: IPatternValue, unused: *T)->s32
    where T is IPatternValue
{
    switch #complete value
    {
    case T as item: return item.number
    }
}

#test
{
    var value: PatternValue
    Swag.require(patternGenericSwitch(ref value, ref value) == 42)
}
