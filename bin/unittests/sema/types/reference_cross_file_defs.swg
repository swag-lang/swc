struct CrossFileRefFloatBox
{
    value: f32
}

func crossFileAddRefValue!{T}(value: *T, rhs: T)->T
{
    return deref value + rhs
}

func crossFileDampRefValue!{T}(currentVelocity: *T, omega, clampedChange, deltaTime: T)->T
{
    let temp = (deref currentVelocity + omega * clampedChange) * deltaTime
    return temp
}
