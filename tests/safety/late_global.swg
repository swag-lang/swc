#global private

// Reading a 'late' global before its first assignment panics under Null safety: no
// static cross-function proof is possible, so the guard always runs at runtime. Driven
// through '#run' so the guard executes at compile time and the panic is observed.

struct LateGlobalSafetyItem
{
    value: s32
}

late var g_lateSafetyUnset: *LateGlobalSafetyItem

#[Swag.Safety(.Null, true)]
func lateSafetyReadUnset()->s32
{
    return g_lateSafetyUnset.value     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    let x = #run lateSafetyReadUnset()
    discard x
}

// The same read after assignment is fine.
var g_lateSafetyStorage:  LateGlobalSafetyItem
late var g_lateSafetySet: *LateGlobalSafetyItem

#[Swag.Safety(.Null, true)]
func lateSafetyReadSet()->s32
{
    return g_lateSafetySet.value
}

#test
{
    g_lateSafetyStorage.value = 5
    g_lateSafetySet = ref g_lateSafetyStorage
    Swag.require(lateSafetyReadSet() == 5)
}

// A read that runs proves the global set for the statements after it, so their guards are
// dropped. A read that may not run proves nothing: each read below that may have been skipped
// leaves the guard on the next one.

#[Swag.Safety(.Null, true)]
func lateSafetyAfterShortCircuit(flag: bool)->s32
{
    if flag and g_lateSafetyUnset.value > 0
    {
        return 1
    }
    return g_lateSafetyUnset.value     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    let x = #run lateSafetyAfterShortCircuit(false)
    discard x
}

#[Swag.Safety(.Null, true)]
func lateSafetyAfterConditional(flag: bool)->s32
{
    let first = flag ? g_lateSafetyUnset.value : 0
    return first + g_lateSafetyUnset.value     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    let x = #run lateSafetyAfterConditional(false)
    discard x
}

#[Swag.Safety(.Null, true)]
func lateSafetyAfterBranch(flag: bool)->s32
{
    var total = 0
    if flag
    {
        total = g_lateSafetyUnset.value
    }
    return total + g_lateSafetyUnset.value     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    let x = #run lateSafetyAfterBranch(false)
    discard x
}

// Even when this loop is empty, the read after it still requires initialization.
#[Swag.Safety(.Null, true)]
func lateSafetyAfterEmptyLoop(count: u32)->s32
{
    var total = 0
    for _ in count
    {
        total += g_lateSafetyUnset.value     // swc-expected-error {{safety_err_runtime}}
    }
    return total + g_lateSafetyUnset.value     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    let x = #run lateSafetyAfterEmptyLoop(0)
    discard x
}

#test
{
    let x = #run lateSafetyAfterEmptyLoop(1)
    discard x
}

late var g_lateSafetyLoopUnset: *LateGlobalSafetyItem

// With no read after the loop, zero iterations must not run the guarded body.
#[Swag.Safety(.Null, true)]
func lateSafetyReadUnsetLoop(count: u32)->s32
{
    var total = 0
    for _ in count
    {
        let item = g_lateSafetyLoopUnset     // swc-expected-error {{safety_err_runtime}}
        total += item.value
    }
    return total
}

#[Swag.NoInline]
func lateSafetyOpaqueCount(count: u32)->u32 => count

#test
{
    let total = #run lateSafetyReadUnsetLoop(0)
    Swag.require(total == 0)
}

#test
{
    let total = lateSafetyReadUnsetLoop(lateSafetyOpaqueCount(0))
    Swag.require(total == 0)
}

#test
{
    let total = lateSafetyReadUnsetLoop(lateSafetyOpaqueCount(1))
    discard total
}

late var g_lateSafetyMemberUnset: *LateGlobalSafetyItem

#[Swag.Safety(.Null, true)]
func lateSafetyReadMemberUnsetLoop(count: u32)->s32
{
    var total = 0
    for _ in count
    {
        let value = g_lateSafetyMemberUnset.value     // swc-expected-error {{safety_err_runtime}}
        total += value
    }
    return total
}

#test
{
    let total = lateSafetyReadMemberUnsetLoop(lateSafetyOpaqueCount(0))
    Swag.require(total == 0)
}

#test
{
    let total = lateSafetyReadMemberUnsetLoop(lateSafetyOpaqueCount(1))
    discard total
}

late var g_lateSafetyAssignUnset: *LateGlobalSafetyItem

#[Swag.Safety(.Null, true)]
func lateSafetyAssignUnsetLoop(count: u32)->s32
{
    var item: *LateGlobalSafetyItem = ref g_lateSafetyStorage
    var total = 0
    for _ in count
    {
        item  = g_lateSafetyAssignUnset     // swc-expected-error {{safety_err_runtime}}
        total += item.value
    }
    return total
}

#test
{
    let total = lateSafetyAssignUnsetLoop(lateSafetyOpaqueCount(0))
    Swag.require(total == 0)
}

#test
{
    let total = lateSafetyAssignUnsetLoop(lateSafetyOpaqueCount(1))
    discard total
}

late var g_lateSafetyFilteredUnset: *LateGlobalSafetyItem

#[Swag.Safety(.Null, true)]
func lateSafetyFilteredUnsetLoop(count: u32)->s32
{
    var total = 0
    for index in count where index < 0
    {
        let item = g_lateSafetyFilteredUnset
        total += item.value
    }
    return total
}

#test
{
    let total = #run lateSafetyFilteredUnsetLoop(4)
    Swag.require(total == 0)
}

late var g_lateSafetyConditionalUnset: *LateGlobalSafetyItem

#[Swag.Safety(.Null, true)]
func lateSafetyConditionalUnsetLoop(count: u32, shouldRead: bool)->s32
{
    var total = 0
    for _ in count
    {
        if shouldRead
        {
            let item = g_lateSafetyConditionalUnset     // swc-expected-error {{safety_err_runtime}}
            total += item.value
        }
    }
    return total
}

#test
{
    let total = #run lateSafetyConditionalUnsetLoop(0, true)
    Swag.require(total == 0)
}

#test
{
    let total = #run lateSafetyConditionalUnsetLoop(2, false)
    Swag.require(total == 0)
}

#test
{
    let total = #run lateSafetyConditionalUnsetLoop(2, true)
    discard total
}

var g_lateSafetyLoopStorage: LateGlobalSafetyItem
late var g_lateSafetyLoop:   *LateGlobalSafetyItem

#[Swag.Safety(.Null, true),
  Swag.Inline]
func lateSafetyReadLoop(count: u32)->s32
{
    var total = 0
    for _ in count
    {
        let value = g_lateSafetyLoop.value
        total += value
    }
    return total
}

#test
{
    g_lateSafetyLoopStorage.value = 6
    g_lateSafetyLoop = ref g_lateSafetyLoopStorage
    Swag.require(lateSafetyReadLoop(4) == 24)
}

#[Swag.Safety(.Null, true), Swag.Safety(.Assert, false)]
func lateSafetyAfterDisabledAssert()->s32
{
    Swag.assert(g_lateSafetyUnset.value == 0)
    return g_lateSafetyUnset.value     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    let x = #run lateSafetyAfterDisabledAssert()
    discard x
}

// Once a store or a read has run, the later reads observe the value.
var g_lateSafetyOther:     LateGlobalSafetyItem
late var g_lateSafetyMany: *LateGlobalSafetyItem

#[Swag.Safety(.Null, true)]
func lateSafetyReadMany(count: u32)->s32
{
    g_lateSafetyOther.value = 3
    g_lateSafetyMany        = ref g_lateSafetyOther
    var total = g_lateSafetyMany.value
    for _ in count
    {
        total += g_lateSafetyMany.value
    }
    return total
}

#test
{
    Swag.require(lateSafetyReadMany(4) == 15)
}

// A qualified read runs the same guard.
namespace LateSafetyStore
{
    late var item: *LateGlobalSafetyItem
}

#[Swag.Safety(.Null, true)]
func lateSafetyReadQualified()->s32
{
    return LateSafetyStore.item.value     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    let x = #run lateSafetyReadQualified()
    discard x
}

// An inlined callee that may return before its read proves nothing to its caller.
#[Swag.Inline]
func lateSafetyMaybeRead(flag: bool)->s32
{
    if not flag
    {
        return 0
    }
    return g_lateSafetyUnset.value
}

#[Swag.Safety(.Null, true)]
func lateSafetyAfterInlineReturn(flag: bool)->s32
{
    let first = lateSafetyMaybeRead(flag)
    return first + g_lateSafetyUnset.value     // swc-expected-error {{safety_err_runtime}}
}

#test
{
    let x = #run lateSafetyAfterInlineReturn(false)
    discard x
}
