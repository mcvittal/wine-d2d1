# Wine audio setup

Recreates the patched d2d1/dcomp Wine, WineASIO, the UADx prefix and yabridge on
Ubuntu or Ubuntu Studio. `./setup.sh help` lists every step; `--dry-run` previews.

## Move to a new machine

1. Old machine: `./setup.sh collect`, then copy this whole repo (including
   `setup/assets/`) across. The assets are git-ignored, so a clone will not have them.
2. New machine: `./setup.sh all`, then log out and back in.
3. Install vendor software. Download the installers yourself, iLok first:

       ./setup.sh installer ua    ~/Downloads/<iLok License Manager installer>.exe
       ./setup.sh installer ua    ~/Downloads/<UA Connect installer>.exe
       ./setup.sh installer dxfix ~/Downloads/<plugin installer>.exe

4. Sign in to UA Connect and install the UADx plugins. Then `./setup.sh sync`
   and `./setup.sh check`.

Licences are not copied: re-authorise them on the new machine, and deactivate on
the old one first if the vendor limits activations.

## Prefixes

| name  | folder              | Wine          | for |
|-------|---------------------|---------------|-----|
| main  | `~/.wine`           | system staging| general plugins (DXVK) |
| dxfix | `~/.wine-dxfix`     | patched d2d1  | JUCE 8 plugins (soothe3, Flatline 3) |
| ua    | `~/.wine-ua-connect`| patched d2d1  | UA Connect and UADx only |
| rx    | `~/.wine-rx12`      | system staging| iZotope RX |

Existing prefixes are never touched unless you set `FORCE=1`. Back one up first.

## Not covered

- REAPER itself, its config and your custom REAPER launcher.
- The `yabridge-with-ara2` fork.
- `wine-shim` on the PATH (the `WINELOADER` dispatcher does that job).
- 32-bit WineASIO.

More background on the UADx fixes: `uadx-wine-yabridge-guide.md` (in your home folder).
