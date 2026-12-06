#global private

#[Swag.DynCast]
struct CastCallBase { number: s32 = 19 }

struct CastCallChild
{
    prefix:     u64 = 7
    using base: CastCallBase
    extra:      s32 = 42
}

interface ICastCall
{
    mtd value()->s32
}

impl ICastCall for CastCallChild
{
    mtd value()->s32 => .extra
}

#[Swag.Safety(.Assume, false), Swag.Safety(.DynCast, false), Swag.Safety(.Null, false)]
func checkedCastCall(value: maybe *CastCallBase)->s32 fail
{
    let child = try cast(*CastCallChild, value)
    return child.extra
}

#[Swag.Safety(.Assume, false), Swag.Safety(.DynCast, true), Swag.Safety(.Null, true)]
func assumedCastCall(value: maybe *CastCallBase)->*CastCallChild
{
    return assume cast(*CastCallChild, value)
}

func fallibleBase(value: maybe *CastCallBase)->maybe *CastCallBase fail
{
    if value == null
    {
        fail Swag.BaseError{"missing base"}
    }
    return value
}

#[Swag.Safety(.Assume, false)]
func assumedCastFromCall(value: maybe *CastCallBase)->*CastCallChild
{
    return assume (cast(*CastCallChild, fallibleBase(value)))
}

#[Swag.Safety(.Null, false)]
func checkedPresence(value: maybe *s32)->s32 fail
{
    return deref (try cast(*s32, value))
}

#test
{
    var child: CastCallChild
    let base:  *CastCallBase = ref child
    Swag.require(base == ref child.base)
    Swag.require(assumedCastCall(base) == ref child)
    Swag.require(assumedCastFromCall(base) == ref child)
    Swag.require(expect checkedCastCall(base) == 42)
    Swag.require((expect cast(*CastCallChild, base)).extra == 42)
    Swag.require(cast(ICastCall, ref child).value() == 42)
    let sum = cast(s64, 10 + 2)
    Swag.require(sum == 12)
    Swag.require(cast(u64, cast(s64, 9) + 1) == 10)
}

#test
{
    var base:     CastCallBase
    var mismatchErrorOutcome: Swag.Error
    var mismatch: #decltype(expect checkedCastCall(ref base))
    catch { mismatch = try checkedCastCall(ref base) } into mismatchErrorOutcome
    let mismatchError = mismatchErrorOutcome.value()
    Swag.require(mismatch == 0 and mismatchError != null)
    var nullErrorOutcome: Swag.Error
    var absent: #decltype(expect checkedCastCall(null))
    catch { absent = try checkedCastCall(null) } into nullErrorOutcome
    let nullError = nullErrorOutcome.value()
    Swag.require(absent == 0 and nullError != null)
    var number: s32 = 27
    Swag.require(expect checkedPresence(ref number) == 27)
    var presenceErrorOutcome: Swag.Error
    var absentNumber:         #decltype(expect checkedPresence(null))
    catch { absentNumber = try checkedPresence(null) } into presenceErrorOutcome
    let presenceError = presenceErrorOutcome.value()
    Swag.require(absentNumber == 0 and presenceError != null)
}

#test
{
    var child: CastCallChild
    let view = cast(ICastCall, ref child)
    Swag.require((expect cast(*CastCallChild, view)) == ref child)
    var number: s32 = 37
    let boxed:  any = number
    Swag.require(expect cast(s32, boxed) == 37)
    var errorOutcome: Swag.Error
    var wrong:        #decltype(expect cast(maybe *CastCallChild, boxed))
    catch { wrong = try cast(maybe *CastCallChild, boxed) } into errorOutcome
    let error = errorOutcome.value()
    Swag.require(wrong == null and error != null)
}
#[Swag.Safety(.Assume, false), Swag.Safety(.DynCast, false), Swag.Safety(.Null, false)]
func checkedBoxedString(value: any)->u64 fail
{
    return (try cast(string, value)).count
}

func nullableStaticInterface(value: maybe *CastCallChild)->maybe ICastCall
{
    return cast(maybe ICastCall, value)
}

#test
{
    let missing:      maybe string = null
    let boxed:        any     = missing
    var errorOutcome: Swag.Error
    var length:       #decltype(expect checkedBoxedString(boxed))
    catch { length = try checkedBoxedString(boxed) } into errorOutcome
    let error = errorOutcome.value()
    Swag.require(length == 0 and error != null)
    Swag.require(nullableStaticInterface(null) == null)
    var child: CastCallChild
    let view = nullableStaticInterface(ref child)
    Swag.require(view != null and view.value() == 42)
}
#[Swag.Safety(.Assume, false), Swag.Safety(.DynCast, false), Swag.Safety(.Null, false)]
func checkedInterfacePresence(value: maybe ICastCall)->s32 fail
{
    return (try cast(ICastCall, value)).value()
}

#test
{
    var errorOutcome: Swag.Error
    var absent:       #decltype(expect checkedInterfacePresence(null))
    catch { absent = try checkedInterfacePresence(null) } into errorOutcome
    let error = errorOutcome.value()
    Swag.require(absent == 0 and error != null)
    var child: CastCallChild
    Swag.require(expect checkedInterfacePresence(cast(ICastCall, ref child)) == 42)
}
