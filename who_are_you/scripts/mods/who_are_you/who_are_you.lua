local mod = get_mod("who_are_you")

mod._info = {
    title = "Who Are You",
    author = "Zombine",
    date = "2027/01/01",
    version = "3.12.0",
}
mod:info("Version " .. mod._info.version)

local NumericUI = get_mod("NumericUI")
local ProfileUtils = require("scripts/utilities/profile_utils")
local TextUtils = require("scripts/utilities/ui/text")
local UISettings = require("scripts/settings/ui/ui_settings")
local math_huge = math.huge
local math_min = math.min
local pairs = pairs
local string_find = string.find
local string_format = string.format
local string_gsub = string.gsub
local string_match = string.match
local string_sub = string.sub
local ICONS = {
    steam = "\xEE\x81\xAB",
    xbox = "\xEE\x81\xAC",
    psn = "\xEE\x81\xB1",
    ps5 = "\xEE\x81\xB1",
    unknown = "\xEE\x81\xAF"
}
-- distinct glyphs of ICONS (psn and ps5 share one)
local ICON_GLYPHS = {
    ICONS.steam,
    ICONS.xbox,
    ICONS.psn,
    ICONS.unknown,
}
local NUM_ICONS = #ICON_GLYPHS

-- archetype name -> "<class icon> ", built once so chat names need no new prefix strings
local ARCHETYPE_ICON_PREFIXES = {}

for archetype_name, glyph in pairs(UISettings.archetype_font_icon) do
    ARCHETYPE_ICON_PREFIXES[archetype_name] = glyph .. " "
end

-- resolution state of an account name
local STATE_UNRESOLVED = "unresolved" -- no usable name yet
local STATE_TENTATIVE = "tentative" -- usable, but the platform or platform username may still change it
local STATE_RESOLVED = "resolved"

-- seconds between lookups of a queued account, doubled after each lookup up to the max
local UNRESOLVED_RETRY_DELAY = 0.1
local UNRESOLVED_MAX_RETRY_DELAY = 0.5
local TENTATIVE_RETRY_DELAY = 0.5
local TENTATIVE_MAX_RETRY_DELAY = 4
-- unresolved accounts are dropped once nothing has asked for them for this long
local UNRESOLVED_EXPIRY = 10
-- tentative names are refined for this long, and rest at least as long before being refined again
local TENTATIVE_EXPIRY = 30

-- ref -> "enable_<ref>" setting id, e.g. nameplate -> enable_nameplate
local ENABLE_SETTING_IDS = {}
-- ref -> "platform_icon_<ref>" setting id
local ICON_SETTING_IDS = {}

for i = 1, #mod.modified_elements do
    local element = mod.modified_elements[i]
    local ref = string_sub(element, 2)

    ENABLE_SETTING_IDS[ref] = "enable" .. element
    ICON_SETTING_IDS[ref] = "platform_icon" .. element
end

mod._account_names = mod:persistent_table("account_names")

-- id -> resolution record of every account that was looked up
local _resolutions = {}
-- id -> resolution record of the accounts that are still being looked up
local _queue = {}

mod._resolutions = _resolutions
mod._queue = _queue

-- settings read every frame are cached here instead of calling mod:get
local _enabled = {}
-- ref -> platform icon setting of that target, with the global one already filled in
local _icon_styles = {}
local _chat_archetype_icon = false
-- bumped whenever a setting changes, so names built from uncached settings get rebuilt
local _settings_revision = 0

local _refresh_settings = function()
    mod.current_style = mod:get("display_style")
    _chat_archetype_icon = mod:get("chat_archetype_icon")

    for ref, setting_id in pairs(ENABLE_SETTING_IDS) do
        _enabled[ref] = mod:get(setting_id)
    end

    local global_icon_style = mod:get("platform_icon")

    for ref, setting_id in pairs(ICON_SETTING_IDS) do
        local icon_style = mod:get(setting_id)

        _icon_styles[ref] = icon_style ~= "use_global" and icon_style or global_icon_style
    end

    _settings_revision = _settings_revision + 1
end

_refresh_settings()

-- bumped whenever a cached name changes, so rendered names get rebuilt
local _name_revision = 0
-- seconds summed from update's dt (DMF passes no t)
local _clock = 0
-- earliest next_check in the queue
local _next_check = math_huge

-- ##############################
-- Manage Account Names
-- ##############################

local _get_record = function(id)
    local record = _resolutions[id]

    if not record then
        record = {
            state = STATE_UNRESOLVED,
            next_check = 0,
            retry_delay = UNRESOLVED_RETRY_DELAY,
            expires_at = 0,
            rest_until = 0,
            -- measurements for tuning the delays, see debug_who_are_you
            requested_at = _clock,
            checks = 0,
        }
        _resolutions[id] = record
    end

    return record
end

local _schedule = function(record, delay)
    local next_check = _clock + delay

    record.next_check = next_check

    if next_check < _next_check then
        _next_check = next_check
    end
end

-- (re)starts looking up an account from the shortest retry delay
local _enqueue = function(id, record, state)
    local is_tentative = state == STATE_TENTATIVE

    record.state = state
    record.retry_delay = is_tentative and TENTATIVE_RETRY_DELAY or UNRESOLVED_RETRY_DELAY
    record.expires_at = _clock + (is_tentative and TENTATIVE_EXPIRY or UNRESOLVED_EXPIRY)
    _queue[id] = record
end

local _clear_queue = function()
    table.clear(_queue)
    _next_check = math_huge
end

-- checks the name itself: vanilla builds "<icon> <name>", and the icon may still be unresolved
-- or wrapped in other mods' markup, so a placeholder name is recognized by the end of the string
mod.is_unknown = function(account_name)
    return account_name == "N/A" or account_name == "[unknown]"
        or string_sub(account_name, -4) == " N/A" or string_sub(account_name, -10) == " [unknown]"
end

mod.account_name = function(id)
    if not id then
        return nil
    end

    local account_name = mod._account_names[id]

    if account_name then
        local record = _resolutions[id]

        -- a tentative name that is shown again after resting gets refined again
        if record and record.state == STATE_TENTATIVE and not _queue[id] and _clock >= record.rest_until then
            _enqueue(id, record, STATE_TENTATIVE)
            _schedule(record, 0)
        end

        if mod:get("hide_identifier_tag") then
            account_name = account_name:gsub("#%d+$", "")
        end
    else
        local record = _queue[id]

        if record then
            -- still asked for, so it stays queued
            record.expires_at = _clock + UNRESOLVED_EXPIRY
        else
            record = _get_record(id)
            _enqueue(id, record, STATE_UNRESOLVED)
            _schedule(record, 0)
        end
    end

    return account_name
end

-- tentative names stay queued so they can be refined later
mod.set_account_name = function(id, name, is_tentative)
    local record = _get_record(id)

    mod._account_names[id] = name

    if not record.cached_at then
        record.cached_at = _clock
        record.first_name_after = _clock - record.requested_at
    end

    if is_tentative then
        if record.state ~= STATE_TENTATIVE then
            _enqueue(id, record, STATE_TENTATIVE)
            _schedule(record, record.retry_delay)
        end
    else
        record.state = STATE_RESOLVED
        record.final_name_after = _clock - record.requested_at
        _queue[id] = nil
    end
end

mod.clear_account_names = function()
    for id, _ in pairs(mod._account_names) do
        mod._account_names[id] = nil
    end

    table.clear(_resolutions)
    _clear_queue()
end

-- vanilla is still resolving the platform or the platform username
local _is_tentative = function(player_info)
    local icon = player_info:platform_icon()

    -- plain find, since other mods may wrap the icon in markup
    if not icon or string_find(icon, ICONS.unknown, 1, true) then
        return true
    end

    local presence_manager = Managers.presence

    if not presence_manager then
        return true
    end

    local myself = presence_manager:presence_entry_myself()
    local platform = player_info:platform()

    if myself and platform == myself:platform() then
        return presence_manager:get_requested_platform_username(platform, player_info:platform_user_id()) == nil
    end

    return false
end

local _resolve = function(account_id, record, social)
    record.checks = record.checks + 1

    local player_info = social:get_player_info_by_account_id(account_id)

    if player_info then
        local account_name = player_info:user_display_name()

        if not mod.is_unknown(account_name) then
            local cached_name = mod._account_names[account_id]

            if cached_name and cached_name ~= account_name then
                _name_revision = _name_revision + 1
            end

            mod.set_account_name(account_id, account_name, _is_tentative(player_info))
            --mod:echo(player_info:character_name() .. ": " .. account_name)
        end
    end
end

-- only accounts whose retry is due are looked up, so idle frames cost a single compare
mod.update = function(dt)
    local clock = _clock + dt

    _clock = clock

    if clock < _next_check then
        return
    end

    local data_service = Managers.data_service
    local social = data_service and data_service.social

    if not social then
        return
    end

    local queue = _queue
    local next_check = math_huge

    for account_id, record in pairs(queue) do
        local record_next_check = record.next_check

        if record_next_check <= clock then
            if clock >= record.expires_at then
                queue[account_id] = nil
                record.rest_until = clock + TENTATIVE_EXPIRY
            else
                _resolve(account_id, record, social)

                if queue[account_id] then
                    local retry_delay = record.retry_delay
                    local max_retry_delay = record.state == STATE_TENTATIVE and TENTATIVE_MAX_RETRY_DELAY or UNRESOLVED_MAX_RETRY_DELAY

                    record_next_check = clock + retry_delay
                    record.next_check = record_next_check
                    record.retry_delay = math_min(retry_delay * 2, max_retry_delay)
                end
            end
        end

        if queue[account_id] and record_next_check < next_check then
            next_check = record_next_check
        end
    end

    _next_check = next_check
end

-- change cross platform icon to acutual platform icons (experimental)
-- own and unrecognized platforms are left to vanilla

mod:hook("PresenceEntryImmaterium", "platform_icon", function(func, self, in_platform, ...)
    local platform = self._immaterium_entry.platform

    if platform == "" then
        platform = in_platform
    end

    local icon = platform ~= self._my_own_platform and ICONS[platform]

    if icon then
        return icon
    end

    return func(self, in_platform, ...)
end)

-- a presence update brings the account name and requests the platform username,
-- so a pending account is looked up right away instead of waiting for its retry

mod:hook_safe("PresenceEntryImmaterium", "update_with", function(self, new_entry)
    local account_id = new_entry.account_id
    local record = account_id and _resolutions[account_id]

    if not record then
        return
    end

    local state = record.state

    if state == STATE_TENTATIVE then
        _enqueue(account_id, record, state)
    elseif state == STATE_UNRESOLVED and _queue[account_id] then
        record.retry_delay = UNRESOLVED_RETRY_DELAY
    else
        return
    end

    _schedule(record, 0)
end)

-- ##############################
-- Modify Display Names
-- ##############################

local _is_myself = function(account_id)
    local player = Managers.player:local_player(1)
    local player_account_id = player and player:account_id()

    return account_id == player_account_id
end

local _format_inline_code = function(property, value)
    return string_format("{#%s(%s)}", property, value)
end

-- Color Selection wraps character names as "{#color(r,g,b)}<name>{#reset()}", but only where its settings
-- color them. So the name itself tells the player color, whatever the load order.
-- returns the bare name and its color tag, or an unwrapped name as it is and nil
local function _split_player_color(name)
    local color_tag, bare_name = string_match(name, "^({#color%([^)]*%)})(.*){#reset%(%)}$")

    if not color_tag then
        return name, nil
    end

    -- the player's own name in chat is wrapped twice
    bare_name = _split_player_color(bare_name)

    -- not one color for the whole name
    if string_find(bare_name, "{#", 1, true) then
        return name, nil
    end

    return bare_name, color_tag
end

-- vanilla builds "<icon> <name>", and the icon can be wrapped in markup (PlayStation's own icon, other mods)
-- returns the bare icon and the name without it, or nil and the name as it is
local _split_platform_icon = function(account_name)
    for i = 1, NUM_ICONS do
        local icon = ICON_GLYPHS[i]
        local icon_start, icon_end = string_find(account_name, icon, 1, true)

        if icon_start then
            local text_before = string_sub(account_name, 1, icon_start - 1)
            local text_behind = string_sub(account_name, icon_end + 1)
            local name = string_match(text_behind, "^{# *reset%(%)}(.*)$")

            -- a reset tag right behind the icon means that the tags in front of it are only for the icon
            if name then
                local other_text, tag = string_match(text_before, "^(.*)({#[^}]*})$")

                while tag and not string_find(tag, "reset", 1, true) do
                    text_before = other_text
                    other_text, tag = string_match(text_before, "^(.*)({#[^}]*})$")
                end

                text_behind = name
            end

            return icon, text_before .. (string_gsub(text_behind, "^ ", ""))
        end
    end

    return nil, account_name
end

-- tags don't nest, so they are repeated wherever something ends them early: behind a reset tag in the text
-- (a platform icon with its own color), and between a colored character name and any text behind it, where
-- Color Selection puts a reset tag on nameplates
local _repeat_tags = function(text, tags, character_name)
    text = string_gsub(text, "{# *reset%(%)}", "%0" .. tags)

    if not character_name then
        return text
    end

    local _, name_end = string_find(text, character_name, 1, true)

    if name_end and name_end < #text then
        text = string_sub(text, 1, name_end) .. tags .. string_sub(text, name_end + 1)
    end

    return text
end

local _apply_player_color = function(name, color_tag, character_name)
    if not color_tag then
        return name
    end

    return color_tag .. _repeat_tags(name, color_tag, character_name) .. "{#reset()}"
end

-- the sub name takes its custom color, else the player color: a character name always, an account name if enabled
local _apply_style = function(name, ref, color_tag, character_name)
    local suffix = ""
    local tags = ""

    if ref and mod:get("enable_override_" .. ref) then
        suffix = "_" .. ref
    end

    if mod:get("enable_custom_size" .. suffix) then
        local size = mod:get("sub_name_size" .. suffix)

        tags = _format_inline_code("size", size)
    end

    local custom_color = mod:get("enable_custom_color" .. suffix) and mod:get("custom_color" .. suffix)

    if custom_color and Color[custom_color] then
        local c = Color[custom_color](255, true)
        local rgb = string_format("%s,%s,%s", c[2], c[3], c[4])

        tags = _format_inline_code("color", rgb) .. tags
    elseif color_tag and (mod.current_style == "account_first" or mod:get("enable_player_color" .. suffix)) then
        tags = color_tag .. tags
    end

    name = _repeat_tags(string_format(" (%s)", name), tags, color_tag and character_name)

    return tags .. name .. "{#reset()}"
end

local modify_character_name = function(name, account_name, account_id, ref)
    local display_style = mod.current_style
    local icon_style = _icon_styles[ref]
    local character_name, color_tag = _split_player_color(name)

    name = character_name

    -- "account_only" is how vanilla builds the account name
    if icon_style ~= "account_only" then
        local icon

        icon, account_name = _split_platform_icon(account_name)

        if icon and icon_style == "character_only" then
            name = icon .. " " .. name
        end
    end

    if display_style == "character_only" or (not mod:get("enable_display_self") and _is_myself(account_id)) then
        name = _apply_player_color(name, color_tag, character_name)
    elseif display_style == "account_only" then
        name = _apply_player_color(account_name, color_tag, character_name)
    elseif display_style == "character_first" then
        name = _apply_player_color(name, color_tag, character_name) .. _apply_style(account_name, ref, color_tag, character_name)
    elseif display_style == "account_first" then
        name = _apply_player_color(account_name, color_tag, character_name) .. _apply_style(name, ref, color_tag, character_name)
    end

    return name
end

-- Chat

-- the sender's class icon prefix, or nil for a blocked sender or an unknown class
local _archetype_icon_prefix = function(player_info)
    if not player_info or player_info:is_blocked() then
        return nil
    end

    local profile = player_info:profile()
    local archetype = profile and profile.archetype

    return archetype and ARCHETYPE_ICON_PREFIXES[archetype.name]
end

-- Color Selection can show the player's own messages as "You" or with the account name
local _is_own_name_replaced = function(player_info, name)
    if not player_info or not player_info:is_own_player() then
        return false
    end

    return _split_player_color(name) ~= _split_player_color(player_info:character_name())
end

-- vanilla also uses this for the join and leave notices; the player's own messages don't go through it
local _modify_chat_name = function(func, self, participant)
    local character_name = func(self, participant)

    if not character_name or character_name == "" then
        return character_name
    end

    local player_info = self:_find_participant_player_info(participant)

    if _is_own_name_replaced(player_info, character_name) then
        return character_name
    end

    local name = character_name

    if _enabled.chat then
        local account_id = participant.account_id
        local account_name = mod.account_name(account_id)

        if account_name then
            name = modify_character_name(character_name, account_name, account_id, "chat")
        end
    end

    -- independent of the chat target, so class icons can be shown without account names
    if _chat_archetype_icon then
        local prefix = _archetype_icon_prefix(player_info)

        if prefix then
            local _, color_tag = _split_player_color(character_name)

            return (color_tag or "") .. prefix .. name
        end
    end

    return name
end

-- hooked once all mods are loaded, so it runs around the hooks they set while loading: Color Selection's
-- repaints the whole name, and would drop the sub name's own color if it ran last
mod.on_all_mods_loaded = function()
    mod:hook(CLASS.ConstantElementChat, "_participant_displayname", _modify_chat_name)
end

-- Lobby

mod:hook_safe(CLASS.LobbyView, "_sync_player", function(self, unique_id, player)
    if not _enabled.lobby then
        return
    end

    local spawn_slots = self._spawn_slots
    local slot_id = self:_player_slot_id(unique_id)
    local slot = slot_id and spawn_slots[slot_id]
    local ref = "lobby"

    if slot then
        local is_synced = slot.synced

        if is_synced and slot.wru_style ~= mod.current_style or not slot.wru_modified or slot.wru_revision ~= _name_revision then
            local profile = player:profile()
            local panel_widget = slot.panel_widget
            local panel_content = panel_widget.content
            local account_id = player:account_id()
            local account_name = mod.account_name(account_id)

            if account_name and profile and panel_content.character_name then
                local character_name = player:name()
                local character_level = profile.current_level .. " \xEE\x80\x86"
                local modified_name = modify_character_name(character_name, account_name, account_id, ref)

                panel_content.character_name = string_format("%s %s", character_level, modified_name)
                slot.wru_modified = true
                slot.wru_style = mod.current_style
                slot.wru_revision = _name_revision
                slot.tl_modified = false
            end
        end
    end
end)

mod:hook_safe(CLASS.LobbyView, "_reset_spawn_slot", function(self, slot)
    slot.wru_modified = false
end)

-- Nameplate

-- marker types are a fixed set, so each one is classified only once
local _player_nameplate_types = {}

local _is_player_nameplate = function(marker_type)
    local is_player_nameplate = _player_nameplate_types[marker_type]

    if is_player_nameplate == nil then
        is_player_nameplate = marker_type:match("nameplate") ~= nil and not marker_type:match("companion")
        _player_nameplate_types[marker_type] = is_player_nameplate
    end

    return is_player_nameplate
end

local function _create_character_text(marker)
    local player = marker.data
    local player_manager = Managers.player
    local is_player_valid = player_manager:player_from_unique_id(marker.player_unique_id) ~= nil

    if not is_player_valid or not player then
        return
    end

    local profile = player:profile()
    local peer_id = player:peer_id()

    marker.peer_id = peer_id

    local character_level = profile and profile.current_level or 1
    local title = ProfileUtils.character_title(profile)
    local archetype = profile and profile.archetype
    local archetype_name = archetype and archetype.name
    local string_symbol = archetype_name and UISettings.archetype_font_icon[archetype_name] or ""
    local text = string_symbol .. " " .. player:name() .. " - " .. tostring(character_level) .. " \xEE\x80\x86"

    if title then
        text = text .. " \n " .. title
    end

    marker.widget.content.header_text = text
    marker.wru_modified = false
    marker.tl_modified = false
end

local _is_nameplate_enabled = function()
    return _enabled.nameplate and mod:is_enabled()
end

-- _create_character_text leaves the Havoc rank to _calculate_markers. Where that doesn't write the
-- nameplate, the earlier callbacks (vanilla's or True Level's) have to run instead.
local _replace_callbacks = function(marker, player)
    local event_update_player_name = marker._event_update_player_name
    local cb_event_player_profile_updated = marker.cb_event_player_profile_updated

    marker.wru_callbacks_replaced = true
    -- vanilla doesn't set these for party members in the hub, but the callbacks need both
    marker.peer_id = player:peer_id()
    marker.player_unique_id = player:unique_id()

    marker._event_update_player_name = function(self)
        if _is_nameplate_enabled() then
            _create_character_text(self)
        elseif event_update_player_name then
            self.wru_modified = false
            event_update_player_name(self)
        end
    end

    marker.cb_event_player_profile_updated = function(self, synced_peer_id, synced_local_player_id, new_profile, force_update)
        if not _is_nameplate_enabled() then
            self.wru_modified = false
            cb_event_player_profile_updated(self, synced_peer_id, synced_local_player_id, new_profile, force_update)

            return
        end

        local valid = force_update or self.peer_id and self.peer_id == synced_peer_id

        if not valid then
            return
        end

        local updated_title = new_profile and ProfileUtils.character_title(new_profile)

        if not updated_title then
            return
        end

        local player_manager = Managers.player
        local player = self.data
        local is_player_valid = player_manager:player_from_unique_id(self.player_unique_id) ~= nil

        if is_player_valid and player then
            player:set_profile(new_profile)
            _create_character_text(self)
        end
    end
end

mod:hook_safe(CLASS.HudElementWorldMarkers, "_calculate_markers", function(self, dt, t)
    if not _enabled.nameplate then
        return
    end

    local markers_by_type = self._markers_by_type
    local current_style = mod.current_style
    local name_revision = _name_revision

    for marker_type, markers in pairs(markers_by_type) do
        if _is_player_nameplate(marker_type) then
            local is_combat = marker_type == "nameplate_party"

            for i = 1, #markers do
                local marker = markers[i]

                if marker.rank_promise then
                    return
                end

                -- a leaving player is deleted a few frames before its nameplate is removed
                if (marker.wru_style ~= current_style or not marker.wru_modified or marker.wru_revision ~= name_revision)
                    and not marker.data.__deleted then
                    local player = marker.data
                    local profile = player:profile()
                    local content = marker.widget.content
                    local account_id = player:account_id()
                    local account_name = mod.account_name(account_id)

                    if account_name and profile and content.header_text then
                        local character_name = player:name()
                        local modified_name = modify_character_name(character_name, account_name, account_id, "nameplate")
                        local _, color_tag = _split_player_color(character_name)

                        -- Color Selection takes a reset tag off the line when it paints it again, so the
                        -- text behind a colored name gets its default color from a tag of its own
                        if color_tag then
                            local default_color = marker.widget.style.header_text.default_text_color
                            local rgb = string_format("%s,%s,%s", default_color[2], default_color[3], default_color[4])

                            modified_name = modified_name .. _format_inline_code("color", rgb)
                        end

                        local character_level = profile.current_level or 1
                        local archetype = profile.archetype
                        local archetype_name = archetype and archetype.name
                        local string_symbol = archetype_name and UISettings.archetype_font_icon[archetype_name] or ""

                        if is_combat then
                            local string_symbol_general = "\xEE\x80\x85"

                            local slot = player.slot and player:slot()
                            local slot_color = UISettings.player_slot_colors[slot] or Color.ui_hud_green_light(255, true)
                            local color = slot_color[2] .. "," .. slot_color[3] .. "," .. slot_color[4]
                            local color_code = _format_inline_code("color", color)
                            local header_text = color_code .. string_symbol_general .. "{#reset()} " .. modified_name
                            local icon_text = color_code .. string_symbol_general .. "{#reset()}"

                            local save_data = Managers.save:account_data()
                            local interface_settings = save_data.interface_settings
                            local character_nameplates_in_mission_type = interface_settings.character_nameplates_in_mission_type

                            if character_nameplates_in_mission_type ~= "none" then
                                if character_nameplates_in_mission_type == "name_and_title" then
                                    local title = ProfileUtils.character_title(profile)

                                    if title then
                                        header_text = header_text .. "\n" .. title
                                    end
                                end
                            else
                                header_text = ""
                            end

                            -- reflects Numeric UI settings
                            if NumericUI and NumericUI:is_enabled() then
                                if NumericUI:get("archetype_icons_in_nameplates") then
                                    local search = NumericUI:get("color_nameplate") and string_symbol_general .. "{#reset%(%)}" or string_symbol_general

                                    header_text = header_text:gsub(search, string_symbol)
                                    icon_text = icon_text:gsub(search, string_symbol)
                                end
                            end

                            content.header_text = header_text
                            content.icon_text = icon_text
                        else
                            if not marker.wru_callbacks_replaced then
                                _replace_callbacks(marker, player)
                            end

                            local header_text = string_symbol .. " " .. modified_name .. " - " .. character_level .. " \xEE\x80\x86"
                            local title = ProfileUtils.character_title(profile)

                            if title then
                                header_text = header_text .. "\n" .. title
                            end

                            content.header_text = header_text
                        end

                        local TrueLevel = get_mod("true_level")
                        local true_level_enabled = TrueLevel and TrueLevel:is_enabled() and TrueLevel.is_enabled_feature("nameplate")

                        if not true_level_enabled and not is_combat and character_level >= 30 then
                            local rank_promise = Managers.data_service.havoc:havoc_rank_cadence_high(player:account_id())

                            rank_promise:next(function (rank)
                                marker.rank_promise = nil

                                if rank then
                                    content.header_text = content.header_text:gsub("%d+ \xEE\x80\x86", tostring(rank) .. " \xEE\x81\x8F")
                                end
                            end)

                            marker.rank_promise = rank_promise
                        end

                        -- not set when the rank arrives: the text can be replaced before that, and then has to be
                        -- written again
                        marker.wru_modified = true
                        marker.wru_style = current_style
                        marker.wru_revision = name_revision
                        marker.tl_modified = false
                    end
                end
            end
        end
    end
end)

-- Team Hud

local modify_player_panel_name = function(self, dt, t, player)
    if not _enabled.team_panel then
        return
    end

    local player_name = self._widgets_by_name.player_name
    local content = player_name.content
    local container_size = player_name.style.text.size
    local ref = "team_panel"

    if container_size then
        container_size[1] = 500
    end

    -- vanilla writes the panel's text again when the name changes, and its player color is part of the name
    if self.wru_style ~= mod.current_style or not self.wru_modified or self.wru_revision ~= _name_revision
        or self.wru_player_name ~= self._current_player_name then
        local profile = player:profile()
        local account_id = player:account_id()
        local account_name = mod.account_name(account_id)

        if account_name and profile and content.text then
            local string_symbol = self._player_name_prefix or ""
            local character_level = self._current_level or profile.current_level
            local character_name = player:name()
            local modified_name = modify_character_name(character_name, account_name, account_id, ref)

            self:_set_player_name(string_symbol .. modified_name, character_level)
            self.wru_modified = true
            self.wru_style = mod.current_style
            self.wru_revision = _name_revision
            self.wru_player_name = self._current_player_name
            self.tl_modified = false
        end
    end
end

mod:hook_safe(CLASS.HudElementPersonalPlayerPanel, "_update_player_features", modify_player_panel_name)
mod:hook_safe(CLASS.HudElementPersonalPlayerPanelHub, "_update_player_features", modify_player_panel_name)
mod:hook_safe(CLASS.HudElementTeamPlayerPanel, "_update_player_features", modify_player_panel_name)
mod:hook_safe(CLASS.HudElementTeamPlayerPanelHub, "_update_player_features", modify_player_panel_name)

mod:hook_safe(CLASS.HudElementTeamPlayerPanelHub, "_set_rich_presence",  function(self)
    self.wru_modified = false
    self.tl_modified = false
end)

local reset_player_panel_name = function(self)
    self._current_player_name = nil
    self.wru_modified = false
    self.tl_modified = false
    self.tl_level_text = nil
    self.tl_level_base_text = nil
end

local refresh_player_name_prefix = function(func, self, player)
    if not player or player.__deleted or not _enabled.team_panel then
        return func(self, player)
    end

    local profile = player:profile()
    local archetype = profile and profile.archetype
    local character_id = profile and profile.character_id
    local archetype_name = archetype and archetype.name
    local player_slot = player.slot and player:slot()
    local previous_prefix = self._player_name_prefix
    local identity_changed = not self.wru_prefix_initialized or character_id ~= self.wru_prefix_character_id
        or archetype_name ~= self.wru_prefix_archetype_name or player_slot ~= self.wru_prefix_slot

    if identity_changed then
        self.wru_prefix_initialized = true
        self.wru_prefix_character_id = character_id
        self.wru_prefix_archetype_name = archetype_name
        self.wru_prefix_slot = player_slot
        self._player_name_prefix = nil
    end

    func(self, player)

    if identity_changed or self._player_name_prefix ~= previous_prefix then
        reset_player_panel_name(self)
    end
end

mod:hook(CLASS.HudElementPersonalPlayerPanel, "_update_player_name_prefix", refresh_player_name_prefix)
mod:hook(CLASS.HudElementPersonalPlayerPanelHub, "_update_player_name_prefix", refresh_player_name_prefix)
mod:hook(CLASS.HudElementTeamPlayerPanel, "_update_player_name_prefix", refresh_player_name_prefix)
mod:hook(CLASS.HudElementTeamPlayerPanelHub, "_update_player_name_prefix", refresh_player_name_prefix)

-- Combat Feed

mod:hook_require("scripts/ui/constant_elements/elements/notification_feed/constant_element_notification_feed_settings", function (settings)
    settings.header_size[1] = 800
end)

mod:hook(CLASS.HudElementCombatFeed, "_get_unit_presentation_name", function(func, self, unit)
    if _enabled.combat_feed then
        local player_unit_spawn_manager = Managers.state.player_unit_spawn
        local player = unit and player_unit_spawn_manager:owner(unit)

        if player then
            local account_id = player:account_id()
            local account_name = mod.account_name(account_id)

            if account_name then
                local player_slot = player:slot()
                local player_slot_color = UISettings.player_slot_colors[player_slot] or Color.ui_hud_green_light(255, true)
                local character_name = player:name()
                local ref = "combat_feed"
                local modified_name = modify_character_name(character_name, account_name, account_id, ref)

                return TextUtils.apply_color_to_text(modified_name, player_slot_color)
            end
        end
    end

    return func(self, unit)
end)

-- Inventory

local _modify_inventory_name = function(widget, player)
    local account_id = player:account_id()
    local account_name = mod.account_name(account_id)

    if account_name then
        local character_name = player:name()
        local ref = "inventory"
        local modified_name = modify_character_name(character_name, account_name, account_id, ref)

        widget.content.text = modified_name
        widget.wru_modified = true
        widget.wru_style = mod.current_style
        widget.wru_revision = _name_revision
    end
end

mod:hook_safe(CLASS.InventoryBackgroundView, "_set_player_profile_information", function(self, player)
    if not _enabled.inventory then
        return
    end

    local widget = self._widgets_by_name.character_name

    widget.wru_modified = false
    _modify_inventory_name(widget, player)
end)

mod:hook_safe(CLASS.InventoryBackgroundView, "update", function(self)
    if not _enabled.inventory or not self._presentation_profile then
        return
    end

    local widget = self._widgets_by_name.character_name

    if widget.wru_modified and widget.wru_style == mod.current_style and widget.wru_revision == _name_revision then
        return
    end

    local player = self._preview_player

    if player and not player.__deleted then
        _modify_inventory_name(widget, player)
    end
end)

-- Inspect Player

mod:hook(CLASS.PlayerCharacterOptionsView, "_set_player_name", function(func, self, name, ...)
    if _enabled.inspect_player then
        local account_id = self._account_id
        local account_name = mod.account_name(account_id)
        local ref = "inspect_player"

        if account_name then
            name = modify_character_name(name, account_name, account_id, ref)
        end
    end

    func(self, name, ...)
end)

-- Gourp Finder

mod:hook_safe(CLASS.GroupFinderView, "_update_listed_group", function(self)
    if not _enabled.group_finder then
        return
    end

    local own_group = self._own_group_visualization
    local members = own_group.members
    local widgets = self._widgets_by_name

    for i = 1, #members do
        local member = members[i]

        if member then
            local widget = widgets["team_member_" .. i]
            local account_id = member.account_id
            local account_name = mod.account_name(account_id)

            if account_name then
                local ref = "group_finder"
                local character_name = widget.content.character_name

                widget.content.character_name = modify_character_name(character_name, account_name, account_id, ref)
            end
        end
    end
end)

local requests = {}
local num_requests = 0
-- player rows of the latest group preview
local preview_rows = {}
local num_preview_rows = 0

-- leaves the row untouched while the account name is unknown, so the next update tries again
local _add_account_name = function(widget, account_id)
    if widget.wru_modified then
        return
    end

    local account_name = mod.account_name(account_id)

    if account_name then
        local content = widget.content

        content.character_name = modify_character_name(content.character_name, account_name, account_id, "group_finder")
        widget.wru_modified = true
    end
end

-- Color Selection wraps an empty name too
local _is_name_missing = function(name)
    return _split_player_color(name) == ""
end

-- vanilla writes the character name once, and leaves it empty while the player's presence is not loaded
local _fill_in_character_name = function(widget, account_id)
    local player_info = Managers.data_service.social:get_player_info_by_account_id(account_id)
    local character_name = player_info:character_name()

    if not _is_name_missing(character_name) then
        widget.content.character_name = character_name
        widget.wru_name_missing = false
        widget.wru_modified = false
    end
end

mod:hook_safe(CLASS.GroupFinderView, "update", function(self)
    if not _enabled.group_finder then
        return
    end

    for i = 1, num_requests do
        local request = requests[i]

        _add_account_name(request.widget, request.account_id)
    end

    -- the rows outlive a closed preview, so they are only looked at while one is open
    if self._previewed_group_id then
        for i = 1, num_preview_rows do
            local widget = preview_rows[i]
            -- a row's position does not match group.members: vanilla lists members more than once
            -- and shows no row for those without presence data
            local account_id = widget.content.element.account_id

            if widget.wru_name_missing then
                _fill_in_character_name(widget, account_id)
            end

            _add_account_name(widget, account_id)
        end
    end
end)

-- not _populate_player_request_grid: once the grid has been drawn, it builds the new rows later
mod:hook_safe(CLASS.GroupFinderView, "_on_populate_player_request_grid_completed", function(self)
    table.clear(requests)
    num_requests = 0

    local grid = self._player_request_grid
    local widgets = grid and grid:widgets() or {}

    for i = 1, #widgets do
        local widget = widgets[i]
        local element = widget.content.element

        if element then
            local widget_type = element.widget_type

            if widget_type == "player_request_entry" then
                num_requests = num_requests + 1
                requests[num_requests] = {
                    widget = widget,
                    account_id = element.join_request.account_id
                }
            end
        end
    end
end)

-- the update hook names the rows, in the same frame and before they are drawn
mod:hook_safe(CLASS.GroupFinderView, "_populate_preview_grid", function(self)
    table.clear(preview_rows)
    num_preview_rows = 0

    local grid = self._preview_grid
    local widgets = grid and grid:widgets() or {}

    for i = 1, #widgets do
        local widget = widgets[i]
        local element = widget.content.element

        if element and element.widget_type == "player_request_entry" then
            num_preview_rows = num_preview_rows + 1
            preview_rows[num_preview_rows] = widget
            widget.wru_name_missing = _is_name_missing(widget.content.character_name)
        end
    end
end)

-- Strike Team Invitation and Join Request

local NAME_AND_LEVEL_FORMAT = "loc_social_menu_character_name_format"
local GROUP_FINDER_ACCOUNT_ID = "00000000-0000-0000-0000-000000000000"

-- description key -> where vanilla keeps the popup id and which target names it
local PARTY_POPUPS = {
    loc_social_party_invite_received_description = {
        ref = "party_invite",
        title_text = "loc_social_party_invite_received_header",
        popups = "_invite_popups",
        attempts = "wru_invite_attempts",
    },
    loc_party_request_to_join_description = {
        ref = "party_join_request",
        title_text = "loc_party_request_to_join_header",
        popups = "_request_to_join_popups",
        attempts = "wru_join_request_attempts",
    },
}

-- reused by every name-and-level format, Localize reads it right away
local _name_and_level_params = {
    character_level = 0,
    character_name = "",
}

-- invitation context (popup.data) -> what its player_name is built from
-- bindings hold no reference to their popup or context, so the weak keys can be collected
local _invite_bindings = setmetatable({}, { __mode = "k" })

-- vanilla's player_name: name and level when the presence has a level, else the bare name
local _format_name_and_level = function(name, level)
    if not level then
        return name
    end

    local params = _name_and_level_params

    params.character_level = level
    params.character_name = name

    return Localize(NAME_AND_LEVEL_FORMAT, true, params)
end

-- an invitation is keyed by party, a join request by joiner
local _start_invite_attempt = function(party_manager, attempts_key, key, account_id)
    local attempts = party_manager[attempts_key]

    if not attempts then
        attempts = {}
        party_manager[attempts_key] = attempts
    end

    local attempt = attempts[key]

    if attempt then
        attempt.outstanding = attempt.outstanding + 1

        -- popups of one party carry no inviter, so pending inviters can't be told apart
        if attempt.account_id ~= account_id then
            attempt.ambiguous = true
        end
    else
        attempts[key] = {
            account_id = account_id,
            outstanding = 1,
            ambiguous = false,
        }
    end
end

-- an attempt ends in its popup, its in-mission notification or its rejected join permission
local _finish_invite_attempt = function(attempts, key)
    local attempt = attempts and attempts[key]

    if not attempt then
        return nil
    end

    local outstanding = attempt.outstanding - 1

    attempt.outstanding = outstanding

    if outstanding <= 0 then
        attempts[key] = nil
    end

    return attempt
end

-- the popup is still the one vanilla shows for its party or joiner
local _is_invite_mapped = function(binding)
    local party_manager = Managers.party_immaterium
    local popups = party_manager and party_manager[binding.popups]

    return popups ~= nil and popups[binding.key] == binding.popup_id
end

local _prune_invite_bindings = function()
    for data, binding in pairs(_invite_bindings) do
        if not _is_invite_mapped(binding) then
            _invite_bindings[data] = nil
        end
    end
end

-- always built from the raw snapshot, so suffixes never stack and account_only keeps the level
local _build_invite_name = function(binding)
    binding.settings_revision = _settings_revision
    binding.name_revision = _name_revision
    binding.has_account_name = false

    local ref = binding.ref

    if not _enabled[ref] then
        return binding.base_name
    end

    local account_id = binding.account_id
    local account_name = mod.account_name(account_id)

    if not account_name then
        return binding.base_name
    end

    binding.has_account_name = true

    return _format_name_and_level(modify_character_name(binding.character_name, account_name, account_id, ref), binding.character_level)
end

-- only the enter animation sizes the window, so a changed description gets the size of that animation's last frame
local _refresh_invite_description = function(handler, data, ui_renderer)
    handler:_set_description_text(Localize(data.description_text, true, data.description_text_params))

    local popup_height = handler:_update_popup_text_height(ui_renderer)
    local widgets_by_name = handler._widgets_by_name
    local background_style = widgets_by_name.popup_background.style
    local texture_style = background_style.texture
    local background_height = texture_style.size[2]
    local background_limit = math_min(popup_height, background_height)
    local uvs = texture_style.uvs

    texture_style.size_addition[2] = background_limit - background_height
    uvs[1][2] = 0
    uvs[2][2] = background_limit / background_height
    -- 26: what the animation adds to the terminal background
    background_style.terminal.size_addition[2] = popup_height + 26
    widgets_by_name.edge_bottom.offset[2] = popup_height * 0.5
    widgets_by_name.edge_top.offset[2] = -popup_height * 0.5

    handler:_force_update_scenegraph()
end

-- recorded before vanilla runs, since an already resolved presence shows the popup right away
mod:hook(CLASS.PartyImmateriumManager, "_handle_immaterium_invite", function(func, self, party_id, invite_token, inviter_account_id)
    if party_id and inviter_account_id and inviter_account_id ~= GROUP_FINDER_ACCOUNT_ID then
        _start_invite_attempt(self, "wru_invite_attempts", party_id, inviter_account_id)

        if _enabled.party_invite then
            mod.account_name(inviter_account_id)
        end
    end

    return func(self, party_id, invite_token, inviter_account_id)
end)

-- outside missions a join request always shows a popup, which may show inside this call
mod:hook(CLASS.PartyImmateriumManager, "_request_to_join_popup", function(func, self, joiner_account_id)
    if joiner_account_id then
        _start_invite_attempt(self, "wru_join_request_attempts", joiner_account_id, joiner_account_id)

        if _enabled.party_join_request then
            mod.account_name(joiner_account_id)
        end
    end

    return func(self, joiner_account_id)
end)

-- only a rejected join permission passes an answer code, and that attempt never shows a popup
mod:hook_safe(CLASS.PartyImmateriumManager, "_decline_party_invite", function(self, party_id, invite_token, answer_code)
    if answer_code ~= nil then
        _finish_invite_attempt(self.wru_invite_attempts, party_id)
    end
end)

-- in a mission the attempt ends in a notification, which keeps its vanilla text
mod:hook_safe(CLASS.PartyImmateriumInviteNotificationHandler, "add_invite", function(self, party_id)
    local party_manager = Managers.party_immaterium

    if party_manager and party_manager._invite_notification_handler == self then
        _finish_invite_attempt(party_manager.wru_invite_attempts, party_id)
    end
end)

mod:hook_safe(CLASS.PartyImmateriumManager, "destroy", function(self)
    for _, popup in pairs(PARTY_POPUPS) do
        self[popup.attempts] = nil
    end

    table.clear(_invite_bindings)
end)

-- vanilla's callback has mapped the new popup id to its party or joiner by now, and the popup isn't presented yet
mod:hook_safe(CLASS.UIManager, "event_show_ui_popup", function(self, data)
    local party_popup = PARTY_POPUPS[data.description_text]

    if not party_popup or data.title_text ~= party_popup.title_text then
        return
    end

    local party_manager = Managers.party_immaterium
    local popups = party_manager and party_manager[party_popup.popups]

    if not popups then
        return
    end

    local active_popups = self._active_popups
    local popup_id

    for i = 1, #active_popups do
        local popup = active_popups[i]

        if popup.data == data then
            popup_id = popup.id

            break
        end
    end

    if not popup_id then
        return
    end

    local key

    for id, mapped_popup_id in pairs(popups) do
        if mapped_popup_id == popup_id then
            -- a popup id mapped twice can't be traced to its attempt
            if key then
                return
            end

            key = id
        end
    end

    if not key then
        return
    end

    local attempt = _finish_invite_attempt(party_manager[party_popup.attempts], key)

    if not attempt or attempt.ambiguous then
        return
    end

    local params = data.description_text_params
    local base_name = params and params.player_name
    local account_id = attempt.account_id
    local presence_manager = Managers.presence
    local presences = presence_manager and presence_manager._presences_by_account_id
    local presence = presences and presences[account_id]

    if not base_name or not presence then
        return
    end

    local character_name = presence:character_name()
    local profile = presence:character_profile()
    local character_level = profile and profile.current_level

    -- the presence must still give vanilla's name, otherwise it changed after the popup was built
    if _format_name_and_level(character_name, character_level) ~= base_name then
        return
    end

    _prune_invite_bindings()

    local binding = {
        popups = party_popup.popups,
        key = key,
        popup_id = popup_id,
        ref = party_popup.ref,
        account_id = account_id,
        character_name = character_name,
        character_level = character_level,
        base_name = base_name,
        shown_name = base_name,
        settings_revision = 0,
        name_revision = 0,
        has_account_name = false,
    }

    _invite_bindings[data] = binding

    local name = _build_invite_name(binding)

    binding.shown_name = name
    params.player_name = name
end)

-- a name that resolved while the popup waited behind another one is applied before vanilla localizes it
mod:hook(CLASS.ConstantElementPopupHandler, "_setup_presentation", function(func, self, data, ui_renderer)
    local binding = _invite_bindings[data]

    if binding then
        if _is_invite_mapped(binding) then
            local name = _build_invite_name(binding)

            binding.shown_name = name
            data.description_text_params.player_name = name
        else
            _invite_bindings[data] = nil
        end
    end

    return func(self, data, ui_renderer)
end)

-- the visible popup takes later or refined names once its enter animation has sized the window
mod:hook_safe(CLASS.ConstantElementPopupHandler, "update", function(self, dt, t, ui_renderer)
    local popup = self._active_popup

    if not popup then
        return
    end

    local data = popup.data
    local binding = _invite_bindings[data]

    if not binding or self._on_enter_anim_id then
        return
    end

    if binding.settings_revision == _settings_revision and binding.name_revision == _name_revision
        and (binding.has_account_name or not _enabled[binding.ref]) then
        return
    end

    local name = _build_invite_name(binding)

    if name == binding.shown_name then
        return
    end

    if popup.closing or not _is_invite_mapped(binding) then
        _invite_bindings[data] = nil

        return
    end

    binding.shown_name = name
    data.description_text_params.player_name = name
    _refresh_invite_description(self, data, ui_renderer)
end)

-- ##############################
-- Cycle Style
-- ##############################

local DISPLAY_STYLES = {
    "character_first",
    "account_first",
    "character_only",
    "account_only",
}
local NUM_DISPLAY_STYLES = #DISPLAY_STYLES

mod.cycle_style = function()
    local ui_manager = Managers.ui

    if ui_manager and not ui_manager:chat_using_input() then
        local current_style = mod.current_style
        local index = 1

        for i = 1, NUM_DISPLAY_STYLES do
            if current_style == DISPLAY_STYLES[i] then
                index = i + 1

                if index > NUM_DISPLAY_STYLES then
                    index = 1
                end

                break
            end
        end

        mod:set("display_style", DISPLAY_STYLES[index], true)

        if mod:get("enable_cycle_notif") then
            mod:echo(mod:localize("current_style") .. mod:localize(mod.current_style))
        end
    end
end

-- ##############################
-- Utilities
-- ##############################

mod:hook_safe(CLASS.UIHud, "init", function()
    local game_mode_name = Managers.state.game_mode:game_mode_name()

    mod.is_in_hub = game_mode_name == "hub"
end)

mod.on_setting_changed = function()
    _refresh_settings()
    -- names that are already shown get rebuilt with the new colors
    _name_revision = _name_revision + 1
end

mod.on_game_state_changed = function(status, state_name)
    if status == "enter" and state_name == "StateLoading" then
        local player = Managers.player:local_player(1)
        local account_id = player and player:account_id()

        if account_id then
            Managers.presence:get_presence(account_id)
        end

        -- the next session asks again for the names it shows
        _clear_queue()
        -- pending invitation attempts stay, a permission check may still show their popup
        _prune_invite_bindings()

        if mod.is_in_hub then
            mod.clear_account_names()
        end
    end
end

-- cache age = clock - cached_at
mod:command("debug_who_are_you", "", function()
    mod:info(string_format("clock: %.2f", _clock))
    mod:dump(_resolutions, "resolutions", 2)
end)