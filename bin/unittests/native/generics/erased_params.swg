#global private

// 'T is Bound' is checked at each call, then erased: every call shares one instance where
// 'T' reads as its bound, so a callback is typed with the caller's struct without a cast.

struct ErasedWnd { id: s32 }
struct ErasedSlider { using wnd: ErasedWnd; progress: f32 }
struct ErasedCounter { using wnd: ErasedWnd; count: s32 }

alias ErasedUpdate = func||(*ErasedWnd, f32)

struct ErasedTrack
{
    target: maybe *ErasedWnd
    update: maybe ErasedUpdate
}

var g_ErasedTrack: ErasedTrack

func erasedAnimate!{T is ErasedWnd}(target: *T, update: func||(*T, f32))
{
    g_ErasedTrack.target = target
    g_ErasedTrack.update = cast(ErasedUpdate, update)
}

func erasedStep(value: f32)
{
    g_ErasedTrack.update!(unwrap g_ErasedTrack.target, value)
}

// The shared instance sees one 'T', whatever the caller passed.
func erasedName!{T is ErasedWnd}(_: *T)->string => #typeof(T).name orelse ""
func plainName!{T}(_: *T)->string => #typeof(T).name orelse ""

// An erased body can forward its 'T' to another erased function.
func erasedForward!{T is ErasedWnd}(target: *T, update: func||(*T, f32)) => erasedAnimate(target, update)

func erasedId!{T is ErasedWnd}(target: *T)->s32 => target.id

func erasedSetCount(counter: *ErasedCounter, value: f32)
{
    counter.count = cast(s32, value)
}

var g_ErasedSlider:  ErasedSlider
var g_ErasedCounter: ErasedCounter

#test
{
    erasedAnimate(ref g_ErasedSlider, func(slider, value) { slider.progress = value })
    erasedStep(0.5)
    Swag.require(g_ErasedSlider.progress == 0.5)

    erasedForward(ref g_ErasedCounter, func(counter, value) { counter.count = cast(s32, value) })
    erasedStep(3)
    Swag.require(g_ErasedCounter.count == 3)

    erasedAnimate(ref g_ErasedCounter, ref erasedSetCount)
    erasedStep(7)
    Swag.require(g_ErasedCounter.count == 7)
}

#test
{
    var slider:  ErasedSlider
    var counter: ErasedCounter
    Swag.require(erasedName(ref slider) == "T")
    Swag.require(erasedName(ref counter) == "T")
    Swag.require(plainName(ref slider) == "ErasedSlider")
    Swag.require(plainName(ref counter) == "ErasedCounter")
}

#test
{
    var slider: ErasedSlider
    slider.id = 9
    Swag.require(erasedId(ref slider) == 9)
    Swag.require(erasedId!{ErasedSlider}(ref slider) == 9)
    Swag.require(erasedId(ref slider.wnd) == 9)
}

// A callback written for the bound accepts every 'T' that starts with it.
func erasedResetWnd(wnd: *ErasedWnd, _: f32)
{
    wnd.id = 0
}

// A parameter that does not mention 'T' types a literal as a plain function's would.
struct ErasedOptions { scale: f32 = 1 }

func erasedScaled!{T is ErasedWnd}(target: *T, options: ErasedOptions)->f32 => options.scale * cast(f32, target.id)

#test
{
    g_ErasedCounter.id = 5
    erasedAnimate(ref g_ErasedCounter, ref erasedResetWnd)
    erasedStep(1)
    Swag.require(g_ErasedCounter.id == 0)

    var slider: ErasedSlider
    slider.id = 3
    Swag.require(erasedScaled(ref slider, {scale: 2}) == 6)
}
