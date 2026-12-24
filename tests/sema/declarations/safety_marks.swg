#global private
#global #[Swag.StrictSafety]

struct Cursor
{
    #[Swag.View]
    text: string
    #[Swag.Up]
    parent: maybe *Cursor
}

#[Swag.Trusted("Only numbers go through it")]
func first(cursor: Cursor)->u8
{
    #[Swag.Trusted("The caller gives a text that is not empty")]
    {
        return cursor.text[0]
    }
}

#test
{
    Swag.require(first({text: "abc"}) == 'a'_u8)
}
