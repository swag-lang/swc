#global #[Swag.StrictSafety]
#global private
using Core

// A function that receives an object does not read all the views in it, and gives it to another one after something ended. The function that put the
// view there knows it, or the type of the object does, and answers for it at the call.

struct View
{
    luma: [..] const u8 = []
    rows: u64
}

struct Picture
{
    pixels: Array!{u8}
}

struct Both
{
    pic: Picture
    #[Swag.View]
    view: View
}

struct Outer
{
    both: Both
}

func fill(both: *Both)
    where both.view keeps both.pic.pixels
{
    both.view = {both.pic.pixels.toSlice(), 1}
}

func reads(view: *const View)->u8 => view.luma.count ? view.luma[0] : 0

// Right: each call proves that the view shows nothing of the picture.
func growsThenReads(view: *const View, target: *Picture)->u8
    where ends target
{
    target.pixels.resize(100)
    return reads(view)
}

func growsThenCalls(view: *const View, target: *Picture)->u8
    where ends target
{
    target.pixels.resize(100)
    let run = func|view|()->u8 => reads(view)
    return run()
}

// Wrong: the type can have a view of its own picture, and this function reads none of its fields.
func givesParts(both: *Both)->u8
    where ends both.pic
{
    return growsThenReads(ref both.view, ref both.pic)     // swc-expected-error {{strict_err_ended_view}}
}

func givesFarParts(outer: *Outer)->u8
    where ends outer.both.pic
{
    return growsThenCalls(ref outer.both.view, ref outer.both.pic)     // swc-expected-error {{strict_err_ended_view}}
}

// Right: two objects of the function.
func givesTwo()->u8
{
    var first, second: Picture
    first.pixels.resize(4)
    second.pixels.resize(4)
    let view = View{first.pixels.toSlice(), 1}
    return growsThenReads(ref view, ref second) + growsThenCalls(ref view, ref second)
}

// Wrong: the view shows the picture that the call ends.
func givesSame()->u8
{
    var first: Picture
    first.pixels.resize(4)
    let view = View{first.pixels.toSlice(), 1}
    return growsThenReads(ref view, ref first)     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: the same, with a clause that names every picture. The callers answer for the view.
func clearsThenReads(view: *const View, target: *Picture)->u8
    where ends any Picture.pixels
{
    target.pixels.clear()
    return reads(view)
}

func passesOn(both: *Both)->u8
    where ends any Picture.pixels
{
    return clearsThenReads(ref both.view, ref both.pic)
}

// Wrong: the view shows one of these pictures.
func clearsSame()->u8
{
    var first: Picture
    first.pixels.resize(4)
    let view = View{first.pixels.toSlice(), 1}
    return clearsThenReads(ref view, ref first)     // swc-expected-error {{strict_err_shared_argument}}
}

func clearsParam(target: *Picture)->u8
    where ends any Picture.pixels
{
    let view = View{target.pixels.toSlice(), 1}
    return clearsThenReads(ref view, target)     // swc-expected-error {{strict_err_shared_argument}}
}

func clearsFilled()->u8
{
    var both = Both{}
    both.pic.pixels.resize(4)
    fill(ref both)
    return passesOn(ref both)     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: the view shows a text.
func clearsOther()->u8
{
    var first: Picture
    let view = View{cast([..] const u8, "text"), 1}
    return clearsThenReads(ref view, ref first)
}
