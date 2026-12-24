#global private

struct GenericClosureOwner
{
    value: s32
    main:  s32
}

impl GenericClosureOwner
{
    mtd capture()->s32
    {
        let target = 7
        return invokeClosure(func|captured = .value, target|()->s32 { return captured + target })
    }

    mtd captureMain()->s32
    {
        let callback = func|main = .main|()->s32 => main
        return callback()
    }
}

func invokeClosure!{T}(work: func||()->T)->T => work()

#test
{
    let owner = GenericClosureOwner{value: 42, main: 84}
    Swag.require(owner.capture() == 49)
    Swag.require(owner.captureMain() == 84)
}
