# Silence — the Swag GUI charter

This folder is the design contract of the GUI toolkit's controls, widgets, dialogs and two
themes, and of the three standard applications (Swag Scope, Swag Capture, Swag Vault). The
examples under `examples/` are teaching programs, not Silence applications.
Examples built on the GUI toolkit use its Swag-rendered caption, title and border. The direct
Pixel examples own their native windows and present through Gpu. Their migration to Swag-drawn
chrome is part of [`design.silence.md`](../../../backlog/design.silence.md).
Examples with multiple pages or palettes keep their navigation and theme selector visible. GUI
examples use Encre and Papier through the toolkit and may show menus, toolbars and other controls
that the toolkit provides. Standalone scripts keep their title and border and follow this same
teaching-program scope; they require neither an application strip nor lens-only commands. The
pictures in [imgs/](imgs/)
are the validated target for the toolkit and standard applications; the text below states the
rules they follow. Where a picture and a rule disagree, the rule wins.

[design.silence.md](../../../backlog/design.silence.md) lists what is still to migrate.

![The two themes](imgs/silence.themes.png)

## The seven laws

1. **The work comes first.** Keep the document, image or list dominant. Repeated task controls
   belong beside it: navigation in a folder, transport in a player, tools and output in an
   editor. Remove decorative bands and duplicate readouts, not the means of doing the work.
2. **Details are asked for.** Metadata, advanced settings and secondary readings appear on
   request. Current mode, selection, progress, failures and the next essential action remain
   understandable without knowing a shortcut or discovering a hover target.
3. **A visible fact can open its operation.** When a displayed value describes an object with a
   natural operation, let that value open the relevant actions for the object. A capture's
   dimensions can open resize commands; its zoom can open zoom and fit commands. Keep the value
   as a quiet menu anchor and reuse the existing commands. Do not make labels clickable when no
   clear operation follows from them.
4. **One command catalog, two ways in.** `Ctrl Space` opens the complete lens: search, go to,
   open, switch view, run any command. An application may also expose a permanent menu glyph
   beside its mark. It opens a classic popup built from the lens's registered commands, grouped
   by family and, where useful, one further submenu. The menu chooses discoverable actions;
   contextual and fine-grained commands may stay in the lens alone. Frequent actions also have
   direct controls, so neither a command name nor a shortcut is needed for the basic task.
5. **One accent at a time.** Voltage acts, Arc chooses. Two yellow things on one screen is one too
   many.
6. **Air is a material.** Measured columns, reading margins, chrome never flush with an edge,
   nothing boxed that space can separate. The work itself may run from one edge of its pane to the
   other: a picture, a page, a table, a code file or the bytes of a file.
7. **The default theme carries the hand.** The toolkit ships two themes, Encre (dark) and Papier
   (light), both recognisable as Swag. An application that wants another look adds its own theme
   on top; the toolkit keeps two to maintain.

## Themes

The toolkit has exactly two palettes. There is no neutral palette and no "Swag dark" variant:
Encre is the dark theme and Papier the light one. The appearance choice offers Dark, Light and
System (follow the operating system). Theme sheets remain the way an application or a user
writes a third theme.

| Token | Encre | Papier | Use |
| --- | --- | --- | --- |
| Ground | `#17181C` | `#F5F4F0` | Window, document background |
| Surface | `#1F2026` | `#FFFFFF` | Floating surfaces: lens, sheet, inspector, dialog, menu, popover |
| Raised | `#2A2C33` | `#EBEAE5` | Hover ground, pressed, track of a slider or progress |
| Line | `#33353D` | `#E0DED7` | Hairline edges of fields, cards, separators |
| Text | `#ECEDF0` | `#1A1B1E` | Body text |
| Soft | `#A3A6B0` | `#55585F` | Secondary text, labels |
| Faint | `#737783` | `#72757C` | Captions, units, hints, line numbers in prose |
| Voltage | `#F7F900` | `#F7F900` | The signature (see roles) |
| Arc | `#38BDF8` | `#0A7FB5` | The second tone (see roles) |
| Arc link | `#7DD3FC` | `#0A6FA0` | Link text |
| Arc selection ground | `rgba(56,189,248,.16)` | `#DCEFFA` | Selected row, segment, menu hover; a selected thumbnail cell takes Arc at 8 % |
| Highlight | `rgba(247,249,0,.22)` | `#FBF68A` | Search occurrences, matched characters |
| Critical | `#FF6B6B` on `rgba(255,107,107,.12)` | `#C42B2B` on `#FBE9E9` | Errors |
| Caution | `#F2B544` on `rgba(242,181,68,.12)` | `#A36A00` on `#FBF1DC` | Warnings |
| Live | `#4ADE80` | `#15803D` | The dot of something running now: a mounted drive |
| Folder | `#C98E7C` | `#8F503F` | Folder glyphs in lists and mosaics. Also tints the folder silhouette in thumbnails. |

Comparisons use Removed (Critical ink) and Added (Live ink) in both palettes. Whole lines use a
12% tint and changed characters use a 30% tint. A minus or plus in the gutter carries the meaning
alongside the colour.

Information notices use Arc. Syntax colouring keeps the shared lexical palette of
`design-swag-identity`, deepened on Papier through `Color.ensureContrast`.

### Roles: Voltage acts, Arc chooses

**Voltage** marks what is being done or where the reader is acting:

- the primary action: on Encre a Voltage fill with ink text; on Papier an ink fill (`#1A1B1E`)
  with paper text — the same button, turned over;
- the keyboard focus ring: 2 px, Voltage on Encre, ink on Papier;
- the text caret: Voltage on Encre, ink on Papier;
- the current search occurrence: Voltage fill with ink text (on Papier, the highlight with an ink
  underline).

The tool in hand is chosen, not acting: its dock cell takes Arc, like any checked glyph — see
Dock.

**Arc** marks what is chosen, elsewhere, on or in progress: the selected row, thumbnail, segment
or tab underline; links; a checked checkbox, radio, switch; slider fill; progress bars;
selection handles on a canvas; the "value changed from default" dot; information notices.

Never put Voltage text on Papier, never wash a row with Voltage, never draw a Voltage rail or band.

### Pointing, focus and selection

These are separate states and each keeps its own signal:

- **Hover** is temporary. Raise the whole hit target under the pointer; do not highlight only its
  text or glyph. It leaves when the pointer leaves.
- **Keyboard focus** is where keys act. Tab, Shift+Tab and explicit keyboard navigation show
  its 2 px ring in Voltage on Encre and ink on Papier. A pointer press clears the ring.
  Opening a surface or restoring its keyboard recipient leaves the ring off. An update
  inside the same surface can carry an existing ring. Moving focus never silently changes
  which item is selected.
- **Selection** is the file or folder the reader chose. Keep it visibly marked after the pointer
  leaves and while the control is not focused. A row uses the Arc selection ground across its full
  bounds. A thumbnail is selected as one cell: its whole hit target, picture, name and facts
  together, takes Arc at 8 % as its ground, bounded by a 1.5 px Arc line inside the cell. The
  picture is neither covered nor enlarged, and nothing is painted under the caption alone. The
  selected glyph may take the selection's ink; unrelated text and facts stay neutral.

Selection is never conveyed by hover alone, by a thin mark that the content covers, or by a glyph
colour alone. Encre and Papier use the same distinction, and every selectable row and tile is
checked in both.

## Measures

| Part | Value |
| --- | --- |
| Window corner | 10 |
| Floating surfaces (lens, sheet, inspector, dialog, popover) corner | 12 |
| Menu and popup corner | 10 |
| Controls corner (button, field, combo) | 6 |
| Chip, swatch, keycap, segment corner | 4–5 |
| Button and field height | 32 (34 in dialogs, 28 in inspectors) |
| List row | 30–32; condensed property row 26 |
| Icon | 16 logical, outline, 1.4 stroke, round caps, in a dock too |
| Dialog status glyph | 24 logical |
| Dock cell | 30 |
| Icon cell in a row of icons | 28, glyph 16 |
| Gap between two neighboring icon actions | 2 (`action_Gap`, `wnd_CaptionActionGap`) |
| Spacing | 4 · 8 · 12 · 16 · 20 · 24 · 32 · 48 |
| Reading column | ~900 for code, ~640 for prose |

Shadows exist only under floating surfaces (`0 30px 80px` at 45–60 % on Encre, 12–16 % on
Papier, with a 1 px line ring). Nothing else casts a shadow.

## Type

Inter for every word, Roboto Mono for every measure (offsets, sizes, counts, durations, paths,
hex values, line numbers). Page titles (a folder name, "Vaults", "Library"): 34–56, weight 800,
tracking −0.03 em. Sheet titles 20–22/800. Dialog titles 17/650. Body 13–15. Section labels:
10.5, uppercase, +0.14 em, weight 600, faint. Large facts (a percentage, a count, a rating):
Inter 200–300 at 26–120.

The toolkit ships Inter in four upright weights, and each role takes one: `Light` (300) for a
large fact — Vault's percentage and capacity, or the sheet's figures;
`Regular` for body text; `SemiBold` (600) for a section label and for a name that leads a row, such
as a vault's; `Bold` for titles, which stand in for the 650–800 weights. Roboto Mono keeps its
regular and bold faces: a light or semibold measure is set regular or bold.

## Wording of commands

Command labels use title-style capitalization in the English reference strings: menu items,
lens entries, button and dialog action captions, tab titles, tooltips that name a command,
quick-style names. Every word takes a capital except articles, coordinating conjunctions and
prepositions of four letters or fewer, unless first or last: "Add Cursor to Line Ends",
"Save as Image…", "Show in Folder". Sentences — help, descriptions, messages, notices — keep
sentence case. Translations follow their language: French stays in sentence case ("Enregistrer
comme image…"). An ellipsis marks a command that asks for more before acting.

## References inside messages

Never add quotation marks around a file name, folder, command, value or other referenced item
in interface messages, titles, confirmations or help. This includes straight quotes, curly
quotes and French guillemets in every translation. Distinguish an inline reference with the
theme's soft text ink, keeping readable contrast; use a separate line for a long name when
needed. It remains ordinary text, without link colour, underline, badge or interaction feedback.
In plain text, write the name directly. Preserve punctuation that belongs to the actual name,
literal content or required syntax; never strip characters from user data.

## Shared rendering

Shared visual families use one rendering implementation in `gui`. Use a widget for an element
with its own interaction lifecycle, and content/options-based rendering helpers for repeated
cells in virtualized views. File tiles share image fitting, hover and selection outlines, names,
metadata and badges across applications; loading, caching and application actions remain with
their hosts. A rendering improvement must reach every consumer without copying paint code.

Golden tests choose one palette each, arbitrarily when authored and fixed across runs. Cover
Encre and Papier across different tests, never by repeating a composition or looping through
palettes in the same test. Color-role and contrast assertions can cover both palettes without
duplicating screenshots.

## Window chrome

![Reading in Encre](imgs/scope.read.png)

- No caption band, no menu bar, no accent rail, no caption glow, no status bar.
- The top 52 px is part of the content area and draggable wherever no control sits;
  double-click maximizes.
- The non-interactive application mark is 24 px, centred vertically in the top strip. It shows the glyph alone, in Voltage on Encre and Arc on Papier, distinct from the monochrome command glyphs. It has no tile or interaction feedback.
- The document's name is centred at the top, 12 px, faint. An application using the command menu
  places one quiet, icon-only menu button immediately after its mark on the left. Three horizontal
  strokes identify a list of commands, distinct from the application glyph. Its tooltip names
  "Commands" in the current language. It remains visible at every window width and opens an
  anchored popup; it does not require a second caption band. Applications without this menu may
  keep a named lens entrance in the existing strip.
- **One gap between icons.** Wherever icon actions stand in a row — the top strip, the line of
  readings at the foot of a document, a viewer's floating bar of commands — two neighboring cells
  are `action_Gap` (2) apart, never more and never less, and a row ends flush against the edge it
  belongs to. The Explorer's header line and the search bar follow it too. The line of readings
  keeps 28 cells with 16 glyphs, the same for every viewer, the zoom included: it parts from the cell before it by the same gap, and two rows that meet on the
  line are parted by it as well, not by the 16 that parts two groups of words. A viewer does not
  choose any of these: the host spaces the cells of every row it hosts each time the row is laid
  out (`Viewer.spaceIconRow`), and a test checks every viewer against the measure. A new row of
  icons is built from the shared factories (`Viewer.createReadingButton`,
  `Viewer.createActionButton`) and carries no margin of its own.
  In Scope, the application actions in the caption also use 28 px cells with 16 px glyphs,
  so their centres are 30 px apart, the same as the reading line's icon actions.
- The window buttons are faint glyphs at the top right, lighter than the application actions:
  a 12 px glyph, where an action carries a 16 px glyph in Soft. A 1 px rule in
  Line, 16 px tall, stands in the middle of a 24 px gap between the last action and the window
  buttons. Under the pointer a window button reaches full contrast on the raised ground; close
  takes the critical ink on its tint, and only then.
- Every standard application places the shared Appearance button immediately before the window
  controls, unless its strip carries one window menu there; that menu then names the appearance.
  Both open the anchored option sheet for Theme and Language. Option sheets apply
  settings as they are chosen and keep the current page open for further changes. An outside
  press dismisses the sheet. The same appearance choices are available from the lens and the
  command menu.
- Scope's Outline and Contents actions stand on the bottom line of the pane they act on, framed
  while open. The outline opens in a left lane; viewer analysis panels remain in the right lane.
  The title strip holds no action of a document: beside the window controls it holds two buttons
  only: the layouts, which also add a pane, then the window menu
  (**Recent Files**, **Full Screen**, **Appearance**). View As and Information belong to the pane
  they act on; their commands, lens entries and shortcuts stay. An active mode uses an Arc fill
  and outline, including an open outline and a viewer choice that differs from the default.
  Privacy and File Store marks stand on the bottom line of each pane they apply to.
- A tab named after the folder it browses shows that folder's glyph, whatever its layout; other
  grids show their layout.
- Scope's active scene tab uses the selected button's tinted ground and faint outline.
  Tab labels stay in Soft ink and file icons keep their file-kind hue across states. The cell
  with keyboard focus keeps its quiet label and uses only an outline.
- Scope offers Match Document as its default appearance. An authored opaque document canvas
  selects the corresponding light or dark palette. PDF and workbook grids follow their paper.
  A Markdown reading preset can supply the document's appearance. A document without an
  appearance preference follows the desktop. Dark, Light and System set the window palette.
- The window shadow is restrained: 35 % on Encre and 24 % on Papier. It separates the surface
  from its surroundings without competing with the work. Floating panels and sheets use the
  stronger shadow described in [Measures](#measures).
- A document shows its position with a 1 px thread on the right edge and a short mark. Scrollable
  controls reserve a narrow gutter outside their content for a 4 px thumb in an 8 px cell.
  The thumb gains contrast on hover and during a drag. Its 16 px target stays clear of window
  resize edges.
  A parent of scrollable content leaves a full scrollbar gutter in its trailing and bottom
  padding. When a bar appears, the child grows into that padding on the trailing axis; its
  leading edge and the available content size stay unchanged.
- No page carries a permanent reminder of keys at its foot: the lens (`Ctrl Space`) and the
  application menu glyph are the discoverable entries. Only what is empty may invite, in words,
  as the home of a vault or of Swag Scope does.
- `Ctrl+Space` opens the lens from any focused control. The window handles it before the focused
  viewer or field, even when that control also uses `Space`.
- **A keyboard shortcut is always drawn as keys.** Each key stands in its own small cap, an even
  hairline ring on the chip corner, the keys of a chord side by side. The shape is a tile of the
  theme atlas, `keycap_Border`. One drawing does it everywhere: `Gui.paintKeyCaps`, which menus,
  option sheets, the lens, tooltips, hints, dialogs, shortcut lists and anything an application
  paints itself all call. A shortcut is never plain text: not in parentheses after a name, not in faint mono, not spelled inside a sentence.
- Code passes a shortcut as the text `Input.formatKeyShortcut` writes, its keys separated by spaces
  (`Ctrl Shift S`), through the field made for it: `shortcut` in a menu, an option sheet, a lens row or
  a command state, `Wnd.setToolTip` and `Wnd.addToolTipHint` for a tooltip, `HintLine` and `HintLabel`
  for keys with what they do. The drawing translates the names and turns arrow names into arrows.
- What a key does is a few lowercase words after it ("compile", "views, stages, examples").
- Only text that cannot hold a drawing names a key in words: an accessibility name, a log, a
  system message, the content of an opened document.

## Motion

Motion says where a thing came from and that the interface heard the hand. It is never there to
be noticed: if a viewer remembers an animation, it was too much.

- **Short.** 120 ms for state feedback (hover, press, a switch), 180 ms for a surface arriving,
  220 ms for a change of layout. Leaving takes two thirds of arriving. Only progress lasts longer.
- **Decelerate in, plain out.** Arrivals ease out: they start at speed and settle. Departures fade.
  No overshoot, bounce, spring, wobble, blur trail, or scale above one.
- **Opacity carries the change; travel only says where from.** At most 8 px of travel for a
  floating surface, 16 px for a page. The lens fades in with its backdrop blur, a dialog with
  its dim; neither travels, keeping the work stationary. The sheet and the inspector arrive 8 px from the
  edge they stand against; the mini-bar and a menu leave their anchor by 4 px, the mini-bar
  rising when it stands above its selection. A notice opens its own height, then its words
  fade in; dismissed, its words fade out first, then its height closes, so the content under it
  rises instead of jumping.
- **A state eases, a mark grows.** A check box fills and its mark grows into it; a radio dot grows
  from the centre of its ring as it fades from the option left; a disclosure chevron turns its
  quarter turn. Each takes the 120 ms of state feedback.
- **The hand causes it.** Nothing moves unprompted except progress and activity. No pulse, no idle
  loop, no animated glyph, no attention-seeking entrance.
- **Input never waits.** Focus, hit testing and the keyboard reach the final state at once; an
  animation running when the next change arrives retargets from what is on screen. Typing, the
  caret, the selection in a list, the focus ring and an error appear instantly.
- **Scroll bars rest.** Only the bar under the pointer gains contrast. It stays clear during a
  thumb drag and fades back to 30% when the pointer leaves. The track remains translucent.
- **Reduced motion is honoured.** When the system asks for reduced motion, decorative motion
  completes immediately; progress keeps moving.

| Moment | Duration | Curve | Travel |
| --- | --- | --- | --- |
| Hover, press, check, switch knob | 120 ms | ease out | knob slides its track |
| Check mark, radio dot, disclosure chevron | 120 ms | ease out | mark grows, chevron turns |
| Tab underline to the chosen tab | 180 ms | ease out | the underline slides |
| Lens with its blur, dialog with its dim | 180 ms | ease out | none |
| Sheet, inspector arriving | 180 ms | ease out | 8 px from their edge |
| Mini-bar, menu arriving | 180 ms | ease out | 4 px away from the anchor |
| Any floating surface leaving | 120 ms | linear fade | none |
| Page change | 180 ms | ease out | 16 px |
| Drop place moving inside a pane | 180 ms | ease out | from the edge or the place it leaves |
| Panel or notice changing the layout | 220 ms | ease in-out | its own size |
| Notice dismissed | 120 ms fade, then 220 ms close | linear, then ease in-out | its own size |
| Scroll bar hover entering or leaving | 120 ms | ease out | none |

## Shared components

### Drop target

`FileDropHighlight` shows every drop, in every application. A 14% Arc wash with a hairline covers the
place that takes the file, and one chip names the result when the content does not already invite the
drop. The content stays readable. The wash fades in and out, glides inside one area and fades between
two. An application that needs more, such as the edges of the Scope panes, embeds the control and adds
only its own marks.

### Lens

![The lens on Papier](imgs/scope.lens.paper.png)

Opened by `Ctrl Space`. 600–640 wide, near the top third, surface colour, corner 12, floating
shadow. The document behind stays recognizable through a frosted-glass material: a Gaussian blur
with a 3.5 px logical standard deviation, unchanged saturation, and a neutral veil using the
theme's shadow ink at 14%. Its position stays stable in both themes; the lens and its text stay
sharp. An input of 64 px with 22 px
light text; results grouped under section labels (In this file, Symbol, Open, View as, commands
by family); rows of 38–40 px with a leading glyph or number, matched characters highlighted,
the chosen row on the Arc selection ground. Selecting a row never shifts its shortcut or detail.
Enter is taught once in the footer, not repeated beside the selection. The footer lists the keys
(`↑` `↓` choose, `↵` go) and clickable source links (`:` line, `/` files, `>` actions) for sources
the application actually supports. Clicking a source preserves the query and narrows its scope;
clicking Actions with an empty input browses all commands. `Esc` clears a query, then closes.

The lens is the application's command palette as much as its search, and it starts from where
the reader is:

- Before anything is typed it is a direct action list. Keep a compact, stable set of basic
  actions first, followed by selection or viewer actions and then recent commands. Capture
  keeps capture, open, library, export and copy available while an annotation is selected.
  Scope changes its basic group when the task changes between reading and exploring, not when
  a different file or row is selected. Basic actions must fit the first viewport at the minimum
  supported window size. A disabled action keeps its position and explains its prerequisite.
- Typing expresses intent. A strong title match must not sit below weak content matches merely
  because one provider registered first. The ranking contract below governs this order; explicit
  source selection remains available when the reader knows which kind of result they want.
- An action that cannot run now stays listed, in the disabled ink and with its matches faded,
  so the reader learns it exists; it cannot be chosen.
- Every action shows its shortcut as key caps at the end of its row, so the lens also teaches
  the keys it stands in for. An action rendered by a provider keeps its glyph and shortcut too;
  alternate title painting changes only how the searchable title is drawn.
- Exclusive choices sit together in child `ComboBox` widgets, using the same segmented control as
  form properties. Do not draw a substitute control in the lens. Alternate choice titles may use
  familiar marks, such as filled stars for ratings, while keeping their words searchable and their
  segments sized to the painted mark.
- Inside the lens, keep the common actions as a short group of named rows. Do not duplicate them
  in an icon toolbar above the results: that spends the first viewport twice and creates a second
  navigation order. An inline row is for one exclusive choice, not unrelated action shortcuts.
- A section label is always `Gui.SectionLabel` — small spaced semibold capitals in the faint ink —
  whether a component, an application header or a painted list draws it; nobody shapes its own.
  The console is the one exception: its rows are all text of one kind, so its section titles are small words in Arc.
- Without a prefix, a command row speaks to the reader: its title and what it is for, never its
  canonical name. A command the application already lists is not listed again by the document in hand.
- `>` opens the console, where the real command counts. Each part of a row has its own look: the
  family of the command in faint mono, its own name in strong mono, its arguments in Arc, its
  shortcut as key caps at the right, and a second line in the soft ink that says what it is for. The
  highlight stands exactly on the letters found. A command that cannot run keeps a readable name, and
  its second line says why in the caution ink ("Unavailable: nothing selected"). Choices drawn as one
  control spread over rows, one command to a row. The title still finds the command. The footer names
  this prefix `console`. A command a document adds only because the window already offers it is not
  listed: its whole name still runs it.
- A search of the console that finds one command opens its help page at once.
- In the console, a first word that spells a command's canonical name
  turns the query into a command line: the words that follow are its argument tokens, read by
  `Core.CommandLine.tokenize`. The lens then becomes the help page of that command, on one left edge:
  the command, what it is for, a rule, then one row for each argument with its name, its value or the
  values it takes, and its explanation. An argument already given shows its value in the text ink; the one
  being typed lists its values under it. Nothing is said twice: the general argument help shows only
  when the arguments do not explain themselves. The window's examples follow as mono lines. A line that cannot run stays listed
  and says why: arguments needed, an open quote, or the command's own reason. Enter runs it by
  name, through the route MCP uses. `>` alone lists the command lines run last. `Tab` writes the
  chosen command, with its arguments, into the input; the footer teaches it only in the room the
  keys that run a row leave. There is no separate console surface with a transcript.

#### Direct controls and task walkthroughs

These walkthroughs are design checks against the source and whole-window goldens, not results
from observed user sessions. They set the acceptance tasks for lens and application changes.

| Task | Cost when everything goes through the lens | Required direct route |
| --- | --- | --- |
| First Capture launch, mouse only | A shortcut hint explains a key, but offers no visible command entrance | A permanent command-menu glyph beside the app mark; Capture Area is immediately visible in the empty state |
| Capture a region, add an arrow, copy into a message | Opening a modal palette to finish interrupts work on the canvas; Copy can mean an object or the finished picture | Keep the tool dock; offer explicit Copy Image and Save as Image together beside the work |
| Annotate three successive captures | Selecting an annotation must not replace the route to the next capture | Capture Area and Last Area keep their positions; expose delay/cursor/output choices in one capture settings group |
| Correct an annotation and undo | Reopening the lens for each correction hides the effect behind a dimmed canvas | Direct selection tools and Undo/Redo; keep settings open while adjusting, with visible feedback |
| Find yesterday's capture in an empty or populated library | A Library link attached only to recent thumbnails is not a reliable route | Library is an independent command; visible filter, sort and return to editor on its page |
| Open a film, pause, seek, change volume | Modal search interrupts watching and hides the timeline | A transport with play/pause, seek and volume; subtitles, audio and speed beside it; full screen in the shared window strip |
| Browse films, open one, return to the folder | Repeated lens calls for Back or Up make ordinary exploration expensive | Stable Back/Forward/Up and current location in the page header; sorting and view choices remain nearby |
| Resume a film later | A beautifully empty player cannot replace a missing resume feature | Store playback position and offer Resume / Start from Beginning; this is product behavior, not a cosmetic lens fix |
| Create or unlock a Vault | An unfamiliar command entrance must not be required before the first task | Visible New Vault and Open File, an explicit return from the creation form, and Mount in the unlocked row; keep file actions first in the lens |
| Find an unfamiliar action | A blank search field requires the product's exact vocabulary | Browse command families without typing; search recognizes localized synonyms and restrained spelling errors |

There is no universal top toolbar copied across every mode. A folder gets navigation, a player
gets transport, and an editor gets tools and output. Put three to five frequent actions in a
stable task group using the shared controls, with words beside unfamiliar icons. Keep secondary
choices in a small adjacent menu or the lens. Never make a row of unlabeled icons stand in for
discoverability. Direct controls route through the same command identifiers and state as the lens.

### Command identity and execution

Give each command a stable, language-independent name. Start with the owning application or
module, then use dot-separated lower camel case segments, such as `capture.properties.color`
or `prism.view.camera.set`. An indexed choice may use a decimal suffix. Use the same canonical
name in command calls and saved shortcuts.

Use `Core.Commands` to describe and execute operations. GUI resolves the active window and
supplies wording, availability, checked state, shortcuts and argument examples. A key, a menu,
a direct control and the lens send the same name through the window's command routing. An
application can also register that window's commands in the shared catalog. A module registers
its operations under the live target it owns, and the application lends those targets to the lens
with `Lens.View.addCatalogSource`. A defined command is visible to every client: the lens search,
the lens command line and MCP list and run the same commands, the window's and the module
targets' alike, and the lens shows a module command's typed result in a toast. Settings are
not described one by one: `Commands.addSettings` turns a settings record into a `get` and a `set`
command, its fields found by reflection, nested ones named through their struct
(`render.volumetricFog: true`). A command that names its `argumentType` lets the lens complete
its argument names and enum values, and flag an unknown argument or an invalid value as it is
typed. Declare one for every command that takes arguments: MCP describes and types them from it.
Each field of that struct explains itself with `#[CommandLine.ArgParams(help: "...")]`, in one short
sentence that the application's property text resolver translates.
Swag Scope, Swag
Capture and Swag Vault expose these commands through MCP `list_commands` and `run_command`. The lens command line, typed after
`>`, is the console: it reads the same names and arguments, and `Lens.View.runCommand`
runs them by the same route as MCP.

A result that identifies a file, filter or destination supplies the value to the same command.
Keep paths, names and positions in the invocation, independent of translated labels, search text
and row positions. Every argument is written `name: value`, everywhere: `track: 3 reveal: true` in
the console, where only a value with spaces takes quotes, and `{"track": 3, "reveal": true}` in MCP.
Never give a command argument leading dashes, which belong to the command line of a program. In
code, `Core.Commands.arguments!{Options}({track: 3, reveal: true})` writes the tokens and refuses a
name the options lack at compile time, and `Core.Commands.parse` reads them back. The handler validates the parsed arguments against its current target before acting. A compact
menu posts those tokens with its command identifier through `MenuCtrl`. A dialog can collect
parameters and send the completed invocation to the same handler a console adapter would use.
A switch that saves a setting sends its new value to the named command.
A control owns its continuous interactions, such as dragging a selection or moving a scrollbar, and
exposes named commands for their discrete equivalents when those are useful.

Review every application surface and every Scope viewer with its own commands. Find those
commands in the Actions category of the lens in their active context. For changed actions, verify
their state and argument help in MCP discovery, then invoke them by name with the lens closed.
Verify the effect and confirm that their direct controls, menus, shortcuts and results use the
same command route.

Repeated editing controls remain visible while editing. Playback controls can recede during
uninterrupted playback, but appear immediately on pointer movement, remain while hovered or
keyboard-focused, and are visible when paused. Pointer use, keyboard traversal and tooltips must
agree. A novice must be able to open, browse, perform and leave the main task using only the
pointer; an experienced reader must be able to complete it without the pointer.

### Application command menu

The menu button opens a popup anchored to the button, with the menu ground, gap, shadow, row
height, shortcuts, checks and disabled states defined under Controls. The root lists a small set
of familiar application families. Put ordinary actions directly in their family. Reserve a named
subgroup for a long or subordinate set that would obscure those actions: at most three popup
levels including the root. Keep every popup within the minimum window height. The builder
separates adjacent sections of direct actions and the transition to submenus automatically.
A menu selection uses the same identifier
and current state as the lens; hidden commands are omitted and unavailable ones remain faint.

The menu is generated from command registrations. Each registration can specify its menu family,
subgroup or exclusion; an application does not maintain a second menu command list. The lens stays
complete, including commands omitted from the menu and actions supplied by contextual sources.
The popup closes after a choice or `Esc`, and it leaves the image or document undimmed.

A popup menu entry may carry a second, faint line saying what the choice gives, as View As does.
A menu whose choices form two parallel sets may break into columns, each under a heading, as Add
Pane does for the left and the right: `Left` and `Right` cross them, `Up` and `Down` stay in one.

An application that registers the shared appearance owner exposes Theme and Language as menu
subgroups. Their entries come from the shipped palettes and registered languages, show the current
exclusive choice, and apply it directly. The appearance sheet remains the presentation of a
dedicated appearance button; a menu entry does not open that sheet.

#### Search intent and predictable ranking

Search must be deterministic and local. It does not need a remote language model. The following
is the ranking contract. The shared matcher handles normalized words and one-edit recovery;
applications supply alternative phrases through their translated command registrations.

1. Normalize surrounding and repeated whitespace, case and accents for comparison while
   preserving the original label and correct UTF-8 highlight spans. Treat terminal command
   ellipses as presentation, not a required part of a query.
2. Rank an exact title first, then whole words and word prefixes (allow multiple words in any
   order), then declared localized aliases, initials, and finally approximate matches. A query
   such as `image copy` must find Copy Image; `plein ecran` must find Plein écran.
3. Within an equally strong match class, prefer usable actions relevant to the current task.
   Use context and recent use only as bounded tie-breakers. Keep deterministic ties in the
   declared order; never rearrange the empty-query basic actions according to usage history.
4. Only offer typo recovery as a fallback for meaningful words: initially one insertion,
   deletion, substitution or adjacent transposition in one word of at least four characters per
   query. Every other word must match a distinct word prefix; two misspelled words do not qualify.
   Never fuzz numbers, paths, shortcuts or line addresses. Show the real command label, never
   silently rewrite the input or run a guessed action. Keep exact disabled matches visible with
   their reason, without treating an unavailable match as grounds to hide usable alternatives.
5. Keep result kinds recognizable: actions, files and occurrences. An exact command beats a
   loose occurrence, an exact filename remains findable, and occurrences retain document order
   within their section. Cap previews per source and offer Show All before one source fills the
   lens. Prefixes are accelerators; clickable, named scope controls carry the same capability.
6. Use aliases from the user's vocabulary: screenshot/capture, export/save image, mute/sound,
   subtitle/caption, and their translations. Match command families as well as labels so a
   reader can browse Capture or Playback without guessing one leaf command. Do not turn a long
   hidden description into a source of weak matches.

When nothing matches, keep the query, identify the active scope, and offer All Commands or a
scope reset. Do not leave the user with an unexplained empty list. A list that overflows must
advertise that it scrolls before the first wheel movement. The lens keeps named Previous Results
and More Results controls below an overflowing list. They overlap one row between pages and
keep the keyboard choice in view; wheel and Page Up / Page Down remain available. The list
height stays stable while browsing. A named All Sources link removes a source prefix while
preserving the query. Keep navigation and source controls reachable at minimum width
and with French labels, without colliding with the keyboard help.

The executable corpus includes these task phrases in the application's active language:

| Application | English query | French query | Command |
| --- | --- | --- | --- |
| Capture | screenshot | copie ecran | Capture Area |
| Capture | export image | exporter image | Save as Image |
| Capture | history | historique | Library |
| Scope | open movie | ouvrir film | Open |
| Scope | media library | mediatheque | Explore |
| Scope | cinema | cinema | Full Screen |
| Vault | new container | nouveau conteneur | New Vault |
| Vault | open container | ouvrir conteneur | Open File |

The toolkit corpus also checks `svae image`, `image svae`, insertions, deletions and substitutions;
rejects two errors, short-word guesses, paths and numbers; and keeps UTF-8 spans on the original
label. An alias never paints its byte offsets onto a different displayed title. Exact title
matches outrank aliases, and a disabled exact match does not suppress a usable fallback.

#### Acceptance of a lens change

Use Encre and Papier, English and French, the minimum window size and a non-default display
scale. Compare complete task sequences, not just the number of visible controls. For the tasks
above, check first successful action, unnecessary lens reopenings, mistaken object/image copy,
backtracking, and recovery from a typo. Test with a fresh profile as well as recent history.
History must improve convenience without becoming a prerequisite.

Keep an executable query corpus with exact commands, filenames, collisions with document text,
multiword queries, aliases, accents, typos, disabled actions and no-result queries. Assert the
first usable result and the reachable alternatives, not only that something matches. Golden
images cover fixed shortcut columns and overflowing result lists; interaction tests cover source
switching, focus return, keyboard traversal and settings changed without reopening the lens.

### Sheet (`I`)

The information about what the window shows. It stands **beside** the work, never over it: docked
at the right, 320 wide until the reader drags its edge, on the window ground behind a hairline,
with no card, corner or shadow. The document gives it the room and takes it back. It stays open
until its own key closes it: Escape belongs to the work, not to a panel beside it. One lane holds
one panel: the sheet and the panel of a viewer, such as the byte analysis, replace each other.

Where both cannot stand — in full screen, or in a window or cell too narrow — the same sheet
floats, inset 24 from the edges, surface, corner 12, and Escape closes it.

It reads as a presentation before a report. A picture (poster, cover, preview) or a 40 px tile
with the glyph of the kind of file, the title at 17/800, one line of identity in Inter; the
figures as chips; the genres as pills; then the story, the readings, and the sources at the
bottom. One primary action at most, links in Arc. Mono is kept for what is read character by
character: a checksum, a byte range, permissions.

Its color is **the hue of the kind of file**, the one its glyph already has in the Explorer, and
Arc for a kind that has none. It appears as a wash that fades out over the first 160 px, on the
ground of the tile, chips and pills, and as a small mark before each section label. Words keep the
inks of the palette. Every panel of information — the sheet, the comparison of two files, the
panel of a viewer — draws its ground and its sections with `InfoSheet.paintGround` and
`InfoSheet.paintSection`, so none has a look of its own.

![Explorer with a sheet](imgs/scope.explorer.png)

### Inspector

The sheet shape docked at the right (304 wide) carrying a property grid: section labels,
rows of label (88) and editor, no border around an individual setting. It folds to an edge tab
("Properties · I") so the work takes the full width.

### Mini-bar

A floating toolbar placed next to the selected object: 4 px padding, corner 8, surface,
floating shadow, 28 px buttons, separators of 1 × 16. It carries only what applies to the
selection, and `•••` opens the inspector.

### Dock

A vertical floating tool rail at the left edge, vertically centred: surface, corner 10, 6 px
padding, 30 px cells, glyphs 16 (`toolDock_CellSize`, `toolDock_Glyph`). The active tool sits on
the Arc selection ground with an Arc glyph.

### Toast

![Failure toast in Encre](imgs/gui.toast.png) ![Confirmation toast in Papier](imgs/gui.toast.paper.png)

A short confirmation of something the hand just did — copied, saved, removed, mounted — or a
failure that does not need a question. One card stands centred above the bottom edge of its
parent or the part of it the application sets aside for its work. The single-line card is 48 high with
corner 10, 18 of side padding, a floating shadow and a strong hairline. The card stays neutral:
its tone is a badge filled with one color, holding an Arc check mark, an information glyph, a
caution glyph or a critical glyph. A program may put its own picture there; one with colors of
its own, such as the application mark on the news of an update, stands without the badge. The sentence is bold, the name or path uses secondary
ink, and an optional action sits on a raised ground with Arc link ink ("Undo", "Show", "Details").

It arrives with the floating arrival, 8 px upward; it stays 3 s, 4.5 s when it carries an
action, and as long as the pointer is over it; then it leaves with the floating departure. It
never takes the keyboard. A new toast replaces the one on screen rather than stacking under it.
Anything that needs an answer is a dialog, not a toast.

Transient events and persistent states have different homes. A saved file or copied picture is
confirmed by a toast; the toast may offer one immediate action. A mode that stays in force is
shown by the control that can leave that mode, in the part of the window where it applies. A
capability that remains unavailable is shown beside the affected command, with its exact details
available by clicking the status. Neither state takes a dismissible full-width bar: dismissal
would hide a fact that still holds. Keep the status visible until its cause changes, and let the
work retain its space. Colour the active-mode mark in Arc and the unavailable-capability mark in
its failure tone; the status words remain in body ink. Both follow the current palette.

## Controls

![Controls in Encre](imgs/gui.controls.ink.png)

![Controls in Papier](imgs/gui.controls.paper.png)

- **Buttons**: primary (see roles), secondary (transparent, 1 px line ring, text colour), quiet
  (text only, soft), destructive (secondary with critical text). Disabled ink is an opaque
  40–45 % mix of body text over the ground, quieter than an available button.
  Focus: 2 px ring offset by 2 px.
- **Icon buttons**: 32 cells, glyph soft; hover raised ground; checked: Arc selection ground,
  Arc glyph, faint Arc ring. A disabled glyph uses 25 % body ink over the ground so its thinner
  stroke stays visibly quieter than an available glyph.
- **Segments** (exclusive choices side by side): one selector, everywhere. No frame and no track
  surround the values; the row or field that holds them takes no hover ground. Each value is as wide
  as what it shows, and the first one stands under its heading. The chosen one is Arc link ink on the
  Arc selection ground inside a faint 1 px Arc ring, 26 high at most, corner 4; the others are soft and take the text colour under
  the pointer. The keyboard ring takes the place of the faint one. The values are words, glyphs, or a
  glyph before its word; a glyph alone names itself in a tooltip. When the room is short the padding
  gives way first, then a hosted choice opens as a list. `ComboBox` with `Segmented` is the control,
  and the option sheet draws its rows with the same strip: never build another one from radio
  buttons, icon buttons or tabs. Round and button tabs, which choose a page, take the same ground
  and ink.
- **Fields**: 32 high, surface ground with a 1 px line ring; hover a stronger ring; focus 2 px
  Voltage/ink ring; error 2 px critical ring and a message line below with a critical dot;
  disabled transparent with a faint ring. Placeholder faint. Password field with an eye glyph.
- **Combo box**: a field with a faint `▾`, in the text colour under the pointer or while its list
  is open; its list is a popup surface (corner 10) with the chosen row on the Arc ground and `✓`
  in Arc.
- **Checkbox / radio / switch**: off is a 1.5 px line ring; on is Arc (white check on Papier,
  ink check on Encre); mixed shows a dash. Switch 34 × 20, knob white when on.
- **Slider**: 2 px track on raised, Arc fill, 14 px white knob, value in mono beside it.
- **Progress**: 4 px track, Arc fill; indeterminate is a moving Arc segment; circular is an Arc
  arc on a raised ring.
- **Tabs**: words as wide as themselves with 22 px between two, the first word on the bar's edge
  in line with the title above; text in faint, the active one in text colour with a 2 px Arc
  underline exactly under its words.
- **Lists, trees, headers**: rows 30, hover raised (it comes in and goes out over 120 ms),
  selection Arc ground; header labels faint with a hairline under, each title aligned as its
  cells are and the sort marker right after its words; tree chevrons faint, turning a quarter
  turn when a branch opens. The Places tree of Swag Scope alone has rows of 26, the height of a
  condensed property row. Dates, sizes and counts in faint mono; the name column takes the room
  the others leave. A list with no row says so in one faint sentence where its rows would be.
- **Menus**: raised ground, corner 10, 6 px padding, rows 30, hover/selection Arc ground, shortcuts as
  key caps at the right, `✓` in Arc, `›` for submenus, separators of one hairline inset 10.
  A noninteractive note keeps body-text contrast without a hover state; an unavailable command
  stays faint.
  Anchored menus leave 6 px of clear space from their opener and 8 px from window edges.
  The opener has a quiet selected ground, without an extended border or independent shadow.
  Align text openers with the entries' wording when room permits; centre icon-only openers
  and option panels. Edge clearance takes priority. Glyphs keep 10 px before their wording.
- **Openers and their arrow**: one rule says whether a button that opens a menu, a popup or a
  sheet carries a chevron. The chevron answers one question, whether pressing the control acts or
  opens, so it appears only where that is ambiguous.
  - A button with words or a value that opens a menu or a sheet (a zoom reading, a sort
    criterion, a format, a quiet link) always carries a faint chevron after its words, pointing
    toward where the surface opens. Without it a value reads as an action.
  - The menu part of a split command (an action and a neighbour that opens its variants) always
    carries the chevron. It is the only sign that separates acting from choosing a variant.
  - A button with an icon alone that opens a menu or a sheet (options, view, filters, search
    options, play mode, overflow) never carries a chevron. The surface anchors to the button, and
    the button keeps its quiet selected ground while the surface is open.
  - A chevron never marks a direct action, and an icon-only opener keeps the ordinary cell of an
    icon button, never a wider cell made for an arrow.
  A quiet control made with `IconButton.createQuiet` has words by nature, so its `menu` choice is
  the whole rule: true when it opens something, false when it acts.
- **Notices**: a tinted ground of the tone, a 7 px dot in the tone, bold first phrase, no
  border, no icon tile.
- **Tooltip**: surface (Papier: ink with paper text), corner 6, 12 px.
- **Scrollbars**: a 4 px thumb in an 8 px cell and a 16 px pointer target. The track is a
  translucent tint (4%, 8% on hover), never an opaque strip over the content. The thumb rests at
  30% opacity and gains contrast within its pointer target or during a drag, without growing wider.

## Property grid

Swag Capture shows the four layouts in its options dialog.
[List](../../../apps/modules/swagcapture/tests/goldens/options.capture.encre.png)
· [Grid](../../../apps/modules/swagcapture/tests/goldens/options.grid.editor.paper.png)
· [Condensed](../../../apps/modules/swagcapture/tests/goldens/options.condensed.capture.encre.png)
· [Panel](../../../apps/modules/swagcapture/tests/goldens/options.panel.recording.paper.png)

![Search, sections, states](imgs/gui.properties.ctrl.paper.png)

**List** stacks a semibold label, quieter 12 px help and the editor. **Grid** has a name column
that fits the captions and a value column. **Condensed** keeps the two columns and 26 px rows,
with flat value editors and space between groups. **Panel** aligns the captions of its
self-labelled controls and uses a hairline after each category label. The same state cues apply
in all four layouts.

- section labels are uppercase faint, collapsible with a small faint chevron, no band behind;
- a changed value carries a 6 px Arc dot after its name and a faint `↺` that restores it;
- read-only shows the value in faint with a lock glyph and no editable frame;
- an error is a critical ring on the editor and a critical-dot message below; a warning is a
  caution-dot message (in Condensed, a caution mark in the left margin);
- a note is an information notice (Arc tint, Arc `i`);
- mixed values across a multiple selection read "Mixed values" (translated) in faint italic;
- search highlights matched characters with the highlight colour and shows a result count;
  section navigation lists counts; the layout menu floats beside its `•••` button.

A nested structure is a **group**, in all four layouts: a faint chevron and the structure's name,
its fields one step in, and a pale guide under the chevron that stops at the last visible field.
No ground or box marks the group; in Panel its name is followed by a hairline paler than a
category's, and Condensed keeps its guide paler still. The first level is open and deeper
levels start folded, and each group keeps its open state when the grid is built again. A group
with an `enabled` flag carries the flag's check box in its header, after the chevron, and the
flag's own row goes; switched off, the header says "Off" on the right and its fields' names fade
while they stay editable. A folded group says on the right how many settings it holds, or how
many of them changed, and the Arc dot of a change it hides sits on its header. Space on a header
with a switch turns the group on or off, and its context menu folds and switches it.
[List](../../../std/modules/gui/tests/goldens/properties.groups.list.open.ink.png)
· [Grid](../../../std/modules/gui/tests/goldens/properties.groups.grid.open.paper.png)
· [Condensed](../../../std/modules/gui/tests/goldens/properties.groups.condensed.folded.paper.png)
· [Panel](../../../std/modules/gui/tests/goldens/properties.groups.panel.folded.ink.png)

## Dialogs

![Dialogs in Encre](imgs/dialogs.ink.png)

![Dialogs in Papier](imgs/dialogs.paper.png)

A dialog is a floating sheet: surface, corner 12, floating shadow over a dimmed window, padding
28, gap 16. It has **no caption band and no close cross**: its title (17/650) is the first line
of the body. The body text is 13.5/21 in soft. Actions sit at the bottom right inside the same
surface, the primary rightmost; the bottom left stays empty, without an `Esc` hint: the Cancel button
already says the box can be left. An error leads with a critical glyph, a question with an Arc
question glyph, and an important information message with an Arc information glyph. Confirmations
default to a caution warning glyph. Each is one theme-colored outline,
without a tile or band. An error's technical detail sits on a mono faint line. Forms put labels above
fields (12.5 soft). The file dialog shows places as
text tabs, a path field that filters, rows with mono dates and sizes, and the type filter as a
quiet `▾` at the bottom left. About shows the application tile (52, corner 12), the name
21/800, version and date in mono, the capability line, then links.

Dialogs size themselves from their content with a standard minimum width of 440. Scope's volume
picker fits its title and action buttons, with the same theme inset and spacing.

### The file box, in every mode

![The file box in every mode, Papier](imgs/dialogs.file.modes.paper.png)

![The file box in every mode, Encre](imgs/dialogs.file.modes.ink.png)

- **Choose a folder.** Only folders are listed, without sizes; there is no type filter. The
  bottom-left slot shows the full path of the selected folder, ellipsized to fit, and stays empty
  without an explicit selection. The primary action stays "Select" and keeps its width; the title names folders.
- **Save.** The rows stand in faint ink: they are context, not choices. The name field is
  labelled above, focused, its stem selected and the extension written after it in faint, so
  typing replaces the name and keeps the type. The type filter holds the bottom-left slot and
  changes that extension.
- **Choose several files.** Each row carries a checkbox; the chosen rows stand on the Arc
  selection ground. After the type filter, the bottom-left slot counts the choice in faint mono
  ("3 chosen · 23 KB") and the primary action says how many it opens ("Open the 3").
- **New folder.** A form of one field, "Name", its proposed name selected, with a faint line
  saying where it goes ("In Documents / swag") and "Create" as the primary action.
- **Replace.** The title names the file (rapport.pdf already exists.), the body says what is
  lost, a mono faint line gives its size and date, and the primary action is destructive.

## Applications

Every application follows the window chrome above, uses the lens for its commands, and leaves
the screen to its work.

### Swag Scope

![Reading](imgs/scope.read.png) ![Video](imgs/scope.video.png)

- Reading: the document alone in a centred column, above a quiet reading line.
  The line speaks of the document only. `F8` and `Shift F8` open the next and the previous file, and
  so do Next File and Previous File in the menu and the lens; no control on the line repeats them.
  A reader with nothing to say has no line. A pane that follows another starts it with its link glyph.
  `Ctrl Space` opens the lens for file, view and reading actions.
  `I` opens file and reading details. A quiet outline glyph on the reading line, `Ctrl Shift O` and the lens open
  the full outline on demand. It remains a scrollable list beside the page, without an
  information card.
- Panes: every Scope pane, Explorer or viewer, carries one top bar, 40 high: the **Tree · Folder ·
  File** selector with icons only, the pane's path, the file's kind glyph before its name, then the viewer chip (View As:
  the kind's glyph in its hue, signature ink when it is not the default), the pane menu and close.
  View As adds the viewer name from 1000 px of pane width. The bar
  alone names the file and carries its cross: no title-strip duplicate. In a tab of several
  panes, each header stays in place, with its menu and cross visible even at rest. The focused
  pane carries a 3 × 16 px Arc mark in the leading margin of its header. A single pane draws no mark. One quiet glyph starts the bottom line of a pane that follows another, or
  could, and cuts or restores that link; the edge two panes share carries no mark. A
  drag over a pane washes the place releasing fills with 14% Arc and names the result in one chip,
  without hiding the content. An edge offers a new pane only once the pointer rests on it. The bottom line keeps the state and
  the viewer's own actions. A pane narrower
  than 440 folds the selector into one button, at rest too, and drops readings before it cuts the
  name. In a single pane over a film or in full screen, the bar floats and comes and goes with the viewer's commands. The
  [pane design](../multiview/panes.md) holds the rest.
- Explorer: every cell carries its own header line and its own foot line; the window strip
  holds its tabs and none of the explorer's navigation. The page keeps 12 px of air at each side at every
  width, so a pane fills its room, its header line is 40 high and the listing starts 6 under it. The header reads, from the start:
  the form selector; the breadcrumb on the same line, without a folder icon, which keeps the
  last levels, sends earlier ancestors to its overflow and stays editable (`Ctrl L`). In every pane the path keeps
  96 px clear before the buttons, or 56 before the filter field and the chips, and folds its
  ancestors to do so. The name alone may use that air before it is cut. Then comes the filter
  as a search glyph; the pane menu and close. Back, Forward, Parent Folder and pinning are in the
  pane menu, and keep their keys. The house glyph always opens the root menu, with hidden levels
  before the location commands. Counts and sizes start the foot line, and its right end holds the sort and
  the **View** button with its fixed sliders glyph. The folder name appears only in the breadcrumb, as its last
  and strongest level. A chosen item is selected as a cell (see Pointing, focus and selection),
  its details belonging to the sheet.
  - **Search.** There is no permanent filter field. The search glyph, `Ctrl F` or `/`
    opens the filename field in place on the header line, with its match options; Escape puts it away and gives the keys back to the listing. A query
    in force stays as chips. The match options also hold the scope: this folder, or **Search
    Below** for its subfolders. Results take the place of the listing with their location, a
    search under way offers **Stop** in the foot, and the places it left out are listed there.
    Lifting the query puts the folder back where it was. An empty result offers **Search Below**
    and **Clear Filter** as quiet links under its sentence. Letters typed on the listing jump to
    the first name they start, and open nothing.
  - **Chips.** Each filter in force, the name looked for, each file fact of the query, the
    search below and a file kind, stands as a small chip
    on the Arc selection ground between the breadcrumb and the search glyph. Pressing a chip or
    its cross lifts that filter. A narrow cell squeezes the chips, then drops them, before it
    squeezes the path further.
  - **Sort.** In views without column headers, the sort button names the current criterion and
    shows its direction with a chevron. A cell too narrow for it offers the choice in the View sheet.
    In Details the column headers carry the sort. An order by date, type or size cuts the listing
    into groups, folders first: today, yesterday, the last seven days, then months; one group per
    extension; bands of sizes. A section label opens each group in every view and stays at the top
    of the page while its group is in view. The groups follow the order and have no option.
  - **View.** The sliders button opens a sheet for the listing mode and **Filter by type**.
    **Auto** is the default listing mode. It uses medium thumbnails when at least 60% of the
    immediate entries are supported images, videos or 3D scenes. Volume roots, empty folders and
    archives open in Details with Auto. It follows the width of the cell: below 520, small
    thumbnails; below 360, Names in place of Details. In Details, a listing too narrow for its
    columns first narrows the name to 180, then sends columns away, Type first, then Created and
    Size; the column of the order stays, and all come back with the room. The calculation uses the complete listing and stays
    independent of filters or thumbnail loading. A manual mode is saved for that location until
    the reader selects Auto. In private folders it applies only to the current visit.
    Settings apply as they are chosen and the sheet stays open for further changes. A press
    outside dismisses it. Archives offer **Extract All**. Thumbnail views offer **Captions** and
    **Organization** (automatic, grid, covers or posters). Film and music thumbnails also offer
    **Artwork** (online or local pictures). In Details, **Columns** chooses, fits and resets the
    columns. **Hidden Items**, off by default, lists hidden files and dot files in faint ink.
    **Refresh** stays at the foot.
  - **Foot.** A single quiet line under the listing, inset like the page: the count of its
    items and their total size, then what is chosen ("1 selected", "3 selected, 24 MB"), or
    "N of M items" while a filter is in force. With several files chosen, **Open** and
    **Compare** stand as links at its end. The foot carries no key reminder.
  - **Loading.** The listing shows the centered Swag spinner after 200 ms of waiting. Once it
    appears, it stays for at least 500 ms. File details can continue to arrive after the listing.
- The cell takes the shape of what the folder holds, as a media player would show it:
  - **A mixed folder** uses an even grid of 4:3 cells on the raised ground. Each preview presents
    the file as its reader shows it. Sound shows the waveform and any supplied cover. Fonts
    show their specimen and glyphs. Worksheets show the opening grid and its visible charts.
    Preview views leave out interactive controls, panels, selection marks and status lines.
    When a file has no preview, the tile shows its kind glyph.
    A folder uses its own silhouette, with a low tab cut at 45 degrees and a hairline around the
    body. It shows one, two or three cells for that many items, four cells for four items, and
    three cells with a mono "+N" for more. An empty folder shows a quiet "empty" and a subfolder
    uses a small folder silhouette.
    Under it: the name, elided in its middle so its extension stays, then one mono line of facts
    in soft ink (dimensions or pages or duration, then the size or a folder's item count, always
    at the same side). A type glyph stands beside the name only when the cell shows no preview.
  - **Films**: portrait posters in their own shape (never squashed), the playback progress as an
    Arc thread along the poster's foot, title and year · duration under it; the sheet carries the
    poster, the rating, "Resume at 1 h 12" as the one primary action, the people and the file,
    and at its foot who said what ("Sources Apple · Wikipedia · Wikidata").
  - **Music, a library**: square covers, album name then artist · year in mono.
  - **Music, one album**: the cover large at the left with Play and Shuffle under it; at the
    right "ALBUM · 2001", the title, the artist, the facts in mono, then the tracks as rows
    (number, title, duration in mono), the playing one on the Arc ground with ▶.
  - **Photos**: the even grid, every picture cropped to its cell by the chosen framing, under it
    the name and the size in mono; the one under the pointer ringed.
  The kind is read from what most of the folder holds; the View sheet can always force grid,
  covers, posters or details.
  In a folder silhouette, a solitary picture keeps its bounds. The contents use a softer tone
  against the folder ground.
  Photos and video frames fill the rounded tile. The crop favors strong contours and avoids
  cutting across them when possible. Framed 3D subjects keep an inset on the theme ground.
  Posters and album covers keep their aspect and the whole artwork. In the grid, reader previews
  keep the surface and document colors they render in the active theme. A theme change refreshes
  those previews that use it. Photos, film frames and catalog artwork keep their own colors.
  Framed 3D previews fit their subject after the transparent margins are removed.
  - **Details** is a list of rows whose columns the reader chooses under **Columns** in the
    View sheet (Type, Size, Modified, Duration, Created, Accessed, Attributes, Dimensions,
    Lines; the name always stays), with fit to the width and reset beside them.
- Scenes: tiled scenes place explorers and viewers side by side, stacked, in a grid, and with
  three views a side-by-side scene is a row of three cells and a stacked one a column of three.
  A scene's views can be linked. With **Link Explorer to Content** a file chosen in an explorer
  opens in the linked content cell. Activating a folder takes the next linked explorer to that
  folder while the source stays in place. A single click selects an entry. A double click or
  Enter opens it. An archive listing keeps its own navigation and does not take part in the chain.
  The selector turns a pane into a tree, a folder or a file without moving it, and the tree opens
  the files it lists in the pane that follows it. The tree uses the same Places sections as the
  flat page, including special folders and recent folders. Section labels stay in place as folder branches expand or collapse.
  Only drives and network shares unfold, so a folder has one place in the tree. Pinned, special
  and recent folders are shortcuts: choosing one opens the folder and selects its own row under
  its drive. A drive mounted inside another one shows among the drives only. The tree follows
  the folders and drives that come, go or change name, and keeps its selection, open branches and
  visible position. When the current folder disappears, the nearest folder above takes the
  selection. A folder that can't be read says so in one faint row below it, and choosing that row
  reads the folder again.
  In the tree the arrows move the keyboard alone and Enter opens the row it reached. Left folds a
  branch or goes to the folder above, Right unfolds it or enters it, and typing letters or digits
  finds a folder by name. A click opens a folder, a double click also folds or unfolds it, and a
  middle click opens it in a new tab. Only a folder with subfolders to show has a chevron. The
  folders on screen are looked into in the background, never a closed drive, and a folder whose
  answer is in doubt keeps its chevron. **Collapse All** closes every branch without leaving the
  current folder, whose drive takes the selection; this command and **Refresh** are in the menu
  of the tree, over a folder as over the empty room. A folded branch that holds the current folder
  takes its selection until it opens again. A click on a section label folds or unfolds its
  section, as a faint chevron after the label shows; the choice is kept for the next sessions.
  Opening a folder never unfolds a section: the selection waits, hidden, in **Drives**. A pinned
  folder is dragged to another place of its section, or moved with **Move Up** and **Move Down** in
  its menu, and the home follows that order. Escape, or a drop outside the section, leaves the
  order alone. Two shortcuts with the same name show, faint after it, the nearest folder above that
  differs. A drive shows its name and its letter once it answers, such as "Windows (C:)", and its
  free space in a tooltip; a network drive that nobody opened is not asked. Open branches come back
  with the session, as their drives answer, except the folders of a private place.
  Choosing a folder opens it in the next linked Explorer when there is one, and that Explorer's
  navigation updates the tree selection. The file viewer can stay linked on the right.
- An empty pane of a tiled scene has one look, whether it is chosen or not: one faint sentence
  above its two direct actions, the cross of every pane at the top right, and the link of the pane
  at the bottom left when an Explorer could drive it. The chosen one takes the focus mark of every
  other pane. Only a linked pane names the Explorer in its sentence; a click on the struck chain
  links the empty pane. A small pane gives up the sentence first.

![A mixed folder](imgs/scope.explorer.mixed.png)

![A mixed folder in Papier](imgs/scope.explorer.mixed.paper.png)

![Films](imgs/scope.explorer.films.png)

![A music library](imgs/scope.explorer.music.png)

![One album](imgs/scope.explorer.album.png)

![One album in Papier](imgs/scope.explorer.album.paper.png)

![Photos](imgs/scope.explorer.photos.png)

The Scope pictures of this section and of the home and archive below are generated: the real window
renders them from `golden/charter.swg` in `apps/modules/swagscope/tests/cases/golden/`
(generated gradient pictures and tiny generated files, 1280 x 800, one palette per scenario), and
`tools/design/refresh-charter-images.py` copies the golden images here. They show the folder as the window draws it
(path as a breadcrumb, one foot line ending in the View button), not a mock-up.

![A chain of three cells in Papier](imgs/scope.chain.paper.png)

![A linked reader in Encre](../../../apps/modules/swagscope/tests/goldens/file-steps.linked.encre.png)

![A vacant cell](imgs/scope.vacant.png)

- Video: picture edge to edge; on hover a top veil with title, a bottom veil with the timeline
  (Arc progress, white knob, chapter ticks, hover time), time in mono, chips for subtitles,
  audio, speed.
- Markdown: a centred reading column and a full outline opened on demand beside the document.
  No footer or progress thread stays on the page.
- Hex: structure as text tabs, an airy grid, Arc selection, Voltage cursor byte, a floating
  inspector with the value under the cursor in large type.
- Font: a large specimen, the family name, style tabs, a glyph grid with the chosen glyph on the
  Arc ground, a sample field and sizes with mono labels.

![Markdown](imgs/scope.markdown.paper.png) ![Hex](imgs/scope.hex.png) ![Font](imgs/scope.font.paper.png)

![Home](imgs/scope.home.paper.png) ![Home, a first launch](imgs/scope.home.png)

- Home is shown at launch and in every new single tab. The recent files and places share a
  measured page (at most 880) of two columns whose parts share their edges, each under a section label. The
  reading holds the main column. **Continue** (or **Last opened**) is the last file
  as a card: its preview at 16:10 with how far it was read as an Arc thread along its foot, its
  name 22/Bold, its folder and time in faint mono, and at the foot of the words the one primary
  action that names where it takes the file up again ("Resume at 1:12", "Resume at Page 3 of
  40", "Resume at 38 %") with a quiet "Start Over" beside it, or "Open" when there is nothing
  to resume. **Recent** holds the five files before it as shared file tiles at 4:3, with the time
  and, when they have one, where they were left in faint mono; only a decoded picture or a page
  of text is a preview, anything else keeps the glyph of its kind. The tile under the pointer is
  ringed and offers a `×` on its own ground that removes it from the history (Delete does the
  same on the chosen tile). "Clear…" ends the label of the tiles and offers the partial clears —
  the entries whose file is gone, with their count, the entries older than a month — and, apart
  and in critical ink, clearing everything, which asks first. Beside a history, **Open** is the
  first section of the places, level with the card's label: **Open File…** and **Explore Folder**
  as rows of the list, their glyph, their name and their shortcut in key caps where a place shows
  its detail, and under them, faint on the edge of their names, the line that invites a file or
  folder drop. The card keeps its one action alone. In a narrow page the invitation and the two
  actions, as buttons, share one line between the card and the recent tiles. Without any history the reading
  column keeps the Scope mark, large and faint, that invitation and the same two actions, centred
  together. The places stand in a column of 260 beside the reading, or under it when the page is
  narrower than 720, as one list in sections: **Pinned** (a filled star, unpinned by the star that replaces
  the detail under the hand), **Folders** (the system's desktop, documents, downloads, pictures,
  videos and music, each with its own glyph), **Drives** (a line case glyph) and **Recent Folders** (up to six folders, each
  taken from the last location shown when an Explorer closes). Pinned and recent folders show
  their parent in faint mono. The row under the hand is raised. An unavailable drive or pinned
  folder stays listed with the critical glyph.
  Explorer folder menus offer the same pin action as the address bar. Updating Places keeps its
  selection, open tree branches and visible position whenever those entries still exist.
  Places appear before their availability checks finish. Tab reaches the recent tiles, actions
  and places, and scrolls the focused item into view. A long tile name scrolls on hover. A folder
  appears once on the page, in its first section. The page scrolls when taller than the window,
  with a thin thumb at its edge. **Places**, at the end of the Explorer's address menu and in the
  lens, shows this page. Older entries are in the lens under `/`.

![Archive](imgs/scope.archive.png) ![Archive on Papier](imgs/scope.archive.paper.png)

- Archive: the explorer's page grammar inside the archive — the cell header with the path in
  the archive as a breadcrumb and the search glyph, where the Extract All glyph stands
  beside it until the cell is narrow and then moves into the View sheet, and a foot line of counts
  and sizes (compressed, extracted, method) that the View button ends; rows with a glyph, the name, a thin Arc bar for the
  compression ratio, mono size and date. The chosen entry is described on a floating card: a
  preview, the name, its identity line, sizes before and after, ratio, date, checksum, and
  "Open" (primary) and "Extract…". Backspace climbs a folder.

![Image](imgs/scope.image.png) ![PDF](imgs/scope.pdf.paper.png) ![Sound](imgs/scope.sound.png)

- Image: the picture alone, centred on the ground; a mini-bar on movement (previous, next,
  zoom, fit, rotate, adjustments); the reading line gives name, size, format, weight and the
  rank in the folder; the zoom stands at the right of it.
- PDF: pages on the ground with the paper shadow, the full outline opened on demand, the position
  thread at the right, page and zoom in the reading line.
- Sound: the cover, the title large, artist, album and year, then the waveform with what is
  played in Arc and the times in mono; transport on a mini-bar; the format in the reading line.
  A file with markers draws each one as a hairline across the bars, its name under them where there
  is room. Its loops are thin lines between the bars and the names, the one that repeats in Arc. A
  name goes to its marker and a line plays its loop. A file without any keeps the bars alone.

![MIDI](imgs/scope.midi.png) ![Table](imgs/scope.table.paper.png) ![HTML](imgs/scope.html.paper.png)

- MIDI: tracks at the left with their colour dot and channel (a muted track faint), a piano roll
  on bar rules, the play head in Voltage; transport and tempo on a mini-bar.
- Sound, MIDI and Video end their transport with the same volume control: the mute button, then the
  slider. Moving the slider while muted lets the sound be heard again. A bar with no room for the
  slider leaves mute and volume to the options.
- Table: the file name as title, a mono line of rows, columns, separator and encoding; the
  header with the column name and its inferred type in faint mono; numbers right-aligned in
  mono; hairlines between rows; the chosen row on the Arc ground; a sum of the chosen numeric
  column in the reading line.
- HTML: the page takes the whole pane and preserves its authored layout and margins. The full
  outline opens on demand; source and rendering are two views of the lens.

![Subtitles](imgs/scope.subtitle.png) ![Binary](imgs/scope.binary.png) ![Text](imgs/scope.text.paper.png)

- Subtitles: the cues as a reading list — number and times in faint mono, the text in reading
  type, the current cue on the Arc ground — over a thin timeline of the cues with the position
  in Voltage.
- Binary: a report page — the file name, a mono identity line (format, machine, kind, signature,
  size), large light figures (sections, imports, entropy, strings), the sections as one
  proportional bar with its legend, then the imports by library; the parts of the report are
  named in the reading line and are lens entries.
- Text: prose in a reading column of 680, 16/22, no line numbers; code keeps its line numbers,
  starts on the edge of its pane and has a line pitch of 1.35 times the fixed face size.

### Swag Capture

![Annotating](imgs/capture.annotate.png) ![In its window, French, Papier](imgs/capture.frame.paper.png)

- The editor shows the capture on the ground, a dock of tools at the left, a mini-bar next to the
  selection and the inspector at the right (foldable). Its compact task controls stand in the top
  strip, with no band of their own: capture and the library after the command glyph, where work
  comes in; Save Image… and Copy Image, the editor's one primary action, before the window
  buttons, where it goes out; the title centred between the two. The library leaves the output
  out. The picture's own resize handles show only while the pointer is near its edges, so at rest
  the only handles are the selection's. Every command remains in the lens, including capture
  modes, recent captures and the library; secondary choices may use adjacent menus. The size and
  zoom readings at the foot of the editor are quiet menu anchors: size opens image-size commands
  and zoom opens zoom, actual-size and fit commands. These menus reuse the commands already in
  the lens.
- Swag Capture starts in a movable capture window. Its title bar moves and closes it, and another
  window can take focus while it stays open. The work window offers area, full-screen and
  active-window capture, video recording, and More Captures for the remaining targets. The
  picture group has one destination for every still capture: Clipboard, Annotate in Place,
  or Editor. A settings row groups cursor and delay. The editor and library own recent captures.
- Minimize to Notification Area is the only entry to resident mode, from the capture window
  or the editor's lens. A notice confirms that Capture is still running. The icon opens a
  transient menu with the same capture commands. Opening the capture window or the editor
  removes the icon. Quit at the end of the menu and the work window's close button both exit.
- On Windows, Copy Area and Quit in the capture window selects a rectangle, copies it and exits.
  Canceling the selection returns to the capture window. Copy and Quit is also available in the
  in-place destination menu for captures started outside resident mode.
- Capture temporarily clears its controls from the screen. Canceling brings back the work
  window it started from, and a capture already launched from resident mode stays behind the icon.
  The Editor destination and the in-place editor's Open in Editor action open the full editor.
  Copy from the capture window brings it back with a preview of the last copied screen capture.
  In resident mode a three-second notice confirms the copy with the same preview as the menu.
  Copy from the editor returns to the editor.

![Resident hub, Encre](imgs/capture.hub.png) ![Hub keyboard selection, Papier](imgs/capture.hub.keyboard.paper.png)

![The same home from the resident icon, French, Papier](imgs/capture.resident.menu.paper.png)

- The capture control starts an image area capture directly, and the adjacent Video action starts
  a video area capture. The chevron groups image targets, video targets and GIF, then offers delay
  and cursor choices. Both formats can target the whole desktop, one monitor, an active window or
  a drawn area. Area selection shows the desktop dimmed, with no roaming rectangle at rest. A
  drag reveals the chosen zone at full brightness, its 1 px Voltage edge, a mono size chip and a
  pixel loupe. Hold W to preview the exact window under the pointer and click to choose it; A
  opts a drawn area into following its window. The keys at the foot stand on floating ground,
  since the frozen screen can be any picture. Right click while drawing abandons the rectangle
  and lets the reader draw another; Escape leaves the capture.
- After a video area is chosen, the selection overlay leaves. A narrow frame and a preparation
  pill remain over the live desktop, so the target window can be used before Record. A fixed area
  stays at screen coordinates; a window chosen with W follows that window. The pill shows which
  behavior is active. Screen and monitor video commands start directly, with the configured
  countdown. The recording pill stays outside the captured pixels when possible.
- Editing in place, right after a capture: the desktop stays dimmed and the captured zone
  stands in full light with a white hairline edge, its size in a mono chip and Arc handles that
  still move its edges. The annotations are drawn on it directly. One floating bar hangs under
  the zone (above it, or beside it, when the screen has no room). The tools appear as glyphs,
  with the chosen one on the Arc ground, followed by the colour, a save icon, a labeled
  destination, a quiet chevron, and a faint `×`. The menu offers Copy, Pin, and Open in Editor.
  The last successful destination becomes the primary button and Enter action after restart
  as well. Copy is the initial destination. Copy and Quit applies only to the current capture.
  The tools end with Pixelate, which hides what must not leave the screen before the copy.
  The hints name the current Enter action, `Ctrl+S` to save, and `Esc` to cancel.

  ![Editing in place](imgs/capture.inplace.png) ![In-place destinations, Papier](imgs/capture.inplace.paper.png)
- Library: page title, folders as text tabs with mono counts, tags as chips (chosen in Arc),
  a grid of captures, rating and dates in mono. The lens at rest offers what can be done with
  the chosen captures — open, export, tags, favourite, move to a folder, delete — and their
  rating as one row of segments, then what the page shows as another; every other command of
  the page (view, sort, folders, dates, applications, tags) is one word away. The page keeps no
  hint line and no footer reminder: `↵` opens, `Del` deletes, `F2` renames, `0–5` rate and `/` filters, and the lens names
  those keys.
- Shape editing, per kind: arrow (curve handles, start/end glyph pickers, sizes), callout (inline
  text, tail handle, font/size/style "Aa" segments), masks (image, blur, pixelation, magnifier,
  capture as a radio list), step numbers (mini-bar with number stepper and reset), multiple
  selection (common settings, align, arrange, group), colour popover (recent, palette, exact
  value, opacity) and quick styles (each a small picture of the shape it draws, in its own
  colours, the chosen one ringed in Arc, then `+`).
- Words are typed in place, for every shape that carries some — a text, a callout, the label of a
  step: a double click, Enter or `F2` lays a field per line over the shape, in its face, size,
  ink and alignment. Enter breaks the line (a step keeps its label on Enter), `Ctrl+Enter` or a
  click elsewhere keeps the words as one step of the history, `Esc` lets them go. A rotated shape
  straightens over `motion_QuickSeconds` while its words are typed, and turns back after.
- The text mini-bar is compact — colour, face list, size in mono, **B** *I*, the alignments
  across and down, delete, `•••` — and stands above or below the selection, never over the dock,
  the inspector or an edge of the capture; while words are typed it stands below them. The
  inspector keeps the face, the size and the style "Aa" segments.
- The lens closes with the recent captures as a strip of pictures ended by `Library →`; `↓`
  reaches the strip, `←` `→` go along it, Enter opens the one ringed in Arc. Library also has its
  own basic action, so an empty recent strip never removes that route.
- The inspector shows the presets of the selection's kind (of the tool in hand without a
  selection; none for a selection of several kinds) in up to two rows across the column: the
  style in force when no preset carries it, the presets ordered by use, `•••` opening every
  preset when some are left out, and `+` last. The row is one stop of Tab, entered on the
  preset in force: `←` `→` go along it, Enter applies the preset ringed in the focus ink, and
  Enter or `↓` on `•••` opens the popover, where the arrows, Enter and `Esc` go on; `Esc` gives
  the keys back to the row. The preset in force is named under the row; a right click
  renames it, replaces it with the current style or removes it. The head rows of the inspector
  scroll with its settings, which stand 30 apart under TEXT, SHAPE, STROKE, ENDS, EFFECTS and
  POSITION. Several objects are titled by their kinds ("2 rectangles · 1 text"), what they
  share first. Library folder tabs give their count in mono.
- The dock holds eight tools in 30-pixel cells: select, shape (and polygon), arrow (and line),
  text, callout, draw (and highlighter), step, image (and pixel selection, favourites). A cell
  with a corner mark lists its group on a click on the mark or a right click; every tool keeps
  its command, its lens entry and its key, and comes into its cell when used.
- Every action is reachable from the lens, frequent actions have direct controls, and the lens
  names the key at the end of the row. A letter is typed when a field holds the focus, so a field keeps it; Tab walks the
  inspector down its rows and the mini-bar along its controls. The hint line teaches the keys of
  the mode in force: the tool in hand; the selection (`← ↑ → ↓` nudge, `Ctrl D`, then
  `↵` for the words of a shape that has some, `Delete` otherwise: four keys are what the room
  beside the inspector holds); or the words being typed.

  | Keys | Action |
  | --- | --- |
  | `Ctrl Space` | the lens |
  | `I` | fold or unfold the inspector |
  | `V` `R` `P` `A` `L` `T` `C` `D` `H` `N` `M` `X` `F` | select, shape, polygon, arrow, line, text, callout, draw, highlighter, step, image, pixel selection, favourites |
  | `← ↑ → ↓`, `Shift` + arrow | nudge the selection 1 px, 10 px |
  | `Delete` | delete the selection |
  | `Ctrl D` | duplicate the selection |
  | `Ctrl G`, `Ctrl Shift G` | group, ungroup |
  | `]` `[`, `Ctrl ]` `Ctrl [` | forward, backward a step; to the front, to the back (also `PgUp` `PgDn`, `Home` `End`) |
  | `Ctrl A`, `Esc`, `Ctrl Shift I` | select all, none, invert |
  | `↵`, `F2` | type the words of the selection; then `Ctrl ↵` keeps them, `Esc` lets them go |
  | `Ctrl C` `Ctrl X` `Ctrl V` | copy, cut, paste; `Ctrl Shift A` copies the whole picture |
  | `Ctrl Z`, `Ctrl Y` | undo, redo |
  | `Ctrl N`, `Ctrl Shift N`, `Ctrl O` | new capture, new from the clipboard, open an image |
  | `Ctrl S`, `Ctrl Shift S` | save the linked image, save as |
  | `Ctrl Shift D`, `Ctrl Shift T` | duplicate the capture, flatten it |
  | `Ctrl +`, `Ctrl -`, `Ctrl 0` | zoom in, out, to 100 % |
  | `Print`, `Ctrl Print`, `Alt Print`, `Ctrl Shift Print` | capture an area, the screen, the active window, the last area again |
  | `Ctrl Alt O` | options |

![Arrow, Papier](imgs/capture.edit.arrow.paper.png) ![Callout](imgs/capture.edit.callout.png)
![Mask](imgs/capture.edit.mask.png) ![Steps](imgs/capture.edit.steps.png)
![Multiple](imgs/capture.edit.multi.png) ![Colour](imgs/capture.edit.color.paper.png)
![Area](imgs/capture.area.png) ![Library](imgs/capture.library.png) ![Lens](imgs/capture.lens.paper.png)
![Recent captures](imgs/capture.recent.png)

- The strip of recent captures, shown on demand at the foot of the editor, offers its three
  sizes in words above the pictures, and its key, `Ctrl Shift H`, in the View menu. Each capture
  is a file tile without a caption. Like the library, it fits the whole picture inside the cell
  at its original aspect ratio. The pointer draws a hairline around the cell, and Arc rings the
  capture being edited.
  A capture linked to an image file carries a link chip inside its picture's corner, soft while
  the image matches and in the caution tone once the capture changed since.

- Quick styles: each preset is a small picture of the shape it draws, in its own colours — a
  rectangle or an ellipse with its outline, fill and weight, an arrow with its curve and head,
  "Aa" with its fill and outline, a callout bubble with its tail, a numbered step, a marker stroke,
  a mask's pattern — in a 38 × 31 cell on the raised ground, corner 6, so that five presets and
  the cell after them fill the inspector's column. The preset in force has the
  Arc ring at a 2 px gap; "+" (a hairline cell) saves the selected shape as a new preset. The
  inspector shows only the row of the tool in use, under its title; never letters, glows or bare
  outlined squares standing for a shape.

![Quick styles](imgs/capture.presets.png) ![Quick styles, Papier](imgs/capture.presets.paper.png)

### Swag Vault

- The window is a list of vaults under a page title. The two ways to another vault end the
  title's line: "New Vault" as a secondary button with its `+`, and "Open a File…" in quiet words
  with its glyph. The vaults follow in two groups, each under a section label with its count in
  faint mono: the mounted ones first, then the locked ones. A row gives the name 20/600, a mono
  line of where the container is and how it opens, and a dot (mounted: live; locked: ring); the
  line does not repeat what the row shows otherwise.
- A mounted vault stands on the surface ground. Its drive is a large light figure (Inter Light 34)
  that opens it; a destination too long to read at a glance is named in ordinary words instead.
  An Arc thread under the words says how full the drive is, with the room left in faint mono, and
  "Unmount" stands last.
- A locked vault rests on the ground with a faint chevron. The pointer or the keyboard raises its
  ground and names what choosing it does, "Unlock". Choosing it unfolds it in place (password,
  drive, key files link, read-only, primary "Mount"). The unfolded header offers an edit glyph
  for the password, stored key files and capacity.
- An empty vault list shows the home. The mark, large and faint, gives the page its centre.
  A title (22, bold) says that no vault is open, and two soft lines introduce vaults. Under them
  "New Vault" is the primary action, with "Open a File…" beside it as a secondary button.
  Under a hairline, a faint hint invites the user to drop a vault file on the window. About
  describes the algorithms that protect the vault.
  The home keeps no hint line, and neither does the list of vaults.
- Create and progress keep their page navigation. The create form shows capacity in large type,
  and progress shows the randomisation percentage over an Arc line.
- The caption's settings gear opens Options from the vault list and stays pressed while the page
  is open. The gear and the close button beside the Options title both return to the vault list.
  The options remain rows with a title, a help paragraph and an Arc switch.
- Resident mode is an explicit option, off for existing settings. Closing the window hides it
  behind its notification-area icon while mounts, operations and security monitoring continue.
  Reducing the window keeps the ordinary taskbar behavior. Activating the icon restores the
  window; its detached menu offers the window, Open a File, mounted destinations with Open,
  Unmount and Force Unmount, Unmount All, Options, and Unmount and Quit. These actions share the
  lens commands. The menu identifies drives by their mount destinations.
- The list keeps recent vaults during the session, and each can be removed individually. Privacy mode
  skips saving the vault list, file picker history and startup mounts to disk. The window title shows
  “Privacy Mode” while it is active.
- An ordinary unmount retains an occupied drive and reports that it remains accessible. Force
  Unmount is a separate warning with Cancel as the default; it invalidates open handles and can
  lose pending application writes. Automatic policies use ordinary unmounts and retain a visible
  failure when a protected drive remains mounted. Unmount and Quit exits only after all drives
  close successfully; a partial failure keeps the resident owner available.
- Session startup is a separate opt-in, available only in resident mode, and opens behind the
  icon. Protected startup mounts wait for the user's access in the main window. A missing tray
  always leaves the window accessible. The options viewport clears the title strip and scrolls when longer translations or the window's minimum size require it.

![List](imgs/vault.list.png) ![A locked vault under the pointer](imgs/vault.list.hover.paper.png)
![Home](imgs/vault.home.paper.png) ![Unlock](imgs/vault.unlock.paper.png)
![Create](imgs/vault.create.paper.png) ![Progress](imgs/vault.progress.png) ![Options](imgs/vault.options.png)
![Resident icon menu, Encre](imgs/vault.resident.menu.png)

## Icons

**Command meanings use fixed glyphs.** Application options and preferences always use the
small gear, `ThemeIcons.Settings`, in the caption, command menu and lens. The sliders glyph,
`ThemeIcons.Options`, denotes adjustments local to a viewer or task, never the application's
options page. Reuse these semantic glyphs instead of choosing a similar-looking alternative.
Different commands shown together use distinct glyphs. Repeated targets carry a distinguishing
mark, such as the monitor number in Capture.

**Actions inside prose use RichString links.** A localized sentence owns its full layout,
including the action and the words after it. Use `Gui.LabelFlags.LinkActions` on the label,
with `<a>` around the interactive words. Enabled actions keep a link-colored underline;
disabled actions derive their underline from the disabled text ink, at reduced opacity. The rule
must never be brighter or have greater contrast than the disabled text. Inline rules use
`label_LinkUnderlineOpacity` (35%) so they stay subordinate to the words. They remain keyboard
reachable while enabled. Applications do not paint or position a separate button inside a
sentence; GUI and Pixel own wrapping, baseline alignment, hit testing and state colors.

**Kinds of file.** In every control — listings, menus, breadcrumbs, buttons and the lens — a
file's glyph carries one quiet hue of its kind: pictures green, films violet, sounds amber, code
slate, paged documents old rose, archives sand and folders terracotta. Plain files without a
defined kind use neutral ink. Tinted glyphs keep their hue on hover and selection. The folder
silhouette in a thumbnail takes a 12% tint of the Folder color over Raised, with a matching
hairline tinted over Line. The name and facts stay neutral, and Arc marks the selection. A cell
showing a real preview (a poster, a cover, a page) has no glyph and so no hue. Each theme has its
own set, deepened on Papier. `Theme.icon` assigns these colors, `Theme.fileGlyph` resolves the kind
from a name, and `Icon.paint` applies the defined color before the control's fallback ink.

See the mixed-folder renders in [Encre](imgs/scope.explorer.mixed.png) and
[Papier](imgs/scope.explorer.mixed.paper.png).

Interface icons are outline glyphs on a 16 grid, 1.4 stroke, round caps and joins, no fill except
for a deliberate dot or play triangle. Application icons keep their two-colour tile (Voltage glyph
on ink) for the taskbar and the About box; inside a window the glyph is drawn monochrome at low
opacity.

A glyph is judged at 16 physical pixels at 100 % scale, in both themes, with its pixels enlarged:
inner marks keep 3 units from their frame, a distinguishing detail sits outside the shared shape,
and an object is drawn by its silhouette. The rules and their reasons are in
[design-swag-identity](../../../.agents/skills/design-swag-identity/SKILL.md#draw-the-interface-icons).

## Verifying a surface

Judge surfaces against their reference pictures through fixed-palette golden scenarios. Cover
Encre and Papier in different scenarios. An unrelated change in a golden is a finding. See
[validate-swag-changes](../../../.agents/skills/validate-swag-changes/SKILL.md) for the commands.
