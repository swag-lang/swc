#global #[Swag.StrictSafety]
#global private

struct MyStruct {}

/**
# Implementing 'opCount' for Iteration

The 'opCount' method in Swag specifies how many iterations a loop
performs when looping over a struct instance. By defining it, you
make the struct act like an iterable object with a controlled length.
*/

impl MyStruct
{
    // Return the number of iterations for loops using this struct
    mtd opCount() => 4_u64
}

/**
With 'opCount' defined, an instance of 'MyStruct' can be used in loops
just like arrays or other iterable types. The loop executes the number
of times returned by 'opCount'.
*/

#test
{
    let v = MyStruct{}
    Swag.require(v.count == 4)
    var cpt = 0
    for _ in v
    {
        cpt += 1
    }

    Swag.require(cpt == 4)
}
