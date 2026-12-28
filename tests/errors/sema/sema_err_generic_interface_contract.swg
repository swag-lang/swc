#global private

interface IValue
{
    mtd value()->s32
}

func readValue!{T}(value: *T)->s32
    #when T is IValue     // swc-expected-note {{the constraint '#when T is IValue' is declared here}}
{
    let view: IValue = value
    return view.value()
}

struct Missing {}

struct Present {}

impl IValue for Present
{
    mtd value()->s32 => 42
}

#test
{
    var value: Missing
    discard readValue(ref value)     // swc-expected-error {{sema_err_function_where_failed}}
}

#test
{
    var value: Present
    discard readValue(ref value)
    discard readValue!{Present}(ref value)
}

struct ValueHolder!{T}
    #when T is IValue     // swc-expected-note {{the constraint '#when T is IValue' is declared here}}
{
    value: T
}

#test
{
    var holder: ValueHolder!{Missing}     // swc-expected-error {{sema_err_generic_struct_where_failed}}
}

func overloaded!{T}(value: *T)->s32
    #when T is IValue     // swc-expected-note {{the constraint '#when T is IValue' is declared here}}
{
    let view: IValue = value
    return view.value()
}

func overloaded(value: bool)->s32 { discard value
    return 0 }

#test
{
    var value: Missing
    discard overloaded(ref value)     // swc-expected-error {{sema_err_generic_function_instantiation_failed}}
}

func rejectedCall!{T}(value: T)
    #when accepts(T)     // swc-expected-note {{the constraint '#when accepts(T)' is declared here}}
{}

#[Swag.ConstExpr]
func accepts(type: typeinfo)->bool { discard type
    return false }

#test
{
    rejectedCall(1)     // swc-expected-error {{sema_err_function_where_failed}}
}

func rejectedBlock!{T}(value: T)
    #when { return false }     // swc-expected-note {{the constraint '#when { return false }' is declared here}}
{}

#test
{
    rejectedBlock(1)     // swc-expected-error {{sema_err_function_where_failed}}
}

// swc-expected-note@+2 {{accepts(T))' is declared here}}
func rejectedMultiline!{T}(value: T)
    #when (T is IValue and
           accepts(T)) {}

#test
{
    rejectedMultiline(Present{})     // swc-expected-error {{sema_err_function_where_failed}}
}
