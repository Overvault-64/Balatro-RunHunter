local mod = SMODS.current_mod
local config = mod.config or {}

local function load_config_from_file()
    local mod_path = (mod and mod.path) or ""
    if mod_path == "" then return (mod and mod.config) or config or {} end

    local chunk = loadfile(mod_path .. "config.lua")
    if not chunk then return (mod and mod.config) or config or {} end

    -- Allow unquoted IDs in config lists, e.g. {bl_arm} -> "bl_arm"
    local env = setmetatable({}, {
        __index = function(_, k)
            local g = _G[k]
            return g ~= nil and g or k
        end,
    })
    if setfenv then setfenv(chunk, env) end

    local ok, cfg = pcall(chunk)
    return (ok and type(cfg) == "table") and cfg or ((mod and mod.config) or config or {})
end

config = load_config_from_file()

local RunHunter = {
    -- reroll state machine
    pending_check       = false,
    frames_waited       = 0,
    recheck_attempts    = 0,
    next_recheck_frame  = 0,
    consecutive_rerolls = 0,
    id_guide_done       = false,
    run_token           = 0,
    evaluated_token     = -1,
    reroll_state        = "IDLE", -- IDLE | REQUESTED | WAITING_NEXT_RUN
    waiting_from_token  = nil,

    -- hunt mode
    hunting             = false,

    -- HUD overlay
    hud_state           = "IDLE",   -- IDLE | HUNTING | FOUND | STOPPED | FAILED
    hud_timer           = 0,
    hud_rerolls         = 0,

    -- keyboard debounce
    key_ctrl_r_prev     = false,
    key_r_prev          = false,
}

local HUD_LINGER = 4

--------------------------------------------------------------------------
-- Logging
--------------------------------------------------------------------------

local log_path = nil

local function rh_log(msg, reset)
    if not (config and config.log) then return end
    if not log_path then
        local mp = (mod and mod.path) or ""
        log_path = mp ~= "" and (mp .. "RunHunter.log") or "Mods/RunHunter/RunHunter.log"
    end
    local f = io.open(log_path, reset and "w" or "a")
    if not f then return end
    if not reset then
        local base = os.date("%Y-%m-%d %H:%M:%S")
        if love and love.timer then
            base = string.format("%s.%03d", base, math.floor((love.timer.getTime() % 1) * 1000))
        end
        f:write("[" .. base .. "] [RunHunter] " .. tostring(msg) .. "\n")
    end
    f:close()
end

if config and config.log then rh_log(nil, true) end

--------------------------------------------------------------------------
-- ID dump
--------------------------------------------------------------------------

local function generate_id_guide_once()
    if RunHunter.id_guide_done then return end
    RunHunter.id_guide_done = true

    local mod_path = (mod and mod.path) or ""
    if mod_path == "" then return end

    local blind_ids, tag_ids, voucher_ids = {}, {}, {}
    if G and G.P_BLINDS  then for k    in pairs(G.P_BLINDS)  do blind_ids[#blind_ids + 1] = k end end
    if G and G.P_TAGS    then for k    in pairs(G.P_TAGS)    do tag_ids[#tag_ids + 1] = k end end
    if G and G.P_CENTERS then for k, v in pairs(G.P_CENTERS) do
        if v and v.set == "Voucher" then voucher_ids[#voucher_ids + 1] = k end
    end end

    table.sort(blind_ids); table.sort(tag_ids); table.sort(voucher_ids)

    local content = "blinds: "   .. table.concat(blind_ids,   ", ") .. "\n\n"
                 .. "tags: "     .. table.concat(tag_ids,     ", ") .. "\n\n"
                 .. "vouchers: " .. table.concat(voucher_ids, ", ") .. "\n"

    local guide_path = mod_path .. "ID_dump.txt"
    local ok, err
    if NFS and NFS.write then
        ok = pcall(function() NFS.write(guide_path, content) end)
    else
        local f; f, err = io.open(guide_path, "w")
        if f then f:write(content); f:close(); ok = true end
    end

    if ok then rh_log("ID dump generated: " .. guide_path)
    else       rh_log("ERROR: failed to write ID dump: " .. tostring(err)) end
end

--------------------------------------------------------------------------
-- Data readers
--------------------------------------------------------------------------

local function to_id(v)
    if v == nil then return nil end
    if type(v) == "string" then return v end
    if type(v) ~= "table"  then return tostring(v) end
    return (v.config and v.config.blind  and v.config.blind.key)
        or (v.config and v.config.center and v.config.center.key)
        or v.key or v.id or v.name
end

local function get_boss_ante1()
    local game = G and G.GAME
    if not game then return nil, false end
    local blind = (game.blind_choices and game.blind_choices.Boss)
               or (game.round_resets  and game.round_resets.blind_choices and game.round_resets.blind_choices.Boss)
    local id = to_id(blind)
    return id, id ~= nil
end

local function get_tags_start()
    local game = G and G.GAME
    if not game then return nil, nil, false end
    local bt = game.round_resets and game.round_resets.blind_tags
    if type(bt) ~= "table" then return nil, nil, false end
    local small = type(bt.Small) == "string" and bt.Small or nil
    local big   = type(bt.Big)   == "string" and bt.Big   or nil
    return small, big, (small ~= nil or big ~= nil)
end

local function get_first_shop_voucher()
    local game = G and G.GAME
    if not game or not game.current_round then return nil, false end
    local voucher = game.current_round.voucher
    if type(voucher) ~= "table" then return nil, false end
    if voucher[1] then
        local id = to_id(voucher[1])
        return id, id ~= nil
    end
    if type(voucher.spawn) == "table" then
        local keys = {}
        for k, v in pairs(voucher.spawn) do if v then keys[#keys + 1] = tostring(k) end end
        table.sort(keys)
        if keys[1] then return keys[1], true end
    end
    return nil, true
end

local function collect_snapshot()
    local boss,   boss_ok   = get_boss_ante1()
    local t1, t2, tags_ok   = get_tags_start()
    local vchr,   vchr_ok   = get_first_shop_voucher()
    return {
        boss_ante1         = boss,  boss_ok = boss_ok,
        tag1               = t1,    tag2    = t2,   tags_ok = tags_ok,
        first_shop_voucher = vchr,  vchr_ok = vchr_ok,
    }
end

--------------------------------------------------------------------------
-- Rule evaluation
--------------------------------------------------------------------------

local RULES = {
    { "boss_ante1",         "boss_ante1",         "boss_ok"  },
    { "tag1",               "tag1",               "tags_ok"  },
    { "tag2",               "tag2",               "tags_ok"  },
    { "first_shop_voucher", "first_shop_voucher",  "vchr_ok"  },
}

local function make_set(list)
    local s = {}
    for _, v in ipairs(list or {}) do s[v] = true end
    return s
end

local function rule_enabled(name)
    local r = (config.rules or {})[name]
    return r and r.enabled
end

local function rule_is_noop(rule)
    return not rule or (#(rule.allowed_ids or {}) == 0 and #(rule.denied_ids or {}) == 0)
end

local function check_list_rule(value, rule)
    local denied = make_set(rule.denied_ids or {})
    if denied[value] then return false end
    local allowed = make_set(rule.allowed_ids or {})
    return next(allowed) == nil or allowed[value] == true
end

local function evaluate(snapshot)
    local rules   = config.rules or {}
    local missing = {}
    local reject  = nil

    for _, entry in ipairs(RULES) do
        local name, field, ready_field = entry[1], entry[2], entry[3]
        if rule_enabled(name) then
            local rule = rules[name]
            if not rule_is_noop(rule) then
                if not snapshot[ready_field] or snapshot[field] == nil then
                    missing[#missing + 1] = name
                elseif not reject and not check_list_rule(snapshot[field], rule) then
                    reject = name .. "=" .. tostring(snapshot[field])
                end
            end
        end
    end

    if not reject and config.disallow_duplicate_start_tags then
        if snapshot.tag1 ~= nil and snapshot.tag2 ~= nil and snapshot.tag1 == snapshot.tag2 then
            reject = "duplicate_tags=" .. tostring(snapshot.tag1)
        end
    end

    return #missing == 0, missing, reject
end

--------------------------------------------------------------------------
-- HUD overlay
--------------------------------------------------------------------------

local HUD_COLORS = {
    HUNTING = {0.95, 0.55, 0.1,  0.92},
    FOUND   = {0.2,  0.85, 0.3,  0.92},
    STOPPED = {0.65, 0.65, 0.65, 0.85},
    FAILED  = {0.85, 0.2,  0.2,  0.92},
}

local function set_hud(state, rerolls)
    RunHunter.hud_state   = state
    if rerolls ~= nil then RunHunter.hud_rerolls = rerolls end
    if state ~= "HUNTING" and state ~= "IDLE" then
        RunHunter.hud_timer = HUD_LINGER
    end
end

local function hud_message()
    local s   = RunHunter.hud_state
    local n   = RunHunter.hud_rerolls
    local max = tonumber(config.max_consecutive_rerolls) or 500
    if s == "HUNTING" then
        return string.format("Hunting...  reroll %d/%d", n, max)
    elseif s == "FOUND" then
        return string.format("Run found!  %d rerolls", n)
    elseif s == "STOPPED" then
        return string.format("Hunt stopped  (%d rerolls)", n)
    elseif s == "FAILED" then
        return string.format("Hunt failed - limit reached  (%d/%d)", n, max)
    end
    return nil
end

--------------------------------------------------------------------------
-- Reroll logic
--------------------------------------------------------------------------

local request_new_run

local function set_reroll_state(state)
    RunHunter.reroll_state = state
    rh_log("reroll_state -> " .. state)
end

local function stop_hunt(reason, rerolls)
    RunHunter.hunting = false
    set_hud(reason, rerolls)
    if reason == "FOUND" then
        play_sound('holo1', 1.3, 1.0)
        play_sound('generic1', 1.0, 0.6)
    elseif reason == "FAILED" then
        play_sound('negative', 0.5, 0.9)
        play_sound('cancel', 0.7, 0.5)
    else
        play_sound('cancel', 0.85, 0.6)
    end
    rh_log("hunt stopped: " .. reason)
end

request_new_run = function()
    if RunHunter.reroll_state ~= "IDLE" then return true end

    set_reroll_state("REQUESTED")
    local source_token = RunHunter.run_token

    G.E_MANAGER:add_event(Event({
        trigger   = "after",
        delay     = tonumber(config.reroll_delay_seconds) or 0.35,
        blockable = false,
        func = function()
            if RunHunter.reroll_state ~= "REQUESTED" then return true end

            RunHunter.waiting_from_token = source_token
            set_reroll_state("WAITING_NEXT_RUN")

            local ok, err = pcall(function()
                if not (G and type(G.delete_run) == "function" and type(G.start_run) == "function") then
                    error("missing delete_run/start_run")
                end
                local game  = G.GAME or {}
                local stake = game.stake
                    or (G.PROFILES
                        and G.PROFILES[G.SETTINGS.profile]
                        and G.PROFILES[G.SETTINGS.profile].MEMORY
                        and G.PROFILES[G.SETTINGS.profile].MEMORY.stake)
                    or 1
                G.GAME.viewed_back = nil
                G:delete_run()
                G:start_run({ stake = stake, challenge = game.challenge and game.challenge_tab or nil })
            end)

            if ok then
                rh_log("Reroll requested")
            else
                RunHunter.waiting_from_token = nil
                set_reroll_state("IDLE")
                rh_log("ERROR: unable to trigger auto-reroll: " .. tostring(err))
            end
            return true
        end,
    }))

    return true
end

local function finalize_check(snapshot)
    if not RunHunter.hunting then return end

    local ready, _, reject = evaluate(snapshot)

    if ready and not reject then
        local final_count = RunHunter.consecutive_rerolls
        RunHunter.consecutive_rerolls = 0
        local rules  = config.rules or {}
        local active = {}
        for _, entry in ipairs(RULES) do
            local name, field = entry[1], entry[2]
            local r = rules[name]
            if r and r.enabled and not rule_is_noop(r) then
                active[#active + 1] = name .. "=" .. tostring(snapshot[field])
            end
        end
        rh_log("Run accepted | matched: " .. (#active > 0 and table.concat(active, ", ") or "(no active rules)"))
        stop_hunt("FOUND", final_count)
        return
    end

    local max_rr = tonumber(config.max_consecutive_rerolls) or 500
    if RunHunter.consecutive_rerolls >= max_rr then
        rh_log("Reached max_consecutive_rerolls=" .. tostring(max_rr) .. ". Keeping run.")
        stop_hunt("FAILED", RunHunter.consecutive_rerolls)
        return
    end

    RunHunter.consecutive_rerolls = RunHunter.consecutive_rerolls + 1
    set_hud("HUNTING", RunHunter.consecutive_rerolls)
    rh_log("Run rejected (" .. tostring(reject) .. "), reroll #" .. RunHunter.consecutive_rerolls)
    request_new_run()
end



--------------------------------------------------------------------------
-- Game hooks
--------------------------------------------------------------------------

local game_start_run_ref = Game.start_run
function Game:start_run(args)
    game_start_run_ref(self, args)

    config = load_config_from_file()

    RunHunter.run_token          = RunHunter.run_token + 1
    RunHunter.pending_check      = true
    RunHunter.frames_waited      = 0
    RunHunter.recheck_attempts   = 0
    RunHunter.next_recheck_frame = tonumber(config.min_eval_frames) or 45

    if RunHunter.reroll_state == "WAITING_NEXT_RUN"
        and RunHunter.waiting_from_token
        and RunHunter.run_token > RunHunter.waiting_from_token
    then
        RunHunter.waiting_from_token = nil
        set_reroll_state("IDLE")
    end

    generate_id_guide_once()
end

local game_update_ref = Game.update
function Game:update(dt)
    game_update_ref(self, dt)

    -- HUD timer tick
    if RunHunter.hud_timer > 0 then
        RunHunter.hud_timer = RunHunter.hud_timer - dt
        if RunHunter.hud_timer <= 0 then
            RunHunter.hud_state = "IDLE"
            RunHunter.hud_timer = 0
        end
    end

    -- Keyboard input
    local ctrl_down    = love.keyboard.isDown("lctrl") or love.keyboard.isDown("rctrl")
    local r_down       = love.keyboard.isDown("r")
    local ctrl_r_now   = ctrl_down and r_down
    local r_only_now   = r_down and not ctrl_down

    -- Hunt is only valid at ante 1, before any hand is played and before any blind is skipped
    local function is_huntable()
        if not (G and G.GAME and G.STAGE == G.STAGES.RUN) then return false end
        local ante   = G.GAME.round_resets and G.GAME.round_resets.ante
        local played = G.GAME.hands_played or 0
        if ante ~= 1 or played ~= 0 then return false end
        local bs = G.GAME.round_resets and G.GAME.round_resets.blind_states
        if bs and (bs.Small == 'Skipped' or bs.Big == 'Skipped' or bs.Boss == 'Skipped') then
            return false
        end
        return true
    end

    -- Ctrl+R rising edge -> start hunt
    if ctrl_r_now and not RunHunter.key_ctrl_r_prev then
        if is_huntable() then
            RunHunter.hunting             = true
            -- Always discard current run first, then evaluate from the first rerolled run.
            RunHunter.consecutive_rerolls = 1
            set_hud("HUNTING", 1)
            rh_log("Hunt started by Ctrl+R | forcing initial reroll")

            -- Skip evaluating the current run.
            RunHunter.pending_check   = false
            RunHunter.evaluated_token = RunHunter.run_token
            RunHunter.frames_waited   = 0

            request_new_run()
        end
    end
    RunHunter.key_ctrl_r_prev = ctrl_r_now

    -- R only rising edge -> stop hunt
    if r_only_now and not RunHunter.key_r_prev then
        if RunHunter.hunting then
            stop_hunt("STOPPED")
            rh_log("Hunt stopped by R key")
        end
    end
    RunHunter.key_r_prev = r_only_now

    -- Evaluation loop
    if not RunHunter.hunting then return end
    if not is_huntable() then
        -- Player somehow advanced past ante 1 / played a hand while hunting
        stop_hunt("STOPPED")
        return
    end
    if not RunHunter.pending_check then return end
    if RunHunter.evaluated_token == RunHunter.run_token then return end
    if not (G and G.GAME and G.STAGE == G.STAGES.RUN) then return end

    RunHunter.frames_waited = RunHunter.frames_waited + 1
    if RunHunter.frames_waited < RunHunter.next_recheck_frame then return end

    local snapshot       = collect_snapshot()
    local ready, missing = evaluate(snapshot)

    if not ready then
        local interval     = math.max(1, math.floor(tonumber(config.recheck_interval_frames) or 12))
        local max_attempts = math.max(0, math.floor(tonumber(config.recheck_max_attempts) or 0))
        RunHunter.recheck_attempts = RunHunter.recheck_attempts + 1

        if max_attempts > 0 and RunHunter.recheck_attempts >= max_attempts then
            rh_log("recheck timeout after " .. RunHunter.recheck_attempts .. " attempts, missing=[" .. table.concat(missing, ",") .. "]")
            return
        end

        RunHunter.next_recheck_frame = RunHunter.frames_waited + interval
        rh_log("recheck #" .. RunHunter.recheck_attempts .. " missing=[" .. table.concat(missing, ",") .. "]")
        return
    end

    RunHunter.pending_check   = false
    RunHunter.evaluated_token = RunHunter.run_token

    rh_log("snapshot -> boss=" .. tostring(snapshot.boss_ante1)
        .. " tag1=" .. tostring(snapshot.tag1)
        .. " tag2=" .. tostring(snapshot.tag2)
        .. " voucher=" .. tostring(snapshot.first_shop_voucher))

    finalize_check(snapshot)
end

local game_draw_ref = Game.draw
function Game:draw()
    game_draw_ref(self)

    local sw = love.graphics.getWidth()
    local sh = love.graphics.getHeight()
    local font = G and G.FONTS and G.FONTS.m or love.graphics.getFont()
    love.graphics.setFont(font)

    -- Hint bar visibility/position (used also to anchor HUD just above it)
    local hint_visible = false
    local hint_bar_y = nil
    local hint_bar_h = nil
    if G and G.STATE == G.STATES.BLIND_SELECT then
        local ante   = G.GAME and G.GAME.round_resets and G.GAME.round_resets.ante
        local played = G.GAME and (G.GAME.hands_played or 0)
        local bs     = G.GAME and G.GAME.round_resets and G.GAME.round_resets.blind_states
        local skipped = bs and (bs.Small == 'Skipped' or bs.Big == 'Skipped' or bs.Boss == 'Skipped')
        if ante == 1 and played == 0 and not skipped then
            hint_visible = true
            hint_bar_h = font:getHeight() + 14
            hint_bar_y = sh - hint_bar_h - 12
        end
    end

    -- HUD overlay (bottom-center, just above hint bar when visible)
    local msg = hud_message()
    if msg then
        local col = HUD_COLORS[RunHunter.hud_state]
        if col then
            local pad_x, pad_y = 18, 10
            local tw = font:getWidth(msg)
            local th = font:getHeight()
            local bw = tw + pad_x * 2
            local bh = th + pad_y * 2
            local bx = (sw - bw) / 2
            local by = hint_visible and hint_bar_y and (hint_bar_y - bh - 10) or (sh - bh - 28)
            love.graphics.setColor(0, 0, 0, 0.55)
            love.graphics.rectangle("fill", bx - 2, by - 2, bw + 4, bh + 4, 6, 6)
            love.graphics.setColor(col[1], col[2], col[3], col[4])
            love.graphics.rectangle("fill", bx, by, bw, bh, 5, 5)
            love.graphics.setColor(1, 1, 1, 1)
            love.graphics.print(msg, bx + pad_x, by + pad_y)
        end
    end

    -- Hint bar (bottom-center, only on blind select screen at ante 1 before any action)
    if hint_visible then
        local c_orange = {0.95, 0.55, 0.1}
        local c_grey   = {0.60, 0.60, 0.60}
        local c_white  = {1,    1,    1   }
        local c_dark   = {0.08, 0.08, 0.08}

        -- measure all parts
        local parts = {
            { text = " Ctrl+R ",  col = c_orange, is_badge = true  },
            { text = "  Start hunt     ", col = c_white,  is_badge = false },
            { text = " R ",        col = c_grey,   is_badge = true  },
            { text = "  Stop",    col = c_white,  is_badge = false },
        }

        local total_w = 0
        for _, p in ipairs(parts) do
            total_w = total_w + font:getWidth(p.text)
        end

        local bar_h    = hint_bar_h
        local bar_pad  = 16
        local bar_w    = total_w + bar_pad * 2
        local bar_x    = (sw - bar_w) / 2
        local bar_y    = hint_bar_y
        local text_y   = bar_y + 7

        -- background
        love.graphics.setColor(0, 0, 0, 0.60)
        love.graphics.rectangle("fill", bar_x - 2, bar_y - 2, bar_w + 4, bar_h + 4, 6, 6)
        love.graphics.setColor(0.15, 0.15, 0.15, 0.90)
        love.graphics.rectangle("fill", bar_x, bar_y, bar_w, bar_h, 5, 5)

        -- draw parts left to right
        local cx = bar_x + bar_pad
        for _, p in ipairs(parts) do
            local tw = font:getWidth(p.text)
            local th = font:getHeight()
            if p.is_badge then
                -- badge pill behind text
                love.graphics.setColor(p.col[1], p.col[2], p.col[3], 1)
                love.graphics.rectangle("fill", cx, text_y - 1, tw, th + 2, 4, 4)
                love.graphics.setColor(c_dark[1], c_dark[2], c_dark[3], 1)
            else
                love.graphics.setColor(p.col[1], p.col[2], p.col[3], 1)
            end
            love.graphics.print(p.text, cx, text_y)
            cx = cx + tw
        end
    end -- hint_visible

    love.graphics.setColor(1, 1, 1, 1)
end

return RunHunter
