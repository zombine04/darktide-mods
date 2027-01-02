local mod = get_mod("true_level")
local ref = "team_panel"

local SALVAGE_NAME = Localize("loc_expeditions_currency_name_hud")
local SALVAGE_SYMBOL = mod.get_symbol("salvage")
local PLAYER_NAME_WITH_SALVAGE_WIDTH = 700
local RICH_TEXT_RESET = "{#reset()}"
local PROFILE_SCOPE = "true_level_team_panel_update"
local string_find = string.find
local tostring = tostring
local math_max = math.max

-- The game mode is fixed for the lifetime of a game mode manager, so resolve it
-- once per manager instead of every frame for every panel.
local _cached_game_mode_manager = nil
local _cached_expedition_game_mode = nil

local _expedition_game_mode = function()
    local game_mode_manager = Managers.state.game_mode

    if not game_mode_manager then
        return nil
    end

    if game_mode_manager == _cached_game_mode_manager then
        return _cached_expedition_game_mode
    end

    if game_mode_manager:game_mode_name() ~= "expedition" then
        _cached_game_mode_manager = game_mode_manager
        _cached_expedition_game_mode = nil

        return nil
    end

    local game_mode = game_mode_manager:game_mode()

    if not game_mode then
        return nil
    end

    _cached_game_mode_manager = game_mode_manager
    _cached_expedition_game_mode = game_mode.expedition_currency and game_mode or nil

    return _cached_expedition_game_mode
end

local _salvage_enabled = function(game_mode)
    return game_mode and mod.is_enabled_feature(ref) and mod._player_salvage_style ~= "off"
end

local _set_widget_visible = function(widget, visible)
    if not widget then
        return
    end

    local changed = false

    if widget.visible ~= visible then
        widget.visible = visible
        changed = true
    end

    if widget.content.visible ~= visible then
        widget.content.visible = visible
        changed = true
    end

    if changed then
        widget.dirty = true
    end
end

local _hide_vanilla_salvage = function(panel, clear_text)
    local widget = panel._widgets_by_name.expedition_currency

    if not widget then
        return
    end

    if clear_text and widget.content.text ~= "" then
        widget.content.text = ""
        widget.dirty = true
    end

    panel.tl_vanilla_salvage_hidden = true
    _set_widget_visible(widget, false)
end

local _restore_vanilla_salvage = function(panel, show_widget)
    local widget = panel._widgets_by_name.expedition_currency

    panel.tl_vanilla_salvage_hidden = nil

    if widget then
        panel._expedition_currency = nil
        panel._expedition_loot = nil

        if show_widget then
            _set_widget_visible(widget, true)
        end

        widget.dirty = true
    end
end

local _ends_with = function(text, suffix)
    return suffix ~= "" and string.sub(text, -#suffix) == suffix
end

local _trim_trailing_resets = function(text)
    local count = 0

    while _ends_with(text, RICH_TEXT_RESET) do
        text = string.sub(text, 1, #text - #RICH_TEXT_RESET)
        count = count + 1
    end

    return text, count
end

local _trim_previous_salvage = function(text, previous_text)
    if not previous_text or previous_text == "" then
        return text, "", false
    end

    local original_text = text
    local previous_body, previous_reset_count = _trim_trailing_resets(previous_text)

    if previous_body == "" then
        return original_text, "", false
    end

    local suffix = " " .. previous_body
    local trailing_reset_count = 0
    local removed = false

    repeat
        local reset_count

        text, reset_count = _trim_trailing_resets(text)

        if _ends_with(text, suffix) then
            text = string.sub(text, 1, #text - #suffix)
            trailing_reset_count = math.max(trailing_reset_count, reset_count - previous_reset_count)
            removed = true
        else
            text = text .. string.rep(RICH_TEXT_RESET, reset_count)
            break
        end
    until false

    if not removed then
        return original_text, "", false
    end

    -- Keep formatting resets added after salvage by other HUD mods.
    return text, string.rep(RICH_TEXT_RESET, trailing_reset_count), true
end

-- Color Selection clears tl_modified without restoring the name, so the text to
-- render can already be our level text, plus the reset it puts behind every name.
-- Kept as base text, that reset would be undone and added again every frame.
local _is_level_text = function(text, level_text, salvage_text)
    local name = _trim_previous_salvage(text, salvage_text)

    return (_trim_trailing_resets(name)) == (_trim_trailing_resets(level_text))
end

local _reset_salvage_state = function(panel)
    panel.tl_salvage_text = nil
    panel.tl_salvage_base_text = nil
    panel.tl_salvage_widget_text = nil
    panel.tl_salvage_amount = nil
    panel.tl_salvage_style = nil
    panel.tl_salvage_color = nil
end

local _remove_player_salvage = function(panel)
    local widget = panel._widgets_by_name.player_name
    local previous_text = panel.tl_salvage_text

    if not widget or not previous_text then
        _reset_salvage_state(panel)

        return
    end

    local content = widget.content
    local text = content.text or ""
    local current_text, trailing_text = _trim_previous_salvage(text, previous_text)
    current_text = current_text .. trailing_text

    if current_text ~= text then
        content.text = current_text
        widget.dirty = true
    end

    _reset_salvage_state(panel)
end

local _player_salvage_amount = function(game_mode, player)
    if not game_mode or not player or player.__deleted or not player:is_human_controlled() then
        return nil
    end

    local peer_id = player.peer_id and player:peer_id()

    if not peer_id then
        return nil
    end

    return game_mode:expedition_currency(peer_id) or 0
end

local _player_salvage_text = function(style, salvage_amount, color_code)
    local text = ""

    if style == "text" then
        text = "| " .. tostring(salvage_amount) .. " " .. SALVAGE_NAME .. " " .. SALVAGE_SYMBOL
    else
        text = "| " .. tostring(salvage_amount) .. " " .. SALVAGE_SYMBOL
    end

    if color_code and color_code ~= "default" and Color[color_code] then
        local c = Color[color_code](255, true)

        text = string.format("{#color(%s,%s,%s)}", c[2], c[3], c[4]) .. text .. "{#reset()}"
    end

    return text
end

local _expand_name_width = function(widget)
    local container_size = widget.style.text.size

    if container_size then
        container_size[1] = math_max(container_size[1], PLAYER_NAME_WITH_SALVAGE_WIDTH)
    end
end

local _append_player_salvage = function(panel, player, game_mode, style, color_code)
    local widget = panel._widgets_by_name.player_name

    if not widget then
        return false
    end

    local salvage_amount = _player_salvage_amount(game_mode, player)

    if not salvage_amount then
        _remove_player_salvage(panel)

        return false
    end

    local content = widget.content
    local original_text = content.text or ""

    -- Nothing changed since the last frame: leave the widget text untouched.
    -- Other HUD mods may reset the width every frame, so keep enforcing it.
    if original_text == panel.tl_salvage_widget_text and salvage_amount == panel.tl_salvage_amount
        and style == panel.tl_salvage_style and color_code == panel.tl_salvage_color then
        _expand_name_width(widget)

        return true
    end

    local text = _player_salvage_text(style, salvage_amount, color_code)
    local current_text, trailing_text, removed = _trim_previous_salvage(original_text, panel.tl_salvage_text)

    if not removed and panel.tl_salvage_text ~= text then
        current_text, trailing_text = _trim_previous_salvage(current_text, text)
    end

    if current_text == "" then
        local cleaned_text = current_text .. trailing_text

        if cleaned_text ~= original_text then
            content.text = cleaned_text
            widget.dirty = true
        end

        return false
    end

    _expand_name_width(widget)

    local new_text = current_text .. " " .. text .. trailing_text

    if original_text ~= new_text then
        content.text = new_text
        widget.dirty = true
    end

    panel.tl_salvage_text = text
    panel.tl_salvage_base_text = current_text
    panel.tl_salvage_widget_text = new_text
    panel.tl_salvage_amount = salvage_amount
    panel.tl_salvage_style = style
    panel.tl_salvage_color = color_code

    return true
end

local _sync_level_text = function(panel)
    local level_text = panel.tl_level_text
    local widget = panel._widgets_by_name.player_name

    if not level_text or not widget then
        return
    end

    local content = widget.content
    local text = content.text

    if not text or text == level_text then
        return
    end

    if text == panel.tl_level_base_text then
        content.text = level_text
        widget.dirty = true
    elseif not string_find(text, level_text, 1, true) then
        panel.tl_modified = false
    end
end

local _toggle_level_display = function(self)
    self._supported_features.level = mod.is_enabled_feature(ref)
end

local _toggle_salvage_display = function(self)
    local game_mode = _expedition_game_mode()

    if _salvage_enabled(game_mode) then
        _hide_vanilla_salvage(self, true)
    elseif self.tl_vanilla_salvage_hidden or self.tl_salvage_text then
        _remove_player_salvage(self)
        _restore_vanilla_salvage(self, game_mode ~= nil)
    end
end

local _toggle_vanilla_features = function(self)
    _toggle_level_display(self)
    _toggle_salvage_display(self)
end

mod:hook_safe(CLASS.HudElementPersonalPlayerPanel, "update", _toggle_vanilla_features)
mod:hook_safe(CLASS.HudElementTeamPlayerPanel, "update", _toggle_vanilla_features)

local _reset_player_name = function(panel)
    panel._current_player_name = nil
    panel.tl_modified = false
    panel.tl_level_text = nil
    panel.tl_level_base_text = nil
    panel.wru_modified = false
end

local _refresh_player_name_prefix = function(func, self, player)
    if not player or player.__deleted or not mod.is_enabled_feature(ref) then
        return func(self, player)
    end

    local profile = player:profile()
    local archetype = profile and profile.archetype
    local character_id = profile and profile.character_id
    local archetype_name = archetype and archetype.name
    local player_slot = player.slot and player:slot()
    local previous_prefix = self._player_name_prefix
    local identity_changed = not self.tl_prefix_initialized or character_id ~= self.tl_prefix_character_id
        or archetype_name ~= self.tl_prefix_archetype_name or player_slot ~= self.tl_prefix_slot

    if identity_changed then
        self.tl_prefix_initialized = true
        self.tl_prefix_character_id = character_id
        self.tl_prefix_archetype_name = archetype_name
        self.tl_prefix_slot = player_slot
        self._player_name_prefix = nil
    end

    func(self, player)

    if identity_changed or self._player_name_prefix ~= previous_prefix then
        _reset_player_name(self)
    end
end

mod:hook(CLASS.HudElementPersonalPlayerPanel, "_update_player_name_prefix", _refresh_player_name_prefix)
mod:hook(CLASS.HudElementPersonalPlayerPanelHub, "_update_player_name_prefix", _refresh_player_name_prefix)
mod:hook(CLASS.HudElementTeamPlayerPanel, "_update_player_name_prefix", _refresh_player_name_prefix)
mod:hook(CLASS.HudElementTeamPlayerPanelHub, "_update_player_name_prefix", _refresh_player_name_prefix)

-- hub

local _progression_promises = {}

local _request_true_levels = function(cache, character_id, account_id)
    if not character_id or _progression_promises[character_id] then
        return
    end

    local havoc_promises = mod._havoc_promises
    local previous_levels = cache[character_id]
    local havoc_rank_cadence_high = nil
    local progression_promise = Managers.backend.interfaces.progression:get_progression("character", character_id)
    local rank_promise = Managers.data_service.havoc:havoc_rank_cadence_high(account_id)

    _progression_promises[character_id] = progression_promise

    if account_id and not havoc_promises[account_id] then
        havoc_promises[account_id] = rank_promise
    end

    progression_promise:next(function(character_progression)
        if _progression_promises[character_id] ~= progression_promise then
            return
        end

        _progression_promises[character_id] = nil

        if cache[character_id] == previous_levels then
            mod.cache_true_levels(cache, character_id, character_progression, havoc_rank_cadence_high, account_id)
            mod.desynced(ref)
        end
    end):catch(function(e)
        if _progression_promises[character_id] == progression_promise then
            _progression_promises[character_id] = nil
        end

        mod.debug.dump(e, "progression", 3)
    end)

    rank_promise:next(function(rank)
        if havoc_promises[account_id] == rank_promise then
            havoc_promises[account_id] = nil
        end

        havoc_rank_cadence_high = rank

        if mod.cache_havoc_rank(cache, character_id, rank) then
            mod.desync_all()
        end
    end):catch(function(e)
        if havoc_promises[account_id] == rank_promise then
            havoc_promises[account_id] = nil
        end

        mod.debug.dump(e, "havoc_rank", 3)
    end)
end

local _update_team_player_entry = function(self)
    local player = self._data.player
    local player_deleted = player.__deleted

    if not player_deleted and player:is_human_controlled() then
        local account_id = player:account_id()
        local profile = player:profile()
        local character_id = profile and profile.character_id
        local true_levels = mod.get_true_levels(character_id)

        if not true_levels then
            _request_true_levels(mod._others, character_id, account_id)
        end
    end
end

mod:hook_safe(CLASS.HudElementTeamPlayerPanelHub, "init", _update_team_player_entry)
mod:hook_safe(CLASS.HudElementTeamPlayerPanelHub, "_set_rich_presence", _update_team_player_entry)

-- handler

mod:hook_safe(CLASS.HudElementTeamPanelHandler, "init", function(self)
    local local_player = Managers.player:local_player_safe(1)
    local account_id = local_player:account_id()
    local character_id = local_player:character_id()

    _request_true_levels(mod._self, character_id, account_id)
end)

mod:hook_safe(CLASS.HudElementTeamPanelHandler, "destroy", function()
    table.clear(_progression_promises)
end)

mod:hook_safe(CLASS.HudElementTeamPanelHandler, "_remove_panel", function()
    mod.desynced(ref)
end)

mod:hook_safe(CLASS.HudElementTeamPanelHandler, "_add_panel", function()
    mod.desynced(ref)
end)

local _update_team_panels = function(self)
    if not mod.is_enabled_feature(ref) then
        return
    end

    local player_panels_array = self._player_panels_array
    local num_panels = #player_panels_array

    if mod.should_replace(ref) then
        for i = 1, num_panels do
            local panel = player_panels_array[i].panel

            _remove_player_salvage(panel)
            panel._current_player_name = nil
            panel.tl_modified = false
            panel.tl_level_text = nil
            panel.tl_level_base_text = nil
            panel.wru_modified = false
            panel.tl_prefix_initialized = false
        end

        mod.synced(ref)

        return
    end

    local game_mode = _expedition_game_mode()
    local salvage_enabled = _salvage_enabled(game_mode)
    local salvage_style = mod._player_salvage_style
    local salvage_color = mod._player_salvage_color

    for i = 1, num_panels do
        local data = player_panels_array[i]
        local panel = data.panel

        if panel.tl_modified then
            _sync_level_text(panel)
        end

        if mod.is_ready(panel) then
            local player = data.player
            local player_deleted = player.__deleted

            if not player_deleted and player:is_human_controlled() then
                local profile = player:profile()
                local character_id = profile and profile.character_id
                local true_levels = mod.get_true_levels(character_id)

                if true_levels then
                    local widget = panel._widgets_by_name.player_name
                    local content = widget.content
                    local text_style = widget.style.text
                    local container_size = text_style.size
                    local player_name = content.text
                    local level_text = mod.replace_level(player_name, true_levels, ref, true)

                    content.text = level_text
                    -- Retained widgets are only redrawn when marked dirty.
                    widget.dirty = true
                    panel.tl_modified = true
                    panel.tl_level_text = level_text
                    panel.tl_level_base_text = not _is_level_text(player_name, level_text, panel.tl_salvage_text) and player_name or nil

                    if container_size then
                        container_size[1] = 500
                    end

                    -- In the hub the own panel has no size, and Who Are You resets the size
                    -- of the others on every update. The addition works for both.
                    text_style.size_addition = mod._is_in_hub and mod._hub_name_size_addition or nil

                    mod.debug.rendered(panel, character_id, ref)
                end
            end
        end

        local player = data.player
        local player_deleted = player.__deleted

        if not player_deleted and player:is_human_controlled() then
            if salvage_enabled then
                _append_player_salvage(panel, player, game_mode, salvage_style, salvage_color)

                -- The panel update hook already re-hides it every frame.
                if not panel.tl_vanilla_salvage_hidden then
                    _hide_vanilla_salvage(panel, true)
                end
            elseif panel.tl_vanilla_salvage_hidden or panel.tl_salvage_text then
                _remove_player_salvage(panel)
                _restore_vanilla_salvage(panel, game_mode ~= nil)
            end
        end
    end
end

mod:hook_safe(CLASS.HudElementTeamPanelHandler, "update", function(self, dt, t, ui_renderer)
    mod.debug.profile_start(PROFILE_SCOPE)
    _update_team_panels(self)
    mod.debug.profile_stop(PROFILE_SCOPE)
end)
