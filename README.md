# CoffeeCup

Menu bar keep-awake for macOS. A full, steaming cup means the Mac stays awake. An empty cup means it sleeps normally.

- Click: on for 2 hours, or off if already on.
- Right-click (or option-click): durations, lid-closed mode, low-battery cutoff, open at login, quit.

Lid-closed mode runs `pmset -a disablesleep 1`, the only switch that keeps a MacBook awake with the lid shut on battery. It needs root, so macOS asks for your password each time it flips, unless a sudoers rule allows that one command. Quitting, turning it off, a timer ending, or the battery reaching the cutoff (default 10%) sets it back to 0. Launch also resets it, in case the app crashed while on.

Build: `./build.sh`, then copy `build/CoffeeCup.app` to `~/Applications`.
