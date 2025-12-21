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
    for _, v in pairs(t) do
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
        title = _("Select icon"),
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

    local widgets
    if type(registered) == "table" and next(registered) ~= nil then
        widgets = registered
        cache.debug.source = "registered_widgets"
    else
        local ok, enabled_plugins = pcall(function()
            local enabled = PluginLoader:loadPlugins()
            return enabled
        end)
        if ok and type(enabled_plugins) == "table" then
            widgets = enabled_plugins
            cache.debug.source = "pluginloader"
        else
            self._action_cache = cache
            return cache
        end
    end

    cache.debug.widget_candidates = 0
    local plugin_menu_keys = {}
    for __, widget in pairs(widgets) do
        cache.debug.widget_candidates = cache.debug.widget_candidates + 1
        if widget ~= self and isPluginWidget(widget) and type(widget.addToMainMenu) == "function" then
            local plugin_id = getPluginIdFromPath(widget.path) or (widget.path or "plugin")
            local tmp = {}
            local ok = pcall(widget.addToMainMenu, widget, tmp)
            if ok then
                for key, item in pairs(tmp) do
                    plugin_menu_keys[tostring(key)] = true
                    if type(item) == "table" then
                        local action_id = string.format("%s:%s", plugin_id, tostring(key))
                        local label = Menu.getMenuText(item)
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
        local label = Menu.getMenuText(item)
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
        for _, v in ipairs(t) do
            if type(v) == "table" then
                local id = v.id
                if id then
                    addSystemAction(id, v)
                end
                local sub = v.sub_item_table
                if type(sub) == "table" then
                    walkSystemMenuTable(sub)
                end
            end
        end
    end

    local tab_item_table = menu and menu.tab_item_table
    if type(tab_item_table) == "table" and #tab_item_table > 0 then
        for _, tab in ipairs(tab_item_table) do
            walkSystemMenuTable(tab)
        end
    else
        local menu_items = menu and menu.menu_items
        if type(menu_items) == "table" then
            for key, item in pairs(menu_items) do
                addSystemAction(key, item)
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

    self._action_cache = cache
    return cache
end

function AppLauncher:showDebugInfo()
    local cache = self:buildActionCache(true)
    local dbg = cache and cache.debug or {}
    local lines = {
        string.format("source=%s", tostring(dbg.source)),
        string.format("registered_widgets_type=%s", tostring(dbg.registered_widgets_type)),
        string.format("widget_candidates=%s", tostring(dbg.widget_candidates)),
        string.format("action_candidates=%s", tostring(dbg.action_candidates)),
        string.format("plugin_actions=%d", #(cache and cache.ordered_ids or {})),
        string.format("system_actions=%d", #(cache and cache.system_ordered_ids or {})),
    }
    UIManager:show(InfoMessage:new{
        text = table.concat(lines, "\n"),
    })
end

function AppLauncher:getActionById(action_id)
    local cache = self:buildActionCache(false)
    return cache.actions[action_id]
end

function AppLauncher:getActionsForCategory(category_id)
    local cache = self:buildActionCache(false)
    local assignments = self:getAssignments()
    local results = {}

    for i, action_id in ipairs(cache.ordered_ids) do
        if assignments[action_id] == category_id then
            table.insert(results, action_id)
        end
    end

    for i, action_id in ipairs(cache.system_ordered_ids) do
        if assignments[action_id] == category_id then
            table.insert(results, action_id)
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
        UIManager:show(InfoMessage:new{
            text = tostring(err),
        })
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

function AppLauncher:showActionHoldMenu(action_id)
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

function AppLauncher:makeHubMenuItemForAction(action_id)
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
            self:showActionHoldMenu(action_id)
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
                local item = self:makeHubMenuItemForAction(action_id)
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
            local entry = self:makeHubMenuItemForAction(action_id)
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
    table.insert(settings_tab, {
        text = _("Debug info"),
        callback = function()
            self:showDebugInfo()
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

return AppLauncher
