#global #[Swag.Proven(.BoundCheck)]
#global private

// '#global' states the contract for every function of the file: each function below carries
// no bound check, and the tests run them. 'proven_file_fault.swg' holds the rejected side.

func fileLoopSum(values: [4] s32)->s32
{
    var total = 0
    for i in 4
    {
        total += values[i]
    }

    return total
}

func fileTestedRead(values: [..] const s32, index: u64)->s32
{
    if index >= values.count
    {
        return 0
    }

    return values[index]
}

// A scope adds its own class to the file's.
#[Swag.Proven(.Overflow)]
impl Scoped
{
    func decrement(value: u32)->u32
    {
        if value == 0
        {
            return 0
        }

        return value - 1
    }
}

struct Scoped {}

#test
{
    let values = [1, 2, 3, 4]
    Swag.require(fileLoopSum(values) == 10)
    Swag.require(fileTestedRead(values, 1) == 2)
    Swag.require(fileTestedRead(values, 9) == 0)
    Swag.require(Scoped.decrement(3) == 2)
    Swag.require(Scoped.decrement(0) == 0)
}
