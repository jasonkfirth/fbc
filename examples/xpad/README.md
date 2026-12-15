# GETXPAD examples

These examples use the Xbox-style `GETXPAD` function from gfxlib. `GETXPAD`
itself is a compiler intrinsic and does not require an include file.

- `first-pad.bas` shows the smallest useful polling loop for pad 0 without
  including any `.bi` helper.
- `active-state.bas` scans pad slots and shows which pads are active, missing, or previously disconnected.
- `stick-view.bas` gives a visual display of sticks, triggers, d-pad, and buttons.

All three examples exit with `Esc` on a keyboard, or `Start` + `Select` on a connected controller.

## JS target

Serve the generated HTML, JavaScript and WebAssembly files together over
HTTPS or localhost. Focus the page and press a controller button. In
`stick-view.bas`, keys 1 through 4 select browser slots 0 through 3.
Unplugging a pad clears its display. Reconnect it and press a button again.
The browser may assign a different slot.

The bottom of the display shows the eight `GETJOYSTICK` axes and button
mask. For a device without a standard gamepad mapping, these follow browser
order. A dash pair marks an unavailable axis.
