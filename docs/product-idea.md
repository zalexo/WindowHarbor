# The idea and purpose of WindowHarbor

> **Status of this document: the goal of the product.** It is not an acceptance report.
> What works today is in [Limits](limits.md).

The original goal was written on 5 November 2026. The user confirmed the name WindowHarbor.

## Where the idea comes from

A MacBook moves between work environments with different monitors all the time. When
screens are connected, disconnected or changed, windows lose their usual positions. The
user then moves the applications back to the right monitors by hand and resizes them.
This is repeated upkeep of the workspace, and it takes attention away from the work.

The user wants an application that stays in memory, watches windows and monitors, and
remembers which window was on which screen, at what size and in which mode. When a
familiar monitor or set of monitors returns, the applications should go back to their
usual layout. The original request covers ordinary windows, windows maximized on the
desktop, and native fullscreen windows.

## Clarification from the user: the priority failure

The problem is the hot unplug and replug of a cable while the MacBook is running. After
wake from sleep everything is fine. The windows still look like separate native
fullscreen Spaces, but those Spaces end up on one monitor, and sometimes macOS puts them
back itself. Whether the same Space UUID and managed ID survive has not been measured.
The priority goal is to return the existing Spaces to their monitors when their
continuity is confirmed, and to keep Split View where that can be shown to work.

## Why build our own application

We want a controlled mechanism for automatic workspace memory. The user arranges windows
in the usual way, the application learns, and when the environment returns it restores
the result. We want control over the learning rules, the safety of the profiles, how much
data is read and how good the restore is. We want to see why a result is only partial,
and to fix the real problems of one specific MacBook and dock step by step.

This is not a claim that the idea is unique. Rectangle Pro, Stay, Display Maid and Moom
already solve similar problems. Building our own project is justified by the quality of
the behaviour we need and by control over the implementation. Its product value still
has to be confirmed by practical trials.

## Desired behaviour

1. WindowHarbor lives in the menu bar. It starts at login only if the user turns that
   on, and it runs quietly in the background.
2. When it first meets an environment, the user arranges the windows. Later, lasting
   changes become the new memory of that environment.
3. A window is tied to a specific display and to its own placement. Different
   environments keep different states of the same window.
4. Connecting a familiar environment starts a restore after the monitors settle. The
   restore allows for a slow dock and for macOS possibly restoring windows by itself
   after a cable is reconnected.
5. Temporary moves made by macOS when a screen is disconnected do not overwrite the
   saved, comfortable layout.
6. An ordinary window gets its earlier geometry back. A maximized window fills the
   current available area. For native fullscreen, the goal for the future is to return
   the existing Space itself to the right monitor when its identity is confirmed. Keeping
   Split View needs a separate check.
7. If a window is unavailable, ambiguous, or the application refuses the size, the
   result reports a skip or an error and the original profile is kept.
8. The user can pause the automation, save the current positions explicitly, and start a
   restore by hand.
9. Data stays local. Window titles, documents and screenshots are not read to work out
   geometry.

## What is still ahead

**Plan:** confidence and ambiguity handling, manual binding of windows, aliases for
monitors, telling user intent apart from system moves, schema migrations, multi-step
history, a whole-Space Mission Control backend, and Space-level settling. The
compatibility of each of these paths still has to be accepted separately. Fullscreen
research remains research. It is not proof of a result.

## What is not in the current first version

This application does not create documents and does not restore the contents of closed
windows. It does not replace the system session restore, and it does not launch missing
applications for the sake of a layout. It does not become a tiling window manager with
its own mandatory zones, and it does not intercept every mouse drag. The first version
does not sync profiles to the cloud and does not collect telemetry.

Managing Spaces and fullscreen is not ruled out as a wish for the product. It is
postponed as an unsolved stage that needs research. The current core does not require
turning off SIP, injecting code into other applications, or using private WindowServer
APIs.

## Success criteria

These are acceptance goals, not results that have already been measured.

- After 20 repetitions of connecting a familiar workspace, the supported live floating
  and maximized windows return to the expected areas within 4 points, except for
  application limits that are clearly diagnosed.
- The last stable layout is not lost because of a cable hotplug, the order in which
  screens appear, a temporary lack of AX access, or the application's own restore.
  Sleep and wake stay a general compatibility check. They are not a failure the user
  sees.
- A new position set by hand is remembered once the transition is over and is restored
  in the next cycle. The application does not fight the user over where a window goes.
- Skips, errors and a missing permission are visible in the status. On an error the data
  is not replaced with an empty database.
- The application does not switch focus, does not unminimize windows, and does not
  change the Space or fullscreen state without separate, justified behaviour.
- The resident application stays responsive, and CPU use and delays are checked with
  real applications and monitors. Numeric budgets are to be set after the first
  measurement.
- For the full original idea: the native fullscreen scenario on the right screen is
  confirmed separately, or the technical limit is described honestly and a further
  approach is agreed.

## How it works in plain words

The application identifies the workspace by its connected screens and remembers where
the windows go for that set of screens. Observers report when a window changes, and the
core decides whether it may learn at that moment. When the set of screens changes,
recording is closed for a while, until macOS has rearranged the windows and the dock has
woken up. After the screens settle, the application finds the familiar profile, puts
back the windows it is sure about, and checks the result. Then it opens learning again.

For the detailed flow, the diagram and the responsibility of each file, see the
[High-Level Design](architecture/high-level-design.md) and the
[Architectural Design](architecture/architectural-design.md).
