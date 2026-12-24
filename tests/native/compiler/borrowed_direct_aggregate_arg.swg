#global private

struct BorrowedArgBox!{T}
{
    value: T
}

func makeBorrowedArgBox!{T}(value: T)->BorrowedArgBox!{T}
{
    return {value: value}
}

#test
{
    let nested = makeBorrowedArgBox(makeBorrowedArgBox(42))
    Swag.require(nested.value.value == 42)
}
