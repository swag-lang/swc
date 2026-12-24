#global private

struct ErasedBase { x: s32 }
struct ErasedView { using base: ErasedBase; progress: f32 }
struct ErasedOther { using base: ErasedBase; count: s32 }
struct ErasedLate { a: s32; using base: ErasedBase }

func erasedRead!{T is ErasedBase}(target: *T)->s32 => target.x
func erasedNotify!{T is ErasedBase}(target: *T, notify: func||(*T)) { notify(target) }
func erasedScalar!{T is s32}(_: *T) {}     // swc-expected-error {{sema_err_erased_param_bound_not_struct}}
struct ErasedBox!{U is ErasedBase} { item: maybe *U }     // swc-expected-error {{sema_err_erased_param_in_struct}}

#test
{
    var shifted: ErasedLate
    discard erasedRead(ref shifted)     // swc-expected-error {{sema_err_erased_param_not_bound}}
}

#test
{
    var value = 1_s32
    discard erasedRead(ref value)     // swc-expected-error {{sema_err_erased_param_not_struct}}
}

#test
{
    var value = 1_s32
    erasedScalar(ref value)
}

#test
{
    var box: ErasedBox!{ErasedBase}
    box.item = null
}

// A callback typed with another struct than the target cannot be read through the bound.
#test
{
    var view: ErasedView
    erasedNotify(ref view, func(other: *ErasedOther) { other.count = 1 })     // swc-expected-error {{sema_err_cannot_cast}}
}

// The body cannot hand a callback typed with 'T' another object than the one it received.
var g_ErasedOtherBase: ErasedBase

func erasedForge!{T is ErasedBase}(target: *T, notify: func||(*T))
{
    notify(target)
    notify(ref g_ErasedOtherBase)     // swc-expected-error {{sema_err_erased_param_forged}}
}
