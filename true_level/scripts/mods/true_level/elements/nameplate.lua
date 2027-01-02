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

-- Vanilla (or Who Are You) writes its own text after a name or profile change. The levels are then added again.
-- Most of these events are about other players, so the text often stays as it is.
local _wrap_callback = function(marker, name)
    local callback = marker[name]

    if not callback then
        return
    end

    marker[name] = function(self, ...)
        local content = self.widget.content
        local header_text = content.header_text

        callback(self, ...)

        if content.header_text ~= header_text then
            self.tl_modified = false
        end
    end
end

local _update_nameplates = function(self)
    if not mod.is_enabled_feature(ref) then
        return
    end

    if mod.should_replace(ref) then
        local nameplate_units = self._nameplate_units

        for unit, data in pairs(nameplate_units) do
            local marker_id = data.marker_id

            if marker_id then
                Managers.event:trigger("remove_world_marker", marker_id)

                nameplate_units[unit] = nil
            end
        end

        mod.synced(ref)

        return
    end

    if not _is_display_location() then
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