#global private

func invoke(body: func||()) { body() }

func invokePlain(body: func()) { body() }

var plainValue: u32

#test
{
    var value = 0_u32
    let body  = func|ref value|()
    {
        defer value += 1
        value += 10
    }
    body()
    Swag.require(value == 11)
}

// An explicit return and nested scopes must preserve cleanup order after callable conversion.
#test
{
    var value = 0_u32
    invoke(func|ref value|()
    {
        defer value = value * 10 + 1
        scope
        {
            defer value = value * 10 + 2
            return
        }
    })
    Swag.require(value == 21)
}

#test
{
    plainValue = 0
    invokePlain(func()
    {
        defer plainValue += 1
        plainValue += 10
    })
    Swag.require(plainValue == 11)
}

#test
{
    var value = 0_u32
    invoke(func|ref value|()
    {
        defer value += 1
        value += 10
    })
    Swag.require(value == 11)
}
