# The demo video

The README's video is made so it can be made again whenever emira changes. A tape says what happens; the director plays it on a display of its own under this checkout's daemon and records the take; the studio cuts the take into a video with a moving camera. The camera keys off markers the tape leaves, not off pixels, so after a change a new take and a new render are all it takes.

```
.github/demo/
  emira.toml  the config the take's daemon runs with
  tapes/      what happens, a command a line (readme.tape)
  director/   plays a tape and records the take (Swift)
  takes/      recorded takes (not tracked)
  studio/     cuts takes into videos (Remotion); src/cuts/ has one per video
```

```sh
make demo                 # record tapes/readme.tape, then render studio/out/readme.webp
make demo-take TAPE=…     # just record
make demo-render CUT=…    # just render
make demo-studio          # preview the cuts in a browser, to tune the camera
```

## The stage

A take never touches the screens you work on, but it borrows the desktop and the keyboard for about a minute.

- **The display is virtual**: `CGVirtualDisplay`, private CoreGraphics declared in the `VirtualDisplay` target, a 1920×1080 point display drawn at 2x beside the others. It lives exactly as long as the director. macOS offers its HiDPI mode only a moment after it attaches, and only to a process that dequeues AppKit's events, so the director runs under `NSApp.run()`.
- **The daemon is this checkout's.** Every running `emira-daemon` is stopped with SIGTERM, which hands its windows back, and `.build/release/emira-daemon` starts on `.github/demo/emira.toml`. Afterwards it's stopped the same way and app-bundle daemons are opened again.
- **The take display gets an empty workspace 1.** Everything on the other displays moves to workspace 9, and each of those displays hands its emptied workspace to the take display. A tape has 1–8 to itself.
- **Its windows are stand-ins**: `standin`, built beside the director, one window of one colour with no title bar and Fiber's traffic lights. Nothing about one changes but where emira puts it, which keeps the film to windows moving and cheap to encode. It opens as big as the biggest display, so its still is cropped to its tile (`window = "crop"`). It runs through a link named for its colour, since macOS names an app without a bundle after the path it ran from. Stand-ins quit before the daemon does, so it doesn't hand their windows back.
- **The wallpaper is macOS's solid Gold**, which the tape's colours were picked against.
- **Input is real**, posted where the hardware's goes, and only ever to an app the take started: a step that finds anything else frontmost stops the take, and so does moving the mouse or pressing a key, since the director's events carry a tag and a person's don't. The pointer waits on another display.

The terminal it runs from needs Accessibility and Screen Recording, which the daemon and `screencapture` inherit. Turn on Do Not Disturb first: a notification would land on the take display.

## The recording

`screencapture -v` of the take display: H.264 at 3840×2160, at most 60 fps, only the frames that changed. Not ScreenCaptureKit, which drops every window's shadow from a display capture while emira paints shadows on the stills it animates, so shadows would flicker at each animation. `screencapture` stamps no host times, so the take opens with a magenta patch in the display's bottom-left corner at a noted host time; the director finds its first frame in the movie and writes `timeline.json` in movie time: markers, steps and the chords pressed, each with the command `.github/demo/emira.toml` binds it to.

## Tapes

Settings come first, then the steps, one to a line. Steps before `Record` set the scene and aren't recorded. `#` starts a comment.

| Setting | |
|---|---|
| `Display 1920x1080` | the take display's size in points |
| `Seed N` | varies the rhythm of key presses, otherwise the same every take |
| `Color NAME RRGGBB` | a colour a stand-in can be, by name (no `#`) |

| Step | |
|---|---|
| `Sleep 1.2s` | |
| `Key fn+shift+leftbracket …` | presses each in turn; keys are named as `[keys]` names them |
| `Open NAME` | a stand-in of that colour; waits for its window to take focus on the take display |
| `Wait windows N`, `Wait workspace NAME`, `Wait still` | the take display's workspace holds N windows; shows NAME; nothing emira draws is moving. Each takes a timeout, 10s by default |
| `Mark NAME [TARGET]` | notes the time, and where TARGET is, for the camera. Mark what animates in once it has settled |
| `Record` | starts recording |

A target is `display` (the default), `focused`, `column`, `workspace` (the take display's windows together) or a rect in display points (`@X,Y,W,H`). A repeated press is one `Key` step, so its presses come quickly, as a person's do.

## The studio

A cut is a Remotion composition in `studio/src/cuts/`, listed in `cuts/index.ts`: the tapes whose takes it uses, its size and length, and what it draws.

- **`Take`** draws the take display as a rounded screen over the backdrop. Shots are keyed to the take (seconds, a marker, or a step's start or end by its line) and frame the display, a marker's rect, several markers together or a rect, filling `fill` of the picture, tilted in 3D, or just past one side (`offscreen`). Moves ease `smooth`, `gentle`, `crash`, `whip`, `spring`, `emira` (emira's own critically damped spring) or `linear`, and a zoom turns about the point that stays put; `drift` keeps pushing in slowly after a move settles. Fast moves are blurred in renders only, across half a frame.
- **`Keys`** shows the chords as keycaps over the commands they run; **`Backdrop`** is one colour and the wordmark at rest, drawn by `.github/logo/scene.ts`.

The README's video is an animated WebP, the one format GitHub plays inline and on a loop: drop `out/readme.webp` into the README's editor on github.com and use the `user-attachments` URL it gives, within the 10 MB a free plan takes. Remotion renders near lossless to `out/<cut>-master.mp4` in BT.709, and `encode.sh` scales it to 800 wide at 60 fps and encodes it lossless; lossy leaves blocks wherever something fades. It needs ffmpeg and img2webp (`brew install ffmpeg webp`).
