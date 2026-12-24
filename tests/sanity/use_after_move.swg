#global private
#global #[Swag.Safety(.Assert, true)]

// 'SafetyWhat.Lifecycle' has two halves, each behind its own attribute:
// - 'Swag.Sanity(.Lifecycle)', the static sanitizer check: a PROVEN read of a local
//   abandoned by '#move'/'#relocate' (moved-from and not reset) is a compile-time error;
// - 'Swag.Safety(.Lifecycle)', the runtime poisoning: abandoned or dropped storage is
//   filled with 0xDD, so an access the static check cannot prove fails
//   deterministically instead of reading stale bits.
// A '#move' of a type with 'opDrop' is NOT concerned: the source is reset to its
// default value, which is defined behavior.

struct UamItem
{
    x: u32
    y: u32
}

struct UamDropped
{
    x: u32 = 9
}

impl UamDropped
{
    mtd opDrop() {}
}

var g_sink: u32

// An opaque call: the static check conservatively forgets moved-from ranges across
// calls, which lets the runtime-poison tests below observe the 0xDD pattern.
func opaque()
{
    g_sink += 1
}

#[Swag.Safety(.Lifecycle, false)]
func lifecycleSafetyDisabled()->bool
{
    return #safety(Swag.SafetyWhat.Lifecycle)
}

#[Swag.Safety(.Lifecycle, true)]
func lifecycleSafetyEnabled()->bool
{
    return #safety(Swag.SafetyWhat.Lifecycle)
}

#test
{
    Swag.require(lifecycleSafetyDisabled() == false)
    Swag.require(lifecycleSafetyEnabled() == true)
}

// ---------------------------------------------------------------------------
// Static check: proven reads of moved-from locals.
// ---------------------------------------------------------------------------

// Reading a local abandoned by '#relocate'.
#[Swag.Sanity(.Lifecycle, true)]
#test
{
    var a = UamItem{x: 1}
    var b: UamItem
    b = #relocate a            // swc-expected-note {{sanity_note_move_origin}}
    Swag.require(a.x == 1)     // swc-expected-error {{sanity_err_use_after_move}}
}

// Reading a non-first field of the abandoned local.
#[Swag.Sanity(.Lifecycle, true)]
#test
{
    var a = UamItem{x: 1, y: 2}
    var b: UamItem
    b = #relocate a            // swc-expected-note {{sanity_note_move_origin}}
    Swag.require(a.y == 2)     // swc-expected-error {{sanity_err_use_after_move}}
}

// Reading a local given away with '#move' when the type has no 'opDrop': the source is
// not reset, its stale bits are abandoned.
#[Swag.Sanity(.Lifecycle, true)]
#test
{
    var a = UamItem{x: 4}
    var b = #move a     // swc-expected-note {{sanity_note_move_origin}}
    discard b
    Swag.require(a.x == 4)     // swc-expected-error {{sanity_err_use_after_move}}
}

// Reading the moved-from local THROUGH a pointer taken before the move: the lattice
// tracks the stack address across the pointer slot and still proves the stale read.
#[Swag.Sanity(.Lifecycle, true)]
#test
{
    var a = UamItem{x: 4}
    let p = ref a.x     // swc-expected-note {{sema_note_borrow_taken_here}}
    var b = #move a     // swc-expected-note {{sanity_note_move_origin}}
    discard b
    Swag.require(deref p == 4)     // swc-expected-error {{sanity_err_use_after_move}}
}

// ---------------------------------------------------------------------------
// Valid programs: must NOT be flagged.
// ---------------------------------------------------------------------------

// Reinitializing one field repairs that field without making another moved-from
// field readable.
#[Swag.Sanity(.Lifecycle, true)]
#test
{
    var a = UamItem{x: 1, y: 2}
    var b = #move a
    a.x = 23
    Swag.require(a.x == 23)
    Swag.require(a.y == 2)     // swc-expected-error {{sanity_err_use_after_move}}
    discard b
}

// A wide read that starts in the repaired field still overlaps the moved range.
#[Swag.Sanity(.Lifecycle, true)]
#test
{
    var a = UamItem{x: 5, y: 6}
    var b = #move a
    a.x = 27
    let wide = cast(*u64, ref a.x)
    Swag.require(deref wide == 0)     // swc-expected-error {{sanity_err_use_after_move}}
    discard b
}

// Reinitializing another field does not make a pointer into the moved field writable.
#[Swag.Sanity(.Lifecycle, true)]
#test
{
    var a = UamItem{x: 3, y: 4}
    let p = ref a.y
    var b = #move a
    a.x     = 25
    deref p = 26     // swc-expected-error {{sanity_err_write_after_move}}
    discard b
}

// Reassigning the moved-from local makes it readable again.
#[Swag.Sanity(.Lifecycle, true)]
#test
{
    var a = UamItem{x: 1}
    var b: UamItem
    b = #relocate a
    a = UamItem{x: 5}
    Swag.require(a.x == 5)
    Swag.require(b.x == 1)
}

// '#move' of a type with 'opDrop' resets the source to its defaults: reading it is
// defined behavior and is not flagged.
#[Swag.Sanity(.Lifecycle, true)]
#test
{
    var a = UamDropped{x: 3}
    var b = #move a
    Swag.require(b.x == 3)
    Swag.require(a.x == 9)
}

// A move on only one path is not a proven use-after-move at the join.
var g_takeBranch = false

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    var a = UamItem{x: 1}
    var b: UamItem
    if g_takeBranch
    {
        b = #relocate a
    }
    Swag.require(a.x == 1)
}

// ---------------------------------------------------------------------------
// Runtime poisoning: when the static check cannot prove the read (an opaque call in
// between), the abandoned storage is observed as 0xDD bytes.
// ---------------------------------------------------------------------------

#[Swag.Safety(.Lifecycle, true)]
#test
{
    var a = UamItem{x: 1}
    var b: UamItem
    b = #relocate a
    opaque()
    Swag.require(a.x == 0xDDDD_DDDD)
    Swag.require(b.x == 1)
}

#[Swag.Safety(.Lifecycle, true)]
#test
{
    var a = UamItem{x: 6}
    var b = #move a     // no 'opDrop': the abandoned source is poisoned
    opaque()
    Swag.require(a.x == 0xDDDD_DDDD)
    Swag.require(b.x == 6)
}

// 'Swag.drop' poisons the dropped storage; the caller re-initializes it before reuse.
#[Swag.Safety(.Lifecycle, true)]
#test
{
    var a = UamDropped{x: 3}
    Swag.drop(ref a)
    opaque()
    Swag.require(a.x == 0xDDDD_DDDD)
    Swag.init(ref a)
    Swag.require(a.x == 9)
}

// ---------------------------------------------------------------------------
// Disabled: raw abandonment semantics, no poison, no static check.
// ---------------------------------------------------------------------------

#[Swag.Safety(.Lifecycle, false), Swag.Sanity(.Lifecycle, false)]
#test
{
    var a = UamItem{x: 3}
    var b: UamItem
    b = #relocate a
    Swag.require(a.x == 3)     // stale bits are still readable when the check is off
    Swag.require(b.x == 3)
}
