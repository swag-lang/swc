#global private

func semaTest001()
{
    for
    {
        var x = 0
        discard x
    }
}

func semaTest002()
{
    for
    {
        for
        {
            var x = 0
            discard x
        }
    }
}
