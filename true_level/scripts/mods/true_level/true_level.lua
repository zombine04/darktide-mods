local mod = get_mod("true_level")

mod._info = {
    title = "True Level",
    author = "Zombine & LucLeto",
    date = "2026/12/31",
    version = "1.14.1",
}
mod:info("Version " .. mod._info.version)

local ProfileUtils = require("scripts/utilities/profile_utils")
local UIRenderer = require("scripts/managers/ui/ui_renderer")

mod._self = mod:persistent_table("self")
mod._others = mod:persistent_table("others")
mod._queue = mod:persistent_table("queue")
mod._havoc_promises = mod:persistent_table("havoc")
mod._havoc_assignments = mod:persistent_table("havoc_assignment_cache")
mod._havoc_assignment_pending = {}
mod._havoc_assignment_queue = {}
mod._havoc_assignment_active = 0
mod._havoc_assignment_refs = {}
mod._havoc_assignment_changed = false
mod._havoc_assignment_shared = mod:persistent_table("havoc_assignment_shared")
mod._havoc_assignment_shared_raw = mod:persistent_table("havoc_assignment_shared_raw")
mod._havoc_assignment_local = nil
mod._havoc_assignment_published = nil
mod._account_characters = mod:persistent_table("account_characters")
mod._account_characters_promise = nil
mod._account_characters_outdated = true
mod._account_characters_retry_at = nil
mod._xp_settings = mod:persistent_table("xp_settings")
mod._xp_promise = nil
mod._xp_failures = 0
mod._xp_retry_at = nil
mod._synced = {}
mod._is_in_hub = false

local XP_RETRY_BASE_DELAY = 2
local XP_RETRY_MAX_DELAY = 30
local XP_MAX_ATTEMPTS = 6

local _now = function()
    local time_manager = Managers.time

    return time_manager and time_manager:has_timer("main") and time_manager:time("main") or 0
end

local _validate_xp_table = function(level_array)
    if type(level_array) ~= "table" then
        return "expected table, got " .. type(level_array)
    end

    local max_level = #level_array

    if max_level < 2 then
        return "expected at least 2 levels, got " .. max_level
    end

    for i = 1, max_level do
        local xp = level_array[i]

        if type(xp) ~= "number" then
            return "level " .. i .. " is " .. type(xp)
        end
    end

    if level_array[max_level] <= level_array[max_level - 1] then
        return "xp does not increase at max level " .. max_level
    end

    return nil
end

local _schedule_xp_retry = function(reason)
    local failures = mod._xp_failures + 1

    mod._xp_failures = failures

    if failures >= XP_MAX_ATTEMPTS then
        local queued = 0

        for _ in pairs(mod._queue) do
            queued = queued + 1
        end

        mod._xp_retry_at = nil
        Log.warning("true_level", "xp settings unavailable after %d attempts (%s), %d characters waiting; retrying after the next game state change", failures, reason, queued)

        return
    end

    local delay = math.min(XP_RETRY_MAX_DELAY, XP_RETRY_BASE_DELAY * 2 ^ (failures - 1)) * (0.5 + math.random() * 0.5)

    mod._xp_retry_at = _now() + delay
    mod:info(string.format("xp settings request failed (%s), retry %d/%d in %.1fs", reason, failures, XP_MAX_ATTEMPTS - 1, delay))
end

mod._fetch_xp_settings = function()
    local xp_settings = mod._xp_settings

    if not table.is_empty(xp_settings) or mod._xp_promise or mod._xp_failures >= XP_MAX_ATTEMPTS then
        return
    end

    local retry_at = mod._xp_retry_at

    if retry_at and _now() < retry_at then
        return
    end

    mod._xp_retry_at = nil

    local progression_interface = Managers.backend.interfaces.progression
    local ok, xp_promise = pcall(progression_interface.get_xp_table, progression_interface, "character")

    if not ok then
        _schedule_xp_retry(tostring(xp_promise))

        return
    end

    mod._xp_promise = xp_promise
    mod:info("fetching xp settings...")

    xp_promise:next(function(xp_per_level_array)
        if mod._xp_promise ~= xp_promise then
            return
        end

        mod._xp_promise = nil

        local invalid_reason = _validate_xp_table(xp_per_level_array)

        if invalid_reason then
            _schedule_xp_retry("invalid xp table: " .. invalid_reason)

            return
        end

        local max_level = #xp_per_level_array

        xp_settings.level_array = xp_per_level_array
        xp_settings.total_xp = xp_per_level_array[max_level]
        xp_settings.max_level = max_level
        mod._xp_failures = 0
        mod.debug.dump(xp_settings, "xp_settings")

        local queue = mod._queue

        if not table.is_empty(queue) then
            for char_id, args in pairs(queue) do
                mod.cache_true_levels(unpack(args))
                queue[char_id] = nil
            end
        end

        mod.desync_all()
    end):catch(function(e)
        mod:dump(e, "xp_settings", 3)

        if mod._xp_promise ~= xp_promise then
            return
        end

        mod._xp_promise = nil
        _schedule_xp_retry(type(e) == "table" and "status " .. tostring(e.status) or tostring(e))
    end)
end

local _reset_xp_retry = function()
    if mod._xp_failures == 0 then
        return
    end

    mod._xp_failures = 0
    mod._xp_retry_at = nil

    if next(mod._queue) ~= nil then
        mod._fetch_xp_settings()
    end
end

local _populate_data = function(base_data, havoc_rank_cadence_high)
    local xp_settings = mod._xp_settings
    local level_array = xp_settings.level_array
    local total_xp = xp_settings.total_xp
    local max_level = xp_settings.max_level
    local current_level = base_data.currentLevel
    local current_xp = base_data.currentXp
    local current_xp_in_level = base_data.currentXpInLevel
    local needed_xp_for_next = base_data.neededXpForNextLevel
    local true_levels = {
        current_xp = current_xp,
        current_level = current_level,
    }

    if current_level < max_level then
        true_levels.xp_per_level = level_array[current_level + 1] - level_array[current_level]
        true_levels.remaining_xp = current_xp_in_level
        true_levels.needed_xp = needed_xp_for_next
    else
        local xp_per_level = level_array[max_level] - level_array[max_level - 1] -- 11,100
        local xp_over_max_level = current_xp - total_xp
        local remaining_xp = xp_over_max_level % xp_per_level
        local additional_level = math.floor(xp_over_max_level / xp_per_level)
        local true_level = current_level + additional_level

        true_levels.xp_per_level = xp_per_level
        true_levels.remaining_xp = remaining_xp
        true_levels.needed_xp = xp_per_level - remaining_xp
        true_levels.additional_level = additional_level
        true_levels.true_level = true_level
        true_levels.prestige = math.floor(current_xp / total_xp)
        true_levels.havoc_rank = havoc_rank_cadence_high
    end

    return true_levels
end

mod.cache_true_levels = function(self_or_others, character_id, base_data, havoc_rank_cadence_high, account_id)
    if table.is_empty(mod._xp_settings) then
        mod._fetch_xp_settings()

        local queue = mod._queue

        if not queue[character_id] then
            queue[character_id] = {
                self_or_others,
                character_id,
                base_data,
                havoc_rank_cadence_high,
                account_id
            }
        end

        return
    end

    local true_levels = _populate_data(base_data, havoc_rank_cadence_high)

    true_levels.account_id = account_id
    self_or_others[character_id] = true_levels
    mod.debug.dump(true_levels, character_id)
    mod.debug.timing("xp_ready", character_id)
end

mod.cache_havoc_rank = function(self_or_others, character_id, havoc_rank_cadence_high)
    if not havoc_rank_cadence_high then
        return false
    end

    local true_levels = self_or_others[character_id]

    if not true_levels then
        local args = mod._queue[character_id]

        if args and args[1] == self_or_others then
            args[4] = havoc_rank_cadence_high
        end

        return false
    end

    if not true_levels.true_level or true_levels.havoc_rank == havoc_rank_cadence_high then
        return false
    end

    true_levels.havoc_rank = havoc_rank_cadence_high

    return true
end

-- ############################################################
-- Havoc Assignment
-- ############################################################

local HAVOC_CHARGE_SYMBOLS = {
    "\xEE\x80\x91",
    "\xEE\x80\x92",
    "\xEE\x80\x93",
}
local SHARE_KEY = "true_level_havoc_assignment"
local SHARE_MAX_BYTES = 8
local SHARE_MAX_RANK = 99
local HAVOC_ASSIGNMENT_TTL = 600
local HAVOC_ASSIGNMENT_MAX_AGE = 3600
local HAVOC_ASSIGNMENT_MAX_REQUESTS = 2
local HAVOC_ASSIGNMENT_MAX_RANK = 40
local EXPIRED = -math.huge

local _can_fetch_havoc_assignment = function()
    local state_managers = Managers.state
    local game_mode_manager = state_managers and state_managers.game_mode
    local game_mode_name = game_mode_manager and game_mode_manager:game_mode_name()

    return not game_mode_name or game_mode_name == "hub" or game_mode_name == "prologue_hub"
end

local _fetch_local_havoc_assignment = function()
    local havoc_service = Managers.data_service.havoc

    return havoc_service:available_orders():next(function(orders)
        local current_order = nil
        local max_rank = 0

        if type(orders) == "table" then
            for i = 1, #orders do
                local order = orders[i]
                local rank = order.data and tonumber(order.data.rank)

                if rank and max_rank < rank then
                    max_rank = rank
                    current_order = order
                end
            end
        end

        if current_order then
            return {
                rank = max_rank,
                charges = tonumber(current_order.charges),
            }
        end

        return havoc_service:summary():next(function(summary)
            local summary_order = summary and summary.current_order
            local rank = summary_order and tonumber(summary_order.rank)

            return rank and { rank = rank } or nil
        end)
    end)
end

local _fetch_other_havoc_assignment = function(account_id)
    local backend = Managers.backend

    return backend:authenticate():next(function()
        local path = "/data/" .. account_id .. "/havoc/summary"

        return backend:title_request(path, { method = "GET" })
    end):next(function(data)
        local body = data and data.status == 200 and data.body
        local current_order = body and (body.currentOrder or body.current_order)
        local rank = current_order and tonumber(current_order.rank)

        return rank and { rank = rank } or nil
    end)
end

local _is_local_account = function(account_id)
    local player = Managers.player:local_player_safe(1)

    return player and player:account_id() == account_id
end

local _push_presence_key = function(key)
    local presence_manager = Managers.presence

    if presence_manager and type(presence_manager._update_my_presence) == "function" then
        pcall(presence_manager._update_my_presence, presence_manager, { [key] = true })
    end
end

local _publish_havoc_assignment = function(clear)
    -- A late backend response must not count as published while the hook that sends it is off.
    if not clear and not mod:is_enabled() then
        return
    end

    local value = ""
    local assignment = mod._havoc_assignment_local

    if not clear and assignment then
        value = assignment.rank .. ":" .. (assignment.charges or "")
    end

    local published = mod._havoc_assignment_published

    if value == published or (value == "" and published == nil) then
        return
    end

    mod._havoc_assignment_published = value
    _push_presence_key(SHARE_KEY)
end

local _decode_shared_havoc_assignment = function(raw)
    if type(raw) ~= "string" or raw == "" or #raw > SHARE_MAX_BYTES then
        return nil
    end

    local rank, charges = raw:match("^(%d+):(%d?)$")

    rank = tonumber(rank)

    if not rank or rank < 1 or rank > SHARE_MAX_RANK then
        return nil
    end

    return {
        rank = rank,
        charges = tonumber(charges),
    }
end

local _is_same_havoc_assignment = function(a, b)
    if a == b then
        return true
    elseif not a or not b then
        return false
    end

    return a.rank == b.rank and a.charges == b.charges
end

local _update_shared_havoc_assignment = function(presence, account_id)
    if not account_id then
        return
    end

    local raw = presence:_key_value_string(SHARE_KEY)
    local shared_raw = mod._havoc_assignment_shared_raw

    if raw == shared_raw[account_id] then
        return
    end

    shared_raw[account_id] = raw

    local shared = mod._havoc_assignment_shared
    local previous = shared[account_id]
    local assignment = _decode_shared_havoc_assignment(raw)

    shared[account_id] = assignment

    if _is_same_havoc_assignment(previous, assignment) then
        return
    end

    if previous or mod._havoc_assignments[account_id] or mod._havoc_assignment_pending[account_id] then
        mod.desync_all()
    end
end

local _store_havoc_assignment = function(account_id, rank, charges)
    local assignments = mod._havoc_assignments
    local entry = assignments[account_id]
    local changed = false

    if entry then
        changed = entry.rank ~= rank or entry.charges ~= charges
    else
        entry = {}
        assignments[account_id] = entry
        changed = rank ~= nil
    end

    entry.rank = rank
    entry.charges = charges
    entry.fetched_at = _now()

    if _is_local_account(account_id) then
        mod._havoc_assignment_local = rank and entry or nil
        _publish_havoc_assignment()
    end

    if changed then
        mod.debug.dump(entry, "havoc_assignment: " .. account_id)
    end

    return changed
end

local _finish_havoc_assignment_batch = function()
    if next(mod._havoc_assignment_pending) ~= nil then
        return
    end

    local refs = mod._havoc_assignment_refs

    if mod._havoc_assignment_changed then
        for ref in pairs(refs) do
            mod.desynced(ref)
        end
    end

    table.clear(refs)
    mod._havoc_assignment_changed = false
end

local _request_next_havoc_assignment = nil

local _settle_havoc_assignment = function(account_id, assignment, failed)
    local pending = mod._havoc_assignment_pending

    if not pending[account_id] then
        return
    end

    pending[account_id] = nil
    mod._havoc_assignment_active = mod._havoc_assignment_active - 1

    if failed then
        local entry = mod._havoc_assignments[account_id]

        if entry then
            entry.fetched_at = _now()
        else
            mod._havoc_assignments[account_id] = { fetched_at = _now() }
        end
    elseif _store_havoc_assignment(account_id, assignment and assignment.rank, assignment and assignment.charges) then
        mod._havoc_assignment_changed = true
    end

    _request_next_havoc_assignment()
    _finish_havoc_assignment_batch()
end

local _start_havoc_assignment_request = function(account_id)
    mod._havoc_assignment_active = mod._havoc_assignment_active + 1

    local fetch = _is_local_account(account_id) and _fetch_local_havoc_assignment or _fetch_other_havoc_assignment
    local ok, promise = pcall(fetch, account_id)

    if not ok then
        mod.debug.echo("havoc assignment request failed: " .. tostring(promise))
        _settle_havoc_assignment(account_id, nil, true)

        return
    end

    promise:next(function(result)
        _settle_havoc_assignment(account_id, result)
    end):catch(function(e)
        mod.debug.dump(e, "havoc_assignment", 3)
        _settle_havoc_assignment(account_id, nil, true)
    end)
end

_request_next_havoc_assignment = function()
    local queue = mod._havoc_assignment_queue

    while mod._havoc_assignment_active < HAVOC_ASSIGNMENT_MAX_REQUESTS and queue[1] do
        local account_id = table.remove(queue, 1)

        if _can_fetch_havoc_assignment() then
            _start_havoc_assignment_request(account_id)
        else
            mod._havoc_assignment_pending[account_id] = nil
        end
    end
end

local _request_havoc_assignment = function(account_id, ref)
    local pending = mod._havoc_assignment_pending

    if not pending[account_id] then
        if not _can_fetch_havoc_assignment() then
            return
        end

        if not GameParameters.prod_like_backend or not math.is_uuid(account_id) then
            _store_havoc_assignment(account_id, nil, nil)

            return
        end

        local queue = mod._havoc_assignment_queue

        pending[account_id] = true

        if _is_local_account(account_id) then
            table.insert(queue, 1, account_id)
        else
            queue[#queue + 1] = account_id
        end

        _request_next_havoc_assignment()
    end

    if ref and pending[account_id] then
        mod._havoc_assignment_refs[ref] = true
    end
end

local _get_havoc_assignment = function(account_id, ref)
    local shared = mod._havoc_assignment_shared[account_id]

    if shared then
        return shared
    end

    local entry = mod._havoc_assignments[account_id]

    if not entry or _now() - entry.fetched_at >= HAVOC_ASSIGNMENT_TTL then
        _request_havoc_assignment(account_id, ref)
        entry = mod._havoc_assignments[account_id]
    end

    return entry and entry.rank and entry or nil
end

mod.request_local_havoc_assignment = function()
    local player = Managers.player:local_player_safe(1)
    local account_id = player and player:account_id()

    if account_id then
        _get_havoc_assignment(account_id)
    end
end

mod.set_local_havoc_assignment = function(rank, charges)
    local player = Managers.player:local_player_safe(1)
    local account_id = player and player:account_id()

    if account_id and rank then
        _store_havoc_assignment(account_id, rank, charges)
    end
end

mod.expire_havoc_assignment = function(account_id)
    local entry = mod._havoc_assignments[account_id]

    if entry then
        entry.fetched_at = EXPIRED
    end
end

-- Drop long-unused accounts to keep the session cache bounded. Only called in
-- the hub, where pruned entries can be fetched again on demand.
local _prune_havoc_assignments = function()
    local now = _now()
    local assignments = mod._havoc_assignments
    local pending = mod._havoc_assignment_pending
    local player = Managers.player:local_player_safe(1)
    local local_account_id = player and player:account_id()

    for account_id, entry in pairs(assignments) do
        local fetched_at = entry.fetched_at

        if fetched_at ~= EXPIRED and now - fetched_at >= HAVOC_ASSIGNMENT_MAX_AGE
            and not pending[account_id] and account_id ~= local_account_id then
            assignments[account_id] = nil
        end
    end
end

local _get_best_setting = function(base_id, reference)
    local setting_id = base_id .. "_" .. reference
    local setting = mod:get(setting_id)
    local global_setting = mod:get(base_id)

    if setting == "use_global" then
        setting = global_setting
    elseif type(global_setting) == "boolean" then
        setting = setting == "on" and true or false
    end

    return setting
end

-- ############################################################
-- Settings Cache
-- ############################################################

local RESOLVED_SETTING_IDS = {
    "display_style",
    "prioritize_other_levels",
    "level_icon",
    "level_color",
    "enable_account_level",
    "account_level_icon",
    "account_level_color",
    "enable_prestige_level",
    "prestige_level_icon",
    "prestige_level_color",
    "enable_havoc_rank",
    "havoc_rank_icon",
    "havoc_rank_color",
    "enable_havoc_assignment",
    "havoc_assignment_icon",
    "havoc_assignment_color",
    "enable_havoc_assignment_charges",
    "enable_havoc_missions",
    "havoc_missions_icon",
    "havoc_missions_color",
    "separator",
}

local _resolved_settings = {}

local _resolve_settings = function(reference)
    local settings = _resolved_settings[reference] or {}

    settings.enabled = mod:get("enable_" .. reference)

    for i = 1, #RESOLVED_SETTING_IDS do
        local base_id = RESOLVED_SETTING_IDS[i]

        settings[base_id] = _get_best_setting(base_id, reference)
    end

    _resolved_settings[reference] = settings

    return settings
end

local _get_settings = function(reference)
    return _resolved_settings[reference] or _resolve_settings(reference)
end

mod._hub_name_size_addition = { 0, 0 }

local _refresh_settings = function()
    local elements = mod._elements

    for i = 1, #elements do
        _resolve_settings(elements[i])
    end

    mod._player_salvage_style = mod:get("player_salvage_style")
    mod._player_salvage_color = mod:get("player_salvage_color")
    mod._nameplate_display_location = mod:get("nameplate_display_location")
    mod._hub_name_size_addition[1] = mod:get("hub_name_extra_width")
end

_refresh_settings()

-- ############################################################
-- Account Level
-- ############################################################

local ACCOUNT_CHARACTERS_RETRY_DELAY = 30

local _store_account_characters = function(account_id, characters, characters_progression)
    local progression_by_id = {}

    for i = 1, #characters_progression do
        local progression = characters_progression[i]

        progression_by_id[progression.id] = progression
    end

    -- The character list decides which characters exist.
    local list = {}

    for i = 1, #characters do
        local character_id = characters[i].id

        list[i] = {
            id = character_id,
            progression = progression_by_id[character_id],
        }
    end

    local account_characters = mod._account_characters

    account_characters.account_id = account_id
    account_characters.list = list
end

local _request_account_characters = function(account_id)
    local backend_interfaces = Managers.backend.interfaces
    local characters_promise = backend_interfaces.characters:fetch()
    local progression_promise = backend_interfaces.progression:get_entity_type_progression("character")
    local promise = Promise.all(characters_promise, progression_promise)

    mod._account_characters_promise = promise
    mod._account_characters_outdated = false
    mod._fetch_xp_settings()

    promise:next(function(results)
        if mod._account_characters_promise ~= promise then
            return
        end

        local characters, characters_progression = unpack(results, 1, 2)

        _store_account_characters(account_id, characters, characters_progression)
        mod._account_characters_promise = nil
    end):catch(function(e)
        if mod._account_characters_promise ~= promise then
            return
        end

        mod._account_characters_promise = nil
        mod._account_characters_outdated = true
        mod._account_characters_retry_at = _now() + ACCOUNT_CHARACTERS_RETRY_DELAY
        mod.debug.dump(e, "account_characters", 3)
    end)
end

-- mod._self is not enough for the sum: it lacks characters while the character
-- select screen was not open, and it keeps deleted ones.
local _refresh_account_characters = function(account_id)
    if mod._account_characters_promise then
        return
    end

    if not mod._account_characters_outdated and mod._account_characters.account_id == account_id then
        return
    end

    local retry_at = mod._account_characters_retry_at

    if retry_at and _now() < retry_at then
        return
    end

    _request_account_characters(account_id)
end

-- Drops an open request as well: its answer can be outdated, and it is never
-- answered when a sign-out has canceled it.
local _expire_account_characters = function()
    mod._account_characters_promise = nil
    mod._account_characters_outdated = true
end

local _get_character_level = function(character)
    local level = character.level

    if not level then
        local progression = character.progression
        local true_levels = progression and _populate_data(progression)

        -- The game treats a character without progression as level 1.
        level = true_levels and (true_levels.true_level or true_levels.current_level) or 1
    end

    -- The played character is refreshed more often than the list.
    local cached_levels = mod._self[character.id]

    if cached_levels then
        level = math.max(level, cached_levels.true_level or cached_levels.current_level)
    end

    character.level = level

    return level
end

-- Returns the own account and its level, or no level while a part of the sum is missing.
local _read_account_level = function()
    local player = Managers.player:local_player_safe(1)
    local account_id = player and player:account_id()

    if not account_id then
        return nil, nil
    end

    _refresh_account_characters(account_id)

    local account_characters = mod._account_characters

    if account_characters.account_id ~= account_id or table.is_empty(mod._xp_settings) then
        return account_id, nil
    end

    local list = account_characters.list
    local account_level = 0

    for i = 1, #list do
        account_level = account_level + _get_character_level(list[i])
    end

    return account_id, account_level
end

-- ############################################################
-- Shared Numbers
-- ############################################################

-- One whole number per account: the account level and the completed Havoc
-- missions. The own number is read locally and published in the own presence, the
-- numbers of other players come from their presence.

local SHARED_NUMBER_WITHDRAWN = "none"
local SHARED_NUMBER_MAX_DIGITS = 6
local SHARED_NUMBERS_POLL_INTERVAL = 2
local LOCAL_STATS_USER = 1

local _shared_numbers_poll_countdown = 0

-- Returns the own account and its count, or no count while the stats are not loaded.
local _read_havoc_missions = function()
    local stats = Managers.stats
    local user = stats and stats._users[LOCAL_STATS_USER]

    if not user then
        return nil, nil
    end

    -- The stats read as 0 until they are loaded.
    if not user.saved_data or user.state == "pulling" then
        return user.account_id, nil
    end

    return user.account_id, stats:read_user_stat(LOCAL_STATS_USER, "havoc_missions")
end

local ACCOUNT_LEVEL = {
    share_key = "true_level_account_level",
    setting_id = "enable_account_level",
    read_local = _read_account_level,
    shared = mod:persistent_table("account_level_shared"),
}

local HAVOC_MISSIONS = {
    share_key = "true_level_havoc_win_count",
    -- Published by the Havoc Tally add-on. True Level only reads it.
    fallback_share_key = "havoc_tally",
    setting_id = "enable_havoc_missions",
    share_setting_id = "share_havoc_missions",
    read_local = _read_havoc_missions,
    shared = mod:persistent_table("havoc_missions_shared"),
}

local SHARED_NUMBERS = {
    ACCOUNT_LEVEL,
    HAVOC_MISSIONS,
}
local NUM_SHARED_NUMBERS = #SHARED_NUMBERS

-- only read from outside, to check the numbers in the game
mod._shared_numbers = SHARED_NUMBERS

local _desync_shared_number = function(number)
    local elements = mod._elements
    local setting_id = number.setting_id

    for i = 1, #elements do
        local element = elements[i]

        if _get_settings(element)[setting_id] then
            mod._synced[element] = false
        end
    end
end

-- A number without a sharing option is always shared.
local _is_sharing_enabled = function(number)
    local share_setting_id = number.share_setting_id

    return not share_setting_id or mod:get(share_setting_id)
end

local _publish_shared_number = function(number, withdraw)
    local local_value = not withdraw and _is_sharing_enabled(number) and number.local_value
    local value = local_value and tostring(local_value) or nil

    if value == number.published then
        return
    end

    number.published = value or SHARED_NUMBER_WITHDRAWN
    _push_presence_key(number.share_key)
    -- A withdrawn key is sent once and then left out of later presence streams.
    number.published = value
end

local _publish_shared_numbers = function(withdraw)
    for i = 1, NUM_SHARED_NUMBERS do
        _publish_shared_number(SHARED_NUMBERS[i], withdraw)
    end
end

local _update_local_number = function(number)
    local account_id, value = number.read_local()

    -- A number that is not known right now keeps its last value for the same account.
    if account_id == number.account_id and (value == nil or value == number.local_value) then
        return
    end

    number.local_value = value
    number.account_id = account_id
    _publish_shared_number(number)
    _desync_shared_number(number)
end

local _decode_shared_number = function(raw)
    if type(raw) ~= "string" or #raw > SHARED_NUMBER_MAX_DIGITS or not raw:match("^%d+$") then
        return nil
    end

    return tonumber(raw)
end

local _update_shared_number = function(number, presence, account_id, is_level_known)
    local value = _decode_shared_number(presence:_key_value_string(number.share_key))
    local fallback_share_key = number.fallback_share_key

    if not value and fallback_share_key then
        value = _decode_shared_number(presence:_key_value_string(fallback_share_key))
    end

    local shared = number.shared
    local previous = shared[account_id]

    if value == previous then
        return
    end

    shared[account_id] = value

    -- A level that was unknown until now has not been drawn without the number.
    if previous or is_level_known then
        _desync_shared_number(number)
    end
end

local _update_shared_numbers = function(presence, account_id, is_level_known)
    local entry = presence._immaterium_entry

    -- A newer presence replaces the whole entry, so each entry is read only once.
    if not account_id or entry == presence.tl_shared_numbers_entry then
        return
    end

    presence.tl_shared_numbers_entry = entry

    for i = 1, NUM_SHARED_NUMBERS do
        _update_shared_number(SHARED_NUMBERS[i], presence, account_id, is_level_known)
    end
end

local _get_shared_number = function(number, account_id)
    if account_id == number.account_id then
        return number.local_value
    end

    return number.shared[account_id]
end

local string_find = string.find
local string_gsub = string.gsub
local string_match = string.match
local string_sub = string.sub

-- Returns the next non-empty line starting at init, and the position after it.
local _line_at = function(text, init)
    local line_start = string_find(text, "[^\n]", init)

    if not line_start then
        return nil
    end

    local line_end = string_find(text, "\n", line_start, true)

    if line_end then
        return string_sub(text, line_start, line_end - 1), line_end + 1
    end

    return string_sub(text, line_start), nil
end

local _has_title = function(text)
    local first_line, next_init = _line_at(text, 1)
    local second_line = next_init and _line_at(text, next_init)

    return second_line ~= nil, first_line, second_line
end

local _apply_color_to_text = function(color_code, text)
    local c = Color[color_code](255, true)
    local color_prefix = string.format("{#color(%s,%s,%s)}", c[2], c[3], c[4])

    return color_prefix .. text .. "{#reset()}"
end

local levels = {
    {
        key = "level",
        symbol_key = "level_custom",
        color_id = "level_color",
        val = ""
    },
    {
        key = "account_level",
        symbol_key = "account_level_custom",
        color_id = "account_level_color",
        val = ""
    },
    {
        key = "prestige_level",
        symbol_key = "prestige_level_custom",
        color_id = "prestige_level_color",
        val = ""
    },
    {
        key = "havoc_rank",
        symbol_key = "havoc_rank_custom",
        color_id = "havoc_rank_color",
        val = ""
    },
    {
        key = "havoc_assignment",
        symbol_key = "havoc_assignment_custom",
        color_id = "havoc_assignment_color",
        val = "",
        merged = false
    },
    {
        key = "havoc_missions",
        symbol_key = "havoc_missions_custom",
        color_id = "havoc_missions_color",
        val = ""
    }
}

local _init_levels = function()
    for i = 1, #levels do
        local level = levels[i]

        level.val = ""
        level.merged = false
    end
end

local level_texts = {}
local level_separator = " "

local _concat_levels = function(settings)
    local len = #levels
    local separator = settings.separator

    table.clear(level_texts)
    level_separator = separator

    for i = 1, len do
        local level = levels[i]
        local val = level.val

        if val ~= "" then
            local symbol = mod.get_symbol(level.symbol_key)
            local level_text = nil

            if level.merged then
                level_text = symbol
            elseif symbol ~= "" then
                level_text = val .. separator .. symbol
            else
                level_text = tostring(val)
            end

            if level_text ~= "" then
                local color_code = settings[level.color_id]

                if color_code and color_code ~= "default" and Color[color_code]then
                    level_text = _apply_color_to_text(color_code, level_text)
                end

                if level.merged then
                    level_texts[#level_texts] = level_texts[#level_texts] .. separator .. level_text
                else
                    level_texts[#level_texts + 1] = level_text
                end
            end
        end
    end

    return table.concat(level_texts, separator)
end

mod.get_level_texts = function()
    return level_texts, level_separator
end

local _trim_added_levels = function(text)
    -- Color markup can make the appended level suffix start with "{#color...}"
    -- instead of a digit, so strip both plain and colored variants.
    text = text:gsub("%s+%-%s+%d.*", "")
    text = text:gsub("%s+%-%s+{#.-}%d.+", "")

    return text
end

local NAME_AND_LEVEL_FORMAT = "loc_social_menu_character_name_format"
local NAME_AND_LEVEL_SAMPLE = {
    character_level = "\1",
    character_name = "\2",
}
local LEVEL_FIRST_PATTERN = "^%d+ " .. mod._symbols.level

local _localized_level_pattern = nil

local _resolve_localized_level_pattern = function()
    local sample = Localize(NAME_AND_LEVEL_FORMAT, true, NAME_AND_LEVEL_SAMPLE)

    if sample == "" then
        return nil
    end

    local name_start, name_end = string_find(sample, "\2", 1, true)

    if not name_start then
        return false
    end

    local before = string_sub(sample, 1, name_start - 1)
    local level_first = string_find(before, "\1", 1, true) ~= nil
    local token = level_first and string_match(before, "^(.-)%s*$") or string_match(string_sub(sample, name_end + 1), "^%s*(.*)$")

    if not string_find(token, "\1", 1, true) then
        return false
    end

    local pattern = string_gsub((string_gsub(token, "[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")), "\1", "%%d+")

    pattern = level_first and "^" .. pattern or pattern .. "$"

    return pattern ~= LEVEL_FIRST_PATTERN and pattern
end

local _replace_level = function(text, true_levels, reference, need_adding)
    _init_levels()

    local settings = _get_settings(reference)

    mod._symbols.level_custom = settings.level_icon
    mod._symbols.prestige_level_custom = settings.prestige_level_icon
    mod._symbols.havoc_rank_custom = settings.havoc_rank_icon

    local display_style = settings.display_style
    local show_prestige = settings.enable_prestige_level
    local show_havoc_rank = settings.enable_havoc_rank
    local show_havoc_assignment = settings.enable_havoc_assignment
    local disable_normal_level = settings.prioritize_other_levels
    local current_level = true_levels.current_level
    local additional_level = true_levels.additional_level
    local true_level = true_levels.true_level
    local prestige = true_levels.prestige
    local havoc_rank = true_levels.havoc_rank
    local level_icon = mod.get_symbol()
    local suffix = " " .. level_icon
    local has_title, player_name, title = _has_title(text)

    if has_title then
        text = player_name
    else
        text = text:gsub("\n", "")
    end

    if need_adding then
        text = _trim_added_levels(text)
    end

    if display_style ~= "none" then
        if display_style == "total" and true_level then
            levels[1].val = true_level
        elseif display_style == "separate" and additional_level then
            levels[1].val = current_level .. " (+" .. additional_level .. ")"
        else -- default
            levels[1].val = current_level
        end
    end

    if settings.enable_account_level then
        local account_id = true_levels.account_id
        local account_level = account_id and _get_shared_number(ACCOUNT_LEVEL, account_id)

        if account_level and account_level > 0 then
            mod._symbols.account_level_custom = settings.account_level_icon
            levels[2].val = account_level
        end
    end

    if show_prestige and prestige then
        levels[3].val = prestige
    end

    if show_havoc_rank then
        local account_id = true_levels.account_id

        if havoc_rank then
            levels[4].val = havoc_rank
        elseif account_id and true_level and not mod._havoc_promises[account_id] then
            local promise = Managers.data_service.havoc:havoc_rank_cadence_high(account_id)

            promise:next(function(rank)
                mod._havoc_promises[account_id] = nil
                true_levels.havoc_rank = rank
            end)

            mod._havoc_promises[account_id] = true
        end
    end

    if show_havoc_assignment and true_level then
        local account_id = true_levels.account_id
        local assignment = account_id and _get_havoc_assignment(account_id, reference)

        if assignment then
            local assignment_text = assignment.rank
            local charges_symbol = nil

            if settings.enable_havoc_assignment_charges and assignment.rank < HAVOC_ASSIGNMENT_MAX_RANK then
                charges_symbol = HAVOC_CHARGE_SYMBOLS[assignment.charges]
            end

            if charges_symbol then
                assignment_text = assignment_text .. settings.separator .. charges_symbol
            else
                levels[5].merged = tonumber(levels[4].val) == assignment.rank
            end

            mod._symbols.havoc_assignment_custom = settings.havoc_assignment_icon
            levels[5].val = assignment_text
        end
    end

    if settings.enable_havoc_missions then
        local account_id = true_levels.account_id
        local havoc_missions = account_id and _get_shared_number(HAVOC_MISSIONS, account_id)

        if havoc_missions and havoc_missions > 0 then
            mod._symbols.havoc_missions_custom = settings.havoc_missions_icon
            levels[6].val = havoc_missions
        end
    end

    if (levels[3].val ~= "" or levels[4].val ~= "" or levels[5].val ~= "") and disable_normal_level then
        levels[1].val = ""
    end

    local levels_text = _concat_levels(settings)
    local localized_pattern = _localized_level_pattern

    if localized_pattern == nil then
        localized_pattern = _resolve_localized_level_pattern()
        _localized_level_pattern = localized_pattern
    end

    if need_adding and levels_text ~= "" then
        text = text .. " - " .. levels_text
    elseif localized_pattern and not need_adding and not string_find(text, LEVEL_FIRST_PATTERN) and string_find(text, localized_pattern) then
        if levels_text == "" or not string_find(levels_text, level_icon, 1, true) or not string_find(text, levels_text, 1, true) then
            text = string_gsub(text, localized_pattern, levels_text)
        end
    elseif levels_text == "" or not string.find(levels_text, suffix, 1, true) or not string.find(text, levels_text, 1, true) then
        text = text:gsub("%d+" .. suffix, levels_text)
    end

    if title then
        text = text .. "\n" .. title
    end

    return text
end

mod.replace_level = function(text, true_levels, reference, need_adding)
    mod.debug.profile_start("true_level_replace_level")

    local result = _replace_level(text, true_levels, reference, need_adding)

    mod.debug.profile_stop("true_level_replace_level")

    return result
end

local SINGLE_LINE_FONT_PERCENT = 80
local WRAP_FONT_PERCENT = 70
local MIN_WRAP_FONT_SIZE = 10

local _scaled_font_size = function(font_size, percent)
    return math.floor(font_size * percent / 100)
end

local _text_width = function(ui_renderer, text, font_type, font_size)
    local width = UIRenderer.text_size(ui_renderer, text, font_type, font_size)

    return width
end

local _split_levels = function(text, levels_text)
    if not levels_text or levels_text == "" then
        return nil
    end

    local level_start, level_end = string.find(text, levels_text, 1, true)

    if not level_start then
        return nil
    end

    local before = string.gsub(string.sub(text, 1, level_start - 1), "[%s%-]+$", "")
    local after = string.match(string.sub(text, level_end + 1), "^%s*(.-)%s*$")

    if before == "" and after ~= "" then
        return levels_text, after
    elseif before ~= "" then
        -- French puts the name first, so text appended by other mods follows the levels.
        return before, string.match(string.sub(text, level_start), "^(.-)%s*$")
    end

    return nil
end

mod.fit_name = function(ui_renderer, text, levels_text, style, max_width)
    local default_font_size = style.tl_default_font_size or style.font_size
    local font_type = style.font_type
    local first_line, second_line = _split_levels(text, levels_text)
    local min_font_size = _scaled_font_size(default_font_size, first_line and SINGLE_LINE_FONT_PERCENT or WRAP_FONT_PERCENT)
    local font_size = default_font_size
    local width = _text_width(ui_renderer, text, font_type, font_size)
    local shift = 0

    style.tl_default_font_size = default_font_size

    while width > max_width and font_size > min_font_size do
        font_size = font_size - 1
        width = _text_width(ui_renderer, text, font_type, font_size)
    end

    if width > max_width and first_line then
        font_size = _scaled_font_size(default_font_size, WRAP_FONT_PERCENT)

        while font_size > MIN_WRAP_FONT_SIZE
            and math.max(_text_width(ui_renderer, first_line, font_type, font_size), _text_width(ui_renderer, second_line, font_type, font_size)) > max_width do
            font_size = font_size - 1
        end

        text = first_line .. "\n" .. second_line
        shift = (2 * font_size - default_font_size) * (style.line_spacing or 1)
    end

    style.font_size = font_size

    local offset = style.offset

    if offset[2] ~= style.tl_offset_y then
        style.tl_base_offset_y = offset[2]
    end

    offset[2] = style.tl_base_offset_y - shift
    style.tl_offset_y = offset[2]

    return text
end

mod.get_true_levels = function(character_id)
    if character_id then
        if mod._self[character_id] then
            return mod._self[character_id], true
        elseif mod._others[character_id] then
            return mod._others[character_id], false
        end
    end

    return nil
end

mod.get_symbol = function(key)
    key = key or "level"

    return mod._symbols[key]
end

mod.is_enabled_feature = function(ref)
    return mod:is_enabled() and _get_settings(ref).enabled
end

mod.should_replace = function(ref)
    if mod.is_enabled_feature(ref) and not mod._synced[ref] then
        return true
    end

    return false
end

local _wru = nil
local _wru_setting_ids = {}
local _wru_was_enabled = nil

local _get_wru = function()
    if not _wru then
        _wru = get_mod("who_are_you")
    end

    return _wru
end

mod.is_wru_enabled = function(key)
    local wru = _get_wru()

    if not wru or not wru:is_enabled() then
        return false
    end

    local setting_id = _wru_setting_ids[key]

    if not setting_id then
        setting_id = "enable_" .. key
        _wru_setting_ids[key] = setting_id
    end

    return wru:get(setting_id) and true or false
end

mod.is_ready = function(target)
    return not target.tl_modified
end

mod.clear_cache = function ()
    table.clear(mod._others)
end

mod.synced = function(ref)
    mod._synced[ref] = true
end

mod.desynced = function(ref)
    mod._synced[ref] = false
end

mod.desync_all = function()
    local elements = mod._elements

    for i = 1, #elements do
        mod._synced[elements[i]] = false
    end
end

mod.desync_all()

-- ############################################################
-- Load Files
-- ############################################################

for _, element in ipairs(mod._elements) do
    local path = "true_level/scripts/mods/true_level/elements/" .. element

    mod:io_dofile(path)
end

mod:io_dofile("true_level/scripts/mods/true_level/true_level_debug")

-- ############################################################
-- Get Character Progression
-- ############################################################

local _refresh_havoc_clearance = function(presence, true_levels)
    if not true_levels.true_level then
        return
    end

    local havoc_rank_cadence_high = presence:havoc_rank_cadence_high()

    if havoc_rank_cadence_high and havoc_rank_cadence_high ~= true_levels.havoc_rank then
        true_levels.havoc_rank = havoc_rank_cadence_high
        mod.desync_all()
    end
end

mod:hook_safe(CLASS.PresenceEntryImmaterium, "update_with", function(self, new_entry)
    local key_values = new_entry.key_values
    local character_profile = key_values and key_values.character_profile
    local character_id = key_values and key_values.character_id and key_values.character_id.value
    local cache = mod._others
    local cached_levels = character_id and cache[character_id]

    if cached_levels then
        _refresh_havoc_clearance(self, cached_levels)
    end

    if character_profile and character_id and not cache[character_id] then
        local backend_profile_data = ProfileUtils.process_backend_body(cjson.decode(character_profile.value))
        local backend_progression = backend_profile_data.progression
        local havoc_rank_cadence_high = self:havoc_rank_cadence_high()

        mod.cache_true_levels(cache, character_id, backend_progression, havoc_rank_cadence_high, new_entry.account_id)
        mod.debug.echo(backend_profile_data.character.name .. ": " .. character_id)
    end

    if key_values then
        _update_shared_havoc_assignment(self, new_entry.account_id)
        _update_shared_numbers(self, new_entry.account_id, cached_levels ~= nil)
    end
end)

-- ############################################################
-- Share Havoc Assignment And Numbers
-- ############################################################

mod:hook(CLASS.PresenceEntryMyself, "create_key_values", function(func, self, white_list)
    local key_values = func(self, white_list)
    local published = mod._havoc_assignment_published

    if published and (not white_list or white_list[SHARE_KEY]) then
        key_values[SHARE_KEY] = published
    end

    for i = 1, NUM_SHARED_NUMBERS do
        local number = SHARED_NUMBERS[i]
        local published_number = number.published
        local share_key = number.share_key

        if published_number and (not white_list or white_list[share_key]) then
            key_values[share_key] = published_number
        end
    end

    return key_values
end)

-- ############################################################
-- Remove Cached Progression
-- ############################################################

local _is_in_hub = function()
    local game_mode_manager = Managers.state.game_mode
    local game_mode_name = game_mode_manager and game_mode_manager:game_mode_name()

    return game_mode_name == "hub"
end

mod:hook_safe("UIHud", "init", function(self)
    mod._is_in_hub = _is_in_hub()

    if mod._is_in_hub then
        _prune_havoc_assignments()
    end

    mod.request_local_havoc_assignment()
end)

mod.on_game_state_changed = function(status, state_name)
    if status == "enter" then
        _reset_xp_retry()
    end

    -- Characters are created and deleted in the main menu, and an error signs the player out.
    if state_name == "StateMainMenu" and status == "exit" or state_name == "StateError" and status == "enter" then
        _expire_account_characters()
    end

    if state_name == "StateGameplay" and status == "exit" and mod._is_in_hub then
        mod.clear_cache()
        mod._is_in_hub = false
        mod.debug.echo("Cache Cleared")
    end
end

mod.on_setting_changed = function(id)
    mod._debug_mode = mod:get("enable_debug_mode")
    _refresh_settings()
    mod._is_in_hub = _is_in_hub()

    -- While the mod is off, the hook that sends the numbers is off too.
    if mod:is_enabled() then
        _publish_shared_numbers()
    end

    mod.desync_all()
end

mod.update = function(dt)
    local xp_retry_at = mod._xp_retry_at

    if xp_retry_at and _now() >= xp_retry_at then
        mod._xp_retry_at = nil
        mod._fetch_xp_settings()
    end

    local wru = _get_wru()
    local wru_enabled = wru and wru:is_enabled() or false

    if wru_enabled ~= _wru_was_enabled then
        if _wru_was_enabled ~= nil then
            mod.desync_all()
        end

        _wru_was_enabled = wru_enabled
    end

    _shared_numbers_poll_countdown = _shared_numbers_poll_countdown - dt

    if _shared_numbers_poll_countdown <= 0 then
        _shared_numbers_poll_countdown = SHARED_NUMBERS_POLL_INTERVAL

        if mod:is_enabled() then
            for i = 1, NUM_SHARED_NUMBERS do
                _update_local_number(SHARED_NUMBERS[i])
            end
        end
    end
end

mod.on_enabled = function()
    mod._is_in_hub = _is_in_hub()
    _expire_account_characters()
    _publish_havoc_assignment()
    _publish_shared_numbers()
    mod.desync_all()
end

mod.on_disabled = function()
    -- DMF has already switched the hooks off here, but this one adds the values
    -- to the presence update that withdraws them.
    mod:hook_enable(CLASS.PresenceEntryMyself, "create_key_values")
    _publish_havoc_assignment(true)
    _publish_shared_numbers(true)
    mod:hook_disable(CLASS.PresenceEntryMyself, "create_key_values")
    mod.restore_party_invite()
end
