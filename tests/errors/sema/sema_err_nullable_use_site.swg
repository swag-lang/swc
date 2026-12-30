#global private

// Use-site nullability enforcement: dereferencing a value whose type is still
// nullable (no dominating null test, no '!', no '?.') is an error, for
// every dereferencing operation: member access, '[]', indexing, and calls
// through function values.

struct NullableUseSiteItem
{
    value: s32
}

impl NullableUseSiteItem
{
    mtd touch()->s32 => .value
}

var g_nullableUseSiteStorage: s32

func nullableUseSiteMember(p: maybe *NullableUseSiteItem)->s32
{
    return p.value     // swc-expected-error {{sema_err_nullable_member_access}}
}

func nullableUseSiteMethod(p: maybe *NullableUseSiteItem)->s32
{
    return p.touch()     // swc-expected-error {{sema_err_nullable_member_access}}
}

func nullableUseSiteInterface(itf: maybe IsItf)->s32
{
    return itf.get()     // swc-expected-error {{sema_err_nullable_member_access}}
}

interface IsItf
{
    mtd get()->s32
}

func nullableInterfacePayload(itf: IsItf)->s32
{
    return deref cast(maybe *s32, itf.buffer)     // swc-expected-error {{sema_err_nullable_deref}}
}

func nullableUseSiteDeref(p: maybe *s32)->s32
{
    return deref p     // swc-expected-error {{sema_err_nullable_deref}}
}

// A failed check lets the test go on, so it proves nothing about the code that follows; a
// requirement stops the test when it fails, and narrows like an assertion.
func nullableUseSiteDerefAfterCheck(p: maybe *s32)->s32
{
    Swag.check(p != null)
    return deref p     // swc-expected-error {{sema_err_nullable_deref}}
}

func nullableUseSiteDerefAfterRequire(p: maybe *s32)->s32
{
    Swag.require(p != null)
    return deref p
}

func nullableUseSiteDerefCast(p: maybe *s32)->u32
{
    return deref cast(maybe *u32, p)     // swc-expected-error {{sema_err_nullable_deref}}
}

func nullableUseSiteIndexBlock(p: maybe [*] s32)->s32
{
    return p[0]     // swc-expected-error {{sema_err_nullable_index}}
}

func nullableUseSiteIndexSlice(s: maybe [..] s32)->s32
{
    return s[0]     // swc-expected-error {{sema_err_nullable_index}}
}

func nullableUseSiteIndexString(s: maybe string)->u8
{
    return s[0]     // swc-expected-error {{sema_err_nullable_index}}
}

func nullableUseSiteCall(f: maybe func()->s32)->s32
{
    return f()     // swc-expected-error {{sema_err_nullable_call}}
}

// A pointer to a nullable slot is as unproven as the slot it names: the outer pointer
// must not smuggle the inner value past the use-site rules.
alias NullableUseSiteSlot      = maybe *NullableUseSiteItem
alias NullableUseSiteBlockSlot = maybe [*] s32
alias NullableUseSiteFnSlot    = maybe func()->s32

struct NullableUseSiteBox
{
    slot:  NullableUseSiteSlot
    block: NullableUseSiteBlockSlot
    fn:    NullableUseSiteFnSlot
}

impl NullableUseSiteBox
{
    mtd const at()->*const NullableUseSiteSlot           => ref .slot
    mtd const atBlock()->*const NullableUseSiteBlockSlot => ref .block
    mtd const atFn()->*const NullableUseSiteFnSlot       => ref .fn
}

func nullableUseSiteThroughRef(box: *NullableUseSiteBox)->s32
{
    let bound = box.at()
    return (deref bound).value     // swc-expected-error {{sema_err_nullable_member_access}}
}

func nullableUseSiteDerefThroughRef(box: *NullableUseSiteBox)->NullableUseSiteItem
{
    let bound = box.at()
    return deref deref bound     // swc-expected-error {{sema_err_nullable_deref}}
}

func nullableUseSiteIndexThroughRef(box: *NullableUseSiteBox)->s32
{
    let bound = box.atBlock()
    return (deref bound)[0]     // swc-expected-error {{sema_err_nullable_index}}
}

func nullableUseSiteCallThroughRef(box: *NullableUseSiteBox)->s32
{
    let bound = box.atFn()
    return (deref bound)()     // swc-expected-error {{sema_err_nullable_call}}
}

// A guard kills the fact after reassignment: the second access is unproven again.
func nullableUseSiteKilled(p: maybe *NullableUseSiteItem, q: maybe *NullableUseSiteItem)->s32
{
    var cur = p
    if cur == null
    {
        return 0
    }
    let a = cur.value
    cur = q
    return a + cur.value     // swc-expected-error {{sema_err_nullable_member_access}}
}

// Aliasing a plain struct is what lets a callee rewrite the nullable fields reached through
// it, so taking its address drops their proofs -- the prefix carrying the kill is itself a
// bare type, which is exactly when the path is NOT nullable-declared.
func nullableUseSiteWritesThroughStructAlias(box: *NullableUseSiteBox)
{
    box.slot = null
}

func nullableUseSiteKilledByStructAlias(source: NullableUseSiteBox)->s32
{
    var local = source
    let first = local.slot!.value
    nullableUseSiteWritesThroughStructAlias(ref local)
    return first + local.slot.value     // swc-expected-error {{sema_err_nullable_member_access}}
}

// An 'Swag.assert' proof is scoped to its own block and does not outlive it.
func nullableUseSiteAssertScoped(p: maybe *NullableUseSiteItem)->s32
{
    scope
    {
        Swag.assert(p != null)
        discard p.value
    }

    return p.value     // swc-expected-error {{sema_err_nullable_member_access}}
}

// An assertion on another path proves nothing about this one.
func nullableUseSiteAssertOtherPath(p: maybe *NullableUseSiteItem, q: maybe *NullableUseSiteItem)->s32
{
    Swag.assert(q != null)
    return p.value     // swc-expected-error {{sema_err_nullable_member_access}}
}

// An assignment inside a branch is a proof for that branch alone: the other path never ran it.
func nullableUseSiteAssignedInBranch(flag: bool, q: *NullableUseSiteItem)->s32
{
    var p: maybe *NullableUseSiteItem
    if flag
    {
        p = q
    }
    return p.value     // swc-expected-error {{sema_err_nullable_member_access}}
}

// The same holds whichever side spells the assignment.
func nullableUseSiteAssignedInElse(flag: bool, q: *NullableUseSiteItem)->s32
{
    var p: maybe *NullableUseSiteItem
    if flag
    {
        p = null
    }
    else
    {
        p = q
    }
    return p.value     // swc-expected-error {{sema_err_nullable_member_access}}
}

// Shared or mutable capture storage does not become stable because one read was non-null.
func nullableReferenceCapture(value: maybe *s32)
{
    var pointer = value
    let read    = func|ref pointer|()->s32
    {
        if pointer != null
        {
            return deref pointer     // swc-expected-error {{sema_err_nullable_deref}}
        }
        return -1
    }
    discard read
}

func nullableMutableCapture(value: maybe *s32)
{
    let read = func|var value|()->s32
    {
        if value != null
        {
            return deref value     // swc-expected-error {{sema_err_nullable_deref}}
        }
        return -1
    }
    discard read
}

// A proof from one branch does not escape that branch.
func nullableCaptureAfterGuard(value: maybe *s32)
{
    let read = func|value|()->s32
    {
        if value != null
        {
            discard deref value
        }
        return deref value     // swc-expected-error {{sema_err_nullable_deref}}
    }
    discard read
}
