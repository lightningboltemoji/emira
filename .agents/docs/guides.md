# Guides

The strip is endless and the screen isn't, so two guides answer "where am I". Both are off by default: a window manager mustn't put a HUD on a screen nobody asked for.

- **The minimap** (`[guide.preview]`) is the strip's own extent drawn small, with the viewport marker travelling to whichever end you're at. It's the cover's projection at another scale, so off-screen columns, workspace slides and animated resizes appear in it without being implemented twice. On a `stack` workspace it's a 1:1 miniature with the marker full.
- **The names guide** (`[guide.names]`) names each column after its largest window, with a count when it holds more than one (`ghostty²`), the focused one filled. `watch` names columns the same way. Short of room it crowds the words, then drops the columns furthest from you.
- **One renderer, two hosts.** The daemon and the settings window draw guides with the same `EmiraGuide` objects, so a preview can't be a second drawing. A renderer takes a `GuideDrawing` (the pure model, already run) and never a `State`, and every cosmetic multiplies by `scale`; `CosmeticScaleTests` holds every frame, radius and stroke to exactly `scale`.
- Type measurement is passed into the model (`GuideFace`, implemented once by `GuideTypeface`), so the model stays a function of its input and the settings window can frame a panel before drawing it.
- A guide with nothing to draw is taken down, never left on its last frame, which would answer "where am I" with the place you just left.
- Each display has its own guide, inset by that display's struts. The struts reach the core on the same `screensChanged` as the display's frame, read once by the daemon, so the guide and the strip can't be inset by different numbers.
- A guide comes up on any motion and leaves `duration` after the last, over `GuideFade` (instant up, 350 ms down), in both hosts.
