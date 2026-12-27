#global #[Swag.StrictSafety]
#global public
using Core

// A call that ends what a variable of the module owns does not receive a view of it. A view that such a variable has can show anything of the
// module: no caller answers for it, as it does for a parameter.

struct Shown
{
    text: string = ""
}

struct Label
{
    name: String
    size: u64
}

#[Swag.Level("Ui")]
var g_Window: Swag.Executor

#[Swag.BoundTo("g_Window")]
var g_Text: String

#[Swag.BoundTo("g_Window")]
var g_Shown: Shown = {}

#[Swag.BoundTo("g_Window")]
var g_Label: Label = {}

func firstOf(shown: *const Shown)->u8 => shown.text.count ? shown.text[0] : 0
func sizeOf(label: *const Label)->u64 => label.size + label.name.toString().count

func changes()
    where on g_Window
    where ends g_Text
{
    g_Text = String.from("other")
}

func changesThenReads(text: string)->u8
    where on g_Window
    where ends g_Text
{
    g_Text = String.from("other")
    return text.count ? text[0] : 0
}

func changesThenGives(shown: *const Shown)->u8
    where on g_Window
    where ends g_Text
{
    changes()
    return firstOf(shown)
}

// Right: these show nothing of the variable.
func givesOther()->u8
    where on g_Window
    where ends g_Text
{
    let text  = String.from("mine")
    let shown = Shown{text: text.toString()}
    return changesThenReads("a") + changesThenReads(text.toString()) + changesThenGives(ref shown)
}

// Wrong: a text of the variable.
func givesText()->u8
    where on g_Window
    where ends g_Text
{
    return changesThenReads(g_Text.toString())     // swc-expected-error {{strict_err_shared_argument}}
}

func givesShown()->u8
    where on g_Window
    where ends g_Text
{
    let shown = Shown{text: g_Text.toString()}
    return changesThenGives(ref shown)     // swc-expected-error {{strict_err_shared_argument}}
}

func shows()
    where on g_Window
    where g_Shown keeps g_Text
{
    g_Shown.text = g_Text.toString()
}

func givesKept()->u8
    where on g_Window
    where ends g_Text
{
    shows()
    return changesThenGives(ref g_Shown)     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: a view that a variable of the module has can show the text.
func givesVariable()->u8
    where on g_Window
    where ends g_Text
{
    changes()
    return firstOf(ref g_Shown)     // swc-expected-error {{strict_err_ended_view}}
}

func givesVariableOf(text: *String)->u8
    where on g_Window
    where ends text
{
    text.clear()
    deref text = String.from("other")
    return firstOf(ref g_Shown)     // swc-expected-error {{strict_err_ended_view}}
}

// Right: this variable has no view.
func givesLabel()->u64
    where on g_Window
    where ends g_Text
{
    changes()
    return sizeOf(ref g_Label)
}

// Right: the view is new.
func givesNew()->u8
    where on g_Window
    where ends g_Text
{
    changes()
    g_Shown.text = "new"
    return firstOf(ref g_Shown)
}
