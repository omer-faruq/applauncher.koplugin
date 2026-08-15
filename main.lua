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

-- 排序浮层所需的 UI 模块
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
    -- 清除之前版本保存的缓存快照（已废弃）
    self.settings:saveSetting("action_cache_snapshot", nil)
    self.settings:flush()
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
                text = _("（空）"),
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
                text = _("（空）"),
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
        title = _("应用启动器"),
        general = true,
    })
end

function AppLauncher:addToMainMenu(menu_items)
    menu_items.applauncher = {
        text = _("应用启动器"),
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
            { id = "favorites", title = _("收藏"), icon = "star.full" },
            { id = "games", title = _("游戏"), icon = "appbar.pokeball" },
            { id = "tools", title = _("工具"), icon = "appbar.tools" },
            { id = "network", title = _("网络"), icon = "wifi" },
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
每个分类下插件的自定义顺序。
category_order 是一个 table：category_id -> { action_id 有序数组 }。
只有用户手动排过序的 action 才会出现在数组里；其余（新装插件等）
通过 getActionsForCategory 的兜底逻辑按 label 追加，不会被打乱已有顺序。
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

-- 注：reorderCategory / reorderAction 已移除 —— 排序统一走 applyCategoryOrder / setCategoryActionOrder。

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
                    text = string.format(_("使用此图标？\n\n%s"), name),
                    icon = name,
                    ok_text = _("使用"),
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
        text = _("取消"),
        callback = function()
            UIManager:close(self._icon_picker_menu)
            self._icon_picker_menu = nil
        end,
    })

    self._icon_picker_menu = Menu:new{
        title = _("选择图标"),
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

    -- 收集插件菜单项的函数（用独立空表 tmp，不影响 KOReader 的 menu_items）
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
                    -- 已处理过该插件，跳过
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

    -- 来源1：registered_widgets（已注册到当前界面菜单的 widget）
    if type(registered) == "table" then
        cache.debug.source = "registered_widgets"
        collectFromWidgets(registered)
    end

    -- 来源2：PluginLoader（所有已启用的 .koplugin 插件，包括未注册到菜单的）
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
                -- 不调用 sub_item_table_func：这些函数假定在用户交互时调用，
                -- 提前调用会触发副作用（弹窗、网络请求等）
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

    -- === 阶段4：补救缺失的 assignment action ===
    -- 某些插件（如 zlibrary、opdsplus）在阅读界面下 addToMainMenu 返回空或不同的 key，
    -- 导致它们的 action 不在缓存中。这里尝试从 menu.menu_items 中找回这些 action。
    local assignments = self:getAssignments()
    local menu_items = menu and menu.menu_items
    if type(menu_items) == "table" then
        for action_id, cat_id in pairs(assignments) do
            if not cache.actions[action_id] then
                local saved_plugin_id, saved_menu_key = action_id:match("^(.-):(.+)$")
                if saved_menu_key then
                    -- 策略A：直接从 menu.menu_items 按 key 查找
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
                        -- 策略B：遍历 menu.menu_items，按 plugin_id 前缀匹配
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

    -- 1. 收集归属于该分类的全部 action（精确 + 模糊，兼容 menu_key 漂移）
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
                        members[cid] = true
                        table.insert(rest, cid)
                        break
                    end
                end
            end
        end
    end

    -- 2. 顺序：先按用户在 category_order 中定义的顺序，未被定义的新项按 label 追加。
    --    这样已确定的排序永远不会被插件自身或缓存重建打乱，除非用户再次调整。
    local results = {}
    local seen = {}
    for _, action_id in ipairs(custom) do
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
    for _, action_id in ipairs(rest) do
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
        title = category.title or _("分类"),
        buttons = {{
            {
                text = _("重命名"),
                callback = function()
                    UIManager:close(dialog)
                    local input
                    input = InputDialog:new{
                        title = _("重命名分类"),
                        input = category.title or "",
                        buttons = {
                            {
                                {
                                    text = _("取消"),
                                    callback = function()
                                        UIManager:close(input)
                                    end,
                                },
                                {
                                    text = _("确定"),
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
                text = _("更换图标"),
                callback = function()
                    UIManager:close(dialog)
                    self:showIconPicker(category)
                end,
            },
            {
                text = _("删除"),
                callback = function()
                    UIManager:close(dialog)
                    UIManager:show(ConfirmBox:new{
                        text = _("删除此分类？"),
                        ok_text = _("删除"),
                        ok_callback = function()
                            self:deleteCategory(category.id)
                            self:reopenMenu(true)
                        end,
                    })
                end,
            },
            {
                text = _("取消"),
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
                text = _("从分类中移除"),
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
                text = _("原始长按操作"),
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
            text = _("取消"),
            callback = function()
                self:closeActionHoldDialog()
            end,
        },
    })

    local title = action.label or _("操作")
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
        fallback_text = action.label or _("操作")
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
            if category_id then
                self:openActionSort(category_id, action_id)
            else
                self:showActionHoldMenu(action_id)
            end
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
                    text = _("（空）"),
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
                text = _("（空）"),
                enabled = false,
            })
        end
        table.insert(tabs, tab)
    end

    local settings_tab = { icon = "appbar.settings" }
    table.insert(settings_tab, {
        text = _("全部应用"),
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
                    text = _("（空）"),
                    enabled = false,
                })
            end
            return entries
        end,
    })
    table.insert(settings_tab, {
        text = _("系统设置"),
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
                    text = _("（空）"),
                    enabled = false,
                })
            end
            return entries
        end,
    })
    table.insert(settings_tab, {
        text = _("顶部菜单"),
        sub_item_table_func = function()
            local entries = {}
            for i, cat in ipairs(categories) do
                table.insert(entries, {
                    text = cat.title or _("分类"),
                    callback = function()
                        self:showCategoryHoldMenu(cat)
                    end,
                })
            end
            if #entries == 0 then
                table.insert(entries, {
                    text = _("（空）"),
                    enabled = false,
                })
            end
            return entries
        end,
    })
    table.insert(settings_tab, {
        text = _("添加分类"),
        callback = function()
            local input
            input = InputDialog:new{
                title = _("新建分类"),
                input = "",
                buttons = {
                    {
                        {
                            text = _("取消"),
                            callback = function()
                                UIManager:close(input)
                            end,
                        },
                        {
                            text = _("确定"),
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
        text = _("刷新缓存"),
        callback = function()
            self:buildActionCache(true)
            self:reopenMenu(true)
        end,
    })
    if #settings_tab == 0 then
        table.insert(settings_tab, {
            text = _("（空）"),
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
            title = _("应用启动器"),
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

    -- 注入分类 tab 长按排序入口：长按分类图标进入分类顺序排序浮层。
    -- TouchMenu 的 init（构建 bar）在 UIManager:show 之后才执行，
    -- 因此用 nextTick 确保 bar 已就绪再为图标注入 hold_callback。
    if Device:isTouchDevice() then
        UIManager:nextTick(function()
            local bar = main_menu.bar
            if not bar or not bar.icon_widgets then
                -- 防御：若某 KOReader 版本字段名变化或尚未就绪，注入静默失败→长按分类无反应。
                self:_warnOnce("applauncher:category_sort_inject",
                    "applauncher: 未能获取 TouchMenu.bar.icon_widgets，分类长按排序入口未注入（功能缺失，非崩溃）")
                return
            end
            local cats = self:getCategories()
            for i, ib in ipairs(bar.icon_widgets) do
                -- 仅前 #cats 个 tab 是真实分类，末尾的 settings tab 不注入排序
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
长按分类图标后进入：调整分类（tab）顺序。
src_index 为被长按分类在 categories 中的 1-based 位置。
--]]
local SortOverlay  -- 前向声明（修复前向引用崩溃）：SortOverlay 类实体在文件末尾定义，
                     -- 此处先知明局部变量，使其作用域覆盖下方的 openCategorySort/openActionSort，
                     -- 避免运行时引用到全局 nil（main.lua:1292 崩溃根因）。

-- 透明占位控件：仅提供显式尺寸，作为 FrameContainer 的 self[1] 使用。
-- 关键：本版 FrameContainer:getSize() 无条件取 self[1]（源码 framecontainer.lua:55，
-- 不读 dimen 字段），空 FrameContainer 会因 self[1] 为 nil 而崩溃；SolidBar 继承
-- Widget，其 getSize 返回自身 dimen，可安全占位，FrameContainer 再绘制 background 色。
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
        title = _("调整分类顺序"),
        on_commit = function(new_order)
            self:applyCategoryOrder(new_order)
        end,
    }
    UIManager:show(overlay)
end

function AppLauncher:applyCategoryOrder(new_order)
    if type(new_order) ~= "table" then
        return
    end
    local categories = self:getCategories()
    local by_id = {}
    for _, cat in ipairs(categories) do
        by_id[cat.id] = cat
    end
    local new_categories = {}
    for _, id in ipairs(new_order) do
        if by_id[id] then
            table.insert(new_categories, by_id[id])
            by_id[id] = nil
        end
    end
    -- 兜底：未被排序覆盖的分类（如后续新增）补回末尾，避免丢失
    for _, cat in ipairs(categories) do
        if by_id[cat.id] then
            table.insert(new_categories, cat)
        end
    end
    self.settings:saveSetting("categories", new_categories)
    self.settings:flush()
    self:reopenMenu(true)
end

--[[--
长按插件名后进入：调整某分类下插件的顺序。
category_id 决定顺序持久化的归属；action_id 决定被拖动项。
--]]
function AppLauncher:openActionSort(category_id, action_id)
    local cache = self:buildActionCache(false) -- 构建一次，排序与取标签共用（D9）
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
    for _, id in ipairs(action_ids) do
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
        title = _("调整插件顺序"),
        on_commit = function(new_order)
            self:setCategoryActionOrder(category_id, new_order)
            self:reopenMenu(true)
        end,
    }
    UIManager:show(overlay)
end

--[[--
排序浮层（独立覆盖层）。
- category 模式：横向排布分类图标，竖向插入条光标，左右滑动移动。
- action   模式：纵向排布插件（文字），横向插入条光标，上下滑动移动。
- 手势：Pan 实时跟随光标（重绘），PanRelease / Swipe 落位。
- cursor 为插入位置 [1, n+1]（落在第 cursor 项之前）；src_index 为被拖动项原位置。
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
    -- 步进阈值（灵敏度）：累计拖动每超过 unit_size 即移动一个插入位。
    -- 已 clamp 不会越界；最终落点以光标显式预览为准（D7：纯敏感度参数，设备侧微调即可）。
    self.unit_size = self.mode == "category"
        and Screen:scaleBySize(72) or Screen:scaleBySize(54)

    local hint = self.mode == "category"
        and _("左右滑动移动分类，松手落位；下方按钮可完成或取消")
        or _("上下滑动移动插件，松手落位；下方按钮可完成或取消")
    local title_w = TextWidget:new{
        text = (self.title or "") .. "\n" .. hint,
        face = Font:getFace("smallinfofont"),
        alignment = "center",
    }
    self.title_w = title_w

    -- 内容容器（分类横向 / 插件纵向），稍后由 refreshContent 填充
    self.content_group = self.mode == "category"
        and HorizontalGroup:new{ align = "center" }
        or VerticalGroup:new{ align = "center" }

    -- 底部「完成 / 取消」按钮（修复 D2：提供显式退出路径，避免误触进入后被困）
    local btn_row = HorizontalGroup:new{ align = "center" }
    local spacer = SolidBar:new{ dimen = Geom:new{ w = Screen:scaleBySize(20), h = 1 } }
    local btn_done = Button:new{
        text = _("完成"),
        callback = function() self:commit() end,
    }
    local btn_cancel = Button:new{
        text = _("取消"),
        callback = function()
            self._committed = true -- 守卫：阻止任何后续误提交（D3）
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

    -- 浮层外观修复（问题1根因）：原 root 强制 width/height = 全屏 且 background=WHITE，
    -- 而 FrameContainer:paintTo 用强制宽高填充整屏白色 → 底层菜单被完全遮挡（“仅剩浮层”）。
    -- 改为：居中自适应白色面板（不强制宽高），底层菜单在面板四周仍可见，形成真正的“浮层”。
    -- 手势仍全屏捕获（下方 ges_events 覆盖整屏），面板外轻点/拖动均被吞掉，不穿透到底层菜单。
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

    self.dimen = Geom:new{
        x = 0, y = 0,
        w = Screen:getWidth(),
        h = Screen:getHeight(),
    }

    -- 手势：覆盖整屏，且所有手势均显式返回 true 吞掉，避免穿透到下层 TouchMenu（D1/D4）
    self.ges_events.Tap = { GestureRange:new{ ges = "tap", range = self.dimen } }
    self.ges_events.Pan = { GestureRange:new{ ges = "pan", range = self.dimen } }
    self.ges_events.PanRelease = { GestureRange:new{ ges = "pan_release", range = self.dimen } }
    self.ges_events.Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } }
    self.ges_events.Hold = { GestureRange:new{ ges = "hold", range = self.dimen } }
    -- 关键修复（问题2/问题3根因）：长按后拖动手势是 hold_pan / hold_pan_release，而非 pan / pan_release。
    -- 若不单独注册，onPan 永不触发 → 光标不跟随；且手势会穿透到底层菜单引发不稳定/崩溃。
    self.ges_events.HoldPan = { GestureRange:new{ ges = "hold_pan", range = self.dimen } }
    self.ges_events.HoldPanRelease = { GestureRange:new{ ges = "hold_pan_release", range = self.dimen } }

    self:refreshContent()
end

-- 修复 D8：重建内容组并替换 inner 中对应子节点，不破坏 FrameContainer 布局结构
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
    self.content_group = content
    if self.inner then
        self.inner[2] = content
    end
end

function SortOverlay:makeSlot(k)
    local highlighted = (k == self.cursor)
    local w, h
    if self.mode == "category" then
        w = Screen:scaleBySize(8)
        h = Screen:scaleBySize(64)
    else
        w = Screen:getWidth() - 2 * Size.padding.default
        h = Screen:scaleBySize(8)
    end
    -- 插入条：FrameContainer 负责绘制背景色，但其 getSize 强制取 self[1]（不读 dimen），
    -- 故内部用一个透明 SolidBar 占位提供尺寸，避免 self[1] 为 nil 崩溃。
    return FrameContainer:new{
        bordersize = 0,
        margin = 0,
        padding = 0,
        -- 未激活的插入条设为白色（与面板同色→隐形），仅激活条显示黑色，使光标移动更醒目
        background = highlighted and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE,
        SolidBar:new{ dimen = Geom:new{ w = w, h = h } },
    }
end

function SortOverlay:makeItem(k)
    local item = self.items[k]
    local highlighted = (k == self.src_index)
    local inner
    if self.mode == "category" then
        -- IconWidget 内置「找不到图标→回退 icon-not-found.svg、不崩溃」保护（iconwidget.lua:34-35,79-81）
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
        bordercolor = Blitbuffer.COLOR_BLACK,
        margin = 0,
        padding = Size.padding.default,
        inverted = highlighted,
        inner,
    }
end

function SortOverlay:onPan(arg, ges)
    if self._committed then return true end
    local pos = ges.pos
    if not pos then return true end
    if not self._pan_start then
        self._pan_start = { cursor = self.cursor, x = pos.x, y = pos.y }
        -- 以内容区平均单元格尺寸把“手指位移”换算成“移动格数”，实现跟手（不再用阈值跳步）
        local cg = self.content_group
        local avg = Screen:scaleBySize(48)
        if cg then
            local sz = cg:getSize()
            local n = self.n > 0 and self.n or 1
            if self.mode == "category" then
                avg = sz.w / n
            else
                avg = sz.h / n
            end
        end
        self._avg_cell = avg > 0 and avg or Screen:scaleBySize(48)
        return true
    end
    -- 跟手：按手指相对起点的位移换算插入位（BD 镜像时水平方向取反）
    local disp = self.mode == "category" and (pos.x - self._pan_start.x) or (pos.y - self._pan_start.y)
    if self.mode == "category" and BD.mirroredUILayout() then disp = -disp end
    local cells = math.floor(disp / self._avg_cell + 0.5)
    local new_cursor = math.max(1, math.min(self.n + 1, self._pan_start.cursor + cells))
    if new_cursor ~= self.cursor then
        self.cursor = new_cursor
        self:refreshContent()
        -- 局部刷新（仅面板区域），避免整屏闪烁伤眼
        local region = (self.panel and self.panel.dimen and self.panel.dimen.w and self.panel.dimen.w > 0)
            and self.panel.dimen or self.dimen
        UIManager:setDirty(self, "partial", region)
    end
    return true
end

function SortOverlay:onPanRelease()
    self._pan_start = nil
    self:commit()
    return true
end

function SortOverlay:onHoldPan(arg, ges)
    -- 路由：长按拖动与普通拖动共用同一套光标跟随逻辑（hold_pan 同样携带累计 distance/pos）
    return self:onPan(arg, ges)
end

function SortOverlay:onHoldPanRelease()
    -- 路由：抬手落位提交
    return self:onPanRelease()
end

function SortOverlay:onSwipe(arg, ges)
    if self._committed then return true end
    local step = dirToStep(ges.direction, self.mode)
    -- 修复 D4：即使方向与模式不匹配（零步进），也返回 true 吞掉，阻止穿透到下层菜单
    if step == 0 then
        return true
    end
    local dist = ges.distance or 0
    local steps = math.max(1, math.floor(dist / self.unit_size))
    self.cursor = math.max(1, math.min(self.n + 1, self.cursor + step * steps))
    self:commit()
    return true
end

function SortOverlay:onHold()
    -- 吞噬长按，避免穿透到底层菜单
    return true
end

function SortOverlay:onTap()
    -- 修复 D1：吞噬轻点，避免穿透到底层 TouchMenu（切换 tab / 激活菜单项）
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
    -- 修复 D3：守卫，杜绝 swipe 与 pan_release 竞态导致的双重提交
    if self._committed then
        return
    end
    self._committed = true
    self._pan_start = nil -- 修复 D6：提交后复位拖拽起点，避免后续 stale
    local new_order = self:computeOrder()
    if self.on_commit then
        self.on_commit(new_order)
    end
    UIManager:close(self)
end

return AppLauncher
