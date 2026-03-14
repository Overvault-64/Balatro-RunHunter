# RunHunter

A Steamodded mod for Balatro that **automatically rerolls a new run** until your configured startup conditions are satisfied.

![alt text](screenshots/image.png)

![alt text](screenshots/image1.png)
## What it checks

Only data that can be read immediately (no manual seed searching), for example:

- Ante 1 boss
- startup tags
- first shop voucher (when available)

The run is kept **only if all enabled rules pass**.

![alt text](screenshots/image2.png)

## How to use

1. Start the game once and begin a run
2. Open `Mods/RunHunter/ID_dump.txt`
3. Copy/paste the IDs into `config.lua`

- `allowed_ids`: if not empty, current value must be in this list
- `denied_ids`: if current value is in this list, run is rejected
- `disallow_duplicate_start_tags`: if `true`, startup `tag1` and `tag2` must be different (`tag1 ~= tag2`)

`denied_ids` always has priority over `allowed_ids`.

If `tag1` and `tag2` use overlapping `allowed_ids` (example: both allow `tag_rare` and `tag_investment`),
set `disallow_duplicate_start_tags = true` to force two distinct startup tags.

## Notes

- `min_eval_frames` delays first evaluation to avoid startup/shuffle timing issues.
- `reroll_delay_seconds` delays the actual reroll call after a rejected run.
- `recheck_interval_frames` and `recheck_max_attempts` control data rechecks while waiting for readable values.
- `max_consecutive_rerolls` prevents infinite loops caused by overly strict filters.