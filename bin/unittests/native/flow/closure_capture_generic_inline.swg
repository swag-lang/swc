#global private

struct GenericClosureOwner
{
    value: s32
}

impl GenericClosureOwner
{
    mtd capture()->s32
    {
        let target = 7
        return invokeClosure(func|captured = .value, target|()->s32 { return captured + target })
    }
}

func(T) invokeClosure(work: func||()->T)->T => work()

#test
{
    let owner = GenericClosureOwner{value: 42}
    Swag.require(owner.capture() == 49)
}
