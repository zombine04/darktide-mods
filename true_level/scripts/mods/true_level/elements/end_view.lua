local mod = get_mod("true_level")
local ref = "end_view"
local NAME_GAP = 40
local REST_TOLERANCE = 0.01
local MIN_WIDTH_CHANGE = 1
local math_abs = math.abs

mod:hook_safe(CLASS.EndView, "init", function(self)
    mod.desynced(ref)
end)

local _apply_havoc_report = function(self)
    local session_report = self._session_report

    if not session_report or session_report.dummy or self.tl_havoc_report == session_report then
        return
    end

    self.tl_havoc_report = session_report

    local session_report_raw = session_report.eor
    local mission = session_report_raw and session_report_raw.mission
    local game_mode_details = mission and mission.gameModeDetails

    if not game_mode_details or game_mode_details.type ~= "havoc" then
        return
    end

    local character_report = session_report.character
    local havoc_order_reward = character_report and character_report.havoc_order_reward

    if havoc_order_reward then
        mod.set_local_havoc_assignment(tonumber(havoc_order_reward.current_rank), tonumber(havoc_order_reward.current_charges))
    end

    local team_report = session_report_raw.team
    local participant_reports = team_report and team_report.participants
    local player = Managers.player:local_player_safe(1)
    local local_account_id = player and player:account_id()

    if participant_reports then
        for i = 1, #participant_reports do
            local account_id = participant_reports[i].accountId

            if account_id and account_id ~= local_account_id then
                mod.expire_havoc_assignment(account_id)
            end
        end
    end
end

local _name_max_width = function(self, spawn_slots, num_slots)
    local max_width = self:_scenegraph_size("panel")

    for i = 2, num_slots do
        local widget = spawn_slots[i].widget

        if widget then
            local offset_x = widget.offset[1]

            for j = 1, i - 1 do
                local other_widget = spawn_slots[j].widget

                if other_widget then
                    local spacing = math_abs(offset_x - other_widget.offset[1])

                    if spacing < max_width then
                        max_width = spacing
                    end
                end
            end
        end
    end

    -- The panels share one position until they are drawn for the first time.
    if max_width == 0 then
        return nil
    end

    return max_width - NAME_GAP
end

-- The camera moves after the screen has opened and the panels drift apart with it,
-- so the names keep their first fit until the panels stand still.
local _update_name_max_width = function(self, spawn_slots, num_slots)
    local max_width = _name_max_width(self, spawn_slots, num_slots)
    local last_width = self.tl_last_name_width
    local fitted_width = self.tl_name_max_width

    self.tl_last_name_width = max_width

    if not max_width then
        return fitted_width
    end

    if fitted_width then
        local is_moving = not last_width or math_abs(max_width - last_width) > REST_TOLERANCE

        if is_moving or math_abs(max_width - fitted_width) < MIN_WIDTH_CHANGE then
            return fitted_width
        end
    end

    self.tl_name_max_width = max_width

    return max_width
end

local _fit_name = function(self, slot, text, levels_text, max_width)
    local fitted_name = text

    if max_width then
        fitted_name = mod.fit_name(self._ui_renderer, text, levels_text, slot.widget.style.character_name, max_width)
    end

    slot.tl_fit_source = text
    slot.tl_fit_levels_text = levels_text
    slot.tl_fit_width = max_width
    slot.tl_fitted_name = fitted_name

    return fitted_name
end

local _get_fitted_name = function(self, slot, text, max_width, level_texts, separator)
    if text == slot.tl_fit_source and max_width == slot.tl_fit_width then
        return slot.tl_fitted_name
    end

    return _fit_name(self, slot, text, level_texts and table.concat(level_texts, separator), max_width)
end

mod:hook_safe(CLASS.EndView, "_set_character_names", function(self)
    _apply_havoc_report(self)

    if not mod.is_enabled_feature(ref) then
        return
    end

    local session_report = self._session_report
    local is_valid_report = session_report and not session_report.dummy

    if not is_valid_report then
        mod.synced(ref)
        return
    end

    local session_report_raw = session_report and session_report.eor
    local participant_reports = session_report_raw and session_report_raw.team.participants
    local spawn_slots = self._spawn_slots

    if spawn_slots then
        local num_slots = #spawn_slots
        local max_width = _update_name_max_width(self, spawn_slots, num_slots)

        for i = 1, num_slots do
            local slot = spawn_slots[i]
            local widget = slot.widget

            if widget then
                local content = widget.content
                local character_name = content.character_name

                if slot.tl_fit_width ~= max_width and slot.tl_fit_source and character_name == slot.tl_fitted_name then
                    local fitted_name = _fit_name(self, slot, slot.tl_fit_source, slot.tl_fit_levels_text, max_width)

                    if slot.tl_name_text == character_name then
                        slot.tl_name_text = fitted_name
                    end

                    content.character_name = fitted_name
                    character_name = fitted_name
                end

                local account_id = slot.account_id
                local report = self:_get_participant_progression(participant_reports, account_id)
                local player_info = slot.player_info
                local profile = player_info:profile()
                local character_id = profile and profile.character_id
                local true_levels, is_myself = mod.get_true_levels(character_id)

                if account_id and true_levels and report and not mod._havoc_promises[account_id] then
                    if mod.should_replace(ref) then
                        -- update levels
                        local cache = is_myself and mod._self or mod._others
                        local rank_promise = Managers.data_service.havoc:havoc_rank_cadence_high(account_id)
                        local previous_levels = nil

                        rank_promise:next(function(havoc_rank_cadence_high)
                            mod._havoc_promises[account_id] = nil


                            if is_myself and true_levels.true_level then
                                previous_levels = table.clone(true_levels)
                            end

                            mod.cache_true_levels(cache, character_id, report, havoc_rank_cadence_high, account_id)

                            if is_myself and previous_levels then
                                true_levels = mod.get_true_levels(character_id)
                                mod.debug.compare(previous_levels, true_levels)
                            end

                            -- level up notification
                            if previous_levels and previous_levels.true_level < true_levels.true_level then
                                if mod:get("enable_level_up_notif") then
                                    mod._level_up = true
                                end
                            end
                        end)

                        mod._havoc_promises[account_id] = true
                    end

                    local base_name = character_name

                    if slot.tl_name_base_text and slot.tl_name_text == character_name then
                        base_name = slot.tl_name_base_text
                    end

                    local new_name = mod.replace_level(base_name, true_levels, ref)
                    local level_texts, separator = mod.get_level_texts()

                    new_name = _get_fitted_name(self, slot, new_name, max_width, level_texts, separator)

                    if new_name ~= character_name then
                        content.character_name = new_name
                    end

                    slot.tl_name_base_text = base_name
                    slot.tl_name_text = new_name
                elseif character_name ~= slot.tl_fitted_name then
                    content.character_name = _get_fitted_name(self, slot, character_name, max_width)
                end
            end
        end

        mod.synced(ref)
    end
end)

mod:hook_safe(CLASS.EndView, "on_exit", function(self)
    mod.clear_cache()
end)

mod:hook_safe(CLASS.EndPlayerView, "_set_carousel_state", function()
    if mod._level_up then
        Managers.ui:play_2d_sound("wwise/events/ui/play_ui_eor_character_lvl_up")
        mod:notify(mod:localize("level_up"))
        mod._level_up = false
    end
end)