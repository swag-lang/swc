#global private

// A parameter declared '?' advertises that callers may pass null. Every
// unguarded dereference of such a parameter (dereference, member access, indexing,
// call) is rejected AT THE USE SITE: the deref is an error on its own node, so no
// separate whole-function "dead parameter contract" verdict is needed. The honored
// patterns below show the sanctioned proofs (null test, '!', delegation,
// failing exit, conditional). The return-contract and local-contract checks are
// independent — a deref cannot subsume them — and are exercised at the end.

struct NpcItem
{
    value: s32
}

interface INpcFace
{
    mtd get()->s32
}

var g_npcSink: s32

func npcBoom() fail
{
    fail Swag.BaseError{"boom"}
}

func npcCheck(x: maybe *s32)->bool => x != null

// -----------------------------------------------------------------------------
// Dead contracts: rejected.
// -----------------------------------------------------------------------------

func npcErrDeref(x: maybe *s32)->s32
{
    return deref x     // swc-expected-error {{sema_err_nullable_deref}}
}

func npcErrMember(v: maybe *NpcItem)->s32
{
    return v.value     // swc-expected-error {{sema_err_nullable_member_access}}
}

func npcErrIndex(s: maybe [*] s32)->s32
{
    return s[0]     // swc-expected-error {{sema_err_nullable_index}}
}

func npcErrCall(f: maybe func()->s32)->s32
{
    return f()     // swc-expected-error {{sema_err_nullable_call}}
}

func npcErrInterface(i: maybe INpcFace)->s32
{
    return i.get()     // swc-expected-error {{sema_err_nullable_member_access}}
}

// -----------------------------------------------------------------------------
// Honored contracts: accepted.
// -----------------------------------------------------------------------------

// Null test first.
func npcOkGuarded(x: maybe *s32)->s32
{
    if x == null
    {
        return 0
    }
    return deref x
}

// Truthiness guard first.
func npcOkTruthGuard(v: maybe *NpcItem)->s32
{
    if not v
    {
        return 0
    }
    return v.value
}

// Explicit '!' assertion: the caller-visible contract moves to a runtime
// panic, which is a deliberate choice.
func npcOkAsserted(v: maybe *NpcItem)->s32
{
    return v!.value
}

// The first use hands the parameter to someone else: the body cannot be proven
// fatal for null. The dereference itself still needs its own local proof.
func npcOkDelegated(x: maybe *s32)->s32
{
    if not npcCheck(x)
    {
        return 0
    }
    if x == null
    {
        return 0
    }
    return deref x
}

// A failing exit can leave the function before the dereference.
func npcOkFailFirst(x: maybe *s32)->s32 fail
{
    try npcBoom()
    return deref unwrap x
}

// Dereference on one branch only: some executions never touch the parameter.
func npcOkConditional(x: maybe *s32, use: bool)->s32
{
    if use and x != null
    {
        return deref x
    }
    return 0
}

// Never used at all.
func npcOkUnused(_: maybe *s32)->s32
{
    return 1
}

// -----------------------------------------------------------------------------
// Return contracts: a '?' return type that no return path can produce is
// the dual dead contract.
// -----------------------------------------------------------------------------

var g_npcStorage: s32

func npcErrReturnNeverNull(c: bool)->maybe *s32     // swc-expected-error {{sema_err_nullable_return_contract}}
{
    if c
    {
        return ref g_npcStorage
    }
    return ref g_npcStorage
}

// An explicit null return keeps the contract alive.
func npcOkReturnNull(c: bool)->maybe *s32
{
    if c
    {
        return null
    }
    return ref g_npcStorage
}

// Returning a nullable value keeps it alive too.
func npcOkReturnNullable(x: maybe *s32)->maybe *s32
{
    return x
}

// A fallible function is exempt: its 'catch' error path synthesizes null.
func npcOkReturnFallible()->maybe *s32 fail
{
    if g_npcStorage == 0
    {
        fail Swag.BaseError{"boom"}
    }
    return ref g_npcStorage
}

// -----------------------------------------------------------------------------
// Local contracts: a '?' local whose every value is provably non-null wears
// a dead qualifier.
// -----------------------------------------------------------------------------

func npcMayNull()->maybe *s32 => null

func npcFillPtrPtr(pp: *maybe *s32)
{
    deref pp = null
}

func npcErrLocalNeverNull()->s32
{
    var p: maybe *s32 = ref g_npcStorage     // swc-expected-error {{sema_err_nullable_local_contract}}
    if p == null
    {
        return 0
    }
    return deref p
}

// No initializer: the local defaults to null.
func npcOkLocalDefaultsNull(use: bool)->s32
{
    var p: maybe *s32
    if use
    {
        p = ref g_npcStorage
    }
    return p == null ? 0 : deref p
}

// Reassigned with a possibly-null value.
func npcOkLocalNullableValue()->s32
{
    var p: maybe *s32 = ref g_npcStorage
    p = npcMayNull()
    return p == null ? 0 : deref p
}

// Explicit null assignment.
func npcOkLocalNullAssign(c: bool)->s32
{
    var p: maybe *s32 = ref g_npcStorage
    if c
    {
        p = null
    }
    return p == null ? 0 : deref p
}

// Address escape: the callee may store null through it.
func npcOkLocalEscaped()->s32
{
    var p: maybe *s32 = ref g_npcStorage
    npcFillPtrPtr(ref p)
    return p == null ? 0 : deref p
}
