#global private

alias Callback = func||()->s32

struct Box
{
    value: s32
}

struct BorrowedBox
{
    pointer: *s32
}

func returnPointerCapture()->Callback
{
    var value = 7
    return func|pointer = ref value|()->s32 { return deref pointer }     // swc-expected-error {{sanity_err_borrow_escape}}
}

func returnMemberCapture()->Callback
{
    var box = Box{7}
    return func|ref value = box.value|()->s32 { return value }     // swc-expected-error {{sanity_err_borrow_escape}}
}

func returnSliceCapture()->Callback
{
    var values: [2] s32 = [7, 9]
    return func|view = values[0 until 1]|()->s32 { return view[0] }     // swc-expected-error {{sanity_err_borrow_escape}}
}

func returnAggregateCapture()->Callback
{
    var value = 7
    return func|box = BorrowedBox{ref value}|()->s32 { return deref box.pointer }     // swc-expected-error {{sanity_err_borrow_escape}}
}

#[Swag.NoInline]
func borrowedPointer(pointer: *s32)->*s32 => pointer

func returnCallCapture()->Callback
{
    var value = 7
    return func|pointer = borrowedPointer(ref value)|()->s32 { return deref pointer }     // swc-expected-error {{sanity_err_borrow_escape}}
}

func storeTaskCapture()
{
    var task: Swag.Task
    scope
    {
        var value = 7
        task.submit(func|pointer = ref value|() { deref pointer = 9 })     // swc-expected-error {{sanity_err_borrow_escape}}
    }
}

func storeTaskMemberCapture()
{
    var task: Swag.Task
    scope
    {
        var box = Box{7}
        task.submit(func|ref value = box.value|() { value = 9 })     // swc-expected-error {{sanity_err_borrow_escape}}
    }
}

// A caller-owned task survives this function's local capture.
func storeTaskParameterCapture(task: *Swag.Task)
{
    var box = Box{7}
    task.submit(func|ref box|() { box.value = 9 })     // swc-expected-error {{sanity_err_borrow_escape}}
}

// Borrow rejection is a language rule even when optional lifecycle sanity is disabled.
#[Swag.Sanity(.Lifecycle, false)]
func returnUncheckedCapture()->Callback
{
    var value = 7
    return func|pointer = ref value|()->s32 { return deref pointer }     // swc-expected-error {{sanity_err_borrow_escape}}
}

func captureParameter(pointer: *s32)->Callback
{
    return func|saved = pointer|()->s32 { return deref saved }
}

func returnParameterCapture()->Callback
{
    var value = 7
    return captureParameter(ref value)     // swc-expected-error {{sanity_err_borrow_escape}}
}

// Copies of computed scalars carry no borrow of the inputs used to compute them.
func returnComputedCapture()->Callback
{
    var value = 7
    return func|saved = value + 2|()->s32 { return saved }
}

func returnLoadedCapture()->Callback
{
    var value   = 7
    let pointer = ref value
    return func|saved = deref pointer|()->s32 { return saved }
}

var globalValue = 7

func returnGlobalCapture()->Callback
{
    return func|pointer = ref globalValue|()->s32 { return deref pointer }
}

// The task's owner is nested inside the captured storage's lifetime, and waits before reading.
func joinLocalCapture()->s32
{
    var value = 7
    var task: Swag.Task
    task.submit(func|pointer = ref value|() { deref pointer = 9 })
    task.wait()
    return value
}
