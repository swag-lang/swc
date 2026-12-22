#pragma once

SWC_BEGIN_NAMESPACE();

// A named style is the baseline every other option is layered on. It answers
// "what does the formatter do when nothing is configured", which is what makes
// a formatter a community norm rather than a toolbox.
enum class FormatNamedStyle : uint8_t
{
    Preserve, // Normalize nothing: every option keeps the source as written
    Swag,     // The canonical Swag style, and the default
};

SWC_END_NAMESPACE();
