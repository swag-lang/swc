#global #[Swag.StrictSafety]
#global private
using Core, StrictExecutorProvider

// A strict module calls what runs on the executors of a module that it imports, from functions that run there too.

func redraw()
    where on g_Screen
{
    draw()
}

func remix()
    where on g_Sound
{
    mix()
}

#test
{
}
