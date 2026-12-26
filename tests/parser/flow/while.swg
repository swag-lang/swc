#global private

func while_control_flow_ok()
{
    while false
    {
    }

    while true
    {
        break
    }

    return
}

#test
{
    while false
    {
    }

    while true
    {
        while false
        {
            var a = 0
        }
        break
    }

    var counter = 0
    while counter < 3
    {
        counter += 1
    }
}

#test
{
    while let a = 1
    {
    }

    while var b = 0 where b == 1
    {
        b = 1
    }

    while const c = 4 where c > 5 {
        break
    }

    while value is s32 as number
    {
        continue
    }

    while value is s32 as number where number > 2
    {
    }
}
