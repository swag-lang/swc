#global private

struct Value { first, second: u64 }

#[Swag.NoInline]
func fillLocal(target: *u64) { deref target = 223 }

#[Swag.NoInline]
func makeAfterLocalWrite()->Value
{
    var local: u64
    fillLocal(ref local)
    return {first: local}
}

#[Swag.NoInline]
func makeFallible(value: u64)->Value fail => {first: value}

#[Swag.NoInline]
func writeOther(value: Value, target: *u64)->u64
{
    deref target = 227
    return value.first
}

#test
{
    var other: u64
    let result = writeOther(makeAfterLocalWrite(), ref other)
    Swag.require(result == 223 and other == 227)
}

#test
{
    var other: u64
    let result = writeOther(expect makeFallible(229), ref other)
    Swag.require(result == 229 and other == 227)
}

#[Swag.NoInline]
func relayFallible(value: u64, target: *u64)->u64 fail
{
    return writeOther(try makeFallible(value), target)
}

#test
{
    var other: u64
    let result = expect relayFallible(239, ref other)
    Swag.require(result == 239 and other == 227)
}
