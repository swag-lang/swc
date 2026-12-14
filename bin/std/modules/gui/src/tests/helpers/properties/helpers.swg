#global if #command == Swag.CompilerCommand.Test
#global internal

using Swag, Core

func findFieldItem(prop: *Properties, name: string)->maybe *PropertiesItem
{
    for it in prop.items
    {
        let item = unwrap it
        if item.typeValue.name == name
        {
            return item
        }
    }

    return null
}

// --- Custom editor registry -------------------------------------------------

struct PropHeadlessAngle
{
    deg: s32 = 45
}

var g_PropAngleEditorCalls: s32

enum PropGoldenChoice
{
    Automatic
    Manual
    Disabled
}

#[Swag.EnumFlags]
enum PropGoldenGuides
{
    #[Description("Show the center lines.")]
    Centers

    #[Description("Show the outer bounds.")]
    Bounds
}

struct PropGoldenData
{
    #[Category("Appearance"), Name("Visible"), Description("Shows the element in the composed scene.")]
    visible: bool = true

    #[Category("Appearance"), Name("Show guides"),
        Description("Show alignment guides for the selected element while it is moved or resized in the composed scene.")]
    showGuides: bool = true

    #[Category("Appearance"), Name("Opacity"), SliderMinMax(0, 1)]
    opacity: f32 = 0.75

    #[Category("Appearance"), Name("Tint")]
    tint: Pixel.Color = 0xFF38BDF8

    #[Category("Layout"), Name("Offset")]
    offset: Math.Point = {12, 8}

    #[Category("Layout"), Name("Mode"), Properties.ReadOnly]
    mode = PropGoldenChoice.Automatic

    #[Category("Layout"), Name("Guide markers")]
    guides: PropGoldenGuides = .Centers

    #[Category("Text"), Name("Caption"), HelpBox("Changes apply to the next shapes drawn too.")]
    caption: String
}

// The built-in editor families that share the compact value cell.
struct PropCondensedEditorData
{
    checked = true
    rate    = PropGoldenChoice.Manual
    count   = 42
    title: String

    #[MultiLine]
    notes: String

    #[SliderMinMax(1, 100)]
    level: s32 = 25

    #[BoolCombo("Off", "On")]
    choice = true

    #[FontName]
    family: String

    style = Pixel.FontFamilyStyle.Regular
    tint:   Pixel.Color      = 0xFF38BDF8
    offset: Math.Point       = {12, 8}
    guides: PropGoldenGuides = .Centers
    values: Array!{s32}
}

impl Gui.IPropertyNotify for PropGoldenData
{
    mtd impl validateItem(_: *Gui.Properties, item: *Gui.PropertiesItem)->Gui.PropValidationResult
    {
        if item.typeValue.crc == Reflection.fieldCrc(PropGoldenData, #nameof(PropGoldenData.caption)) and .caption.length > 40
        {
            return {.Warning, "Over 40 characters: the caption will be cut."}
        }

        return {}
    }
}

// The settings of a drawn shape, in sections and subsections, for the property editor at its
// fullest: the section list, the search, and the presentation menu.
struct PropCtrlGoldenData
{
    #[Category("Appearance"), Name("Opacity"), SliderMinMax(0, 1)]
    opacity: f32 = 1

    #[Category("Appearance"), Name("Outline Opacity"), SliderMinMax(0, 1)]
    outlineOpacity: f32 = 1

    #[Category("Layout"), Name("Width")]
    width: f32 = 320

    #[Category("Layout"), Name("Height")]
    height: f32 = 200

    #[Category("Text"), Name("Font Size")]
    fontSize: f32 = 14

    #[Category("Advanced/Rendering"), Name("Optimize Gradients")]
    optimizeGradients = true

    #[Category("Advanced/Export"), Name("Scale")]
    scale: f32 = 2
}

// --- Groups ------------------------------------------------------------------
//
// Nested structures five levels deep: groups with and without an `enabled` switch, a switch
// that is off, and changes hidden in folded groups.

enum PropGroupResolution
{
    Full
    Half
    Quarter
}

struct PropGroupSample
{
    radius:  f32 = 1.5
    samples: s32 = 8
}

struct PropGroupFalloff
{
    enabled:  bool = true
    strength: f32  = 0.5
    sample:   PropGroupSample
}

struct PropGroupDetail
{
    scale:   f32 = 1
    falloff: PropGroupFalloff
}

struct PropGroupTemporal
{
    jitter:    bool
    blend:     f32 = 0.05
    clipGamma: f32 = 1.25
}

struct PropGroupShading
{
    enabled:  bool = true
    temporal: PropGroupTemporal
    detail:   PropGroupDetail
}

struct PropGroupReflections
{
    #[Properties.Description("Applies when a scene is next loaded.")]
    enabled:      bool
    resolution:   PropGroupResolution = .Half
    maxRoughness: f32 = 1
}

struct PropGroupFog
{
    enabled: bool = true
    density: f32  = 0.02
    height:  f32  = 10
}

struct PropGroupData
{
    #[Properties.Category("Lighting")]
    exposure: f32 = 0
    #[Properties.Category("Lighting")]
    screenSpace: PropGroupShading
    #[Properties.Category("Lighting")]
    tracedReflections: PropGroupReflections
    #[Properties.Category("Lighting")]
    volumetricFog: PropGroupFog
}
