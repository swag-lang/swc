#global private

alias UnaryFn = func(s32)->s32

func addOne(value: s32)->s32
{
    return value + 1
}

func mulTwo(value: s32)->s32
{
    return value * 2
}

var GAddOne: UnaryFn = ref addOne
var GMulTwo: UnaryFn = ref mulTwo

#test
{
    Swag.require(GAddOne(41) == 42)
    Swag.require(GMulTwo(21) == 42)
}
