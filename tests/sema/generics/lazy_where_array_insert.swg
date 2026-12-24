#global private
using Swag

namespace LazyWhereArrayInsert.Reflection
{
    #[ConstExpr, Inline]
    func canCopy(type: typeinfo)->bool => (type.flags & Swag.TypeInfoFlags.CanCopy) ? true : false
}

struct Array!{T} {}

impl Array
{
    mtd add(value: T)
        where LazyWhereArrayInsert.Reflection.canCopy(T)
    {
        discard value
    }

    mtd insertAt(index: u64, value: T)
        where LazyWhereArrayInsert.Reflection.canCopy(T)
    {
        if index == 0
        {
            return .add(value)
        }
        .add(value)
    }
}

#[ConstExpr]
func signalParameterType!{F}()->typeinfo => cast(typeinfo, unwrap (#typeof(F).parameters)![0].pointedType)

struct Signal!{T} {}

impl Signal
{
    mtd call(params: ...)
    {
        var fn: T

        fn(assume cast(#decltype(signalParameterType!{T}()), params[0]))
    }
}

struct Receiver
{
    signal: Signal!{func||(*Receiver)}
}

struct ReceiverList!{T}
{
    values: Array!{T}
}

impl ReceiverList
{
    mtd insert(value: T)
        where LazyWhereArrayInsert.Reflection.canCopy(T)
    {
        .values.insertAt(0, value)
    }
}

func semaTest001()
{
    var list:     ReceiverList!{Receiver}
    var receiver: Receiver
    list.insert(receiver)
}
