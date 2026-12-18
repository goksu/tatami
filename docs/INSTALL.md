# Trying and installing tatami

tatami has run live on one Mac for one session. Try it by hand before making it the
window manager that starts at login.

## If option keys type characters

Run `tatami check`. If it says Secure Input is on, macOS is withholding every character key
bound with only option or option-shift (option-f, option-1, option-shift-1) from every
application, tatami and AeroSpace alike, and the key types its character instead. Keys
bound with cmd or ctrl, and arrow keys, are not affected.

When the holder is loginwindow, it is a macOS bug, seen on 26.3.1: at every lock screen
loginwindow takes Secure Input eight to ten times and gives it back once, so it stays on
for as long as loginwindow lives. Locking and unlocking again adds to it. Only logging out
and in again, or restarting, clears it, and the next lock screen brings it back. The log
shows it:

```sh
/usr/bin/log show --last 1h --predicate \
  'process == "loginwindow" AND eventMessage CONTAINS "CGSSetSecureEventInput"'
```

When the holder is another application, leave its password field or quit it.

## Try it

```sh
./zig/zig build -Doptimize=ReleaseSafe
./zig-out/bin/tatami check     # permission granted? displays listed?
./zig-out/bin/tatami probe     # what Accessibility reports, and how fast (titles hidden)

# Stop AeroSpace: two window managers would fight over every window.
launchctl bootout gui/$(id -u)/org.nix-community.home.aerospace

./zig-out/bin/tatami start --verbose
```

Go back:

```sh
./zig-out/bin/tatami quit      # or ctrl-c; parked windows return to the screen
./zig-out/bin/tatami rescue    # if anything is still off screen
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/org.nix-community.home.aerospace.plist
```

The terminal that starts tatami needs Accessibility permission (System Settings > Privacy &
Security > Accessibility).

## Run at login

```sh
./scripts/install.sh      # build, copy to ~/.local/bin/tatami, load the launchd agent
./scripts/uninstall.sh    # stop it, bring parked windows back, remove both
```

The first start asks for the Accessibility permission and waits; once tatami is allowed
in System Settings > Privacy & Security > Accessibility it starts by itself within a few
seconds. If it does not, `launchctl kickstart -k gui/$(id -u)/xyz.gakonst.tatami` starts
it over. The log is
`~/Library/Logs/tatami.log`.

- After a crash launchd starts it again, once parked windows are back on screen. After
  `tatami quit` it stays stopped until
  `launchctl kickstart gui/$(id -u)/xyz.gakonst.tatami`.
- The permission belongs to a signature. An unsigned build is a new one every time: macOS
  then lists tatami as allowed and still refuses it, until it is removed from the list
  and allowed again. To keep the permission across builds, name one of your code signing
  identities (`security find-identity -v -p codesigning`) in
  `~/.config/tatami/sign-identity` or `TATAMI_SIGN_IDENTITY`; `install.sh` then signs the
  binary with it.

## Run at login (home-manager)

The same agent as a home-manager module. Not applied anywhere. Install the binary at a
path that does not change on every rebuild, for the reason above.

```nix
{ config, ... }:
{
  launchd.agents.tatami = {
    enable = true;
    config = {
      ProgramArguments = [ "${config.home.homeDirectory}/.local/bin/tatami" "start" ];
      RunAtLoad = true;
      KeepAlive = { SuccessfulExit = false; };
      ProcessType = "Interactive";
      StandardOutPath = "/tmp/tatami.log";
      StandardErrorPath = "/tmp/tatami.log";
    };
  };
  # Remove programs.aerospace (or its launchd agent) in the same change.
}
```

`KeepAlive.SuccessfulExit = false` restarts tatami after a crash but not after
`tatami quit`.

## Remember floating windows at different desks

Add `display-profiles on` to `~/.config/tatami/tatami.conf` and restart Tatami.
New standard windows float by default in this mode. Explicit tiling rules still
apply. Omit this directive or use `display-profiles off` for the usual tiling
behavior. Existing session state can retain a window's mode across restarts.

Arrange the windows once on each setup. Tatami saves the visible workspaces'
floating window positions beside the config in `layout-*.profile`. The display
identities in the filename are sorted, so rearranging displays or changing
resolution keeps the same profile. Closing the laptop lid changes the set of
displays and selects a separate profile. Two desks that report identical display
identities share a profile.

When a display disappears, windows without a saved position on the new setup
fall back to the main display if their old display is gone. Positions and sizes
scale with the usable area. A new desk has no preset app assignments. Move
windows where you want them and let the layout settle before unplugging.

In this mode Tatami tracks each window by its process and window ID, even if
windows of one app have identical titles or overlap on different macOS Spaces.
It skips automatic tab grouping. When restoring a display profile after an
app relaunch, Tatami matches a saved window by app and nonempty title only
when both layouts have a unique match. Profiles store title hashes and do
not launch apps or reopen documents.

For an app with a single resizable standard window, Tatami also remembers
common grid placements across launches, even if the title changes. A left
half on a 2560-point display becomes a left half on a 1728-point laptop.

To keep a single-window app on the display macOS chooses during a reconnect,
add a rule alongside `display-profiles on`. For example, this gives Slack a
left-half default when it launches without a remembered tile.

```conf
rule bundle="com.tinyspeck.slackmacgap" : native-grid 1:2:0:0:1:1
```

The grid uses the same format as the `grid` command. A remembered tile takes
priority at launch. On reconnect, Tatami reads the window's current display
before restoring its size. macOS still selects the Space. The rule does not
pin an app to a specific desktop or send it to an inactive Space.

### Example shortcuts for multiple displays

[The example configuration](../examples/display-profiles/tatami.conf) includes
the Slack rule and shortcuts for halves, quarters and thirds. Copy
[snap.py](../examples/display-profiles/snap.py) to `~/.config/tatami/snap.py`
and merge the bindings you want into `~/.config/tatami/tatami.conf`. The
left and right shortcuts use `/usr/bin/python3` and the standard library.

Press Control-Option-Left or Control-Option-Right to snap the focused window
to that half. Press the same shortcut again to send it to the adjacent
display and snap it to the opposite edge. Control-Option-Command-Left and
Control-Option-Command-Right move the window between displays directly.
