#global internal
#global namespace Viewers.Picture

using Core, Gui

// Visible strings of the image viewer.
//
// Units keep their symbol in every language — `px`, `%` and the `×` between two dimensions are
// read the same way everywhere — so only the words around them are translated.
struct Texts
{
    ui_TipPrevious:            string = "Previous Image"     // Tooltip of the previous-file button.
    ui_TipNext:                string = "Next Image"         // Tooltip of the next-file button.
    ui_TipFit:                 string = "Fit Image"          // Zoom-menu entry fitting the picture to the window.
    ui_PanLeft:                string = "Pan Image Left"     // Move the displayed picture towards that edge.
    ui_PanRight:               string = "Pan Image Right"
    ui_PanUp:                  string = "Pan Image Up"
    ui_PanDown:                string = "Pan Image Down"
    ui_ZoomMenu:               string = "Zoom…"                 // Tooltip of the zoom value menu.
    ui_TipTransform:           string = "Image Orientation"     // Tooltip of the orientation menu button.
    ui_TipPlay:                string = "Play or Pause"         // Tooltip of the animation transport button.
    ui_ItemSelector:           string = "Choose an image in this set"     // Tooltip of the independent image-set selector.
    ui_Frame:                  string = "Frame"
    ui_Image:                  string = "Image"
    ui_RotateClockwise:        string = "Rotate Clockwise"             // Clockwise menu action.
    ui_RotateCounterClockwise: string = "Rotate Counter-Clockwise"     // Counter-clockwise menu action.
    ui_MirrorHorizontal:       string = "Mirror Horizontally"          // Horizontal reflection menu action.
    ui_MirrorVertical:         string = "Mirror Vertically"            // Vertical reflection menu action.
    ui_ResetTransform:         string = "Reset Orientation"            // Restores source orientation.
    ui_CopyImage:              string = "Copy Image"                   // Puts the picture on the clipboard.
    ui_CopyColor:              string = "Copy Color % at %"            // Puts the color of the pixel last under the pointer on the clipboard; its code, then where it is.
    word_Mirrored:             string = "mirrored"                     // Status of reflected image content.
    word_Frame:                string = "frame"                        // One animation frame.
    word_Frames:               string = "frames"                       // Several animation frames.

    // Summaries the host shows beside the file size. `%` takes the pixel size, then the frame
    // count with its noun, or the number of bits one pixel is stored on. A vector document
    // states the extent of its view box instead, which is a coordinate space, not pixels.
    ui_DetailsMovie:  string = "% × % px · %"
    ui_DetailsStill:  string = "% × % px · % bit"
    ui_DetailsVector: string = "% × % · vector"

    // Reading of the point under the pointer, after the summary: its pixel, counted from the
    // top-left corner of the picture as stored, then its color and its opacity.
    ui_ProbePixel:    string = "x %, y %"
    ui_ProbeLeft:     string = "Move Probe Left"
    ui_ProbeRight:    string = "Move Probe Right"
    ui_ProbeUp:       string = "Move Probe Up"
    ui_ProbeDown:     string = "Move Probe Down"
    ui_MoveProbe:     string = "Move Probe"
    ui_CopyProbe:     string = "Copy Pixel Reading"
    ui_ItemLevel:     string = "level %"                          // Mipmap level of the texture item in view.
    ui_ItemLayer:     string = "layer %"                          // Array layer of the texture item in view.
    ui_ItemFace:      string = "face %"                           // Cube face of the texture item in view.
    ui_ItemPage:      string = "page"                             // Independent image page.
    ui_ItemVariant:   string = "variant"                          // Alternative image variant, such as an icon size.
    ui_ItemMask:      string = "mask of layer %"                  // Grayscale mask of the document layer with this number.
    ui_ItemInk:       string = "spot ink"                         // Extra channel of a document that prints one more ink.
    ui_ItemSelection: string = "saved selection"                  // Extra channel of a document that stores a selection.
    ui_ItemOrigin:    string = "at %, %"                          // Position of a layer in its document; its left, then its top.
    ui_ItemHidden:    string = "hidden"                           // The document hides this layer.
    ui_ItemClipped:   string = "clipped"                          // The layer shows only over the one below it.
    ui_ItemEffects:   string = "effects not shown"                // The document gives this layer effects that the picture in view leaves out.
    ui_ItemDisabled:  string = "disabled"                         // The document does not apply this mask.
    ui_ItemInverted:  string = "inverted"                         // The mask hides where it is white.
    ui_ItemAdjusted:  string = "density or feather not shown"     // The document fades or softens this mask.
    ui_FrameDelay:    string = "delay % ms"                       // How long the frame of a paused animation stays on screen.
    ui_ProbeAlpha:    string = "opacity %"                        // The share of opacity, its percent sign included.
    ui_Opaque:        string = "none, every pixel is opaque"      // Transparency reading of a picture whose alpha hides nothing.
    ui_Transparent:   string = "% transparent"                    // Share of pixels the alpha hides wholly.
    ui_Translucent:   string = "% translucent"                    // Share of pixels the alpha lets show through.

    // Blend modes of document layers, by the names that image editors use.
    ui_BlendPassThrough:  string = "Pass Through"
    ui_BlendDissolve:     string = "Dissolve"
    ui_BlendDarken:       string = "Darken"
    ui_BlendMultiply:     string = "Multiply"
    ui_BlendColorBurn:    string = "Color Burn"
    ui_BlendLinearBurn:   string = "Linear Burn"
    ui_BlendDarkerColor:  string = "Darker Color"
    ui_BlendLighten:      string = "Lighten"
    ui_BlendScreen:       string = "Screen"
    ui_BlendColorDodge:   string = "Color Dodge"
    ui_BlendLinearDodge:  string = "Linear Dodge"
    ui_BlendLighterColor: string = "Lighter Color"
    ui_BlendOverlay:      string = "Overlay"
    ui_BlendSoftLight:    string = "Soft Light"
    ui_BlendHardLight:    string = "Hard Light"
    ui_BlendVividLight:   string = "Vivid Light"
    ui_BlendLinearLight:  string = "Linear Light"
    ui_BlendPinLight:     string = "Pin Light"
    ui_BlendHardMix:      string = "Hard Mix"
    ui_BlendDifference:   string = "Difference"
    ui_BlendExclusion:    string = "Exclusion"
    ui_BlendSubtract:     string = "Subtract"
    ui_BlendDivide:       string = "Divide"
    ui_BlendHue:          string = "Hue"
    ui_BlendSaturation:   string = "Saturation"
    ui_BlendColor:        string = "Color"
    ui_BlendLuminosity:   string = "Luminosity"
    ui_BlendUnknown:      string = "unknown blending"

    // Inspection of the decoded pixels: scaling, histogram, channels and clipping.
    ui_FitWidth:           string = "Fit Width"
    ui_FitHeight:          string = "Fit Height"
    ui_ZoomTo:             string = "Zoom to a Percentage…"         // Command and prompt asking for any zoom level.
    ui_ZoomToValue:        string = "Zoom to %"                     // Lens row for a typed percentage, its sign included.
    ui_ZoomRange:          string = "A percentage from % to %."     // Help of the zoom prompt; the smallest and largest levels.
    ui_SmoothScaling:      string = "Smooth Scaling"                // Whether an enlarged picture blends its pixels.
    ui_PixelGrid:          string = "Pixel Grid"                    // Lines between the pixels of an enlarged picture.
    ui_GridThreshold:      string = "Pixel Grid From"               // Smallest zoom showing the pixel grid.
    ui_Histogram:          string = "Histogram"
    ui_CloseHistogram:     string = "Close Histogram"
    ui_InspectionOptions:  string = "Inspection Options"       // Sheet of the counted pixels and the clipping thresholds.
    ui_HistogramCounting:  string = "Reading the pixels…"      // Shown until the first count ends.
    ui_HistogramScope:     string = "% · % × % px · % bit"     // The pixels counted, their extent, then the depth of a channel.
    ui_HistogramLevel:     string = "level % · % px"           // Value under the pointer, then the pixels holding it.
    ui_ScopeTitle:         string = "Counted Pixels"
    ui_ScopeImage:         string = "Whole Image"
    ui_ScopeVisible:       string = "Visible Area"
    ui_ShowClipping:       string = "Show Clipping"     // Marks the pixels at the ends of the scale over the picture.
    ui_Clipped:            string = "shadows % · highlights %"     // Shares of the pixels clipped to black and to white.
    ui_ShadowThreshold:    string = "Shadow Threshold"
    ui_HighlightThreshold: string = "Highlight Threshold"
    ui_ShowChannel:        string = "Show Channel"        // Lens row, before the channel it isolates.
    ui_ChannelColor:       string = "Color"               // The picture as decoded.
    ui_ChannelOpaque:      string = "No Transparency"     // The colors with the alpha ignored.
    ui_ChannelRed:         string = "Red"
    ui_ChannelGreen:       string = "Green"
    ui_ChannelBlue:        string = "Blue"
    ui_ChannelAlpha:       string = "Alpha"
    ui_ChannelLuminance:   string = "Luminance"
    ui_ColumnChannel:      string = "Channel"
    ui_ColumnMinimum:      string = "Min"
    ui_ColumnMean:         string = "Mean"
    ui_ColumnMaximum:      string = "Max"
    cmd_ReadHistogram:     string = "Read Histogram"     // Typed command returning the statistics to a caller.
}

private const FrenchStringsName = "lang/fr/scope.image.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.image.tweak")

private var g_Texts: Gui.TextTable!{Texts}

// Returns the visible strings of the image viewer in the active language.
func texts()->*const Texts => g_Texts.values()

// Returns `count` followed by the noun in the form that count calls for.
func frameCountText(count: s32)->String => Format.toString("% %", count, count == 1 ? texts().word_Frame : texts().word_Frames)

// Registers this viewer's string table with the application.
//
// The embedded translation is published before the table is registered, so the viewer follows
// the language of the application around it. Calling this again is a no-op.
func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.image")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
