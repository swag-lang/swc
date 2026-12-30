#global #[Swag.StrictSafety]
#global namespace CoreTests

func safetyCondition(count: *s32, value: bool)->bool
{
    deref count += 1
    return value
}
