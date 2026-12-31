---
name: sim-example-photos
description: Load real outfit photos into an iOS Simulator's Photos library so item extraction can be tried in the FORM mobile app. Use when asked to push, add, or load example/test photos into a simulator.
---

# Example photos for the simulator

`scripts/sim-example-photos.sh` keeps a set of real outfit photos in the git-ignored
`.example-photos/` directory and pushes them into a simulator's Photos library, where the
app's photo picker finds them.

```sh
scripts/sim-example-photos.sh push "Wardrobe Looks (16 pro)"   # name or UDID
```

## Push

Pick the simulator the user names. If they name none, list the candidates with
`xcrun simctl list devices | grep Booted` and ask. The script boots the device if needed.

If `.example-photos/` is empty, ask the user to put some outfit photos there.
Each push adds every photo again, so pushing twice to one simulator duplicates them in Photos.
Say so instead of pushing a second time unprompted.

The photos are personal data. Keep them in `.example-photos/` and never commit them.
