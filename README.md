# CC: Tweaked Smart

Lua programs for `CC:Tweaked` in Minecraft.

`CC:Tweaked` is a Minecraft mod that adds programmable computers, turtles, and peripherals to the game. This repository is for organizing custom scripts used in that environment.

## Project Layout

- `computer/` computer-side programs
- `storage/` storage automation scripts
- `turtle/` turtle programs

## Notes

- Scripts in this repository are intended to run inside `CC:Tweaked`, not in a standard Lua runtime.
- Prefer keeping reusable logic in small modules and machine-specific behavior in separate entry files.
- Official documentation: <https://tweaked.cc/>

> [!NOTE]
> Run these programs carefully. Many scripts in this repository are designed to control in-game flows, so review the code and required setup before running them in your world.

## References

- CC: Tweaked official site: <https://tweaked.cc/>
- CC: Tweaked source repository: <https://github.com/cc-tweaked/CC-Tweaked>
