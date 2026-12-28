#global private
using Swag

#[Swag.Optimize(true)]
func update(values: *[8] f64, chooseFirst: bool)
{
    var value: f64
    if chooseFirst
    {
        value = (deref values)[0]
    }
    else
    {
        value = (deref values)[1]
    }
    value             *= value
    (deref values)[4] = value
    value             = (deref values)[2] * (deref values)[3]
    (deref values)[5] = value
    (deref values)[6] = (deref values)[4] + (deref values)[5]
    for _ in 3
    {
        value = (deref values)[6] + 0.5
        (deref values)[6] = value
    }
    (deref values)[7] = (deref values)[4] + value
}

#test
{
    var first: [8] f64 = [2, 3, 4, 5, 0, 0, 0, 0]
    var second         = first
    update(ref first, true)
    update(ref second, false)
    Swag.require(first[4] == 4 and first[5] == 20 and first[6] == 25.5 and first[7] == 29.5)
    Swag.require(second[4] == 9 and second[5] == 20 and second[6] == 30.5 and second[7] == 39.5)
}
