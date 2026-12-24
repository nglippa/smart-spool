# Design

## Direction
A Mac utility for a workbench, not a dashboard in a window. Standard sidebar, toolbar, tables,
inspector and sheets. The one distinctive idea: **the only saturated colour on screen is the
user's filament.** Chrome stays system-neutral; spools supply the colour.

## Signature element: the spool gauge
A spool seen face-on. The wound filament is drawn in the spool's colour and its outer radius
follows the remaining amount (by area, like a real winding), so a glance at the shelf reads as a
glance at real spools. Used in the gallery, pickers, inspector, labels and the app icon.

## Rules
- System fonts and semantic colours; light and dark come from the platform.
- Weights use monospaced digits so columns align.
- Status is never colour alone: "Low" and "Empty" carry a word and a symbol.
- Filament swatches get a hairline ring so white and black stay visible in both appearances.
- Overview is a reading layout (headline figures, then lists and charts separated by space and
  dividers), not a grid of identical cards.
- Tiles are used only for the spool gallery, where each tile is a physical object.
- Estimated values are marked "est."; measured values are marked as such in history.
- Every list has an empty state that offers the next action.
- Destructive or irreversible actions confirm, and name what happens to history.

## Accessibility
Spool gauges expose one combined VoiceOver label (name, grams left, percent, status). All actions
are reachable from menus with shortcuts. Text follows the system size; layouts wrap rather than clip.
