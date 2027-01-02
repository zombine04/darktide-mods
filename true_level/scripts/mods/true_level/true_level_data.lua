local mod = get_mod("true_level")

local option_tables = {
    style = {},
    color = {},
    symbol = {},
    player_salvage_style = {
        { text = "player_salvage_style_text", value = "text" },
        { text = "player_salvage_style_icon", value = "icon" },
        { text = "off", value = "off" },
    },
    nameplate_display_location = {
        { text = "nameplate_display_location_everywhere", value = "everywhere" },
        { text = "nameplate_display_location_mourningstar_only", value = "mourningstar_only" },
    },
    separator = {
        { text = "separator_space", value = " " },
        { text = "separator_dot", value = "." },
        { text = "separator_middle_dot", value = "\xC2\xB7" },
        { text = "separator_colon", value = ":" },
        { text = "separator_hyphen", value = "-" },
        { text = "separator_hash", value = "#" },
        { text = "separator_pipe", value = "|" },
    },
    toggle = {
        { text = "on", value = "on" },
        { text = "off", value = "off" },
    }
}

-- style

for i, style in ipairs(mod._styles) do
    option_tables.style[#option_tables.style + 1] = { text = style, value = style }
end

-- color

local _is_duplicated = function(a)
    local join = function(t)
        return string.format("%s,%s,%s", t[2], t[3], t[4])
    end

    for i, table in ipairs(option_tables.color) do
        local b = Color[table.text](255, true)

        if join(a) == join(b) then
            return true
        end
    end

    return false
end

for i, name in ipairs(Color.list) do
    -- if not _is_duplicated(Color[name](255, true)) then
        option_tables.color[#option_tables.color + 1] = { text = name, value = name }
    -- end
end

table.sort(option_tables.color, function(a, b)
    return a.text < b.text
end)

table.insert(option_tables.color, 1, { text = "default", value = "default" })

-- symbol

for name, symbol in pairs(mod._symbols) do
    option_tables.symbol[#option_tables.symbol + 1] = { text = "symbol_" .. name, value = symbol }
end

local data = {
    name = mod:localize("mod_name"),
    description = mod:localize("mod_description"),
    is_togglable = true,
    options = {
        widgets = {
            {
                setting_id = "enable_level_up_notif",
                type = "checkbox",
                default_value = true,
            },
            {
                setting_id = "global",
                type = "group",
                sub_widgets = {
                    {
                        setting_id = "display_style",
                        type = "dropdown",
                        default_value = "separate",
                        tooltip = "display_style_desc",
                        options = option_tables.style,
                        sub_widgets = {
                            {
                                setting_id = "prioritize_other_levels",
                                type = "checkbox",
                                default_value = false,
                                tooltip = "prioritize_other_levels_desc"
                            },
                            {
                                setting_id = "level_icon",
                                type = "dropdown",
                                default_value = mod._symbols.level,
                                options = table.clone(option_tables.symbol),
                            },
                            {
                                setting_id = "level_color",
                                type = "dropdown",
                                default_value = "default",
                                options = table.clone(option_tables.color),
                            },
                        },
                    },
                    {
                        setting_id = "enable_account_level",
                        type = "checkbox",
                        default_value = false,
                        tooltip = "account_level_desc",
                        sub_widgets = {
                            {
                                setting_id = "account_level_icon",
                                type = "dropdown",
                                default_value = mod._symbols.player,
                                options = table.clone(option_tables.symbol),
                            },
                            {
                                setting_id = "account_level_color",
                                type = "dropdown",
                                default_value = "default",
                                options = table.clone(option_tables.color),
                            },
                        },
                    },
                    {
                        setting_id = "enable_prestige_level",
                        type = "checkbox",
                        default_value = false,
                        tooltip = "prestige_level_desc",
                        sub_widgets = {
                            {
                                setting_id = "prestige_level_icon",
                                type = "dropdown",
                                default_value = mod._symbols.aquila,
                                options = table.clone(option_tables.symbol),
                            },
                            {
                                setting_id = "prestige_level_color",
                                type = "dropdown",
                                default_value = "pale_golden_rod",
                                options = table.clone(option_tables.color),
                            },
                        },
                    },
                    {
                        setting_id = "enable_havoc_rank",
                        type = "checkbox",
                        default_value = true,
                        sub_widgets = {
                            {
                                setting_id = "havoc_rank_icon",
                                type = "dropdown",
                                default_value = mod._symbols.havoc_rank,
                                options = table.clone(option_tables.symbol),
                            },
                            {
                                setting_id = "havoc_rank_color",
                                type = "dropdown",
                                default_value = "default",
                                options = table.clone(option_tables.color),
                            },
                        },
                    },
                    {
                        setting_id = "enable_havoc_assignment",
                        type = "checkbox",
                        default_value = true,
                        sub_widgets = {
                            {
                                setting_id = "havoc_assignment_icon",
                                type = "dropdown",
                                default_value = mod._symbols.havoc_assignment,
                                options = table.clone(option_tables.symbol),
                            },
                            {
                                setting_id = "havoc_assignment_color",
                                type = "dropdown",
                                default_value = "default",
                                options = table.clone(option_tables.color),
                            },
                            {
                                setting_id = "enable_havoc_assignment_charges",
                                type = "checkbox",
                                default_value = true,
                                tooltip = "havoc_assignment_charges_desc",
                            },
                        },
                    },
                    {
                        setting_id = "enable_havoc_missions",
                        type = "checkbox",
                        default_value = false,
                        tooltip = "havoc_missions_desc",
                        sub_widgets = {
                            {
                                setting_id = "havoc_missions_icon",
                                type = "dropdown",
                                default_value = mod._symbols.penance,
                                options = table.clone(option_tables.symbol),
                            },
                            {
                                setting_id = "havoc_missions_color",
                                type = "dropdown",
                                default_value = "default",
                                options = table.clone(option_tables.color),
                            },
                            {
                                setting_id = "share_havoc_missions",
                                type = "checkbox",
                                default_value = true,
                                tooltip = "share_havoc_missions_desc",
                            },
                        },
                    },
                    {
                        setting_id = "separator",
                        type = "dropdown",
                        default_value = " ",
                        options = table.clone(option_tables.separator),
                    },
                }
            },
        }
    }
}

local widgets = data.options.widgets

local get_child_options = function(key)
    local child_options = table.clone(option_tables[key])
    table.insert(child_options, 1, { text = "use_global", value = "use_global"})

    return child_options
end

for i, ele in ipairs(mod._elements) do
    widgets[#widgets + 1] = {
        setting_id = ele,
        type = "group",
        sub_widgets = {
            {
                setting_id = "enable_" .. ele,
                type = "checkbox",
                default_value = true,
            },
            {
                setting_id = "display_style_" .. ele,
                type = "dropdown",
                default_value = "use_global",
                options = get_child_options("style"),
                sub_widgets = {
                    {
                        setting_id = "prioritize_other_levels_" .. ele,
                        type = "dropdown",
                        default_value = "use_global",
                        tooltip = "prioritize_other_levels_desc",
                        options = get_child_options("toggle"),
                    },
                    {
                        setting_id = "level_icon_" .. ele,
                        type = "dropdown",
                        default_value = "use_global",
                        options = get_child_options("symbol"),
                    },
                    {
                        setting_id = "level_color_" .. ele,
                        type = "dropdown",
                        default_value = "use_global",
                        options = get_child_options("color"),
                    },
                }
            },
            {
                setting_id = "enable_account_level_" .. ele,
                type = "dropdown",
                -- the main menu already shows the account level below the character slots
                default_value = ele == "main_menu" and "off" or "use_global",
                tooltip = "account_level_desc",
                options = get_child_options("toggle"),
                sub_widgets = {
                    {
                        setting_id = "account_level_icon_" .. ele,
                        type = "dropdown",
                        default_value = "use_global",
                        options = get_child_options("symbol"),
                    },
                    {
                        setting_id = "account_level_color_" .. ele,
                        type = "dropdown",
                        default_value = "use_global",
                        options = get_child_options("color"),
                    },
                },
            },
            {
                setting_id = "enable_prestige_level_" .. ele,
                type = "dropdown",
                default_value = "use_global",
                options = get_child_options("toggle"),
                sub_widgets = {
                    {
                        setting_id = "prestige_level_icon_" .. ele,
                        type = "dropdown",
                        default_value = "use_global",
                        options = get_child_options("symbol"),
                    },
                    {
                        setting_id = "prestige_level_color_" .. ele,
                        type = "dropdown",
                        default_value = "use_global",
                        options = get_child_options("color"),
                    },
                },
            },
            {
                setting_id = "enable_havoc_rank_" .. ele,
                type = "dropdown",
                default_value = "use_global",
                options = get_child_options("toggle"),
                sub_widgets = {
                    {
                        setting_id = "havoc_rank_icon_" .. ele,
                        type = "dropdown",
                        default_value = "use_global",
                        options = get_child_options("symbol"),
                    },
                    {
                        setting_id = "havoc_rank_color_" .. ele,
                        type = "dropdown",
                        default_value = "use_global",
                        options = get_child_options("color"),
                    },
                },
            },
            {
                setting_id = "enable_havoc_assignment_" .. ele,
                type = "dropdown",
                default_value = "use_global",
                options = get_child_options("toggle"),
                sub_widgets = {
                    {
                        setting_id = "havoc_assignment_icon_" .. ele,
                        type = "dropdown",
                        default_value = "use_global",
                        options = get_child_options("symbol"),
                    },
                    {
                        setting_id = "havoc_assignment_color_" .. ele,
                        type = "dropdown",
                        default_value = "use_global",
                        options = get_child_options("color"),
                    },
                    {
                        setting_id = "enable_havoc_assignment_charges_" .. ele,
                        type = "dropdown",
                        default_value = "use_global",
                        tooltip = "havoc_assignment_charges_desc",
                        options = get_child_options("toggle"),
                    },
                },
            },
            {
                setting_id = "enable_havoc_missions_" .. ele,
                type = "dropdown",
                default_value = "use_global",
                tooltip = "havoc_missions_desc",
                options = get_child_options("toggle"),
                sub_widgets = {
                    {
                        setting_id = "havoc_missions_icon_" .. ele,
                        type = "dropdown",
                        default_value = "use_global",
                        options = get_child_options("symbol"),
                    },
                    {
                        setting_id = "havoc_missions_color_" .. ele,
                        type = "dropdown",
                        default_value = "use_global",
                        options = get_child_options("color"),
                    },
                },
            },
            {
                setting_id = "separator_" .. ele,
                type = "dropdown",
                default_value = "use_global",
                options = get_child_options("separator"),
            },
        }
    }

    if ele == "team_panel" then
        table.append(widgets[#widgets].sub_widgets, {
            {
                setting_id = "hub_name_extra_width",
                type = "numeric",
                default_value = 300,
                range = { 0, 700 },
                step_size_value = 10,
                tooltip = "hub_name_extra_width_desc",
            },
            {
                setting_id = "player_salvage_style",
                type = "dropdown",
                default_value = "text",
                options = table.clone(option_tables.player_salvage_style),
                sub_widgets = {
                    {
                        setting_id = "player_salvage_color",
                        type = "dropdown",
                        default_value = "default",
                        options = table.clone(option_tables.color),
                    }
                }
            },
        })
    elseif ele == "nameplate" then
        table.append(widgets[#widgets].sub_widgets, {
            {
                setting_id = "nameplate_display_location",
                type = "dropdown",
                default_value = "everywhere",
                options = table.clone(option_tables.nameplate_display_location),
            },
        })
    end
end

widgets[#widgets + 1] = {
    setting_id = "debug_mode",
    type = "group",
    sub_widgets = {
        {
            setting_id = "enable_debug_mode",
            type = "checkbox",
            default_value = false,
        },
    },
}

return data
