# NetRunner Keyboard demo

This is the first contained implementation of the NetRunner voice-first keyboard surface.

## Product rule

The keyboard is a control rail, not a permanent QWERTY layout:

Clipboard · Copy · Paste · Navigation · Dictate · Terminal · Keyboard

The microphone remains centered. Navigation expands into a temporary directional pad so four arrow keys do not permanently consume four slots.

## Included

- centered dictation control
- clipboard expansion surface
- copy and paste actions
- expandable navigation pad
- terminal controls: Esc, Tab, Ctrl, Interrupt, Run
- keyboard fallback button
- isolated model and view with callbacks for host integration

## Next integration step

Add the two Swift files to the existing iOS target for an in-app demo. Then create an iOS Custom Keyboard Extension target named NetRunner Keyboard and reuse the view from a UIInputViewController wrapper.

The extension wrapper should translate actions through textDocumentProxy and keep session switching/dictation handoff in the containing NetRunner app. This demo intentionally does not dispatch agent work or bypass NetRunner Authority.
