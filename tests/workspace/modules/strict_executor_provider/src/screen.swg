#global #[Swag.StrictSafety]
#global public
using Core

// Executors that the consumer only knows by the texts and the words that name them: `Swag.BoundTo` for the first one, a clause for
// the second one.
#[Swag.Level("Screen")]
var g_Screen: Swag.Executor

#[Swag.Level("Sound")]
var g_Sound: Swag.Executor

#[Swag.BoundTo("g_Screen")]
var g_Frames: u32

func draw()
    where on g_Screen
{
    g_Frames += 1
}

func mix()
    where on g_Sound
{
}
