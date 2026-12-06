#global private

#[Swag.NoCopy]
struct Value
{
    first, second, third: u64
}

#[Swag.NoInline]
func invoke(value: Value, callback: func||(Value, *const Value)->bool)->bool
{
    return callback(value, ref value)
}

#[Swag.NoInline]
func forward(value: Value, callback: func||(Value, *const Value)->bool)->bool
{
    return invoke(value, callback)
}

#[Swag.NoInline]
func same(value: Value, address: *const Value)->bool
{
    var sum = value.first
    sum += value.second
    return sum == 3 and ref value == address
}

#test
{
    var value: Value = Value{first: 1, second: 2, third: 3}
    Swag.require(invoke(value, ref same))
    Swag.require(forward(value, ref same))
    let expected = 1_u64
    Swag.require(invoke(value, func|expected|(arg, address) => arg.first == expected and ref arg == address))
}

#[Swag.NoInline]
func addTwo(value: u64)->u64
{
    var result = value
    result += 2
    return result
}

func sameAfterLocalWrite(value: Value, address: *const Value)->bool
{
    return addTwo(value.first) == 3 and ref value == address
}

#test
{
    var value: Value = Value{first: 1}
    Swag.require(invoke(value, ref sameAfterLocalWrite))
}

func sameWithMath(value: Value, address: *const Value)->bool
{
    return Swag.sqrt(cast(f64, value.first)) == 1 and ref value == address
}

#test
{
    var value: Value = Value{first: 1}
    Swag.require(invoke(value, ref sameWithMath))
}

#[Swag.NoInline]
func invokeFunction(value: Value, callback: func(Value, *const Value)->bool)->bool
{
    return callback(value, ref value)
}

#test
{
    var value: Value = Value{first: 1, second: 2}
    Swag.require(invokeFunction(value, ref same))
}

func sameWithStatic(value: Value, address: *const Value)->bool
{
    #static if #sizeof(Value) == 24
    {
        #static switch #sizeof(Value)
        {
        case 24: return ref value == address
        default: return missingStaticSwitchFunction(value)
        }
    }
    else
    {
        return missingStaticIfFunction(value)
    }
}

#test
{
    var value: Value
    Swag.require(invoke(value, ref sameWithStatic))
}

struct StoredCallback
{
    callback: func||(Value, *const Value)->bool
}

struct NestedCallback
{
    stored: StoredCallback
}

#test
{
    var value:  Value = Value{first: 1, second: 2}
    var holder: StoredCallback = StoredCallback{callback: ref same}
    Swag.require(invoke(value, holder.callback))
    var nested: NestedCallback = NestedCallback{stored: StoredCallback{callback: ref same}}
    Swag.require(invoke(value, nested.stored.callback))
}

#test
{
    var value:    Value = Value{first: 1, second: 2}
    var callback: func||(Value, *const Value)->bool = ref same
    let selected        = callback
    Swag.require(invoke(value, selected))
}

struct AddressHolder
{
    target:        maybe *const Value
    first, second: u64
}

impl AddressHolder
{
    #[Implicit]
    mtd opSet(address: *const Value) { .target = address }
}

func sameWithConstructedHeader(value: Value, address: *const Value)->bool
{
    var holder: AddressHolder = address
    return holder.target == ref value
}

#test
{
    var value: Value
    Swag.require(invoke(value, ref sameWithConstructedHeader))
}

#[Swag.NoInline]
func makeAddressHolder(address: *const Value)->AddressHolder
{
    var result: #returntype = address
    return result
}

func sameWithReturnedHeader(value: Value, address: *const Value)->bool
{
    let holder = makeAddressHolder(address)
    return holder.target == ref value
}

#test
{
    var value: Value
    Swag.require(invoke(value, ref sameWithReturnedHeader))
}
