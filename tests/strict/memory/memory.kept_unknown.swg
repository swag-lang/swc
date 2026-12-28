#global #[Swag.StrictSafety]
#global public
using Core

// What a kept closure or a kept interface shows is not known. A clause that ends the content of a field can end it: an object that
// the field owned, or an element of its list that a caller gave.

struct Thing
{
    name:  String
    value: u32
}

struct Panel
{
    things: Array!{Own!{Thing}}
    plain:  Array!{Thing}
    one:    Own!{Thing}
}

interface IText
{
    mtd const size()->u64,
}

struct Button
{
    #[Swag.View]
    onClick: maybe func||()

    #[Swag.View]
    shown: maybe IText
}

func clearThings(panel: *Panel)
    where ends any Panel.things
{
    panel.things.clear()
}

func clearPlain(panel: *Panel)
    where ends any Panel.plain
{
    panel.plain.clear()
}

func clearOne(panel: *Panel)
    where ends any Panel.one
{
    panel.one = Own!{Thing}{}
}

func ownedThings(panel: *Panel, button: *const Button)
    where ends any Panel.things
{
    clearThings(panel)
    button.onClick!()     // swc-expected-error {{strict_err_ended_view}}
}

func ownedThingsInterface(panel: *Panel, button: *const Button)
    where ends any Panel.things
{
    clearThings(panel)
    discard button.shown!.size()     // swc-expected-error {{strict_err_ended_view}}
}

func ownedOne(panel: *Panel, button: *const Button)
    where ends any Panel.one
{
    clearOne(panel)
    button.onClick!()     // swc-expected-error {{strict_err_ended_view}}
}

// This function does not see that a caller gives an element of a list.
func keeps(button: *Button, first: *Thing)
    where button keeps first
{
    button.onClick = func|first|() { discard first.value; }     // swc-expected-error {{strict_err_stored_capture}}
}

func makes(first: *Thing)->Button
    where result from first
{
    return Button{func|first|() { discard first.value; }, null}     // swc-expected-error {{strict_err_stored_capture}}
}

func clearsThenClicks(panel: *Panel, button: *const Button)
    where ends any Panel.plain
{
    clearPlain(panel)
    button.onClick!()     // swc-expected-error {{strict_err_ended_view}}
}

func callerKeeps(panel: *Panel, button: *Button)
    where button keeps panel
    where ends any Panel.plain
{
    keeps(button, ref panel.plain[0])
    clearsThenClicks(panel, button)     // swc-expected-error {{strict_err_shared_argument}}
}

func callerMakes(panel: *Panel)
    where ends any Panel.plain
{
    let button = makes(ref panel.plain[0])
    clearsThenClicks(panel, ref button)     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: the closure runs before the event.
func clicksThenClears(panel: *Panel, button: *const Button)
    where ends any Panel.plain
{
    button.onClick!()
    clearPlain(panel)
}
