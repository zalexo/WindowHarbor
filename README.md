# WindowHarbor

A Mac menu bar app that remembers where your windows go on every set of screens, and puts
them back when you plug the screens in again.

**Beta** · needs macOS 14 or later · [MIT License](LICENSE)

## Why it exists

You plug in your monitors and find every window piled up on the laptop. Or the editor sits
where the browser should be. So you drag them back, one by one, before you can start work.

WindowHarbor does that dragging for you. It learns how you arrange your open windows for
each combination of screens: the laptop alone, one monitor at home, two at the office.
When a familiar combination comes back, so do the windows.

## How it works

1. **Arrange your windows and keep working.** Once the screens are steady, WindowHarbor
   saves where each window sits on the current setup.
2. **One layout per setup.** Every combination of screens keeps its own saved layout,
   however many monitors it has.
3. **Plug in and carry on.** When a known setup returns, the app waits for macOS to finish
   waking the screens, then moves your open windows back.
4. **You stay in charge.** The menu has Save Current Positions, Restore This Setup Now,
   Pause Automatic Mode and Undo Last Geometry Restore.

On the first start it adopts the current layout and moves nothing.

## What works today

- A separate layout for each set of screens, for ordinary and maximized windows.
- Saving and restoring on its own, with a pause while the screens change.
- A list of saved setups in the menu.
- Manual Save, Restore and Pause, and a one-step Undo of ordinary windows.
- A backup of the saved layouts, and a menu command to recover from it.

## What doesn't work well yet

- **Fullscreen windows and Spaces** (the separate desktops of Mission Control). Moving a
  fullscreen window may take it out of fullscreen and back. Keeping the same Space, Split
  View (two apps side by side in fullscreen) or focus is not guaranteed.
- **Apps that restart.** Matching a new window to the old one is careful but not certain.
  When the app cannot tell which window is which, it leaves the window alone.
- **Other cables, docks or ports.** macOS may give a monitor a new identity, and the app
  then sees a new setup. Joining the two is not built yet.
- **Closed apps.** WindowHarbor never opens apps or documents. It works only with windows
  that are already open.
- **Intel Macs** have not been tested.

Its automated tests pass on macOS 26 with Apple Silicon. The author uses WindowHarbor on
their own Macs, but it has not yet been checked by hand against a wide range of apps and
setups. The full list, and what has been checked so far, is in [Limits](docs/limits.md).

## Privacy

WindowHarbor needs the Accessibility permission to see where windows are and to move them.
It uses it for nothing else.

- It saves which app a window belongs to, which screen it was on, where it stood, and a few
  identifiers to recognize the same window again. All of it stays in a folder on your Mac,
  with a backup beside it.
- It never reads window titles, web addresses or document contents, and takes no
  screenshots.
- No account, no cloud, no analytics. The app you build below never goes online. An
  experimental test build, not offered for download, can check for updates, but only when
  you choose **Check for Updates…**.
- Diagnostic logs stay on your Mac. If you choose to share them, they contain app and
  display identifiers, display serial numbers and window positions.

What exactly is stored, and how to share logs safely:
[local diagnostic archives](docs/diagnostics/local-archives.md).

## Try it

The source is public. The first downloadable build is still in preparation.
To build WindowHarbor yourself, you need macOS 14 or later and Swift 6.0 or later
(Xcode or the Command Line Tools).

```sh
./scripts/test.sh
./scripts/build-app.sh
open dist/WindowHarbor.app
```

Then:

1. Choose **Grant Accessibility Access…** in the menu and allow it in System Settings.
2. Arrange your windows the way you like.
3. That's it. Use the menu when you want to save, restore, pause or undo.

Launch at Login stays off until you turn it on in the menu. Only one copy of the app can
run at a time; a second one quits at once.

## For developers

WindowHarbor is Swift and AppKit, built with Swift Package Manager, with no third-party
libraries in the ordinary build.

- [High-Level Design](docs/architecture/high-level-design.md): purpose, flow and boundaries.
- [Architectural Design](docs/architecture/architectural-design.md): components,
  algorithms and known departures from the requirements.
- [All documents](docs/README.md), with the [product idea](docs/product-idea.md) and the
  [limits](docs/limits.md).
- [Releases](docs/releases.md): test builds, versions and updates.
- [Diagnostics](docs/diagnostics/README.md).
- [Contributing](CONTRIBUTING.md), [tests](Tests/README.md) and
  [rules for people and agents](AGENTS.md).

[macOS CI](.github/workflows/ci.yml) runs the tests and the build on pushes to `main` and
on pull requests. No test moves a real window.

## License

WindowHarbor is distributed under the [MIT License](LICENSE).
