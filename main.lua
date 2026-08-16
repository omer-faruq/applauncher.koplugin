local BD = require("ui/bidi")
local ButtonDialog = require("ui/widget/buttondialog")
local CenterContainer = require("ui/widget/container/centercontainer")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local LuaSettings = require("luasettings")
local Menu = require("ui/widget/menu")
local PluginLoader = require("pluginloader")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local Utf8Proc = require("ffi/utf8proc")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffiUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local _ = require("gettext")

-- UI modules required by the sort overlay
local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local GestureRange = require("ui/gesturerange")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local IconWidget = require("ui/widget/iconwidget")
local Button = require("ui/widget/button")
local InputContainer = require("ui/widget/container/inputcontainer")
local Widget = require("ui/widget/widget")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local VerticalGroup = require("ui/widget/verticalgroup")

local Screen = Device.screen
local joinPath = ffiUtil.joinPath

local AppLauncher = WidgetContainer:extend{
    name = "applauncher",
    is_doc_only = false,
}

local function getPluginIdFromPath(path)
    if type(path) ~= "string" then
        return nil
    end
    return path:match("([^/\\]+)%.koplugin$")
end

local function slugify(text)
    text = (text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    text = text:lower()
    text = text:gsub("[^%w]+", "_")
    text = text:gsub("_+", "_")
    text = text:gsub("^_", ""):gsub("_$", "")
    if text == "" then
        text = "category"
    end
    return text
end

local function isPluginWidget(widget)
    if not widget or widget.path == nil then
        return false
    end
    return type(widget.path) == "string" and widget.path:sub(-9) == ".koplugin"
end

function AppLauncher:init()
    self.settings_path = joinPath(DataStorage:getSettingsDir(), "applauncher.lua")
    self.settings = LuaSettings:open(self.settings_path)
    -- One-time cleanup of the obsolete action_cache_snapshot from earlier versions.
    if self.settings:has("action_cache_snapshot") then
        self.settings:saveSetting("action_cache_snapshot", nil)
        self.settings:flush()
    end
    self:ensureDefaults()

    Dispatcher:init()
    self:onDispatcherRegisterActions()

    if self.ui and self.ui.menu and self.ui.menu.registerToMainMenu then
        self.ui.menu:registerToMainMenu(self)
    end
end

function AppLauncher:_normalizeSubItemTable(t)
    if type(t) ~= "table" then
        return t
    end
    if #t > 0 then
        return t
    end
    if next(t) == nil then
        return {
            {
                text = _("(Empty)"),
                enabled = false,
            },
        }
    end
    local arr = {}
    for __, v in pairs(t) do
        if type(v) == "table" then
            table.insert(arr, v)
        end
    end
    if #arr == 0 then
        return {
            {
                text = _("(Empty)"),
                enabled = false,
            },
        }
    end
    return arr
end

function AppLauncher:onDispatcherRegisterActions()
    Dispatcher:registerAction("applauncher_open", {
        category = "none",
        event = "AppLauncherOpen",
        title = _("App Launcher"),
        general = true,
    })
end

function AppLauncher:addToMainMenu(menu_items)
    menu_items.applauncher = {
        text = _("App Launcher"),
        sorting_hint = "tools",
        callback = function()
            self:open()
        end,
    }
end

function AppLauncher:onAppLauncherOpen()
    self:open()
end

function AppLauncher:ensureDefaults()
    local categories = self.settings:readSetting("categories")
    if type(categories) ~= "table" or #categories == 0 then
        categories = {
            { id = "favorites", title = _("Favorites"), icon = "star.full" },
            { id = "games", title = _("Games"), icon = "appbar.pokeball" },
            { id = "tools", title = _("Tools"), icon = "appbar.tools" },
            { id = "network", title = _("Network"), icon = "wifi" },
        }
        self.settings:saveSetting("categories", categories)
    end

    local assignments = self.settings:readSetting("assignments")
    if type(assignments) ~= "table" then
        assignments = {}
        self.settings:saveSetting("assignments", assignments)
    end

    self.settings:flush()
end

function AppLauncher:getCategories()
    local categories = self.settings:readSetting("categories")
    if type(categories) ~= "table" then
        return {}
    end
    return categories
end

function AppLauncher:getAssignments()
    local assignments = self.settings:readSetting("assignments")
    if type(assignments) ~= "table" then
        return {}
    end
    return assignments
end

--[[--
Custom ordering of actions within each category.
category_order is a table: category_id -> { ordered array of action_ids }.
Only actions the user has manually ordered appear in the array; the rest
(newly installed plugins, etc.) are appended sorted by label via the fallback
logic in getActionsForCategory, so existing order is never disturbed.
--]]
function AppLauncher:getCategoryActionOrder(category_id)
    local order = self.settings:readSetting("category_order")
    if type(order) ~= "table" then
        order = {}
    end
    local list = order[category_id]
    if type(list) ~= "table" then
        list = {}
    end
    return list
end

function AppLauncher:setCategoryActionOrder(category_id, list)
    local order = self.settings:readSetting("category_order")
    if type(order) ~= "table" then
        order = {}
    end
    order[category_id] = list
    self.settings:saveSetting("category_order", order)
    self.settings:flush()
end

-- Note: reorderCategory / reorderAction were removed -- ordering now goes through applyCategoryOrder / setCategoryActionOrder.

function AppLauncher:setAssignment(action_id, category_id)
    local assignments = self:getAssignments()
    if category_id then
        assignments[action_id] = category_id
    else
        assignments[action_id] = nil
    end
    self.settings:saveSetting("assignments", assignments)
    self.settings:flush()
end

function AppLauncher:addCategory(title)
    local categories = self:getCategories()
    local id_base = slugify(title)
    local id = id_base
    local used = {}
    for i, cat in ipairs(categories) do
        used[cat.id] = true
    end
    local n = 2
    while used[id] do
        id = string.format("%s_%d", id_base, n)
        n = n + 1
    end
    table.insert(categories, { id = id, title = title, icon = "appbar.tools" })
    self.settings:saveSetting("categories", categories)
    self.settings:flush()
    return id
end

function AppLauncher:setCategoryIcon(category_id, icon)
    local categories = self:getCategories()
    for i, cat in ipairs(categories) do
        if cat.id == category_id then
            cat.icon = icon
            break
        end
    end
    self.settings:saveSetting("categories", categories)
    self.settings:flush()
end

local function listIconNamesInDir(dir)
    local icons = {}
    local seen = {}
    if lfs.attributes(dir, "mode") ~= "directory" then
        return icons
    end
    for entry in lfs.dir(dir) do
        if entry ~= "." and entry ~= ".." then
            local name = entry:match("^(.*)%.svg$") or entry:match("^(.*)%.png$")
            if name and not seen[name] then
                seen[name] = true
                table.insert(icons, name)
            end
        end
    end
    table.sort(icons)
    return icons
end

function AppLauncher:ensureIconAvailable(icon_name)
    if type(icon_name) ~= "string" or icon_name == "" then
        return
    end

    local md_svg = "resources/icons/mdlight/" .. icon_name .. ".svg"
    local md_png = "resources/icons/mdlight/" .. icon_name .. ".png"
    if lfs.attributes(md_svg, "mode") == "file" or lfs.attributes(md_png, "mode") == "file" then
        return
    end

    local src_svg = "icons/" .. icon_name .. ".svg"
    local src_png = "icons/" .. icon_name .. ".png"
    local src
    if lfs.attributes(src_svg, "mode") == "file" then
        src = src_svg
    elseif lfs.attributes(src_png, "mode") == "file" then
        src = src_png
    else
        return
    end

    local user_icons_dir = DataStorage:getDataDir() .. "/icons"
    if lfs.attributes(user_icons_dir, "mode") ~= "directory" then
        lfs.mkdir(user_icons_dir)
    end
    local ext = src:match("%.([^.]+)$") or "svg"
    local dst = user_icons_dir .. "/" .. icon_name .. "." .. ext
    pcall(ffiUtil.copyFile, src, dst)
end

function AppLauncher:showIconPicker(category)
    if not category or not category.id then
        return
    end

    local items = {}
    local icons = {}
    local seen = {}

    local function addFromDir(dir)
        for i, name in ipairs(listIconNamesInDir(dir)) do
            if not seen[name] then
                seen[name] = true
                table.insert(icons, name)
            end
        end
    end

    addFromDir("resources/icons/mdlight")
    addFromDir("icons")
    addFromDir(DataStorage:getDataDir() .. "/icons")

    table.sort(icons)

    for i, name in ipairs(icons) do
        table.insert(items, {
            text = name,
            checked = (category.icon == name),
            callback = function()
                self:ensureIconAvailable(name)
                UIManager:show(ConfirmBox:new{
                    text = string.format(_("Use this icon?\n\n%s"), name),
                    icon = name,
                    ok_text = _("Use"),
                    ok_callback = function()
                        self:setCategoryIcon(category.id, name)
                        if self._icon_picker_menu then
                            UIManager:close(self._icon_picker_menu)
                            self._icon_picker_menu = nil
                        end
                        self:reopenMenu(true)
                    end,
                })
            end,
        })
    end

    table.insert(items, {
        text = _("Cancel"),
        callback = function()
            UIManager:close(self._icon_picker_menu)
            self._icon_picker_menu = nil
        end,
    })

    self._icon_picker_menu = Menu:new{
        title = _("Choose icon"),
        item_table = items,
        width = Screen:getWidth() - 100,
    }
    UIManager:show(self._icon_picker_menu)
end

function AppLauncher:renameCategory(category_id, new_title)
    local categories = self:getCategories()
    for i, cat in ipairs(categories) do
        if cat.id == category_id then
            cat.title = new_title
            break
        end
    end
    self.settings:saveSetting("categories", categories)
    self.settings:flush()
end

function AppLauncher:deleteCategory(category_id)
    local categories = self:getCategories()
    for i = #categories, 1, -1 do
        if categories[i].id == category_id then
            table.remove(categories, i)
            break
        end
    end

    local assignments = self:getAssignments()
    for action_id, assigned_id in pairs(assignments) do
        if assigned_id == category_id then
            assignments[action_id] = nil
        end
    end

    self.settings:saveSetting("categories", categories)
    self.settings:saveSetting("assignments", assignments)
    self.settings:flush()
end

function AppLauncher:buildActionCache(force)
    if self._action_cache and not force then
        return self._action_cache
    end

    local cache = {
        actions = {},
        ordered_ids = {},
        system_ordered_ids = {},
        built_at = os.time(),
        debug = {
            source = nil,
            registered_widgets_type = nil,
            widget_candidates = 0,
            action_candidates = 0,
        },
    }

    local menu = self.ui and self.ui.menu
    local registered = menu and menu.registered_widgets

    cache.debug.registered_widgets_type = type(registered)

    -- Collect plugin menu entries (use an isolated tmp table so we do not affect KOReader's menu_items)
    local seen_plugins = {}
    cache.debug.widget_candidates = 0
    local plugin_menu_keys = {}

    local function collectFromWidgets(widgets_list)
        if type(widgets_list) ~= "table" then
            return
        end
        for __, widget in pairs(widgets_list) do
            cache.debug.widget_candidates = cache.debug.widget_candidates + 1
            if widget ~= self and isPluginWidget(widget) and type(widget.addToMainMenu) == "function" then
                local plugin_id = getPluginIdFromPath(widget.path) or (widget.path or "plugin")
                if seen_plugins[plugin_id] then
                    -- Already processed this plugin, skip
                else
                    seen_plugins[plugin_id] = true
                    local tmp = {}
                    local ok = pcall(widget.addToMainMenu, widget, tmp)
                    if ok then
                        for key, item in pairs(tmp) do
                            plugin_menu_keys[tostring(key)] = true
                            if type(item) == "table" then
                                local action_id = string.format("%s:%s", plugin_id, tostring(key))
                                local label
                                local ok_label = pcall(function()
                                    label = Menu.getMenuText(item)
                                end)
                                if not ok_label or not label or label == "" or label == "nil" then
                                    local fallback = tostring(item.text)
                                    if fallback and fallback ~= "" and fallback ~= "nil" then
                                        label = fallback
                                    else
                                        label = action_id
                                    end
                                end
                                cache.actions[action_id] = {
                                    id = action_id,
                                    plugin_name = plugin_id,
                                    menu_key = key,
                                    label = label,
                                    item = item,
                                }
                                table.insert(cache.ordered_ids, action_id)
                                cache.debug.action_candidates = cache.debug.action_candidates + 1
                            end
                        end
                    end
                end
            end
        end
    end

    -- Source 1: registered_widgets (widgets already registered with the current menu)
    if type(registered) == "table" then
        cache.debug.source = "registered_widgets"
        collectFromWidgets(registered)
    end

    -- Source 2: PluginLoader (all enabled .koplugin plugins, including those not registered with the menu).
    -- Note: loadPlugins returns plugin *modules* (classes), not live instances. addToMainMenu therefore runs without self.ui/self.settings
    -- and usually fails silently inside the pcall. Any partial success can produce callbacks bound to an uninstantiated module.
    -- We keep the call because loadPlugins is memoized and the pcall prevents crashes; registered_widgets above remains the primary source.
    local ok_plugins, enabled_plugins = pcall(function()
        return PluginLoader:loadPlugins()
    end)
    if ok_plugins and type(enabled_plugins) == "table" then
        if cache.debug.source ~= "registered_widgets" then
            cache.debug.source = "pluginloader"
        end
        collectFromWidgets(enabled_plugins)
    end

    if menu and type(menu.setUpdateItemTable) == "function" then
        pcall(menu.setUpdateItemTable, menu)
    end

    local system_seen = {}
    local function addSystemAction(menu_key, item)
        local key_s = tostring(menu_key)
        if key_s == "KOMenu:menu_buttons" then
            return
        end
        if plugin_menu_keys[key_s] then
            return
        end
        if system_seen[key_s] then
            return
        end
        if type(item) ~= "table" then
            return
        end
        if item.separator then
            return
        end
        if not (item.callback or item.callback_func or item.sub_item_table or item.sub_item_table_func
            or item.text or item.text_func) then
            return
        end
        local action_id = string.format("system:%s", key_s)
        local label
        local ok_label = pcall(function()
            label = Menu.getMenuText(item)
        end)
        if not ok_label or not label or label == "" or label == "nil" then
            local fallback = tostring(item.text)
            if fallback and fallback ~= "" and fallback ~= "nil" then
                label = fallback
            else
                label = key_s
            end
        end
        cache.actions[action_id] = {
            id = action_id,
            plugin_name = "system",
            menu_key = menu_key,
            label = label,
            item = item,
        }
        table.insert(cache.system_ordered_ids, action_id)
        system_seen[key_s] = true
    end

    local function walkSystemMenuTable(t)
        if type(t) ~= "table" then
            return
        end
        for __, v in ipairs(t) do
            if type(v) == "table" then
                local id = v.id
                if id then
                    addSystemAction(id, v)
                end
                local sub = v.sub_item_table
                if type(sub) == "table" then
                    walkSystemMenuTable(sub)
                end
                -- Do not call sub_item_table_func: those functions assume they are invoked during user interaction,
                -- and calling them ahead of time can trigger side effects (dialogs, network requests, etc.)
            end
        end
    end

    local tab_item_table = menu and menu.tab_item_table
    if type(tab_item_table) == "table" and #tab_item_table > 0 then
        for __, tab in ipairs(tab_item_table) do
            walkSystemMenuTable(tab)
        end
    else
        local menu_items = menu and menu.menu_items
        if type(menu_items) == "table" then
            for key, item in pairs(menu_items) do
                addSystemAction(key, item)
                local sub = item and item.sub_item_table
                if type(sub) == "table" then
                    walkSystemMenuTable(sub)
                end
            end
        end
    end

    table.sort(cache.ordered_ids, function(a, b)
        local aa = cache.actions[a] and cache.actions[a].label or ""
        local bb = cache.actions[b] and cache.actions[b].label or ""

        aa = Utf8Proc.lowercase(util.fixUtf8(aa, "?"))
        bb = Utf8Proc.lowercase(util.fixUtf8(bb, "?"))
        return aa < bb
    end)

    table.sort(cache.system_ordered_ids, function(a, b)
        local aa = cache.actions[a] and cache.actions[a].label or ""
        local bb = cache.actions[b] and cache.actions[b].label or ""

        aa = Utf8Proc.lowercase(util.fixUtf8(aa, "?"))
        bb = Utf8Proc.lowercase(util.fixUtf8(bb, "?"))
        return aa < bb
    end)

    -- === Stage 4: recover missing assigned actions ===
    -- Some plugins (e.g. zlibrary, opdsplus) return empty or different keys from addToMainMenu in ReaderUI,
    -- so their actions are missing from the cache. Try to recover them from menu.menu_items here.
    local assignments = self:getAssignments()
    local menu_items = menu and menu.menu_items
    if type(menu_items) == "table" then
        for action_id, cat_id in pairs(assignments) do
            if not cache.actions[action_id] then
                local saved_plugin_id, saved_menu_key = action_id:match("^(.-):(.+)$")
                if saved_menu_key then
                    -- Strategy A: look up directly in menu.menu_items by key
                    local item = menu_items[saved_menu_key]
                    if type(item) == "table" and (item.callback or item.sub_item_table
                        or item.sub_item_table_func or item.callback_func) then
                        local label
                        pcall(function()
                            label = Menu.getMenuText(item)
                        end)
                        if not label or label == "" or label == "nil" then
                            local fallback = tostring(item.text)
                            if fallback and fallback ~= "" and fallback ~= "nil" then
                                label = fallback
                            else
                                label = saved_menu_key
                            end
                        end
                        cache.actions[action_id] = {
                            id = action_id,
                            plugin_name = saved_plugin_id,
                            menu_key = saved_menu_key,
                            label = label,
                            item = item,
                        }
                        table.insert(cache.ordered_ids, action_id)
                    else
                        -- Strategy B: walk menu.menu_items and match by plugin_id prefix
                        for key, mitem in pairs(menu_items) do
                            local key_s = tostring(key)
                            if key_s ~= "KOMenu:menu_buttons" and not cache.actions[action_id] then
                                local rebuilt_id = string.format("%s:%s", saved_plugin_id, key_s)
                                if rebuilt_id == action_id then
                                    local label
                                    pcall(function()
                                        label = Menu.getMenuText(mitem)
                                    end)
                                    if not label or label == "" or label == "nil" then
                                        local fallback = tostring(mitem.text)
                                        if fallback and fallback ~= "" and fallback ~= "nil" then
                                            label = fallback
                                        else
                                            label = key_s
                                        end
                                    end
                                    cache.actions[action_id] = {
                                        id = action_id,
                                        plugin_name = saved_plugin_id,
                                        menu_key = key,
                                        label = label,
                                        item = mitem,
                                    }
                                    table.insert(cache.ordered_ids, action_id)
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    self._action_cache = cache
    return cache
end

function AppLauncher:getActionById(action_id)
    local cache = self:buildActionCache(false)
    if cache and cache.actions then
        return cache.actions[action_id]
    end
    return nil
end

function AppLauncher:getActionsForCategory(category_id, cache)
    cache = cache or self:buildActionCache(false)
    local assignments = self:getAssignments()
    local custom = self:getCategoryActionOrder(category_id)

    -- 1. Collect all actions belonging to this category (exact + fuzzy, tolerates menu_key drift)
    local members = {}
    local rest = {}
    for action_id, assigned_cat in pairs(assignments) do
        if assigned_cat == category_id and cache.actions[action_id] then
            members[action_id] = true
            table.insert(rest, action_id)
        end
    end
    for action_id, assigned_cat in pairs(assignments) do
        if assigned_cat == category_id and not members[action_id] then
            local saved_plugin_id, saved_menu_key = action_id:match("^(.-):(.+)$")
            if saved_menu_key then
                for cid, cached_action in pairs(cache.actions) do
                    if cached_action.menu_key == saved_menu_key and not members[cid] then
                        -- Do not recover an action that is already assigned to a different category.
                        local cached_assignment = assignments[cid]
                        if not cached_assignment or cached_assignment == category_id then
                            members[cid] = true
                            table.insert(rest, cid)
                            break
                        end
                    end
                end
            end
        end
    end

    -- 2. Order: emit the user's category_order first, then append any newly discovered actions sorted by label.
    --    This guarantees an established order is never reshuffled by plugin discovery or cache rebuilds unless the user reorders.
    local results = {}
    local seen = {}
    for __, action_id in ipairs(custom) do
        if members[action_id] then
            table.insert(results, action_id)
            seen[action_id] = true
        end
    end
    table.sort(rest, function(a, b)
        local aa = cache.actions[a] and cache.actions[a].label or ""
        local bb = cache.actions[b] and cache.actions[b].label or ""
        aa = Utf8Proc.lowercase(util.fixUtf8(aa, "?"))
        bb = Utf8Proc.lowercase(util.fixUtf8(bb, "?"))
        return aa < bb
    end)
    for __, action_id in ipairs(rest) do
        if not seen[action_id] then
            table.insert(results, action_id)
            seen[action_id] = true
        end
    end

    return results
end

function AppLauncher:showCategoryHoldMenu(category)
    local dialog
    dialog = ButtonDialog:new{
        title = category.title or _("Category"),
        buttons = {{
            {
                text = _("Rename"),
                callback = function()
                    UIManager:close(dialog)
                    local input
                    input = InputDialog:new{
                        title = _("Rename category"),
                        input = category.title or "",
                        buttons = {
                            {
                                {
                                    text = _("Cancel"),
                                    callback = function()
                                        UIManager:close(input)
                                    end,
                                },
                                {
                                    text = _("OK"),
                                    is_enter_default = true,
                                    callback = function()
                                        local new_title = input:getInputText() or ""
                                        new_title = new_title:gsub("^%s+", ""):gsub("%s+$", "")
                                        UIManager:close(input)
                                        if new_title ~= "" then
                                            self:renameCategory(category.id, new_title)
                                            self:reopenMenu(true)
                                        end
                                    end,
                                },
                            },
                        },
                    }
                    UIManager:show(input)
                end,
            },
            {
                text = _("Change icon"),
                callback = function()
                    UIManager:close(dialog)
                    self:showIconPicker(category)
                end,
            },
            {
                text = _("Delete"),
                callback = function()
                    UIManager:close(dialog)
                    UIManager:show(ConfirmBox:new{
                        text = _("Delete this category?"),
                        ok_text = _("Delete"),
                        ok_callback = function()
                            self:deleteCategory(category.id)
                            self:reopenMenu(true)
                        end,
                    })
                end,
            },
            {
                text = _("Cancel"),
                callback = function()
                    UIManager:close(dialog)
                end,
            },
        }},
    }
    UIManager:show(dialog)
end

function AppLauncher:closeActionHoldDialog()
    if self._action_hold_dialog then
        UIManager:close(self._action_hold_dialog)
        self._action_hold_dialog = nil
    end
end

function AppLauncher:_warnOnce(key, msg)
    if not self._warned_keys then
        self._warned_keys = {}
    end
    if self._warned_keys[key] then
        return
    end
    self._warned_keys[key] = true
    logger.warn(msg)
end

function AppLauncher:_safeWrap(action_id, kind, fn, default)
    if type(fn) ~= "function" then
        return fn
    end
    return function(...)
        local ok, res = pcall(fn, ...)
        if ok then
            return res
        end
        self:_warnOnce(string.format("%s:%s", tostring(action_id), tostring(kind)),
            string.format("applauncher: %s failed for %s", tostring(kind), tostring(action_id)))
        return default
    end
end

function AppLauncher:_safeWrapCallback(action_id, kind, fn)
    if type(fn) ~= "function" then
        return fn
    end
    return function(...)
        local ok, err = pcall(fn, ...)
        if ok then
            return
        end
        self:_warnOnce(string.format("%s:%s", tostring(action_id), tostring(kind)),
            string.format("applauncher: %s failed for %s: %s", tostring(kind), tostring(action_id), tostring(err)))
        UIManager:show(InfoMessage:new{ text = tostring(err) })
    end
end

function AppLauncher:refreshMenuAfterAssignment()
    if not self._active_menu then
        return
    end

    if self._active_menu.tab_item_table then
        self._active_menu.tab_item_table = self:buildTabItemTable()
    end

    if type(self._active_menu.updateItems) == "function" then
        pcall(self._active_menu.updateItems, self._active_menu, self._active_menu.page, self._active_menu.parent_id)
    end
end

function AppLauncher:showActionHoldMenu(action_id, category_id)
    local action = self:getActionById(action_id)
    if not action then
        return
    end

    local categories = self:getCategories()
    local assignments = self:getAssignments()
    local current_category = assignments[action_id]
    local current_category_title
    if current_category then
        for i, cat in ipairs(categories) do
            if cat.id == current_category then
                current_category_title = cat.title
                break
            end
        end
    end

    local buttons = {}

    local row = {}
    for i, cat in ipairs(categories) do
        table.insert(row, {
            text = cat.title,
            callback = function()
                self:setAssignment(action_id, cat.id)
                self:closeActionHoldDialog()
                self:refreshMenuAfterAssignment()
            end,
        })
        if #row == 2 then
            table.insert(buttons, row)
            row = {}
        end
    end
    if #row > 0 then
        table.insert(buttons, row)
    end

    if current_category then
        table.insert(buttons, {
            {
                text = _("Remove from category"),
                callback = function()
                    self:setAssignment(action_id, nil)
                    self:closeActionHoldDialog()
                    self:refreshMenuAfterAssignment()
                end,
            },
        })
    end

    if category_id then
        table.insert(buttons, {
            {
                text = _("Reorder"),
                callback = function()
                    self:closeActionHoldDialog()
                    self:openActionSort(category_id, action_id)
                end,
            },
        })
    end

    local original_hold_callback = action.item and action.item.hold_callback
    if type(original_hold_callback) == "function" then
        table.insert(buttons, {
            {
                text = _("Original long-press action"),
                callback = function()
                    local ok = pcall(original_hold_callback, self._active_menu, action.item)
                    if not ok then
                        ok = pcall(original_hold_callback, self._active_menu)
                    end
                    if not ok then
                        pcall(original_hold_callback)
                    end
                end,
            },
        })
    end

    table.insert(buttons, {
        {
            text = _("Cancel"),
            callback = function()
                self:closeActionHoldDialog()
            end,
        },
    })

    local title = action.label or _("Action")
    if current_category_title then
        title = string.format("%s\n(%s)", title, current_category_title)
    end

    self._action_hold_dialog = ButtonDialog:new{
        title = title,
        buttons = buttons,
    }
    UIManager:show(self._action_hold_dialog)
end

function AppLauncher:makeHubMenuItemForAction(action_id, category_id)
    local action = self:getActionById(action_id)
    if not action or not action.item then
        return nil
    end

    local item = action.item

    local fallback_text = item.text
    if type(fallback_text) ~= "string" or fallback_text == "" then
        fallback_text = action.label or _("Action")
    end

    local sub_item_table_func
    if type(item.sub_item_table_func) == "function" then
        sub_item_table_func = function()
            local ok, res = pcall(item.sub_item_table_func)
            if not ok then
                self:_warnOnce(string.format("%s:%s", tostring(action_id), "sub_item_table_func"),
                    string.format("applauncher: sub_item_table_func failed for %s", tostring(action_id)))
                return nil
            end
            return self:_normalizeSubItemTable(res)
        end
    end

    local entry = {
        text = item.text,
        text_func = self:_safeWrap(action_id, "text_func", item.text_func, fallback_text),
        enabled = item.enabled,
        enabled_func = self:_safeWrap(action_id, "enabled_func", item.enabled_func, true),
        checked = item.checked,
        checked_func = self:_safeWrap(action_id, "checked_func", item.checked_func, false),
        radio = item.radio,
        callback = self:_safeWrapCallback(action_id, "callback", item.callback),
        callback_func = self:_safeWrapCallback(action_id, "callback_func", item.callback_func),
        sub_item_table = self:_normalizeSubItemTable(item.sub_item_table),
        sub_item_table_func = sub_item_table_func,
        keep_menu_open = item.keep_menu_open,
        help_text = item.help_text,
        help_text_func = self:_safeWrap(action_id, "help_text_func", item.help_text_func, nil),
        hold_keep_menu_open = true,
        hold_callback = function()
            self:showActionHoldMenu(action_id, category_id)
        end,
    }

    return entry
end

function AppLauncher:makeCategoryMenuItem(category)
    return {
        text = category.title,
        sub_item_table_func = function()
            local action_ids = self:getActionsForCategory(category.id)
            local entries = {}
            for i, action_id in ipairs(action_ids) do
                local item = self:makeHubMenuItemForAction(action_id, category.id)
                if item then
                    table.insert(entries, item)
                end
            end
            if #entries == 0 then
                table.insert(entries, {
                    text = _("(Empty)"),
                    enabled = false,
                })
            end
            return entries
        end,
        hold_callback = function()
            self:showCategoryHoldMenu(category)
        end,
        hold_keep_menu_open = true,
    }
end

function AppLauncher:buildTabItemTable()
    self:buildActionCache(false)

    local categories = self:getCategories()
    local cache = self:buildActionCache(false)

    local tabs = {}
    for i, cat in ipairs(categories) do
        local tab = { icon = cat.icon or "appbar.tools" }
        local action_ids = self:getActionsForCategory(cat.id)
        for j, action_id in ipairs(action_ids) do
            local entry = self:makeHubMenuItemForAction(action_id, cat.id)
            if entry then
                table.insert(tab, entry)
            end
        end
        if #tab == 0 then
            table.insert(tab, {
                text = _("(Empty)"),
                enabled = false,
            })
        end
        table.insert(tabs, tab)
    end

    local settings_tab = { icon = "appbar.settings" }
    table.insert(settings_tab, {
        text = _("All apps"),
        sub_item_table_func = function()
            local cache_now = self:buildActionCache(true)
            local entries = {}
            for i, action_id in ipairs(cache_now.ordered_ids) do
                local entry = self:makeHubMenuItemForAction(action_id)
                if entry then
                    table.insert(entries, entry)
                end
            end
            if #entries == 0 then
                table.insert(entries, {
                    text = _("(Empty)"),
                    enabled = false,
                })
            end
            return entries
        end,
    })
    table.insert(settings_tab, {
        text = _("System settings"),
        sub_item_table_func = function()
            local cache_now = self:buildActionCache(true)
            local entries = {}
            for i, action_id in ipairs(cache_now.system_ordered_ids) do
                local entry = self:makeHubMenuItemForAction(action_id)
                if entry then
                    table.insert(entries, entry)
                end
            end
            if #entries == 0 then
                table.insert(entries, {
                    text = _("(Empty)"),
                    enabled = false,
                })
            end
            return entries
        end,
    })
    table.insert(settings_tab, {
        text = _("Top menu"),
        sub_item_table_func = function()
            local entries = {}
            for i, cat in ipairs(categories) do
                table.insert(entries, {
                    text = cat.title or _("Category"),
                    callback = function()
                        self:showCategoryHoldMenu(cat)
                    end,
                })
            end
            if #entries == 0 then
                table.insert(entries, {
                    text = _("(Empty)"),
                    enabled = false,
                })
            end
            return entries
        end,
    })
    table.insert(settings_tab, {
        text = _("Add category"),
        callback = function()
            local input
            input = InputDialog:new{
                title = _("New category"),
                input = "",
                buttons = {
                    {
                        {
                            text = _("Cancel"),
                            callback = function()
                                UIManager:close(input)
                            end,
                        },
                        {
                            text = _("OK"),
                            is_enter_default = true,
                            callback = function()
                                local title = input:getInputText() or ""
                                title = title:gsub("^%s+", ""):gsub("%s+$", "")
                                UIManager:close(input)
                                if title ~= "" then
                                    self:addCategory(title)
                                    self:reopenMenu(true)
                                end
                            end,
                        },
                    },
                },
            }
            UIManager:show(input)
        end,
    })
    table.insert(settings_tab, {
        text = _("Refresh cache"),
        callback = function()
            self:buildActionCache(true)
            self:reopenMenu(true)
        end,
    })
    if #settings_tab == 0 then
        table.insert(settings_tab, {
            text = _("(Empty)"),
            enabled = false,
        })
    end

    table.insert(tabs, settings_tab)
    return tabs
end

function AppLauncher:open()
    if self.menu_container then
        return
    end

    self:buildActionCache(true)

    local menu_container = CenterContainer:new{
        ignore = "height",
        dimen = Screen:getSize(),
    }

    local main_menu
    if Device:isTouchDevice() or Device:hasDPad() then
        local TouchMenu = require("ui/widget/touchmenu")
        main_menu = TouchMenu:new{
            width = Screen:getWidth(),
            last_index = self.settings:readSetting("last_tab_index") or 1,
            tab_item_table = self:buildTabItemTable(),
            show_parent = menu_container,
        }
    else
        local item_table = Menu.itemTableFromTouchMenu(self:buildTabItemTable())
        main_menu = Menu:new{
            title = _("App Launcher"),
            item_table = item_table,
            width = Screen:getWidth() - 100,
            show_parent = menu_container,
        }
    end

    self._active_menu = main_menu

    main_menu.close_callback = function()
        if self._active_menu and self._active_menu.last_index then
            self.settings:saveSetting("last_tab_index", self._active_menu.last_index)
            self.settings:flush()
        end
        self:close()
    end

    menu_container[1] = main_menu
    self.menu_container = menu_container
    UIManager:show(menu_container)

    -- Inject the category-tab long-press reorder entry point: long-press a category icon to open the reorder overlay.
    -- TouchMenu's init (which builds the bar) runs after UIManager:show, so use nextTick to ensure the bar is ready
    -- before injecting hold_callback on each icon.
    -- Note: category reordering is only reachable on touch devices. On non-touch D-Pad devices open() still builds a
    -- TouchMenu (because hasDPad() is true), but there is no long-press gesture to trigger category reordering.
    if Device:isTouchDevice() then
        UIManager:nextTick(function()
            local bar = main_menu.bar
            if not bar or not bar.icon_widgets then
                -- Guard: if a KOReader version changes the field name or the bar is not ready yet, the injection fails silently
                -- and long-press on a category simply does nothing (no crash).
                self:_warnOnce("applauncher:category_sort_inject",
                    "applauncher: failed to get TouchMenu.bar.icon_widgets; category long-press reorder entry not injected (feature missing, not a crash)")
                return
            end
            local cats = self:getCategories()
            for i, ib in ipairs(bar.icon_widgets) do
                -- Only the first #cats tabs are real categories; the trailing settings tab does not get reorder injection
                if i <= #cats then
                    local idx = i
                    ib.hold_callback = function()
                        self:openCategorySort(idx)
                    end
                end
            end
        end)
    end

    return true
end

function AppLauncher:close()
    if not self.menu_container then
        return
    end
    UIManager:close(self.menu_container)
    self.menu_container = nil
    self._active_menu = nil
end

function AppLauncher:reopenMenu(force_cache)
    if force_cache then
        self:buildActionCache(true)
    end
    if not self.menu_container then
        return
    end
    self:close()
    UIManager:nextTick(function()
        self:open()
    end)
end

function AppLauncher:onCloseWidget()
    self.menu_container = nil
end

--[[--
Opened after long-pressing a category icon: reorder the category (tab) order.
src_index is the 1-based position of the long-pressed category in categories.
--]]
local SortOverlay  -- Forward declaration (fixes forward-reference crash): the SortOverlay class is defined near the end of the file.
                     -- Declaring the local here makes it visible to openCategorySort/openActionSort below,
                     -- avoiding a runtime reference to global nil (the root cause of the main.lua:1292 crash).

-- Transparent placeholder widget: only provides an explicit size, used as self[1] for FrameContainer.
-- Key point: this version of FrameContainer:getSize() unconditionally reads self[1] (framecontainer.lua:55,
-- it does not read the dimen field), so an empty FrameContainer crashes when self[1] is nil. SolidBar inherits
-- Widget and its getSize returns its own dimen, so it can safely occupy self[1]; FrameContainer then paints the background.
local SolidBar = Widget:extend{
    dimen = Geom:new{ w = 0, h = 0 },
}
function AppLauncher:openCategorySort(src_index)
    local categories = self:getCategories()
    if type(categories) ~= "table" or #categories == 0 then
        return
    end
    src_index = math.max(1, math.min(src_index, #categories))
    local items = {}
    for i, cat in ipairs(categories) do
        table.insert(items, { id = cat.id, icon = cat.icon or "appbar.tools" })
    end
    local overlay = SortOverlay:new{
        mode = "category",
        items = items,
        src_index = src_index,
        title = _("Reorder categories"),
        on_commit = function(new_order)
            self:applyCategoryOrder(new_order)
        end,
    }
    -- Force a full screen refresh before showing the overlay. Without it, the e-ink screen keeps
    -- ghosting/truncation from the just-closed hold menu (ButtonDialog), so the freshly opened
    -- sort list renders incomplete and the user cannot see the full list (must confirm by Done/Cancel).
    UIManager:setDirty(nil, "full")
    UIManager:show(overlay)
end

function AppLauncher:applyCategoryOrder(new_order)
    if type(new_order) ~= "table" then
        return
    end
    local categories = self:getCategories()
    local by_id = {}
    for __, cat in ipairs(categories) do
        by_id[cat.id] = cat
    end
    local new_categories = {}
    for __, id in ipairs(new_order) do
        if by_id[id] then
            table.insert(new_categories, by_id[id])
            by_id[id] = nil
        end
    end
    -- Fallback: append any categories not covered by the new order (e.g. newly added) to the end so none are lost
    for __, cat in ipairs(categories) do
        if by_id[cat.id] then
            table.insert(new_categories, cat)
        end
    end
    self.settings:saveSetting("categories", new_categories)
    self.settings:flush()
    self:reopenMenu(true)
end

--[[--
Opened after long-pressing an action name: reorder actions within a category.
category_id determines which category the order is persisted for; action_id identifies the dragged item.
--]]
function AppLauncher:openActionSort(category_id, action_id)
    local cache = self:buildActionCache(false) -- build once and reuse for ordering and labels (D9)
    local action_ids = self:getActionsForCategory(category_id, cache)
    if #action_ids == 0 then
        return
    end
    local src_index = nil
    for i, id in ipairs(action_ids) do
        if id == action_id then
            src_index = i
            break
        end
    end
    if not src_index then
        return
    end
    local items = {}
    for __, id in ipairs(action_ids) do
        local act = cache.actions[id]
        table.insert(items, {
            id = id,
            label = act and act.label or id,
            icon = act and act.item and act.item.icon,
        })
    end
    local overlay = SortOverlay:new{
        mode = "action",
        items = items,
        src_index = src_index,
        title = _("Reorder actions"),
        on_commit = function(new_order)
            self:setCategoryActionOrder(category_id, new_order)
            self:reopenMenu(true)
        end,
    }
    -- Force a full screen refresh before showing the overlay (see openCategorySort for the rationale).
    UIManager:setDirty(nil, "full")
    UIManager:show(overlay)
end

--[[--
Sort overlay (independent overlay).
- category mode: category icons arranged horizontally, vertical insertion-bar cursor, drag left/right.
- action   mode: action labels arranged vertically, horizontal insertion-bar cursor, drag up/down.
- Gestures: Pan follows the cursor in real time (redraw), PanRelease / Swipe commits.
- cursor is the insertion position in [1, n+1] (before the cursor-th item); src_index is the original position of the dragged item.
--]]
SortOverlay = InputContainer:extend{
    mode = "category",
    items = nil,
    src_index = 1,
    cursor = 1,
    unit_size = nil,
    on_commit = nil,
    title = "",
    _pan_start = nil,
    _committed = false,
}

local function normalizeDir(dir)
    if dir == "left" or dir == "west" then
        return "left"
    elseif dir == "right" or dir == "east" then
        return "right"
    elseif dir == "up" or dir == "north" then
        return "up"
    elseif dir == "down" or dir == "south" then
        return "down"
    end
    return nil
end

local function dirToStep(dir, mode)
    dir = normalizeDir(dir)
    if BD.mirroredUILayout() then
        if dir == "left" then
            dir = "right"
        elseif dir == "right" then
            dir = "left"
        end
    end
    if mode == "category" then
        if dir == "left" then return -1 end
        if dir == "right" then return 1 end
    else
        if dir == "up" then return -1 end
        if dir == "down" then return 1 end
    end
    return 0
end

function SortOverlay:init()
    self.items = self.items or {}
    self.n = #self.items
    self.cursor = self.src_index
    self._committed = false
    self._pan_start = nil
    -- Step threshold (sensitivity): every unit_size of accumulated drag moves the cursor by one slot.
    -- Clamped to stay in bounds; the final drop position is previewed explicitly by the cursor (D7: sensitivity only, can be tuned per device).
    self.unit_size = self.mode == "category"
        and Screen:scaleBySize(72) or Screen:scaleBySize(54)

    -- Width available inside the panel after FrameContainer's own margin/border/padding, used for both the title
    -- and the action-mode slot so the panel never exceeds the screen width.
    local panel_inner_width = Screen:getWidth()
        - 2 * (Size.margin.default + Size.border.window + Size.padding.default)

    local hint = self.mode == "category"
        and _("Drag left/right to reorder categories; release to place. Done/Cancel below.")
        or _("Drag up/down to reorder actions; release to place. Done/Cancel below.")
    local title_w = TextBoxWidget:new{
        text = (self.title or "") .. "\n" .. hint,
        face = Font:getFace("smallinfofont"),
        alignment = "center",
        width = panel_inner_width,
    }
    self.title_w = title_w
    self.panel_inner_width = panel_inner_width

    -- Content container (horizontal for categories / vertical for actions); populated by refreshContent below
    self.content_group = self.mode == "category"
        and HorizontalGroup:new{ align = "center" }
        or VerticalGroup:new{ align = "center" }

    -- Done / Cancel buttons at the bottom (D2: provide an explicit exit path so the user is not trapped after opening)
    local btn_row = HorizontalGroup:new{ align = "center" }
    local spacer = SolidBar:new{ dimen = Geom:new{ w = Screen:scaleBySize(20), h = 1 } }
    local btn_done = Button:new{
        text = _("Done"),
        callback = function() self:commit() end,
    }
    local btn_cancel = Button:new{
        text = _("Cancel"),
        callback = function()
            self._committed = true -- guard: prevent any accidental later commit (D3)
            UIManager:close(self)
        end,
    }
    table.insert(btn_row, btn_done)
    table.insert(btn_row, spacer)
    table.insert(btn_row, btn_cancel)
    self.btn_row = btn_row

    local inner = VerticalGroup:new{
        align = "center",
        title_w,
        self.content_group,
        btn_row,
    }
    self.inner = inner

    -- Overlay appearance fix (root cause of issue #1): the old root forced width/height to full screen with background=WHITE,
    -- and FrameContainer:paintTo fills that forced area with white, completely hiding the underlying menu ("only the overlay visible").
    -- Changed to: a centered, auto-sized white panel (no forced width/height), so the underlying menu remains visible around the panel.
    -- Gestures still cover the full screen (ges_events below use the full-screen range), and taps/drags outside the panel are swallowed
    -- without passing through to the underlying menu.
    local panel = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = Size.border.window,
        margin = Size.margin.default,
        padding = Size.padding.default,
        inner,
    }
    local root = CenterContainer:new{
        dimen = Geom:new{ w = Screen:getWidth(), h = Screen:getHeight() },
        panel,
    }

    self.root = root
    self.panel = panel
    self[1] = root

    -- FIXME: dimen is full-screen, so UIManager:show/close still trigger full-screen refreshes; the partial refresh below only
    -- helps during the pan. Sizing dimen to the panel would avoid the show/close full flashes.
    self.dimen = Geom:new{
        x = 0, y = 0,
        w = Screen:getWidth(),
        h = Screen:getHeight(),
    }

    -- Gestures: cover the full screen, and every handler explicitly returns true to swallow the event and prevent it from reaching the TouchMenu below (D1/D4)
    self.ges_events.Tap = { GestureRange:new{ ges = "tap", range = self.dimen } }
    self.ges_events.Pan = { GestureRange:new{ ges = "pan", range = self.dimen } }
    self.ges_events.PanRelease = { GestureRange:new{ ges = "pan_release", range = self.dimen } }
    self.ges_events.Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } }
    self.ges_events.Hold = { GestureRange:new{ ges = "hold", range = self.dimen } }
    -- Key fix (root cause of issues #2/#3): the drag gesture after a long-press is hold_pan / hold_pan_release, not pan / pan_release.
    -- Without registering these, onPan never fires → cursor does not follow the finger; and the unhandled gestures pass through to the
    -- underlying menu, causing instability/crashes.
    self.ges_events.HoldPan = { GestureRange:new{ ges = "hold_pan", range = self.dimen } }
    self.ges_events.HoldPanRelease = { GestureRange:new{ ges = "hold_pan_release", range = self.dimen } }

    self:refreshContent()
end

-- D8: rebuild the content group and replace the corresponding child in inner, preserving the FrameContainer layout structure
function SortOverlay:refreshContent()
    local content = self.mode == "category"
        and HorizontalGroup:new{ align = "center" }
        or VerticalGroup:new{ align = "center" }
    for k = 1, self.n + 1 do
        table.insert(content, self:makeSlot(k))
        if k <= self.n then
            table.insert(content, self:makeItem(k))
        end
    end
    if self.content_group and type(self.content_group.free) == "function" then
        self.content_group:free()
    end
    self.content_group = content
    if self.inner then
        self.inner[2] = content
        self.inner:resetLayout()
    end
end

function SortOverlay:makeSlot(k)
    local highlighted = (k == self.cursor)
    local w, h
    if self.mode == "category" then
        w = Screen:scaleBySize(8)
        h = Screen:scaleBySize(64)
    else
        w = self.panel_inner_width or (Screen:getWidth() - 2 * (Size.margin.default + Size.border.window + Size.padding.default))
        h = Screen:scaleBySize(8)
    end
    -- Insertion bar: FrameContainer paints the background color, but its getSize unconditionally reads self[1] (not dimen),
    -- so use a transparent SolidBar placeholder inside to provide a size and avoid the nil self[1] crash.
    return FrameContainer:new{
        bordersize = 0,
        margin = 0,
        padding = 0,
        -- Inactive insertion bars are white (same as the panel → invisible); only the active bar is black so cursor movement stands out
        background = highlighted and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE,
        SolidBar:new{ dimen = Geom:new{ w = w, h = h } },
    }
end

function SortOverlay:makeItem(k)
    local item = self.items[k]
    local highlighted = (k == self.src_index)
    local inner
    if self.mode == "category" then
        -- IconWidget has built-in protection: missing icon falls back to icon-not-found.svg without crashing (iconwidget.lua:34-35,79-81)
        inner = IconWidget:new{
            icon = item.icon,
            width = Screen:scaleBySize(48),
            height = Screen:scaleBySize(48),
        }
    else
        inner = TextWidget:new{
            text = item.label or item.text or ("#" .. k),
            face = Font:getFace("smallinfofont"),
        }
    end
    return FrameContainer:new{
        bordersize = highlighted and 2 or 0,
        color = Blitbuffer.COLOR_BLACK,
        margin = 0,
        padding = Size.padding.default,
        invert = highlighted,
        inner,
    }
end

function SortOverlay:onPan(arg, ges)
    if self._committed then return true end
    local pos = ges.pos
    if not pos then return true end
    if not self._pan_start then
        self._pan_start = { cursor = self.cursor, x = pos.x, y = pos.y }
        -- Convert finger displacement into slot count using the average cell size of the content area, for finger-following movement (no threshold stepping)
        local cg = self.content_group
        local avg = Screen:scaleBySize(48)
        if cg then
            local sz = cg:getSize()
            -- The content group contains n items plus n + 1 insertion slots (2n + 1 children total),
            -- so divide by that count instead of n to avoid an oversized cell that makes dragging feel heavy.
            local child_count = self.n > 0 and (2 * self.n + 1) or 1
            if self.mode == "category" then
                avg = sz.w / child_count
            else
                avg = sz.h / child_count
            end
        end
        self._avg_cell = avg > 0 and avg or Screen:scaleBySize(48)
        return true
    end
    -- Finger-following: convert displacement from the pan start into an insertion position (horizontal direction is reversed under BD mirrored UI)
    local disp = self.mode == "category" and (pos.x - self._pan_start.x) or (pos.y - self._pan_start.y)
    if self.mode == "category" and BD.mirroredUILayout() then disp = -disp end
    local cells = math.floor(disp / self._avg_cell + 0.5)
    local new_cursor = math.max(1, math.min(self.n + 1, self._pan_start.cursor + cells))
    if new_cursor ~= self.cursor then
        self.cursor = new_cursor
        self:refreshContent()
        -- Partial refresh (panel area only) to avoid full-screen flashing on e-ink
        local region = (self.panel and self.panel.dimen and self.panel.dimen.w and self.panel.dimen.w > 0)
            and self.panel.dimen or self.dimen
        UIManager:setDirty(self, "partial", region)
    end
    return true
end

function SortOverlay:onPanRelease()
    -- Only finalize the drag preview: reset pan start so a later pan starts fresh.
    -- Do NOT commit here — the user must confirm with Done/Cancel (otherwise a release
    -- silently reorders and closes the overlay, bypassing confirmation).
    self._pan_start = nil
    return true
end

function SortOverlay:onHoldPan(arg, ges)
    -- Route: long-press drag and normal pan share the same cursor-following logic (hold_pan also carries accumulated distance/pos)
    return self:onPan(arg, ges)
end

function SortOverlay:onHoldPanRelease()
    -- Route: release only finalizes the preview, does not commit (see onPanRelease)
    return self:onPanRelease()
end

function SortOverlay:onSwipe(arg, ges)
    if self._committed then return true end
    local step = dirToStep(ges.direction, self.mode)
    -- D4: even if the swipe direction does not match the mode (zero step), return true to swallow it and prevent passing through to the menu below
    if step == 0 then
        return true
    end
    local dist = ges.distance or 0
    local steps = math.max(1, math.floor(dist / self.unit_size))
    self.cursor = math.max(1, math.min(self.n + 1, self.cursor + step * steps))
    -- A swipe only moves the cursor preview; it must NOT commit. Commit is reserved for Done/Cancel.
    self:refreshContent()
    local region = (self.panel and self.panel.dimen and self.panel.dimen.w and self.panel.dimen.w > 0)
        and self.panel.dimen or self.dimen
    UIManager:setDirty(self, "partial", region)
    return true
end

function SortOverlay:onHold()
    -- Swallow long-press to prevent it from passing through to the underlying menu
    return true
end

function SortOverlay:onTap()
    -- D1: swallow taps to prevent them from reaching the TouchMenu below (tab switching / item activation)
    return true
end

function SortOverlay:computeOrder()
    local ids = {}
    for i = 1, self.n do
        ids[i] = self.items[i].id
    end
    local src = self.src_index
    local cur = self.cursor
    if cur > src then
        cur = cur - 1
    end
    if cur == src then
        return ids
    end
    local moved = table.remove(ids, src)
    if moved then
        table.insert(ids, cur, moved)
    end
    return ids
end

function SortOverlay:commit()
    -- D3: guard to prevent double commit from race between swipe and pan_release
    if self._committed then
        return
    end
    self._committed = true
    self._pan_start = nil -- D6: reset pan start after commit to avoid stale state
    local new_order = self:computeOrder()
    -- Skip the expensive save/cache rebuild/menu reopen if the order did not actually change.
    local changed = false
    for i = 1, self.n do
        if new_order[i] ~= self.items[i].id then
            changed = true
            break
        end
    end
    if changed and self.on_commit then
        self.on_commit(new_order)
    end
    UIManager:close(self)
end

return AppLauncher
