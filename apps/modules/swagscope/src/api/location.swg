#global #[Swag.StrictSafety]
#global public
#global namespace Viewer

using Core, Gui

// Owns the presentation and optional operations of one location viewer.
struct LocationView
{
    #[Swag.View]
    view:          maybe *Wnd              // Content window, parented to the factory's parent.
    retire:        maybe Retire            // Releases pending work before the host destroys the view.
    lensSource:    maybe LensSource        // Actions available while the view is visible.
    commandSource: maybe CommandSource     // Operations exposed to the command catalog.
    refresh:       maybe func||()          // Refreshes the same locations on request.
}

// Creates a view for non-empty, absolute directory paths, which can include volume roots.
// The view copies any paths it needs after creation, and validates and reads them asynchronously.
alias LocationCreate = func(*Wnd, [..] const String)->LocationView

// Describes a viewer of filesystem locations.
struct LocationPlugin
{
    key:             String                 // Stable lowercase ASCII key with optional digits after the first letter.
    late name:       PluginName             // Viewer name in the current language.
    late openName:   PluginName             // Title of the action for a known location.
    late chooseName: PluginName             // Title of the action that asks for locations.
    attach:          maybe PluginAttach     // Optional application initialization.
    icon:            ThemeIcons             // Glyph used for discovery and commands.
    late create:     LocationCreate         // Factory for one independent view.
}
