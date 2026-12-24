#global private

struct Entry
{
    value: s32 = 5
}

func load!{T}(source: *const T)->*const T
    where #typeof(#type T).kind == .Struct
{
    return source
}

func load!{T}(source: *const T)->T
    where #typeof(#type T).kind != .Struct
{
    return deref source
}

// Written arguments go through the constraints of every overload, as inferred ones do.
#test
{
    let value = 3_s32
    let entry: Entry
    Swag.require(load(ref value) == 3)
    Swag.require(load!{s32}(ref value) == 3)
    Swag.require(load(ref entry).value == 5)
    Swag.require(load!{Entry}(ref entry).value == 5)
}
