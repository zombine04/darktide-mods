local mod = get_mod("true_level")
local ref = "nameplate"
local NAMEPLATE_TEXT_WIDTH = 800
local PROFILE_SCOPE = "true_level_nameplate_update"
local pairs = pairs

local _get_markers_by_id = function()
    local ui_manager = Managers.ui
    local hud = ui_manager:get_hud()
    local world_markers = hud and hud:element("HudElementWorldMarkers")
    local markers_by_id = world_markers and world_markers._markers_by_id

    return markers_by_id
end

local _is_display_location = function()
    return mod._nameplate_display_location ~= "mourningstar_only" or mod._is_in_hub
end

-- Vanilla (or Who Are You) writes its own text after a name or profile change. The account name and the levels are
-- then added again.
-- Most of these events are about other players, so the text often stays as it is.
local _wrap_callback = function(marker, name)
    local callback = marker[name]

    if not callback then
        return
    end

    local peer_id = marker.data:peer_id()

    marker[name] = function(self, synced_peer_id, synced_local_player_id, new_profile, force_update)
        -- The nameplate of a player who left stays registered while a view is open, and the same peer can come back.
        if self.data.__deleted then
            return
        end

        local content = self.widget.content
        local header_text = content.header_text

        -- Vanilla leaves out a party member's own profile change, so the nameplate would keep the old title.
        callback(self, synced_peer_id, synced_local_player_id, new_profile, force_update or synced_peer_id == peer_id)

        if content.header_text ~= header_text then
            self.wru_modified = false
            self.tl_modified = false
        end
    end
end

-- The levels are written into the text that is already there. A nameplate is only created again where that
-- would leave a level or an account name behind.
local _refresh_nameplates = function(self, markers_by_id)
    local nameplates = self._nameplate_units
    local is_display_location = _is_display_location()
    local is_wru_enabled = mod.is_wru_enabled(ref)

    for unit, data in pairs(nameplates) do
        local marker_id = data.marker_id
        local marker = markers_by_id[marker_id]

        if marker then
            -- Other mods clear the modified flags while the text is still there. These two stay once the account name
            -- or the levels have been written.
            local has_account_name = marker.wru_style
            local has_levels = marker.tl_callbacks_wrapped

            if has_account_name and not is_wru_enabled or has_levels and not is_display_location then
                Managers.event:trigger("remove_world_marker", marker_id)

                nameplates[unit] = nil
                -- The game adds missing nameplates only every 4 seconds, so let it do that right away.
                self._scan_delay_duration = 0
            else
                -- Who Are You writes its part again as well, in the next frame.
                marker.wru_modified = false
                marker.tl_modified = false
            end
        end
    end
end

local _update_nameplates = function(self)
    if not mod.is_enabled_feature(ref) then
        return
    end

    local nameplates = self._nameplate_units
    -- The world markers element and its lookup table live as long as this HUD.
    local markers_by_id = self._tl_markers_by_id

    if not markers_by_id then
        markers_by_id = _get_markers_by_id()
        self._tl_markers_by_id = markers_by_id
    end

    if markers_by_id then
        if mod.should_replace(ref) then
            _refresh_nameplates(self, markers_by_id)
            mod.synced(ref)
        end

        if not _is_display_location() then
            return
        end

        for _, data in pairs(nameplates) do
            local id = data.marker_id
            local marker = markers_by_id[id]

            -- Already processed markers are skipped before any other lookup.
            -- Vanilla writes the whole text once more when the Havoc rank has loaded.
            if marker and (not marker.tl_modified or marker.rank_promise ~= marker.tl_rank_promise) then
                local player = marker.data
                local player_deleted = player.__deleted

                if not player_deleted then
                    local profile = player:profile()
                    local character_id = profile and profile.character_id
                    local true_levels = mod.get_true_levels(character_id)

                    if true_levels then
                        local widget = marker.widget
                        local content = widget.content
                        local header_text = content.header_text
                        local header_style = widget.style.header_text
                        local text_size = header_style and header_style.size

                        if not marker.tl_callbacks_wrapped then
                            marker.tl_callbacks_wrapped = true
                            _wrap_callback(marker, "_event_update_player_name")
                            _wrap_callback(marker, "cb_event_player_profile_updated")
                        end

                        content.header_text = mod.replace_level(header_text, true_levels, ref, true)
                        marker.tl_modified = true
                        marker.tl_rank_promise = marker.rank_promise

                        if text_size then
                            text_size[1] = math.max(text_size[1], NAMEPLATE_TEXT_WIDTH)
                        end
                        mod.debug.echo(content.header_text)
                        mod.debug.rendered(marker, character_id, ref)
                    end
                end
            end
        end
    end
end

mod:hook_safe(CLASS.HudElementNameplates, "update", function(self)
    mod.debug.profile_start(PROFILE_SCOPE)
    _update_nameplates(self)
    mod.debug.profile_stop(PROFILE_SCOPE)
end)