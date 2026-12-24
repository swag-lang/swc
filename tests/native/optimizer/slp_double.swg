#global private
using Swag

#[Swag.Optimize(true)]
func transform(values: *[8] f64)
{
    (deref values)[4] = Swag.sqrt((deref values)[0]) / (deref values)[2]
    (deref values)[5] = Swag.sqrt((deref values)[1]) / (deref values)[3]
}

#[Swag.Optimize(true)]
func reverse(values: *[8] f64)
{
    (deref values)[4] = Swag.sqrt((deref values)[1])
    (deref values)[5] = Swag.sqrt((deref values)[0])
}

#[Swag.Optimize(true)]
func overlapping(values: *[8] f64)
{
    (deref values)[1] = Swag.sqrt((deref values)[0])
    (deref values)[2] = Swag.sqrt((deref values)[1])
}

#[Swag.Optimize(true)]
func observe(values: *[8] f64)->f64
{
    (deref values)[4] = Swag.sqrt((deref values)[0])
    (deref values)[5] = Swag.sqrt((deref values)[1])
    return (deref values)[5]
}

#[Swag.Optimize(true)]
func scaled(values: *[8] f64, scale: f64)
{
    (deref values)[4] = (deref values)[0] * scale
    (deref values)[5] = (deref values)[1] * scale
}

#test
{
    var values: [8] f64 = [81, 16, 3, 2, 0, 0, 0, 0]
    transform(ref values)
    Swag.require(values[4] == 3 and values[5] == 2)
    reverse(ref values)
    Swag.require(values[4] == 4 and values[5] == 9)
    let observed = observe(ref values)
    Swag.require(observed == 4)
    scaled(ref values, 0.25)
    Swag.require(values[4] == 20.25 and values[5] == 4)
    overlapping(ref values)
    Swag.require(values[1] == 9 and values[2] == 3)
}

#[Swag.Optimize(true)]
func snapshotBeforeOverwrite(values: *[8] f64)
{
    let left  = (deref values)[0]
    let right = (deref values)[1]
    (deref values)[0] = -9
    (deref values)[4] = Swag.sqrt(left)
    (deref values)[5] = Swag.sqrt(right)
}

#test
{
    var values: [8] f64 = [81, 16, 3, 2, 0, 0, 0, 0]
    snapshotBeforeOverwrite(ref values)
    Swag.require(values[0] == -9 and values[4] == 9 and values[5] == 4)
}
