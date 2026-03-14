return {
    --------------------------------------------------------------------------
    -- RunHunter config
    --
    -- General logic:
    -- - A run is KEPT only if ALL enabled rules are satisfied.
    -- - If at least one enabled rule fails -> instant auto-reroll.
    --
    -- ID_dump.txt is generated automatically when you start a run.
    --------------------------------------------------------------------------

    enabled = true,
    log = true,
    debug_log_snapshot = true,

    -- Minimum frames to wait before evaluating rules at all.
    -- Helps avoid reroll loops during startup/shuffle animations.
    min_eval_frames = 45,

    -- Recheck loop while waiting for complete run data.
    -- The mod evaluates only when all active-rule data is available.
    recheck_interval_frames = 12,
    recheck_max_attempts = 0, -- 0 = unlimited

    -- Delay before executing reroll function once requested.
    reroll_delay_seconds = 0.20,

    -- Safety: max consecutive rerolls (avoids infinite loops on overly strict config)
    max_consecutive_rerolls = 1000,

    -- If true, startup tags must be different (tag1 ~= tag2).
    -- Useful when tag1/tag2 have overlapping allowed_ids but you want two distinct tags.
    disallow_duplicate_start_tags = true,

    --------------------------------------------------------------------------
    -- RULES
    -- Each rule has:
    -- - enabled: true/false
    -- - allowed_ids: if non-empty, value must be present
    -- - denied_ids: if value is present, run is rejected
    --------------------------------------------------------------------------
    rules = {
        -- Ante 1 boss (usually blind_choices.Boss)
        -- Example IDs (verify in your environment): bl_hook, bl_wall, bl_needle, ...
        boss_ante1 = {
            enabled = true,
            allowed_ids = {

            },
            denied_ids = {

            },
        },

        -- Startup tag #1 (first detected startup tag)
        tag1 = {
            enabled = true,
            allowed_ids = {

            },
            denied_ids = {

            },
        },

        -- Startup tag #2 (second detected startup tag)
        tag2 = {
            enabled = true,
            allowed_ids = {

                denied_ids = {

            },
        },

        -- First shop voucher readable early (when available)
        -- Usually compared against the first predicted voucher.
        first_shop_voucher = {
            enabled = true,
            allowed_ids = {

            },
            denied_ids = {

            },
        },

    },
}