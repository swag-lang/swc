#global private

func ratio(value, by: u32)->u32
    where by != 0 => value / by

#test
{
    let function: func(u32, u32)->u32 = ref ratio     // swc-expected-error {{sema_err_function_condition_use}}
    discard function
}

interface IValue
{
    mtd const at(index: u32)->u32
}

struct Value
{
    count: u32
}

impl IValue for Value
{
    mtd const at(index: u32)->u32
        where index < .count => index
}

#test
{
    let value = Value{3}
    let shown: const IValue = ref value     // swc-expected-error {{sema_err_function_condition_use}}
    discard shown
}

struct Owner
{
    count: u32
}

impl Owner
{
    mtd opDrop()     // swc-expected-error {{sema_err_function_condition_use}}
        where .count != 0
    {
    }
}
