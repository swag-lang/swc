#global #[Swag.StrictSafety]
#global public
using Core

// `result from window.surface.app` names what a view of another object shows.

struct App
{
    names: Array!{String}
}

struct Surface
{
    #[Swag.View]
    app: *App
    #[Swag.View]
    other: *App
}

struct Window
{
    #[Swag.View]
    surface: *Surface
    #[Swag.View]
    spare: *Surface
}

impl Window
{
    mtd app()->*App
        where result from .surface.app => .surface.app

    mtd otherField()->*App
        where result from .surface.app
    {
        return .surface.other     // swc-expected-error {{strict_err_wrong_result}}
    }

    mtd otherSurface()->*App
        where result from .surface.app
    {
        return .spare.app     // swc-expected-error {{strict_err_wrong_result}}
    }

    // Only one of the two surfaces is the one that the clause names.
    mtd oneOfTwo(isSpare: bool)->*App
        where result from .surface.app
    {
        let surface = isSpare ? .spare : .surface
        return surface.app     // swc-expected-error {{strict_err_wrong_result}}
    }

    mtd clearNames()
        where ends any App.names
    {
        .app().names.clear()
    }

    mtd reads()->u64
        where ends any App.names
    {
        let name = .app().names[0].toString()
        .clearNames()
        return name.count     // swc-expected-error {{strict_err_ended_view}}
    }
}
