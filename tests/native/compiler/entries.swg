// 
#global private

var state: s32

#init
{
    state += 1
}

#premain
{
    state += 10
}

// #init and #premain run before first test
#test
{
    state += 100
    Swag.require(state == 111)
}

// State accumulates across tests
#test
{
    state += 1000
    Swag.require(state == 1111)
}

#drop
{
    if state != 11 and state != 1111
    {
        var ptr: maybe [*] u8 = null
        let p = unwrap ptr
        p[111] = 111
    }
}
