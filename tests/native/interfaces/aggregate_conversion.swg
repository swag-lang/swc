#global private

interface IValue
{
    mtd value()->u32
}

struct Value { number: u32 }
impl IValue for Value
{
    mtd impl value()->u32 => .number
}

struct Holder
{
    item:  IValue
    count: u32
}

#[Swag.NoInline]
func read(holder: *Holder)->u32 => holder.item.value()

#test
{
    var value  = Value{37}
    var holder = Holder{item: ref value}
    Swag.require(holder.count == 0)
    Swag.require(read(ref holder) == 37)
}

#test
{
    var first  = Value{17}
    var second = Value{29}
    var holders: [2] IValue = [ref first, ref second]
    Swag.require(holders[0].value() == 17)
    Swag.require(holders[1].value() == 29)
}

#test
{
    var first  = Value{17}
    var second = Value{29}
    let holders: [..] const IValue = [ref first, ref second]
    Swag.require(holders[0].value() == 17)
    Swag.require(holders[1].value() == 29)
}

struct OptionalHolder
{
    item: maybe IValue
}

#test
{
    var value      = Value{43}
    var named: OptionalHolder = OptionalHolder{item: ref value}
    var positional = OptionalHolder{ref value}
    Swag.require(named.item!.value() == 43)
    Swag.require(positional.item!.value() == 43)
}

struct BoxHolder
{
    value: any
    tail:  u32
}

struct CallbackHolder
{
    callback: func||()->u32
}

#[Swag.NoInline]
func runtimeNumber()->u32 => 51

struct MessageBase { message: maybe string }
struct Message { using base: MessageBase }

#test
{
    let value = Message{"nested scalar conversion"}
    Swag.require(value.message == "nested scalar conversion")
}

// Boxing and closure construction also need more than copying the source bytes.
#test
{
    let number                = runtimeNumber()
    var holder                = BoxHolder{value: number}
    var array: [1] any        = [number]
    let slice: [..] const any = [number]
    Swag.require(assume cast(u32, holder.value) == 51)
    Swag.require(assume cast(u32, array[0]) == 51)
    Swag.require(assume cast(u32, slice[0]) == 51)
    Swag.require(holder.tail == 0)

    let callback = CallbackHolder{callback: ref runtimeNumber}
    Swag.require(callback.callback() == 51)
}
