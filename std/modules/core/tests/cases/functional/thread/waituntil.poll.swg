#global #[Swag.StrictSafety]
#global private

#test
{
    var polls = 0_u32
    Threading.waitUntil("the third poll", func|ref polls|()->bool
    {
        polls += 1
        return polls == 3
    })

    Swag.require(polls == 3)
}

