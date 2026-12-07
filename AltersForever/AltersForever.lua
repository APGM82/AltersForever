-- Alters Forever

local ADDON, ns = ...

local PREFIX = "Alters Forever: "
local ROW_HEIGHT = 20
local ROWS = 16
-- descanso: 5 % de barra cada 8 h en posada o ciudad, la cuarta parte fuera, hasta barra y media.
-- Bien descansado (legado, Aventura) suma un 4 % por rango al ritmo y al tope
local rest = { HOUR = 0.05 / 8, OUTSIDE = 1 / 4, CAP = 1.5, TALENT = 1225478, NODE = 110301, PER_RANK = 0.04, MAX_RANK = 5 }

-- medidas de la ventana; en una tabla, que no caben mas locales
local ui = { WIDTH = 740 }

local BAGS = { -1, 0, 1, 2, 3, 4, 5 }
local BANK = { 6, 7, 8, 9, 10, 11, 12, 13, 14 }

local OPTIONS = {
    tooltip     = true,
    button      = true,
    buttonAngle = 225,
    sorts       = {},
    collapsed   = {},       -- bolsas contraidas en la ficha
    theme       = ns.DEFAULT_THEME,
    scale       = 1,
    mailWarning = true,
    cooldownWarning = true,
    auctionWarning = true,
    showHidden  = false,
    tooltipSkipMe = false,
    tooltipTotalOnly = false,
    tooltipShift = false,
    recipeTooltip = true,  -- alters que saben la receta, aparte del inventario
    bgAlpha     = 1,
}

local DATA_VERSION = 4
local MAIL_DAYS = 30
local MAIL_WARNING_DAYS = 3

local MIN_SCALE, MAX_SCALE = 0.6, 1.6

local db, me, myGUID
local bankOpen, mailOpen
local window, minimapButton
local GetContainerNumSlots = C_Container.GetContainerNumSlots
local GetContainerItemInfo = C_Container.GetContainerItemInfo

-- ---------------------------------------------------------------- utilidades

-- la clave es el ingles; lo que no este traducido se ve en ingles
local L = setmetatable({}, { __index = function(_, key) return key end })

for key, value in pairs(ns.L[(GetLocale and GetLocale()) or "enUS"] or {}) do
    L[key] = value
end

local function Say(text, ...)
    local message = L[text]
    if select("#", ...) > 0 then
        message = format(message, ...)
    end
    DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. message)
end

local function ClassColored(c, text)
    local color = RAID_CLASS_COLORS and RAID_CLASS_COLORS[c.class or ""]
    if color and color.colorStr then
        return "|c" .. color.colorStr .. (text or c.name) .. "|r"
    end
    return text or c.name
end

local function ClassIcon(c)
    if not c.class or not CreateAtlasMarkup then return "" end
    return CreateAtlasMarkup("classicon-" .. c.class:lower(), 14, 14) .. " "
end

local function Money(copper)
    copper = copper or 0
    if GetMoneyString then return GetMoneyString(copper, true) end
    return format("%dg %ds %dc", math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100)
end

-- con signo y color: verde lo ganado, rojo lo gastado
local function MoneyChange(copper)
    if copper == 0 then return Money(0) end
    if copper > 0 then return "|cff40bf40+|r" .. Money(copper) end
    return "|cffff5050-|r" .. Money(-copper)
end

-- la semana va de reinicio a reinicio del juego (miercoles en Europa)
local function WeekStart()
    local left = C_DateAndTime and C_DateAndTime.GetSecondsUntilWeeklyReset and C_DateAndTime.GetSecondsUntilWeeklyReset()
    if not left or left <= 0 then return nil, nil end
    -- redondeada a la hora para que no baile entre llamadas
    return math.floor((time() + left - 7 * 86400) / 3600 + 0.5) * 3600, left
end

-- oro al empezar el dia y la semana
local function MarkGold(c)
    local day, week = date("%Y-%m-%d"), WeekStart()
    if not week then return end
    if c.goldDay ~= day then c.goldDay, c.goldDayStart = day, c.money end
    if c.goldWeek ~= week then c.goldWeek, c.goldWeekStart = week, c.money end
end

local function GoldToday(c)
    if c.goldDay ~= date("%Y-%m-%d") then return 0 end
    return (c.money or 0) - (c.goldDayStart or c.money or 0)
end

local function GoldWeek(c)
    if not c.goldWeek or c.goldWeek ~= WeekStart() then return 0 end
    return (c.money or 0) - (c.goldWeekStart or c.money or 0)
end

local function Duration(seconds)
    seconds = math.max(0, math.floor(seconds or 0))
    if seconds >= 86400 then
        return format(L["%dd %dh"], math.floor(seconds / 86400), math.floor(seconds % 86400 / 3600))
    elseif seconds >= 3600 then
        return format(L["%dh %dm"], math.floor(seconds / 3600), math.floor(seconds % 3600 / 60))
    end
    return format(L["%dm"], math.floor(seconds / 60))
end

local function SortedChars()
    local list = {}
    for _, c in pairs(db.chars) do
        if not c.hidden or db.options.showHidden then
            table.insert(list, c)
        end
    end
    table.sort(list, function(a, b) return (a.name or "") < (b.name or "") end)
    return list
end

local function ByName(c) return (c.name or ""):lower() end
-- parte de nivel ya hecha, de 0 a 1; nil en el tope
local function LevelProgress(c)
    if not c.xpMax or c.xpMax == 0 or (c.level or 0) >= (db.maxLevel or 60) then return end
    return math.min((c.xp or 0) / c.xpMax, 0.999)
end

local function LevelText(c)
    local progress = LevelProgress(c)
    if not progress then return tostring(c.level or 0) end
    return format("%d|cff8fb8ff.%d|r", c.level or 0, math.floor(progress * 10))
end

local function ByLevel(c) return (c.level or 0) + (LevelProgress(c) or 0) end
local function BySlot(slot)
    return function(c)
        local prof = c.profs and c.profs[slot]
        return prof and prof.rank or -1
    end
end

local function Played(c)
    local played = c.played or 0
    if c == me and c.playedAt then
        played = played + GetTime() - c.playedAt
    end
    return played
end

-- rangos de Bien descansado; nil si aun no se ha leido el legado del pj
function rest.Ranks(c)
    local ranks = c.legacy and c.legacy.ranks
    if not ranks then return end
    local node = rest.NODE
    for _, tree in ipairs(db.legacy or {}) do
        for _, talent in ipairs(tree) do
            if talent.spell == rest.TALENT then node = talent.id end
        end
    end
    return ranks[node] or 0
end

function rest.Bonus(c) return (rest.Ranks(c) or 0) * rest.PER_RANK end

-- barra por hora, segun donde se quedo
function rest.Rate(c)
    return rest.HOUR * (c.resting and 1 or rest.OUTSIDE) * (1 + rest.Bonus(c))
end

function rest.Cap(c) return rest.CAP * (1 + rest.Bonus(c)) end

-- 1.5 * 1.2 da 1.7999...: redondeado, 180
function rest.Percent(bars) return math.floor(bars * 100 + 0.5) end

-- 15, 3,75 o 4,5: sin ceros de sobra y con la coma del idioma
function rest.Number(x)
    local text = format("%.2f", x):gsub("0+$", ""):gsub("%.$", "")
    return (text:gsub("%.", DECIMAL_SEPERATOR or "."))
end

-- descanso estimado: lo guardado mas lo ganado desde que salio
local function Rested(c)
    if not c.xpMax or c.xpMax == 0 or (c.level or 0) >= (db.maxLevel or 60) then return end
    local bars = (c.rested or 0) / c.xpMax
    if c ~= me and c.lastSeen then
        bars = bars + (time() - c.lastSeen) / 3600 * rest.Rate(c)
    end
    return math.min(bars, rest.Cap(c))
end

-- "+15% al dia"
function rest.RateText(c)
    return format(L["+%s%% a day"], rest.Number(rest.Rate(c) * 24 * 100))
end

-- cuanto lleva, a que ritmo, cuando se llena y el talento de legado
function rest.AddLines(c)
    local rested = Rested(c)
    if not rested then return end
    local cap = rest.Cap(c)
    GameTooltip:AddDoubleLine(L["Rested"], format("%d%% / %d%%", rest.Percent(rested), rest.Percent(cap)), 1, 0.82, 0, 1, 1, 1)
    if c.restedUnsure then
        GameTooltip:AddLine(L["At least this much. Log in with this character once to read it exactly."], 0.6, 0.6, 0.6, true)
    end
    GameTooltip:AddDoubleLine(L["Rest rate"], rest.RateText(c), 1, 0.82, 0, 1, 1, 1)
    GameTooltip:AddLine(c.resting and L["In an inn or city. Elsewhere, a quarter of that."]
        or L["Out of an inn or city: a quarter of the rate there."], 0.6, 0.6, 0.6, true)
    if rested >= cap then
        GameTooltip:AddDoubleLine(L["Full in"], L["already full"], 1, 0.82, 0, 0.4, 0.87, 0.4)
    else
        GameTooltip:AddDoubleLine(L["Full in"], Duration((cap - rested) / rest.Rate(c) * 3600), 1, 0.82, 0, 1, 1, 1)
    end
    local name = C_Spell.GetSpellName(rest.TALENT) or "Well Rested"
    local ranks = rest.Ranks(c)
    if ranks then
        local gray = ranks == 0 and 0.6 or 1
        GameTooltip:AddDoubleLine(format("%s %d/%d", name, ranks, rest.MAX_RANK),
            format(L["+%d%% rate and cap"], ranks * rest.PER_RANK * 100), 1, 0.82, 0, gray, gray, gray)
    else
        GameTooltip:AddDoubleLine(name, L["not read yet"], 1, 0.82, 0, 0.6, 0.6, 0.6)
    end
end

-- ------------------------------------------------------------------- temas

local theme
local skinned = {}

local function Paint(object)
    local color = theme[object.role]
    if object:GetObjectType() == "Texture" then
        -- el texto no se toca
        local alpha = (color[4] or 1) * (db and db.options.bgAlpha or 1)
        object:SetColorTexture(color[1], color[2], color[3], alpha)
    else
        object:SetTextColor(color[1], color[2], color[3])
    end
end

local function Skin(object, role)
    if not object.role then table.insert(skinned, object) end
    object.role = role
    Paint(object)
    return object
end

local function FindTheme(key)
    for _, entry in ipairs(ns.themes) do
        if entry.key == key then return entry end
    end
    return ns.themes[1]
end

local function TitleText()
    local c = theme.title
    return format("|cff%02x%02x%02xAlters Forever|r", c[1] * 255, c[2] * 255, c[3] * 255)
end

local RefreshWindow

-- dibujadas o con plantillas del juego
local natives = {}

-- tema Forever
-- en una tabla: no caben mas locales (limite de 200)
local forever = {
    WHITE = "Interface\\Buttons\\WHITE8X8",
    FONT  = "Fonts\\MORPHEUS.TTF",
    displays = {},
}
-- Morpheus solo tiene letras latinas
forever.LATIN = { enUS = true, enGB = true, esES = true, esMX = true, deDE = true, frFR = true, itIT = true, ptBR = true }
forever.ok = forever.LATIN[(GetLocale and GetLocale()) or "enUS"]

function forever.Plain(parent, layer, sub)
    local t = parent:CreateTexture(nil, layer or "BORDER", nil, sub or 0)
    t:SetTexture(forever.WHITE)
    return t
end

function forever.Gradient(t, orientation, r1, g1, b1, a1, r2, g2, b2, a2)
    if t.SetGradient and CreateColor then
        t:SetGradient(orientation, CreateColor(r1, g1, b1, a1), CreateColor(r2, g2, b2, a2))
    elseif t.SetGradientAlpha then
        t:SetGradientAlpha(orientation, r1, g1, b1, a1, r2, g2, b2, a2)
    else
        t:SetVertexColor(r1, g1, b1, (a1 + a2) / 2)
    end
end

function forever.PaintDisplay(fs)
    if theme.forever and forever.ok then
        fs:SetFont(forever.FONT, fs.displaySize, "")
    else
        fs:SetFont(fs.baseFont[1], fs.baseFont[2], fs.baseFont[3] or "")
    end
end

-- encabezado con la letra de los titulos de mision
function forever.Display(fs, size)
    fs.baseFont = { fs:GetFont() }
    fs.displaySize = size
    table.insert(forever.displays, fs)
    forever.PaintDisplay(fs)
    return fs
end

function forever.FadeIn(frame, duration, fromScale)
    if not frame.fadeIn then
        local group = frame:CreateAnimationGroup()
        local alpha = group:CreateAnimation("Alpha")
        alpha:SetFromAlpha(0)
        alpha:SetToAlpha(1)
        alpha:SetDuration(duration)
        alpha:SetSmoothing("OUT")
        if fromScale then
            local scale = group:CreateAnimation("Scale")
            scale:SetDuration(duration)
            scale:SetSmoothing("OUT")
            if scale.SetScaleFrom then
                scale:SetScaleFrom(fromScale, fromScale)
                scale:SetScaleTo(1, 1)
            else
                scale:SetScale(1 / fromScale, 1 / fromScale)
            end
            if scale.SetOrigin then scale:SetOrigin("CENTER", 0, 0) end
        end
        frame.fadeIn = group
    end
    frame.fadeIn:Stop()
    frame.fadeIn:Play()
end

local function ApplyTheme(key)
    theme = FindTheme(key)
    db.options.theme = theme.key
    for _, object in ipairs(skinned) do
        Paint(object)
    end
    for _, fs in ipairs(forever.displays) do
        forever.PaintDisplay(fs)
    end
    for _, widget in ipairs(natives) do
        widget:SetNative(theme.native)
    end
    if window then
        window.title:SetText(TitleText())
        RefreshWindow()
    end
end

-- ----------------------------------------------------------------- recogida

local function Remember(itemID, link)
    local name = link and link:match("%[(.-)%]")
    if name then db.names[itemID] = name end
end

-- la bolsa que ocupa ese contenedor, si es una bolsa de verdad
local function BagLink(bag)
    if bag < 1 or bag == BANK[1] then return end
    local ok, slot = pcall(C_Container.ContainerIDToInventoryID, bag)
    return ok and slot and GetInventoryItemLink("player", slot) or nil
end

-- tambien por bolsa, para iluminarla en la ficha
local function ScanContainers(list)
    local counts = {}
    me.containers = me.containers or {}
    for _, bag in ipairs(list) do
        local size = GetContainerNumSlots(bag) or 0
        local bagInfo = { size = size, free = 0, items = {}, slots = {}, link = BagLink(bag) }
        for slot = 1, size do
            local info = GetContainerItemInfo(bag, slot)
            if info and info.itemID then
                local count = info.stackCount or 1
                counts[info.itemID] = (counts[info.itemID] or 0) + count
                bagInfo.items[info.itemID] = (bagInfo.items[info.itemID] or 0) + count
                -- casilla a casilla, para pintar la bolsa como es
                bagInfo.slots[slot] = { info.itemID, count, info.hyperlink }
                Remember(info.itemID, info.hyperlink)
            else
                bagInfo.free = bagInfo.free + 1
            end
        end
        me.containers[bag] = size > 0 and bagInfo or nil
    end
    return counts
end

local function ScanBags()
    me.bags = ScanContainers(BAGS)
    local free, total = 0, 0
    for bag = 0, 5 do
        local slots = GetContainerNumSlots(bag) or 0
        local empty, family = C_Container.GetContainerNumFreeSlots(bag)
        if slots > 0 and (family or 0) == 0 then
            free, total = free + (empty or 0), total + slots
        end
    end
    me.bagFree, me.bagSlots = free, total
end

local function ScanBank()
    me.bank = ScanContainers(BANK)
    me.bankSeen = time()
end

-- banco de hermandad: una entrada por hermandad y reino
local guildBank = { slots = MAX_GUILDBANK_SLOTS_PER_TAB or 98 }

function guildBank.MyGuild()
    local name = GetGuildInfo("player")
    if not name then return end
    local realm = GetRealmName() or ""
    local key = name .. "-" .. realm
    db.guilds[key] = db.guilds[key] or { name = name, realm = realm, tabs = {} }
    return db.guilds[key]
end

-- lo que hay de cada objeto, para los tooltips y la busqueda
function guildBank.CountGuildItems(guild)
    local items = {}
    for _, tab in pairs(guild.tabs) do
        for _, item in pairs(tab.slots or {}) do
            items[item[1]] = (items[item[1]] or 0) + item[2]
        end
    end
    guild.items = items
end

function guildBank.ScanGuildTab(tab)
    local guild = guildBank.MyGuild()
    if not guild then return end
    local name, icon, viewable = GetGuildBankTabInfo(tab)
    if not viewable then return end
    local slots = {}
    for slot = 1, guildBank.slots do
        local link = GetGuildBankItemLink(tab, slot)
        local id = link and tonumber(link:match("item:(%d+)"))
        if id then
            local _, count = GetGuildBankItemInfo(tab, slot)
            slots[slot] = { id, count or 1, link }
            Remember(id, link)
        end
    end
    guild.tabs[tab] = { name = name, icon = icon, slots = slots }
    guild.seen, guild.by = time(), me.name
    guildBank.CountGuildItems(guild)
end

-- el juego solo manda una pestana por consulta: de una en una
function guildBank.NextGuildTab()
    guildBank.pending = guildBank.queue and table.remove(guildBank.queue, 1)
    if not guildBank.pending or not guildBank.open then
        guildBank.pending = nil
        return
    end
    local tab = guildBank.pending
    guildBank.queried[tab] = true
    QueryGuildBankTab(tab)
    -- sin respuesta, la siguiente
    C_Timer.After(3, function()
        if guildBank.pending == tab then guildBank.NextGuildTab() end
    end)
end

function guildBank.ReadGuildBank()
    local guild = guildBank.MyGuild()
    if not guild then return end
    guild.money = GetGuildBankMoney()
    local numTabs = GetNumGuildBankTabs() or 0
    if numTabs == 0 then return end
    for tab in pairs(guild.tabs) do
        if tab > numTabs then guild.tabs[tab] = nil end
    end
    guildBank.queue = {}
    for tab = 1, numTabs do
        local _, _, viewable = GetGuildBankTabInfo(tab)
        if viewable then table.insert(guildBank.queue, tab) end
    end
    if not guildBank.pending then guildBank.NextGuildTab() end
end

function guildBank.OpenGuildBank()
    if guildBank.open then return end
    guildBank.open, guildBank.queried = true, {}
    guildBank.ReadGuildBank()
end

-- cada respuesta repasa las pestanas ya pedidas y la que se ve
function guildBank.GuildSlotsChanged()
    if not guildBank.open or guildBank.scanQueued then return end
    guildBank.scanQueued = true
    C_Timer.After(0.2, function()
        guildBank.scanQueued = false
        if not guildBank.open then return end
        local current = GetCurrentGuildBankTab and GetCurrentGuildBankTab()
        if current and current > 0 then guildBank.queried[current] = true end
        for tab in pairs(guildBank.queried) do guildBank.ScanGuildTab(tab) end
        if guildBank.pending then
            guildBank.pending = nil
            guildBank.NextGuildTab()
        end
    end)
end

-- el enlace guarda encantamientos y sufijos ("del oso")
local function ScanWorn()
    me.worn, me.gear = {}, {}
    for slot = 1, 19 do
        local id = GetInventoryItemID("player", slot)
        if id then
            local link = GetInventoryItemLink("player", slot)
            me.worn[id] = (me.worn[id] or 0) + 1
            me.gear[slot] = link or ("item:" .. id)
            Remember(id, link)
        end
    end
end

local function ScanMail()
    local counts, soonest, gold = {}, nil, 0
    local letters = GetInboxNumItems()
    for i = 1, letters do
        local _, _, _, _, money, _, daysLeft, hasItem = GetInboxHeaderInfo(i)
        gold = gold + (money or 0)
        if hasItem or (money or 0) > 0 then
            soonest = math.min(soonest or daysLeft, daysLeft)
        end
        for a = 1, ATTACHMENTS_MAX_RECEIVE or 16 do
            local _, itemID, _, count = GetInboxItem(i, a)
            if itemID then
                counts[itemID] = (counts[itemID] or 0) + (count or 1)
                Remember(itemID, GetInboxItemLink(i, a))
            end
        end
    end
    me.mail = counts
    me.mailLetters = letters
    me.mailMoney = gold
    me.mailExpires = soonest and (time() + soonest * 86400) or nil
end

local function FindAlt(name)
    if not name or name == "" then return end
    local short, realm = strsplit("-", name, 2)
    short = short:lower()
    for _, c in pairs(db.chars) do
        if c ~= me and c.name and c.name:lower() == short
            and (not realm or not c.realm or c.realm:gsub("[%s']", "") == realm:gsub("[%s']", "")) then
            return c
        end
    end
end

-- se apunta al enviarse; el buzon del alt lo corrige
local function Deliver(c, items, money)
    c.mail = c.mail or {}
    for id, count in pairs(items) do
        c.mail[id] = (c.mail[id] or 0) + count
    end
    c.mailLetters = (c.mailLetters or 0) + 1
    c.mailMoney = (c.mailMoney or 0) + (money or 0)
    local expires = time() + MAIL_DAYS * 86400
    c.mailExpires = math.min(c.mailExpires or expires, expires)
end

local outgoing

local function WatchMail()
    hooksecurefunc("SendMail", function(recipient)
        local c = FindAlt(recipient)
        if not c then outgoing = nil return end
        local items = {}
        for a = 1, ATTACHMENTS_MAX_SEND or 12 do
            local _, itemID, _, count = GetSendMailItem(a)
            if itemID then
                items[itemID] = (items[itemID] or 0) + (count or 1)
                Remember(itemID, GetSendMailItemLink(a))
            end
        end
        outgoing = { c = c, items = items, money = GetSendMailMoney() }
    end)

    hooksecurefunc("ReturnInboxItem", function(index)
        local _, _, sender, _, money = GetInboxHeaderInfo(index)
        local c = FindAlt(sender)
        if not c then return end
        local items = {}
        for a = 1, ATTACHMENTS_MAX_RECEIVE or 16 do
            local _, itemID, _, count = GetInboxItem(index, a)
            if itemID then items[itemID] = (items[itemID] or 0) + (count or 1) end
        end
        Deliver(c, items, money)
    end)
end

-- lo que hay detras de una espera: su receta o, si se lanza con un objeto (Salero), el objeto y su profesion.
-- En ns y no local: el archivo esta en el limite de 200 locales de Lua 5.1
function ns.CooldownSource(id)
    if db.recipes[id] then return db.recipes[id] end
    local item = ns.cooldownItems[id]
    if not item then return {} end
    return { item = item[1], skill = item[2] ~= 0 and item[2] or nil, icon = C_Item.GetItemIconByID(item[1]),
             name = C_Item.GetItemNameByID(item[1]) or C_Spell.GetSpellName(id) }
end

-- una vez por espera
local function CheckCooldowns()
    if not db.options.cooldownWarning then return end
    local now = GetServerTime()
    for _, c in pairs(db.chars) do
        c.cooldownsWarned = c.cooldownsWarned or {}
        for id, ready in pairs(c.cooldowns or {}) do
            if ready <= now and c.cooldownsWarned[id] ~= ready then
                c.cooldownsWarned[id] = ready
                Say("%s: %s is ready.", ClassColored(c), ns.CooldownSource(id).name or C_Spell.GetSpellName(id) or id)
            end
        end
    end
end

-- la 1.30 guardaba la espera global en todas las recetas: tantas a la vez no son de verdad
local function ForgetFakeCooldowns(c)
    local bySkill = {}
    for id, ready in pairs(c.cooldowns or {}) do
        local skill = db.recipes[id] and db.recipes[id].skill
        if skill then
            bySkill[skill] = bySkill[skill] or {}
            table.insert(bySkill[skill], { id = id, ready = ready })
        end
    end
    for skill, list in pairs(bySkill) do
        local known = 0
        for _ in pairs(c.recipes and c.recipes[skill] or {}) do known = known + 1 end
        table.sort(list, function(a, b) return a.ready < b.ready end)
        local first = 1
        for i = 2, #list + 1 do
            if i > #list or list[i].ready - list[first].ready > 2 then
                if known > 0 and (i - first) * 2 > known then
                    for j = first, i - 1 do
                        c.cooldowns[list[j].id] = nil
                        if c.cooldownsWarned then c.cooldownsWarned[list[j].id] = nil end
                    end
                end
                first = i
            end
        end
    end
end

-- subastas: se piden al abrir la casa de subastas
local AH_TIME_LEFT = { [0] = 1800, [1] = 7200, [2] = 43200, [3] = 172800 }

local function ScanAuctions()
    local list, counts = {}, {}
    for index = 1, C_AuctionHouse.GetNumOwnedAuctions() do
        local info = C_AuctionHouse.GetOwnedAuctionInfo(index)
        local id = info and info.itemKey and info.itemKey.itemID
        if id then
            local count = info.quantity or 1
            local sold = info.status == 1
            local left = info.timeLeftSeconds or AH_TIME_LEFT[info.timeLeft] or 0
            table.insert(list, { id, info.itemLink, count, info.buyoutAmount or info.bidAmount or 0, time() + left, sold })
            if not sold then counts[id] = (counts[id] or 0) + count end
            Remember(id, info.itemLink)
            db.names[id] = db.names[id] or C_Item.GetItemNameByID(id)
        end
    end
    me.auctions, me.ah, me.auctionsSeen = list, counts, time()
end

local function ScanBids()
    local list = {}
    for index = 1, C_AuctionHouse.GetNumBids() do
        local info = C_AuctionHouse.GetBidInfo(index)
        local id = info and info.itemKey and info.itemKey.itemID
        if id then
            table.insert(list, { id, info.itemLink, 1, info.bidAmount or info.minBid or 0, time() + (AH_TIME_LEFT[info.timeLeft] or 0) })
            Remember(id, info.itemLink)
            db.names[id] = db.names[id] or C_Item.GetItemNameByID(id)
        end
    end
    me.bids = list
end

local function QueryAuctions()
    pcall(C_AuctionHouse.QueryOwnedAuctions, {})
    pcall(C_AuctionHouse.QueryBids, {}, {})
end

-- una vez por cada lectura de la casa de subastas
local function WarnAuctions()
    if not db.options.auctionWarning then return end
    for _, c in pairs(db.chars) do
        if c.auctionsSeen and c.auctionsWarned ~= c.auctionsSeen then
            local sold, ended = 0, 0
            for _, auction in ipairs(c.auctions or {}) do
                if auction[6] then
                    sold = sold + 1
                elseif auction[5] <= time() then
                    ended = ended + 1
                end
            end
            if sold + ended > 0 then
                c.auctionsWarned = c.auctionsSeen
                Say("%s: %d sold and %d ended unsold; check the mail.", ClassColored(c), sold, ended)
            end
        end
    end
end

local function WarnMail()
    if not db.options.mailWarning then return end
    for _, c in pairs(db.chars) do
        local left = c.mailExpires and c.mailExpires - time()
        if left and (c.mailLetters or 0) > 0 and left < MAIL_WARNING_DAYS * 86400 then
            if left > 0 then
                Say("%s has mail that expires in %s.", ClassColored(c), Duration(left))
            else
                Say("%s had mail that may have expired.", ClassColored(c))
            end
        end
    end
end

-- ranuras: 1-2 principales, 3 cocina, 4 pesca, 5 primeros auxilios
local function ScanProfessions()
    local first, second, aid, fishing, cooking = GetProfessions()
    me.profs = {}
    for slot, index in ipairs({ first or false, second or false, cooking or false, fishing or false, aid or false }) do
        if index then
            local name, icon, rank, maxRank, _, _, skillLine = GetProfessionInfo(index)
            me.profs[slot] = { name = name, icon = icon, rank = rank, max = maxRank, skillLine = skillLine }
            if name and skillLine then db.skillLines[name] = skillLine end
        else
            me.profs[slot] = false
        end
    end
end

-- al abrir la profesion la lista tarda en cambiar
local recipeIndex
local scanTries = 0

local function ScanRecipes()
    if C_TradeSkillUI.IsTradeSkillLinked() or C_TradeSkillUI.IsTradeSkillGuild() or C_TradeSkillUI.IsNPCCrafting() then return end
    local base = C_TradeSkillUI.GetBaseProfessionInfo()
    local skillLine = base and base.professionID
    if not skillLine or skillLine == 0 then return end

    local first = C_TradeSkillUI.GetCategories()
    local category = first and C_TradeSkillUI.GetCategoryInfo(first)
    if not category or category.skillLineID ~= skillLine then
        if scanTries < 10 then
            scanTries = scanTries + 1
            C_Timer.After(0.5, ScanRecipes)
        else
            scanTries = 0
            DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. format("could not read recipes (profession %s, first category %s, skill line %s)",
                tostring(skillLine), tostring(first), tostring(category and category.skillLineID)))
        end
        return
    end
    scanTries = 0

    local known = {}
    for _, id in ipairs(C_TradeSkillUI.GetAllRecipeIDs() or {}) do
        local info = C_TradeSkillUI.GetRecipeInfo(id)
        if info and info.learned then
            known[id] = info.relativeDifficulty or 0
            db.recipes[id] = db.recipes[id] or {}
            local recipe = db.recipes[id]
            recipe.name, recipe.icon, recipe.skill = info.name, info.icon, skillLine
            if recipe.item == nil or recipe.reagents == nil then
                local schematic = C_TradeSkillUI.GetRecipeSchematic(id, false)
                recipe.item = schematic and schematic.outputItemID or false
                recipe.reagents = {}
                -- solo los obligatorios; los opcionales no existen en Forever
                local basic = Enum.CraftingReagentType and Enum.CraftingReagentType.Basic
                for _, slot in ipairs(schematic and schematic.reagentSlotSchematics or {}) do
                    local reagent = slot.reagents and slot.reagents[1]
                    if reagent and reagent.itemID and (slot.quantityRequired or 0) > 0
                        and (not basic or slot.reagentType == basic or slot.required) then
                        table.insert(recipe.reagents, { reagent.itemID, slot.quantityRequired })
                    end
                end
            end
        end
    end
    me.recipes = me.recipes or {}
    me.recipes[skillLine] = known
    me.recipesSeen = me.recipesSeen or {}
    me.recipesSeen[skillLine] = time()
    recipeIndex = nil
end

-- desplegar cabeceras dispara estos mismos eventos: sin esto, bucle
local busy, quietUntil = false, 0
local queued = {}

local function RunScan(scan)
    if busy then return end
    busy = true
    local ok, err = pcall(scan)
    busy = false
    quietUntil = GetTime() + 2
    if not ok then DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. "scan error: " .. tostring(err)) end
end

local function ScanLater(scan)
    if busy or GetTime() < quietUntil or queued[scan] then return end
    queued[scan] = true
    C_Timer.After(2, function()
        queued[scan] = nil
        RunScan(scan)
    end)
end

-- se despliegan para leer y se vuelven a plegar, de abajo arriba
local function ScanReputations()
    if not C_Reputation then return end
    local collapsed = {}
    local i = 1
    while i <= C_Reputation.GetNumFactions() do
        local data = C_Reputation.GetFactionDataByIndex(i)
        if data and data.isHeader and data.isCollapsed then
            collapsed[data.name] = true
            C_Reputation.ExpandFactionHeader(i)
        end
        i = i + 1
    end

    local reps, header = {}, nil
    local count = C_Reputation.GetNumFactions()
    for index = 1, count do
        local data = C_Reputation.GetFactionDataByIndex(index)
        if data then
            if data.isHeader and not data.isChild then header = data.name end
            if (not data.isHeader or data.isHeaderWithRep) and data.factionID and data.factionID > 0 then
                local low = data.currentReactionThreshold or 0
                reps[data.factionID] = { data.reaction, (data.currentStanding or 0) - low, (data.nextReactionThreshold or 0) - low }
                db.factions[data.factionID] = { name = data.name, header = header, order = index }
            end
        end
    end
    me.reps = reps

    for index = count, 1, -1 do
        local data = C_Reputation.GetFactionDataByIndex(index)
        if data and data.isHeader and collapsed[data.name] then
            C_Reputation.CollapseFactionHeader(index)
        end
    end
end

-- cada profesion sale dos veces, la hija con parentSkillLineID
local function SkillLine(index)
    local info = C_SkillInfo.GetSkillLineInfo(index)
    if type(info) ~= "table" then return end
    local child = (info.parentSkillLineID or 0) ~= 0
    return info.name, info.isHeader, not info.isCollapsed, info.rank, info.maxRank, info.modifier, child
end

local function ScanSkills()
    if not C_SkillInfo then return end
    local collapsed = {}
    for index = C_SkillInfo.GetNumSkillLines(), 1, -1 do
        local name, isHeader, isExpanded = SkillLine(index)
        if isHeader and not isExpanded then
            collapsed[name] = true
            C_SkillInfo.ExpandSkillHeader(index)
        end
    end
    local list = {}
    local count = C_SkillInfo.GetNumSkillLines()
    local seen
    for index = 1, count do
        local name, isHeader, _, rank, maxRank, modifier, child = SkillLine(index)
        if isHeader then
            table.insert(list, { header = name })
            seen = {}
        elseif name and not child and not (seen and seen[name]) then
            if seen then seen[name] = true end
            table.insert(list, { name, rank or 0, maxRank or 0, modifier or 0 })
        end
    end
    me.skills = list
    for index = count, 1, -1 do
        local name, isHeader = SkillLine(index)
        if isHeader and collapsed[name] then C_SkillInfo.CollapseSkillHeader(index) end
    end
end

local function ScanPvP()
    local pvp = {}
    pvp.lifetime = { GetPVPLifetimeStats() }
    pvp.session = { GetPVPSessionStats() }
    pvp.yesterday = { GetPVPYesterdayStats() }
    pvp.honor = UnitHonor and UnitHonor("player")
    pvp.honorLevel = UnitHonorLevel and UnitHonorLevel("player")
    me.pvp = pvp
end

-- llega con UPDATE_INSTANCE_INFO despues de RequestRaidInfo
local function ScanLockouts()
    local list = {}
    for i = 1, GetNumSavedInstances() do
        local name, _, reset, _, locked, extended, _, isRaid, _, difficulty, total, done = GetSavedInstanceInfo(i)
        if name and (locked or extended) and (reset or 0) > 0 then
            table.insert(list, { name, time() + reset, difficulty, done or 0, total or 0, isRaid })
        end
    end
    for i = 1, GetNumSavedWorldBosses and GetNumSavedWorldBosses() or 0 do
        local name, _, reset = GetSavedWorldBossInfo(i)
        if name and (reset or 0) > 0 then table.insert(list, { name, time() + reset, L["World boss"], 0, 0, true }) end
    end
    table.sort(list, function(a, b) return a[2] < b[2] end)
    me.lockouts = list
    me.lockoutsSeen = time()
end

-- C_Timer no acepta funciones del juego directamente
local function AskLockouts()
    if RequestRaidInfo then RequestRaidInfo() end
end

local function ScanCurrencies()
    local api = C_CurrencyInfo
    if not api or not api.GetCurrencyListSize then return end
    local collapsed = {}
    for index = api.GetCurrencyListSize(), 1, -1 do
        local info = api.GetCurrencyListInfo(index)
        if info and info.isHeader and not info.isHeaderExpanded then
            collapsed[info.name] = true
            api.ExpandCurrencyList(index, true)
        end
    end
    local list = {}
    local count = api.GetCurrencyListSize()
    for index = 1, count do
        local info = api.GetCurrencyListInfo(index)
        if info and info.isHeader then
            table.insert(list, { header = info.name })
        elseif info then
            table.insert(list, { info.name, info.quantity or 0, info.maxQuantity or 0, info.iconFileID })
        end
    end
    me.currencies = list
    for index = count, 1, -1 do
        local info = api.GetCurrencyListInfo(index)
        if info and info.isHeader and collapsed[info.name] then api.ExpandCurrencyList(index, false) end
    end
end

local function Percent(value)
    return format("%.2f%%", value or 0)
end

-- en combate los valores llegan secretos y no se pueden sumar: se lee al salir
local statsWaiting

-- lista ya traducida, como la del panel de personaje
local function ScanStats()
    if InCombatLockdown() then
        statsWaiting = true
        return
    end
    local list, secret = {}, false
    local function Header(text) table.insert(list, { header = text }) end
    local function Stat(label, value) table.insert(list, { label, value }) end
    -- alguno puede llegar secreto tambien fuera de combate
    local function Read(...)
        if issecretvalue then
            for i = 1, select("#", ...) do
                if issecretvalue((select(i, ...))) then
                    secret = true
                    return
                end
            end
        end
        return ...
    end

    Header(L["General"])
    Stat(HEALTH or L["Health"], Read(UnitHealthMax("player")))
    local mana = Read(UnitPowerMax("player", 0))
    if mana and mana > 0 then Stat(MANA or L["Mana"], mana) end

    Header(L["Attributes"])
    for i = 1, 5 do
        local _, value = Read(UnitStat("player", i))
        Stat(_G["SPELL_STAT" .. i .. "_NAME"] or ("stat " .. i), value)
    end

    Header(L["Melee"])
    local low, high = Read(UnitDamage("player"))
    Stat(L["Damage"], format("%d - %d", low or 0, high or 0))
    local base, plus, minus = Read(UnitAttackPower("player"))
    Stat(L["Attack power"], (base or 0) + (plus or 0) + (minus or 0))
    Stat(L["Critical strike"], Percent(Read(GetCritChance())))
    Stat(L["Hit bonus"], Percent(GetHitModifier and Read(GetHitModifier()) or 0))

    local _, rangedLow, rangedHigh = Read(UnitRangedDamage("player"))
    if rangedHigh and rangedHigh > 0 then
        Header(L["Ranged"])
        Stat(L["Damage"], format("%d - %d", rangedLow, rangedHigh))
        local rBase, rPlus, rMinus = Read(UnitRangedAttackPower("player"))
        Stat(L["Attack power"], (rBase or 0) + (rPlus or 0) + (rMinus or 0))
        Stat(L["Critical strike"], Percent(Read(GetRangedCritChance())))
    end

    Header(L["Spells"])
    local power = 0
    for school = 2, 7 do power = math.max(power, Read(GetSpellBonusDamage(school)) or 0) end
    Stat(L["Spell power"], power)
    Stat(L["Healing"], Read(GetSpellBonusHealing()) or 0)
    Stat(L["Spell critical strike"], Percent(Read(GetSpellCritChance(2))))
    local regen, casting = Read(GetManaRegen())
    if mana and mana > 0 then
        Stat(L["Mana every 5 s"], format("%d (%d %s)", (regen or 0) * 5, (casting or 0) * 5, L["casting"]))
    end

    Header(L["Defence"])
    local _, armor = Read(UnitArmor("player"))
    Stat(ARMOR or L["Armour"], armor or 0)
    Stat(L["Dodge"], Percent(Read(GetDodgeChance())))
    Stat(L["Parry"], Percent(Read(GetParryChance())))
    Stat(L["Block"], Percent(Read(GetBlockChance())))

    Header(L["Resistances"])
    for i, key in ipairs({ "Fire", "Nature", "Frost", "Shadow", "Arcane" }) do
        local _, value = Read(UnitResistance("player", i + 1))
        Stat(L[key], value or 0)
    end
    statsWaiting = secret
    if secret then return end
    me.stats = list
end

-- las de la ventana de estadisticas del juego; de cada pj solo las que tienen valor
local function ScanStatistics()
    if not GetStatisticsCategoryList then return end
    local categories, values = {}, {}
    for _, id in ipairs(GetStatisticsCategoryList() or {}) do
        local name, parent = GetCategoryInfo(id)
        local category = { id = id, name = name, parent = parent, stats = {} }
        for i = 1, GetCategoryNumAchievements(id, true) or 0 do
            local statID, statName = GetAchievementInfo(id, i)
            if statID then
                table.insert(category.stats, statID)
                db.statNames[statID] = statName
                local value = GetStatistic(statID)
                if value and value ~= "--" and strtrim(value) ~= "" then values[statID] = value end
            end
        end
        table.insert(categories, category)
    end
    db.statCategories = categories
    me.statistics = values
    me.statisticsSeen = time()
end

-- al salir no se puede: el botin ya esta apagado y GetStatistic tumba el cliente
local statisticsQueued
local function QueueStatistics()
    if statisticsQueued then return end
    statisticsQueued = true
    C_Timer.After(10, function()
        statisticsQueued = false
        RunScan(ScanStatistics)
    end)
end

local statsQueued
local function QueueStats()
    if statsQueued then return end
    statsQueued = true
    C_Timer.After(1, function()
        statsQueued = false
        ScanStats()
    end)
end

-- en Forever los tres arboles clasicos son un solo arbol C_Traits, uno al lado del otro
local TALENT_STEP = 600

local function ReadTalentNodes(configID, treeID)
    local nodes = {}
    for _, nodeID in ipairs(C_Traits.GetTreeNodes(treeID) or {}) do
        local node = C_Traits.GetNodeInfo(configID, nodeID)
        if node and node.ID and node.ID ~= 0 and node.isVisible ~= false then
            local entryID = node.activeEntry and node.activeEntry.entryID or (node.entryIDs and node.entryIDs[1])
            local entry = entryID and C_Traits.GetEntryInfo(configID, entryID)
            local def = entry and entry.definitionID and C_Traits.GetDefinitionInfo(entry.definitionID)
            local spell = def and (def.spellID or def.overriddenSpellID)
            if spell then
                local targets = {}
                for _, edge in ipairs(node.visibleEdges or {}) do table.insert(targets, edge.targetNode) end
                -- todas las entradas y no solo la activa, que cambia de un pj a otro
                local spells = {}
                for _, id in ipairs(node.entryIDs or {}) do
                    local e = C_Traits.GetEntryInfo(configID, id)
                    local d = e and e.definitionID and C_Traits.GetDefinitionInfo(e.definitionID)
                    table.insert(spells, d and (d.spellID or d.overriddenSpellID) or 0)
                end
                table.sort(spells)
                table.insert(nodes, { id = nodeID, x = node.posX, y = node.posY, rank = node.currentRank or 0,
                    max = node.maxRanks or 1, spell = spell, entry = entryID, targets = targets,
                    key = nodeID .. ":" .. (node.maxRanks or 1) .. ":" .. table.concat(spells, "/") })
            end
        end
    end
    return nodes
end

-- fila y columna dentro del arbol; las aristas van del requisito al que lo necesita
local function PlaceTalents(nodes, step, ranks)
    local left, top = math.huge, math.huge
    for _, node in ipairs(nodes) do
        left, top = math.min(left, node.x), math.min(top, node.y)
    end
    local tree, byID, spent = {}, {}, 0
    for _, node in ipairs(nodes) do
        local talent = { id = node.id, spell = node.spell, entry = node.entry, max = node.max,
            icon = C_Spell.GetSpellTexture(node.spell) or 134400,
            tier = math.floor((node.y - top) / step + 0.5) + 1,
            col = math.floor((node.x - left) / step + 0.5) + 1 }
        table.insert(tree, talent)
        byID[node.id] = talent
        ranks[node.id] = node.rank
        spent = spent + node.rank
    end
    for _, node in ipairs(nodes) do
        for _, target in ipairs(node.targets) do
            if byID[target] then byID[target].req = node.id end
        end
    end
    table.sort(tree, function(a, b)
        if a.tier ~= b.tier then return a.tier < b.tier end
        return a.col < b.col
    end)
    return tree, spent
end

-- huella de un arbol: cambia si un parche cambia algun talento o su maximo, no si solo lo mueve
local function TreeSig(nodes)
    local keys = {}
    for _, node in ipairs(nodes) do table.insert(keys, node.key) end
    table.sort(keys)
    local text, hash = table.concat(keys, ","), 0
    for i = 1, #text do hash = (hash * 31 + text:byte(i)) % 4294967296 end
    return format("%08x", hash)
end

-- los rangos de un pj solo se pueden pintar sobre el arbol con el que se leyeron
local function RanksFit(layout, sig, data)
    if data.sig and sig then return data.sig == sig end
    -- datos de antes de la huella: que cada punto caiga en un talento que lo admita
    local max = {}
    for _, tree in ipairs(layout) do
        for _, talent in ipairs(tree) do max[talent.id] = talent.max end
    end
    for id, rank in pairs(data.ranks or {}) do
        if rank > (max[id] or 0) then return false end
    end
    return true
end

local function ScanTalents()
    if not (C_ClassTalents and C_Traits) then return end
    local configID = C_ClassTalents.GetActiveConfigID()
    local config = configID and C_Traits.GetConfigInfo(configID)
    local treeID = config and config.treeIDs and config.treeIDs[1]
    if not treeID then return end
    local nodes = ReadTalentNodes(configID, treeID)
    if #nodes == 0 then return end

    -- entre arboles hay mas hueco que una columna vacia
    table.sort(nodes, function(a, b) return a.x < b.x end)
    local groups = {}
    for i, node in ipairs(nodes) do
        if i == 1 or node.x - nodes[i - 1].x > 2.5 * TALENT_STEP then table.insert(groups, {}) end
        table.insert(groups[#groups], node)
    end

    local trees, ranks, spent = {}, {}, {}
    for t, group in ipairs(groups) do
        table.sort(group, function(a, b) return a.y < b.y end)
        local kept = {}
        for i, node in ipairs(group) do
            -- algun nodo interno sale suelto muy por debajo
            if i > 1 and node.y - group[i - 1].y > 3 * TALENT_STEP then break end
            table.insert(kept, node)
        end
        trees[t], spent[t] = PlaceTalents(kept, TALENT_STEP, ranks)
    end

    local currency = C_Traits.GetTreeCurrencyInfo(configID, treeID, false)
    local sig = TreeSig(nodes)
    db.talents[me.class] = trees
    db.talentSigs[me.class] = sig
    me.talents = { ranks = ranks, spent = spent, free = currency and currency[1] and currency[1].quantity or 0,
        seen = time(), sig = sig }
end

-- arboles de legado: otra configuracion C_Traits, con una moneda comun a los tres
local LEGACY_SYSTEM = 45

-- la separacion entre talentos la elige blizzard (750, luego 900): la distancia mas corta entre dos
local function GridStep(nodes)
    local step
    for _, a in ipairs(nodes) do
        for _, b in ipairs(nodes) do
            local dx, dy = math.abs(a.x - b.x), math.abs(a.y - b.y)
            if dx > 0 and (not step or dx < step) then step = dx end
            if dy > 0 and (not step or dy < step) then step = dy end
        end
    end
    return step or 900
end

-- en el orden de la ventana de legado, con el nombre que les da el juego
local LEGACY_TREES = { { 1189, "LEGACY_TREE_PROGRESSION" }, { 1188, "LEGACY_TREE_ADVENTURE" }, { 1187, "LEGACY_TREE_PROFESSIONS" } }

local function ScanLegacy()
    if not (C_Traits and C_Traits.GetConfigIDBySystemID) then return end
    local configID = C_Traits.GetConfigIDBySystemID(LEGACY_SYSTEM)
    if not configID then return end
    local trees, ranks, spent, currency, all = {}, {}, {}, nil, {}
    for t, entry in ipairs(LEGACY_TREES) do
        local nodes = {}
        for _, node in ipairs(ReadTalentNodes(configID, entry[1])) do
            -- nodos de relleno sin hechizo de verdad
            if C_Spell.GetSpellName(node.spell) ~= UNKNOWN then
                table.insert(nodes, node)
                table.insert(all, node)
            end
        end
        if #nodes == 0 then return end
        trees[t], spent[t] = PlaceTalents(nodes, GridStep(nodes), ranks)
        currency = currency or C_Traits.GetTreeCurrencyInfo(configID, entry[1], false)
    end
    -- el bote es de la cuenta; cada pj gasta el suyo por su cuenta
    currency = currency and currency[1] or {}
    local sig = TreeSig(all)
    db.legacy = trees
    db.legacySig = sig
    db.legacyPoints = currency.maxQuantity or db.legacyPoints
    me.legacy = { ranks = ranks, spent = spent, seen = time(), sig = sig }
end

local talentsQueued
local function QueueTalents()
    if talentsQueued then return end
    talentsQueued = true
    C_Timer.After(1, function()
        talentsQueued = false
        RunScan(ScanTalents)
        RunScan(ScanLegacy)
    end)
end

local function ScanPlayer()
    me.name = UnitName("player")
    me.realm = GetRealmName()
    me.className, me.class = UnitClass("player")
    me.race = UnitRace("player")
    me.level = UnitLevel("player")
    me.guild = GetGuildInfo("player")
    me.money = GetMoney()
    MarkGold(me)
    me.xp, me.xpMax = UnitXP("player"), UnitXPMax("player")
    me.rested = GetXPExhaustion() or 0
    me.resting = IsResting() and true or false
    me.restedUnsure = nil
    me.zone = GetRealZoneText()
    me.lastSeen = time()
end

-- /played sin que salga en el chat
local muted = {}

local function AskPlayed()
    for i = 1, NUM_CHAT_WINDOWS or 10 do
        local frame = _G["ChatFrame" .. i]
        if frame and frame:IsEventRegistered("TIME_PLAYED_MSG") then
            frame:UnregisterEvent("TIME_PLAYED_MSG")
            table.insert(muted, frame)
        end
    end
    RequestTimePlayed()
    C_Timer.After(10, function()
        for _, frame in ipairs(muted) do frame:RegisterEvent("TIME_PLAYED_MSG") end
        wipe(muted)
    end)
end

-- ------------------------------------------------------------------ tooltip

local function ItemName(id)
    local name = db.names[id] or C_Item.GetItemNameByID(id)
    if not name and C_Item.RequestLoadItemDataByID then
        C_Item.RequestLoadItemDataByID(id)
    end
    return name
end

local PLACES = {
    { "bags", "bags" },
    { "bank", "bank" },
    { "mail", "mail" },
    { "worn", "equipped" },
    { "ah",   "auction" },
}

local function AddOwners(tooltip, itemID)
    if not db.options.tooltip or not itemID then return end
    local options = db.options
    local lines, grand = {}, 0
    for _, c in ipairs(SortedChars()) do
        if not (c == me and options.tooltipSkipMe) then
            local total, parts = 0, {}
            for _, place in ipairs(PLACES) do
                local count = c[place[1]] and c[place[1]][itemID]
                if count and count > 0 then
                    total = total + count
                    table.insert(parts, format("%s %d", L[place[2]], count))
                end
            end
            if total > 0 then
                grand = grand + total
                table.insert(lines, { c, total, table.concat(parts, ", ") })
            end
        end
    end
    local guilds = {}
    for _, guild in pairs(db.guilds) do
        local count = guild.items and guild.items[itemID]
        if count and count > 0 then table.insert(guilds, { guildBank.Label(guild), count }) end
    end
    if #lines == 0 and #guilds == 0 then return end
    table.sort(guilds, function(a, b) return a[1] < b[1] end)
    local function AddGuilds()
        for _, line in ipairs(guilds) do
            tooltip:AddDoubleLine("|cff99ff99<" .. line[1] .. ">|r", tostring(line[2]), 1, 1, 1, 1, 1, 1)
        end
    end

    tooltip:AddLine(" ")
    if options.tooltipTotalOnly then
        if #lines > 0 then
            tooltip:AddDoubleLine(L["Your characters"], tostring(grand), theme.header[1], theme.header[2], theme.header[3], 1, 1, 1)
        end
        AddGuilds()
        tooltip:Show()
        return
    end
    local detail = not options.tooltipShift or IsShiftKeyDown()
    for _, line in ipairs(lines) do
        local right = detail and format("%d |cff999999(%s)|r", line[2], line[3]) or tostring(line[2])
        tooltip:AddDoubleLine(ClassColored(line[1]), right, 1, 1, 1, 1, 1, 1)
    end
    if #lines > 1 then
        tooltip:AddDoubleLine(L["Total"], tostring(grand), theme.header[1], theme.header[2], theme.header[3], 1, 1, 1)
    end
    AddGuilds()
    tooltip:Show()
end

-- subclase de receta -> linea de habilidad
local RECIPE_SKILL = { [1] = 165, [2] = 197, [3] = 202, [4] = 164, [5] = 185, [6] = 171, [7] = 129, [8] = 333, [9] = 356, [10] = 755 }
local DIFFICULTY_COLORS = { [0] = "|cffff8040", "|cffffff00", "|cff40bf40", "|cff808080" }

local requiresPattern
local function RequiredSkill(lines)
    if not requiresPattern then
        -- "Requiere %s (%d)", "Benötigt %1$s (%2$d)": los huecos se marcan antes de escapar el resto, que
        -- escapado "%s" ya no se puede distinguir (hasta 1.34 el patron no casaba nunca y todo pedia 0)
        local text = (ITEM_MIN_SKILL or "Requires %s (%d)"):gsub("%%%d*%$?s", "\1"):gsub("%%%d*%$?d", "\2")
        text = text:gsub("([%(%)%.%-%+%*%?%[%]%^%$])", "%%%1")
        requiresPattern = "^" .. text:gsub("\1", ".-"):gsub("\2", "(%%d+)") .. "$"
    end
    for _, text in ipairs(lines) do
        local level = text:match(requiresPattern)
        if level then return tonumber(level) end
    end
end

local function RecipeIDsByName(name)
    if not recipeIndex then
        recipeIndex = {}
        for id, recipe in pairs(db.recipes) do
            if recipe.name then
                local key = recipe.name:lower()
                recipeIndex[key] = recipeIndex[key] or {}
                table.insert(recipeIndex[key], id)
            end
        end
    end
    return recipeIndex[name:lower()] or {}
end

local function TooltipLines(tooltip, data)
    local lines = {}
    if data and data.lines then
        for _, line in ipairs(data.lines) do
            if line.leftText then table.insert(lines, line.leftText) end
        end
    elseif tooltip:GetName() then
        for i = 1, tooltip:NumLines() do
            local left = _G[tooltip:GetName() .. "TextLeft" .. i]
            if left and left:GetText() then table.insert(lines, left:GetText()) end
        end
    end
    return lines
end

local function SkillLineOf(prof)
    return prof and (prof.skillLine or db.skillLines[prof.name])
end

local function ProfessionOf(c, skillLine)
    for _, prof in ipairs(c.profs or {}) do
        if prof and SkillLineOf(prof) == skillLine then return prof end
    end
end

-- la receta que ensena el objeto: de RecipeItems.lua, porque el nombre del objeto a menudo no es el
-- de la receta ("Patron: toga de lino rojo" ensena "Toga roja de lino"). Por el nombre solo los que
-- trajo un parche posterior a la tabla
local function RecipeIDsOfItem(itemID, lines)
    local taught = ns.recipeItems and ns.recipeItems[itemID]
    if taught then return { taught } end
    local itemName = ItemName(itemID) or lines[1]
    if not itemName then return end
    return RecipeIDsByName(itemName:match("^[^:]+:%s*(.+)$") or itemName)
end

local function AddRecipeOwners(tooltip, itemID, data)
    if not db.options.recipeTooltip or not itemID then return end
    local _, _, _, _, _, classID, subClassID = C_Item.GetItemInfoInstant(itemID)
    local skillLine = classID == 9 and RECIPE_SKILL[subClassID]
    if not skillLine then return end
    local lines = TooltipLines(tooltip, data)
    local ids = RecipeIDsOfItem(itemID, lines)
    if not ids then return end
    local required = RequiredSkill(lines) or 0
    local known, canLearn, later, unknown = {}, {}, {}, {}
    for _, c in ipairs(SortedChars()) do
        local prof = ProfessionOf(c, skillLine)
        if prof then
            local list = c.recipes and c.recipes[skillLine]
            local knows
            for _, id in ipairs(ids) do
                if list and list[id] then knows = true end
            end
            if knows then
                table.insert(known, ClassColored(c))
            elseif prof.rank >= required and list then
                table.insert(canLearn, ClassColored(c))
            elseif prof.rank < required then
                table.insert(later, format("%s (%d/%d)", ClassColored(c), prof.rank, required))
            else
                table.insert(unknown, ClassColored(c))
            end
        end
    end
    if #known + #canLearn + #later + #unknown == 0 then return end

    tooltip:AddLine(" ")
    if #known > 0 then tooltip:AddLine(format(L["Already known by: %s"], table.concat(known, ", ")), 0.4, 0.85, 0.4, true) end
    if #canLearn > 0 then tooltip:AddLine(format(L["Can learn it: %s"], table.concat(canLearn, ", ")), 1, 0.85, 0.2, true) end
    if #later > 0 then tooltip:AddLine(format(L["Not enough skill yet: %s"], table.concat(later, ", ")), 1, 0.5, 0.25, true) end
    if #unknown > 0 then tooltip:AddLine(format(L["Open the profession to check: %s"], table.concat(unknown, ", ")), 0.6, 0.6, 0.6, true) end
    tooltip:Show()
end

local function HookTooltips()
    if TooltipDataProcessor and Enum.TooltipDataType then
        TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
            if tooltip == GameTooltip or tooltip == ItemRefTooltip then
                AddOwners(tooltip, data and data.id)
                AddRecipeOwners(tooltip, data and data.id, data)
            end
        end)
    else
        for _, tooltip in ipairs({ GameTooltip, ItemRefTooltip }) do
            tooltip:HookScript("OnTooltipSetItem", function(self)
                local _, link = self:GetItem()
                local id = link and tonumber(link:match("item:(%d+)"))
                AddOwners(self, id)
                AddRecipeOwners(self, id)
            end)
        end
    end
end

-- ------------------------------------------------------------------ ventana

-- lineas sueltas: un rectangulo detras se veria al bajar la opacidad
local function Border(frame, size)
    local sides = {
        { "TOPLEFT", "TOPRIGHT", 0, -size, "y" },
        { "BOTTOMLEFT", "BOTTOMRIGHT", 0, size, "y" },
        { "TOPLEFT", "BOTTOMLEFT", size, 0, "x" },
        { "TOPRIGHT", "BOTTOMRIGHT", -size, 0, "x" },
    }
    local lines = {}
    for _, side in ipairs(sides) do
        local line = Skin(frame:CreateTexture(nil, "BACKGROUND"), "border")
        line:SetPoint(side[1])
        line:SetPoint(side[2])
        if side[5] == "y" then line:SetHeight(size) else line:SetWidth(size) end
        table.insert(lines, line)
    end
    return lines
end

local function Box(parent, faceRole)
    parent.lines = Border(parent, 1)
    local face = Skin(parent:CreateTexture(nil, "BORDER"), faceRole)
    face:SetPoint("TOPLEFT", 1, -1)
    face:SetPoint("BOTTOMRIGHT", -1, 1)
    return face
end

-- lo que mide el texto entero, aunque su caja sea mas estrecha
function ui.TextWidth(fs)
    return (fs.GetUnboundedStringWidth or fs.GetStringWidth)(fs) or 0
end

local function MakeButton(parent, width, label, onClick)
    local btn = CreateFrame("Button", nil, parent)
    btn:SetSize(width, 22)
    btn.face = Box(btn, "button")
    btn.label = Skin(btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"), "text")
    btn.label:SetPoint("CENTER")
    btn.label:SetText(label)

    -- tema Forever: relieve, sombra debajo y brillo dorado con el raton encima
    local shade = forever.Plain(btn, "BORDER", 1)
    shade:SetPoint("TOPLEFT", 1, -1)
    shade:SetPoint("BOTTOMRIGHT", -1, 1)
    local gloss = forever.Plain(btn, "BORDER", 2)
    gloss:SetPoint("TOPLEFT", 1, -1)
    gloss:SetPoint("TOPRIGHT", -1, -1)
    gloss:SetHeight(1)
    gloss:SetVertexColor(1, 0.90, 0.74, 0.16)
    local drop = forever.Plain(btn, "BACKGROUND", -2)
    drop:SetPoint("TOPLEFT", btn, "BOTTOMLEFT", 1, 0)
    drop:SetPoint("TOPRIGHT", btn, "BOTTOMRIGHT", -1, 0)
    drop:SetHeight(1)
    drop:SetVertexColor(0, 0, 0, 0.55)
    local wash = forever.Plain(btn, "ARTWORK", -1)
    wash:SetPoint("TOPLEFT", 1, -1)
    wash:SetPoint("BOTTOMRIGHT", -1, 1)
    wash:SetBlendMode("ADD")
    forever.Gradient(wash, "VERTICAL", 1, 0.82, 0, 0.18, 1, 0.82, 0, 0.03)
    wash:Hide()
    local function Press(down)
        if down then
            forever.Gradient(shade, "VERTICAL", 1, 1, 1, 0.05, 0, 0, 0, 0.40)
        else
            forever.Gradient(shade, "VERTICAL", 0, 0, 0, 0.40, 1, 1, 1, 0.05)
        end
        gloss:SetShown(not down and btn.forever)
    end
    Press(false)
    btn.foreverArt = { shade, gloss, drop }

    btn:SetScript("OnEnter", function(self)
        if self.face.role == "button" then Skin(self.face, "hover") end
        if theme.forever and not theme.native then
            wash:Show()
            for _, line in ipairs(self.lines) do line:SetColorTexture(0.98, 0.84, 0.47, 1) end
        end
    end)
    btn:SetScript("OnLeave", function(self)
        if self.face.role == "hover" then Skin(self.face, "button") end
        wash:Hide()
        Press(false)
        for _, line in ipairs(self.lines) do Paint(line) end
    end)
    btn:SetScript("OnMouseDown", function() if btn.forever then Press(true) end end)
    btn:SetScript("OnMouseUp", function() if btn.forever then Press(false) end end)
    btn:SetScript("OnClick", onClick)

    local native = CreateFrame("Button", nil, btn, "UIPanelButtonTemplate")
    native:SetAllPoints()
    native:SetNormalFontObject(GameFontNormalSmall)
    native:SetHighlightFontObject(GameFontHighlightSmall)
    native:SetText(label)
    native:SetScript("OnClick", function(_, mouse)
        if onClick then onClick(btn, mouse) end
    end)
    btn.native = native
    btn.SetLabel = function(self, text)
        self.label:SetText(text)
        self.native:SetText(text)
    end

    -- el texto nunca se sale del boton: si no cabe, acaba en ...
    local nativeText = native:GetFontString()
    btn.label:SetWordWrap(false)
    if nativeText then nativeText:SetWordWrap(false) end
    local function Fit(self)
        local room = math.max(self:GetWidth() - 10, 1)
        self.label:SetWidth(room)
        if nativeText then nativeText:SetWidth(room) end
    end
    btn:SetScript("OnSizeChanged", Fit)
    Fit(btn)
    -- tan ancho como su texto, entre min y max
    btn.FitWidth = function(self, min, max)
        local width = math.ceil(ui.TextWidth(self.label)) + 20
        width = math.max(min or 0, math.min(width, max or width))
        self:SetWidth(width)
        return width
    end
    btn.SetNative = function(self, on)
        self.native:SetShown(on)
        self.face:SetShown(not on)
        self.label:SetShown(not on)
        self.forever = theme.forever and not on
        for _, t in ipairs(self.foreverArt) do t:SetShown(self.forever) end
    end
    btn:SetNative(theme.native)
    table.insert(natives, btn)
    return btn
end

local function SetSelected(btn, on)
    Skin(btn.face, on and "selected" or "button")
    if on then btn.native:LockHighlight() else btn.native:UnlockHighlight() end
end

local function MakeCheck(parent, label, key, onChange)
    local check = CreateFrame("Button", nil, parent)
    check:SetSize(18, 18)
    local face = Box(check, "box")
    local mark = check:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    mark:SetPoint("CENTER")
    local text = Skin(check:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"), "text")
    text:SetPoint("LEFT", check, "RIGHT", 6, 0)
    text:SetText(label)
    check:SetHitRectInsets(0, -(text:GetStringWidth() + 6), 0, 0)
    check:SetScript("OnEnter", function() Skin(face, "hover") end)
    check:SetScript("OnLeave", function() Skin(face, "box") end)
    check:SetScript("OnClick", function()
        db.options[key] = not db.options[key]
        if onChange then onChange() end
        check.Update()
    end)
    local native = CreateFrame("CheckButton", nil, check, "UICheckButtonTemplate")
    native:SetSize(24, 24)
    native:SetPoint("CENTER")
    native:SetScript("OnClick", function() check:GetScript("OnClick")(check) end)
    check.Update = function()
        local on = db.options[key]
        if on and theme.forever then
            mark:SetText("|TInterface\\Buttons\\UI-CheckBox-Check:18:18|t")
        else
            mark:SetText(on and "|cff66dd66x|r" or "")
        end
        native:SetChecked(on and true or false)
    end
    check.SetNative = function(_, on)
        native:SetShown(on)
        face:SetShown(not on)
        mark:SetShown(not on)
        if db then check.Update() end
    end
    check:SetNative(theme.native)
    table.insert(natives, check)
    check:SetScript("OnShow", check.Update)
    return check
end

local function MakeTable(parent, columns, top, rows)
    local t = CreateFrame("Frame", nil, parent)
    t:SetPoint("TOPLEFT", 12, top)
    t:SetPoint("RIGHT", -12, 0)
    t:SetHeight(18 + rows * ROW_HEIGHT)
    t.offset = 0

    -- con sort, clic en la cabecera
    t.headers = {}
    for _, col in ipairs(columns) do
        local holder = t
        if col.sort then
            holder = CreateFrame("Button", nil, t)
            holder:SetPoint("TOPLEFT", col.x, 0)
            holder:SetSize(col.width, 16)
            holder:SetScript("OnClick", function()
                local current = db.options.sorts[t.id] or {}
                local desc = col.desc or false
                if current.key == col.key then desc = not current.desc end
                db.options.sorts[t.id] = { key = col.key, desc = desc }
                t.offset = 0
                t:Refresh()
            end)
            holder:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_TOP")
                GameTooltip:AddLine(L["Click: sort by this column"], 1, 1, 1)
                GameTooltip:Show()
            end)
            holder:SetScript("OnLeave", function() GameTooltip:Hide() end)
        end
        local header = Skin(holder:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"), "header")
        if holder == t then
            header:SetPoint("TOPLEFT", col.x, 0)
        else
            header:SetPoint("TOPLEFT", 0, 0)
        end
        header:SetWidth(col.width)
        header:SetWordWrap(false)
        header:SetJustifyH(col.justify or "LEFT")
        header:SetText(L[col.title])
        header.title = L[col.title]
        t.headers[col.key] = header
    end

    t.rows = {}
    for i = 1, rows do
        local row = CreateFrame("Button", nil, t)
        row:SetPoint("TOPLEFT", 0, -18 - (i - 1) * ROW_HEIGHT)
        row:SetPoint("RIGHT")
        row:SetHeight(ROW_HEIGHT)
        row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        if i % 2 == 0 then
            Skin(row:CreateTexture(nil, "BACKGROUND"), "stripe"):SetAllPoints()
        end
        local light = Skin(row:CreateTexture(nil, "BORDER"), "row")
        light:SetAllPoints()
        light:Hide()
        -- tema Forever: raya dorada en la fila bajo el raton
        local accent = forever.Plain(row, "ARTWORK")
        accent:SetPoint("TOPLEFT")
        accent:SetPoint("BOTTOMLEFT")
        accent:SetWidth(2)
        accent:SetVertexColor(1, 0.82, 0, 0.85)
        accent:Hide()

        row.cells = {}
        for _, col in ipairs(columns) do
            local cell = Skin(row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall"), "text")
            cell:SetPoint("LEFT", col.x, 0)
            cell:SetWidth(col.width)
            cell:SetJustifyH(col.justify or "LEFT")
            cell:SetWordWrap(false)
            row.cells[col.key] = cell
        end

        row:SetScript("OnEnter", function(self)
            light:Show()
            accent:SetShown(theme.forever and self.data and true or false)
            if t.onEnter and self.data then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                t.onEnter(self.data)
                GameTooltip:Show()
            end
        end)
        row:SetScript("OnLeave", function()
            light:Hide()
            accent:Hide()
            GameTooltip:Hide()
        end)
        row:SetScript("OnClick", function(self, mouse)
            if t.onClick and self.data then t.onClick(self.data, mouse, self) end
        end)
        t.rows[i] = row
    end

    t:EnableMouseWheel(true)
    t:SetScript("OnMouseWheel", function(self, delta)
        self.offset = self.offset - delta
        self:Refresh()
    end)

    local ARROWS = {
        [false] = " |TInterface\\ChatFrame\\UI-ChatIcon-ScrollUp-Up:12:12|t",
        [true]  = " |TInterface\\ChatFrame\\UI-ChatIcon-ScrollDown-Up:12:12|t",
    }

    function t:Refresh()
        local items = self.source()
        local chosen = self.id and db.options.sorts[self.id]
        local sortCol
        for _, col in ipairs(columns) do
            if chosen and col.key == chosen.key and col.sort then sortCol = col end
        end
        for key, header in pairs(self.headers) do
            -- la flecha solo si cabe
            header:SetText(header.title)
            if sortCol and key == sortCol.key then
                header:SetText(header.title .. ARROWS[chosen.desc])
                if ui.TextWidth(header) > header:GetWidth() then header:SetText(header.title) end
                header:SetTextColor(theme.text[1], theme.text[2], theme.text[3])
            else
                Paint(header)
            end
        end
        if sortCol then
            local get, desc, tie = sortCol.sort, chosen.desc, columns[1].sort
            table.sort(items, function(a, b)
                local x, y = get(a), get(b)
                if x == y then
                    if tie then return tie(a) < tie(b) end
                    return false
                end
                if desc then return x > y end
                return x < y
            end)
        end
        self.offset = math.max(0, math.min(self.offset, #items - rows))
        for i, row in ipairs(self.rows) do
            local item = items[i + self.offset]
            row.data = item
            if item then
                for _, cell in pairs(row.cells) do cell:SetText("") end
                self.fill(row.cells, item)
                row:Show()
            else
                row:Hide()
            end
        end
        if self.after then self.after(items) end
    end
    return t
end

-- pestana de personajes

local function CharacterTooltip(c)
    GameTooltip:AddLine(ClassColored(c, c.name .. (c.realm and (" - " .. c.realm) or "")))
    GameTooltip:AddLine(format(L["Level %d %s %s"], c.level or 0, c.race or "", c.className or ""), 1, 1, 1)
    local progress = LevelProgress(c)
    if progress then
        GameTooltip:AddDoubleLine(L["Experience"], format("%d / %d (%d%%)", c.xp or 0, c.xpMax, progress * 100), 1, 0.82, 0, 1, 1, 1)
    end
    if c.guild then GameTooltip:AddLine("<" .. c.guild .. ">", 0.6, 1, 0.6) end
    if Rested(c) then
        GameTooltip:AddLine(" ")
        rest.AddLines(c)
    end
    GameTooltip:AddLine(" ")
    if c.bagSlots then
        GameTooltip:AddDoubleLine(L["Free bag slots"], format("%d / %d", c.bagFree, c.bagSlots), 1, 0.82, 0, 1, 1, 1)
    end
    if c.bankSeen then
        GameTooltip:AddDoubleLine(L["Bank seen"], format(L["%s ago"], Duration(time() - c.bankSeen)), 1, 0.82, 0, 1, 1, 1)
    else
        GameTooltip:AddDoubleLine(L["Bank seen"], L["never"], 1, 0.82, 0, 0.6, 0.6, 0.6)
    end
    if c.mailLetters and c.mailLetters > 0 then
        local left = L["no hurry"]
        if c.mailExpires then
            local seconds = c.mailExpires - time()
            left = seconds > 0 and format(L["expires in %s"], Duration(seconds)) or L["expired"]
        end
        GameTooltip:AddDoubleLine(format(L["Mail: %d"], c.mailLetters), left, 1, 0.82, 0, 1, 1, 1)
        if (c.mailMoney or 0) > 0 then
            GameTooltip:AddDoubleLine(L["Gold in mail"], Money(c.mailMoney), 1, 0.82, 0, 1, 1, 1)
        end
    end
    if c.goldWeek and c.goldWeek == WeekStart() then
        GameTooltip:AddDoubleLine(L["Gold today"], MoneyChange(GoldToday(c)), 1, 0.82, 0, 1, 1, 1)
        GameTooltip:AddDoubleLine(L["Gold this week"], MoneyChange(GoldWeek(c)), 1, 0.82, 0, 1, 1, 1)
    end
    if c.auctions and #c.auctions > 0 then
        GameTooltip:AddDoubleLine(L["Auctions"], #c.auctions, 1, 0.82, 0, 1, 1, 1)
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(L["Left click: open the character"], 0.6, 0.6, 0.6)
    GameTooltip:AddLine(L["Right click: hide or forget this character"], 0.6, 0.6, 0.6)
end

local function RestedText(c)
    local rested = Rested(c)
    if not rested then return "-" end
    local color = rested >= rest.Cap(c) and "|cff66dd66" or "|cff8fb8ff"
    if c.restedUnsure then color = "|cff999999" end
    return format("%s%d%%|r", color, rest.Percent(rested))
end

local function PlayedText(c)
    return c.played and Duration(Played(c)) or "-"
end

local function SeenText(c)
    return c == me and L["now"] or Duration(time() - (c.lastSeen or time()))
end

local function FillCharacter(cells, c)
    cells.name:SetText(ClassIcon(c) .. ClassColored(c) .. (c.hidden and (" |cff808080" .. L["(hidden)"] .. "|r") or ""))
    cells.level:SetText(LevelText(c))
    cells.zone:SetText(c.zone or "")
    cells.money:SetText(Money(c.money))
    cells.rested:SetText(RestedText(c))
    cells.played:SetText(PlayedText(c))
    cells.seen:SetText(SeenText(c))
end

-- ocultar no borra; olvidar si, salvo al actual
local function CharacterDialog(key, text, action, forget)
    StaticPopupDialogs[key] = {
        text = text,
        button1 = action,
        button2 = CANCEL,
        button3 = forget and L["Forget"] or nil,
        OnAccept = function(_, guid)
            local c = db.chars[guid]
            if c then c.hidden = not c.hidden or nil end
            RefreshWindow()
        end,
        OnAlt = function(_, guid)
            local c = db.chars[guid]
            if c then StaticPopup_Show("ALTERSFOREVER_FORGET", c.name, nil, guid) end
        end,
        timeout = 0,
        whileDead = true,
        hideOnEscape = true,
    }
end

CharacterDialog("ALTERSFOREVER_HIDE", L["Hide %s from the lists and tooltips? Nothing is deleted."], L["Hide"], true)
CharacterDialog("ALTERSFOREVER_SHOW", L["Show %s again?"], L["Show"], true)
CharacterDialog("ALTERSFOREVER_HIDE_ME", L["Hide %s from the lists and tooltips? Nothing is deleted."], L["Hide"], false)
CharacterDialog("ALTERSFOREVER_SHOW_ME", L["Show %s again?"], L["Show"], false)

StaticPopupDialogs.ALTERSFOREVER_FORGET = {
    text = L["Forget the saved data of %s?"],
    button1 = YES,
    button2 = NO,
    OnAccept = function(_, guid)
        db.chars[guid] = nil
        RefreshWindow()
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

-- pestana de profesiones

local function ProfessionCell(prof)
    if not prof then return "" end
    local color = prof.rank >= prof.max and "|cffff9933" or "|cffffffff"
    return format("|T%s:14:14|t %s%d/%d|r", prof.icon or 134400, color, prof.rank, prof.max)
end

local function FillProfessions(cells, c)
    cells.name:SetText(ClassIcon(c) .. ClassColored(c) .. (c.hidden and (" |cff808080" .. L["(hidden)"] .. "|r") or ""))
    cells.level:SetText(LevelText(c))
    local profs = c.profs or {}
    for slot = 1, 5 do
        cells["p" .. slot]:SetText(ProfessionCell(profs[slot]))
    end
end

local function ProfessionsTooltip(c)
    GameTooltip:AddLine(ClassColored(c))
    local any
    for _, prof in ipairs(c.profs or {}) do
        if prof then
            any = true
            GameTooltip:AddDoubleLine(format("|T%s:14:14|t %s", prof.icon or 134400, prof.name), format("%d / %d", prof.rank, prof.max), 1, 1, 1, 1, 1, 1)
        end
    end
    if not any then GameTooltip:AddLine(L["No professions"], 0.6, 0.6, 0.6) end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(L["Orange: at the cap, time to visit a trainer"], 1, 0.6, 0.2, true)
    GameTooltip:AddLine(L["Click: its professions and recipes"], 0.6, 0.6, 0.6)
end

-- pestana de busqueda

local function QualityColored(id, name)
    local quality = C_Item.GetItemQualityByID(id)
    local color = quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
    if color and color.hex then
        return color.hex .. name .. "|r"
    end
    return name
end

local function SearchResults(query)
    local results = {}
    query = strtrim(query or ""):lower()
    if #query < 2 then return results end
    local found = {}
    local function Add(owner, items)
        for id, count in pairs(items or {}) do
            local name = ItemName(id)
            if name and name:lower():find(query, 1, true) then
                local entry = found[id]
                if not entry then
                    entry = { id = id, name = name, total = 0, owners = {}, order = {} }
                    found[id] = entry
                    table.insert(results, entry)
                end
                if not entry.owners[owner] then
                    entry.owners[owner] = 0
                    table.insert(entry.order, owner)
                end
                entry.owners[owner] = entry.owners[owner] + count
                entry.total = entry.total + count
            end
        end
    end
    for _, c in ipairs(SortedChars()) do
        for _, place in ipairs(PLACES) do Add(c, c[place[1]]) end
    end
    -- la hermandad sale como uno mas, en verde
    for _, guild in pairs(db.guilds) do
        Add({ name = "|cff99ff99<" .. guildBank.Label(guild) .. ">|r" }, guild.items)
    end
    table.sort(results, function(a, b) return a.name < b.name end)
    return results
end

local function FillSearch(cells, entry)
    local icon = C_Item.GetItemIconByID(entry.id) or 134400
    cells.item:SetText(format("|T%s:14:14|t %s", icon, QualityColored(entry.id, entry.name)))
    local owners = {}
    for _, c in ipairs(entry.order) do
        table.insert(owners, format("%s %d", ClassColored(c), entry.owners[c]))
    end
    cells.who:SetText(table.concat(owners, ", "))
    cells.total:SetText(entry.total)
end

-- ficha del personaje

local DOLL_LEFT = { "HeadSlot", "NeckSlot", "ShoulderSlot", "BackSlot", "ChestSlot", "ShirtSlot", "TabardSlot", "WristSlot" }
local DOLL_RIGHT = { "HandsSlot", "WaistSlot", "LegsSlot", "FeetSlot", "Finger0Slot", "Finger1Slot", "Trinket0Slot", "Trinket1Slot" }
local DOLL_BOTTOM = { "MainHandSlot", "SecondaryHandSlot", "RangedSlot" }
local DOLL_SLOT, DOLL_STEP = 26, 28

local BAG_ICONS = {
    [-1] = "Interface\\Icons\\INV_Misc_Key_03",
    [0]  = "Interface\\Buttons\\Button-Backpack-Up",
    bank = "Interface\\Icons\\INV_Box_02",
}
local BAG_NAMES = {
    [-1] = KEYRING or "Keyring",
    [0]  = BACKPACK_TOOLTIP or "Backpack",
    bank = _G.BANK or "Bank",
}

local FILTERS = {
    { "bags", "Bags" },
    { "bank", "Bank" },
    { "mail", "Mail" },
    { "worn", "Equipped" },
    { "ah",   "Auction" },
    { "all",  "All" },
}

local PLACE_ICONS = {
    bags = "Interface\\Buttons\\Button-Backpack-Up",
    bank = "Interface\\Icons\\INV_Box_02",
    mail = "Interface\\Icons\\INV_Letter_15",
    worn = "Interface\\Icons\\INV_Chest_Chain",
    ah   = "Interface\\Icons\\INV_Misc_Coin_01",
}

local function Matches(id, query)
    if query == "" then return true end
    local name = ItemName(id) or ""
    return name:lower():find(query, 1, true) ~= nil
end

-- una bolsa tal como esta, con sus huecos
local function ContainerGroup(c, bag, query, seen)
    local info = c.containers and c.containers[bag]
    if not info then return end
    local group = { key = "bag" .. bag, info = info, slots = {}, count = format("%d/%d", info.size - info.free, info.size) }
    local id = info.link and tonumber(info.link:match("item:(%d+)"))
    if id then
        group.title = info.link:match("%[(.-)%]") or ItemName(id)
        group.icon = C_Item.GetItemIconByID(id)
        group.quality = C_Item.GetItemQualityByID(id)
    else
        group.title = BAG_NAMES[bag] or BAG_NAMES.bank
        group.icon = BAG_ICONS[bag] or BAG_ICONS.bank
    end

    local function Add(itemID, count, link)
        seen[itemID] = true
        table.insert(group.slots, { id = itemID, total = count, link = link, dim = not Matches(itemID, query) })
    end
    if info.slots then
        for slot = 1, info.size do
            local item = info.slots[slot]
            if item then
                Add(item[1], item[2], item[3])
            else
                table.insert(group.slots, { empty = true })
            end
        end
    else
        -- guardado antes de 1.20: sin el orden de las casillas
        group.unsorted = true
        local ids = {}
        for itemID in pairs(info.items or {}) do table.insert(ids, itemID) end
        table.sort(ids, function(a, b) return (ItemName(a) or "") < (ItemName(b) or "") end)
        for _, itemID in ipairs(ids) do Add(itemID, info.items[itemID]) end
        for _ = 1, info.free or 0 do table.insert(group.slots, { empty = true }) end
    end
    return group
end

-- correo, equipado y subastas van juntos, por nombre
local function PlaceGroup(c, place, title, query, seen)
    local group = { key = place, title = title, icon = PLACE_ICONS[place], slots = {} }
    for id, count in pairs(c[place] or {}) do
        if Matches(id, query) then
            seen[id] = true
            table.insert(group.slots, { id = id, total = count, name = ItemName(id) or "" })
        end
    end
    if #group.slots == 0 then return end
    table.sort(group.slots, function(a, b) return a.name < b.name end)
    group.count = #group.slots
    return group
end

local function CharacterGroups(c, filter, query)
    local groups, seen = {}, {}
    query = strtrim(query or ""):lower()
    local function Containers(place, list, title)
        local any
        for _, bag in ipairs(list) do
            local group = ContainerGroup(c, bag, query, seen)
            if group then
                table.insert(groups, group)
                any = true
            end
        end
        -- sin bolsas guardadas, al menos lo que lleva
        if not any then
            local group = PlaceGroup(c, place, title, query, seen)
            if group then table.insert(groups, group) end
        end
    end
    if filter == "all" or filter == "bags" then Containers("bags", BAGS, L["Bags"]) end
    if filter == "all" or filter == "bank" then Containers("bank", BANK, L["Bank"]) end
    for _, place in ipairs({ { "mail", "Mail" }, { "worn", "Equipped" }, { "ah", "Auction" } }) do
        if filter == "all" or filter == place[1] then
            local group = PlaceGroup(c, place[1], L[place[2]], query, seen)
            if group then table.insert(groups, group) end
        end
    end
    -- con un solo sitio y sin bolsas, el separador sobra
    if #groups == 1 and not groups[1].info then groups[1].title = nil end
    local unique = 0
    for _ in pairs(seen) do unique = unique + 1 end
    groups.unique = unique
    return groups
end

-- casillas como las de la bolsa
local SLOT, GAP = 37, 5
local HEADER, GROUP_GAP = 26, 6

-- el arte del juego si el cliente lo trae
local function SetArt(texture, atlas, file)
    if atlas and C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(atlas) then
        texture:SetAtlas(atlas)
        return true
    end
    if file then
        texture:SetTexture(file)
        return true
    end
end

local function SetSlotItem(slot, item, count)
    slot.item = item
    slot.icon:SetTexture(C_Item.GetItemIconByID(item) or 134400)
    slot.icon:SetDesaturated(false)
    slot.icon:Show()
    slot.count:SetText(count and count > 1 and count or "")
    local quality = C_Item.GetItemQualityByID(item)
    local color = quality and quality >= 2 and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
    if color then
        slot.quality:SetVertexColor(color.r, color.g, color.b)
        slot.quality:Show()
    else
        slot.quality:Hide()
    end
end

-- hueco libre de la bolsa
local function SetSlotEmpty(slot)
    slot.item = nil
    slot.icon:Hide()
    slot.quality:Hide()
    slot.count:SetText("")
end

-- item puede ser un id o un enlace
local function MakeSlot(parent, size)
    local slot = CreateFrame("Button", nil, parent)
    slot:SetSize(size, size)
    slot.face = Box(slot, "box")

    -- tema Blizzard: fondo y marco de las casillas de las bolsas
    slot.art = slot:CreateTexture(nil, "BACKGROUND", nil, 1)
    slot.art:SetAllPoints()
    SetArt(slot.art, "bags-item-slot64", "Interface\\PaperDoll\\UI-Backpack-EmptySlot")
    slot.frame = slot:CreateTexture(nil, "OVERLAY", nil, -1)
    slot.frame:SetSize(size * 64 / 37, size * 64 / 37)
    slot.frame:SetPoint("CENTER", 0, -1 * size / 37)
    slot.frame:SetTexture("Interface\\Buttons\\UI-Quickslot2")

    slot.icon = slot:CreateTexture(nil, "ARTWORK")
    slot.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)

    slot.quality = slot:CreateTexture(nil, "OVERLAY")
    slot.quality:SetTexture("Interface\\Common\\WhiteIconFrame")
    slot.quality:SetAllPoints()

    slot.count = slot:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
    slot.count:SetPoint("BOTTOMRIGHT", -3, 3)

    slot.SetItem = SetSlotItem
    slot.SetEmpty = SetSlotEmpty
    slot.SetNative = function(self, on)
        self.art:SetShown(on)
        self.frame:SetShown(on)
        self.face:SetShown(not on)
        for _, line in ipairs(self.lines) do line:SetShown(not on) end
        local inset = on and 0 or 2
        self.icon:ClearAllPoints()
        self.icon:SetPoint("TOPLEFT", inset, -inset)
        self.icon:SetPoint("BOTTOMRIGHT", -inset, inset)
    end
    slot:SetNative(theme.native)
    table.insert(natives, slot)

    slot:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    slot:SetScript("OnEnter", function(self)
        if not self.item and not self.empty then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        if type(self.item) == "string" then
            GameTooltip:SetHyperlink(self.item)
        elseif self.item then
            GameTooltip:SetItemByID(self.item)
        else
            GameTooltip:SetText(self.empty, 0.6, 0.6, 0.6)
        end
        GameTooltip:Show()
    end)
    slot:SetScript("OnLeave", function() GameTooltip:Hide() end)
    slot:SetScript("OnClick", function(self)
        if not self.item or not IsModifiedClick() then return end
        local link = self.item
        if type(link) ~= "string" then link = select(2, C_Item.GetItemInfo(link)) end
        if link then HandleModifiedItemClick(link) end
    end)
    return slot
end

-- separador de cada bolsa: icono, nombre, huecos y la raya de debajo
local function MakeGroupHeader(parent)
    local header = CreateFrame("Button", nil, parent)
    header:SetHeight(HEADER)

    header.toggle = header:CreateTexture(nil, "ARTWORK")
    header.toggle:SetSize(14, 14)
    header.toggle:SetPoint("LEFT", 0, 1)

    header.icon = header:CreateTexture(nil, "ARTWORK")
    header.icon:SetSize(18, 18)
    header.icon:SetPoint("LEFT", header.toggle, "RIGHT", 4, 0)
    header.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    header.iconBorder = header:CreateTexture(nil, "OVERLAY")
    header.iconBorder:SetTexture("Interface\\Common\\WhiteIconFrame")
    header.iconBorder:SetPoint("TOPLEFT", header.icon, -1, 1)
    header.iconBorder:SetPoint("BOTTOMRIGHT", header.icon, 1, -1)

    header.title = forever.Display(header:CreateFontString(nil, "OVERLAY", "GameFontNormal"), 15)
    header.title:SetPoint("LEFT", header.icon, "RIGHT", 7, 0)
    header.title:SetJustifyH("LEFT")

    header.count = header:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    header.count:SetPoint("RIGHT", -GAP - 4, 1)

    header.line = header:CreateTexture(nil, "ARTWORK")
    header.line:SetPoint("BOTTOMLEFT", 0, 2)
    header.line:SetPoint("BOTTOMRIGHT", -GAP, 2)
    header.atlas = SetArt(header.line, "Options_HorizontalDivider")
    if header.atlas then
        header.line:SetHeight(2)
    else
        header.line:SetColorTexture(1, 1, 1, 1)
        header.line:SetHeight(1)
    end

    header.Set = function(self, group)
        self.group = group
        self.icon:SetTexture(group.icon or 134400)
        local color = group.quality and group.quality >= 2 and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[group.quality]
        if color then
            self.iconBorder:SetVertexColor(color.r, color.g, color.b)
            self.title:SetTextColor(color.r, color.g, color.b)
        else
            self.iconBorder:SetVertexColor(0.6, 0.6, 0.6)
            local c = theme.header
            self.title:SetTextColor(c[1], c[2], c[3])
        end
        self.title:SetText(group.title)
        self.count:SetText(group.count or "")
        local collapsed = db.options.collapsed[group.key]
        self.toggle:SetTexture(collapsed and "Interface\\Buttons\\UI-PlusButton-Up" or "Interface\\Buttons\\UI-MinusButton-Up")
        local d = theme.dim
        self.count:SetTextColor(d[1], d[2], d[3])
        -- la raya del juego en el tema Blizzard, la del tema en los demas
        if theme.native then
            if self.atlas then
                self.line:SetVertexColor(1, 1, 1, 1)
            else
                self.line:SetVertexColor(1, 0.82, 0, 0.45)
            end
        else
            local b = theme.border
            self.line:SetVertexColor(b[1], b[2], b[3], 0.8)
        end
    end

    header:SetHighlightTexture("Interface\\Buttons\\UI-Listbox-Highlight2", "ADD")
    header:GetHighlightTexture():SetAlpha(0.25)
    header:SetScript("OnEnter", function(self)
        local group = self.group
        if not group then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        if group.info and group.info.link then
            GameTooltip:SetHyperlink(group.info.link)
        else
            GameTooltip:SetText(group.title)
        end
        if group.info then
            GameTooltip:AddLine(format(L["%d of %d slots free"], group.info.free, group.info.size), 1, 1, 1)
        end
        if group.unsorted then
            GameTooltip:AddLine(L["Open it with this character to see it slot by slot."], 1, 0.82, 0, true)
        end
        GameTooltip:AddLine(L["Click to collapse or expand, Shift-click for all."], 0.6, 0.6, 0.6, true)
        GameTooltip:Show()
    end)
    -- contraer una, o todas con Mayus
    header:SetScript("OnClick", function(self)
        local group, collapsed = self.group, db.options.collapsed
        if not group then return end
        local fold = not collapsed[group.key] or nil
        if IsShiftKeyDown() then
            for _, other in ipairs(parent.groups or {}) do
                if other.key then collapsed[other.key] = fold end
            end
        else
            collapsed[group.key] = fold
        end
        parent:Refresh()
        if GameTooltip:IsOwned(self) then self:GetScript("OnEnter")(self) end
    end)
    header:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return header
end

-- grupos con su separador; la rueda baja de fila en fila
local function MakeGrid(parent, top, cols, height)
    local grid = CreateFrame("Frame", nil, parent)
    grid:SetPoint("TOPLEFT", 12, top)
    grid:SetSize(cols * (SLOT + GAP), height)
    grid.offset = 0
    grid.slots, grid.headers = {}, {}

    grid:EnableMouseWheel(true)
    grid:SetScript("OnMouseWheel", function(self, delta)
        self.offset = self.offset - delta
        self:Refresh()
    end)

    local function Rows(groups)
        local rows = {}
        for _, group in ipairs(groups) do
            local folded = group.title and db.options.collapsed[group.key]
            if group.title then table.insert(rows, { header = group, height = HEADER }) end
            for from = 1, folded and 0 or #group.slots, cols do
                table.insert(rows, { group = group, from = from, height = SLOT + GAP })
            end
            rows[#rows].height = rows[#rows].height + GROUP_GAP
        end
        return rows
    end

    function grid:Refresh()
        local groups = self.source()
        self.groups = groups
        local rows = Rows(groups)
        self.rows = rows

        -- hasta donde se puede bajar sin dejar hueco abajo
        local first, used = #rows + 1, 0
        for i = #rows, 1, -1 do
            if used + rows[i].height > height + GAP + GROUP_GAP then break end
            used = used + rows[i].height
            first = i
        end
        local lastOffset = math.max(0, first - 1)
        self.offset = math.max(0, math.min(self.offset, lastOffset))

        local y, nSlots, nHeaders = 0, 0, 0
        local top = rows[self.offset + 1]
        self.topGroup = top and (top.header or top.group)
        for i = self.offset + 1, #rows do
            local row = rows[i]
            if y + (row.header and HEADER or SLOT) > height then break end
            if row.header then
                nHeaders = nHeaders + 1
                local header = self.headers[nHeaders]
                if not header then
                    header = MakeGroupHeader(self)
                    self.headers[nHeaders] = header
                end
                header:ClearAllPoints()
                header:SetPoint("TOPLEFT", 0, -y)
                header:SetPoint("RIGHT", self, "RIGHT")
                header:Set(row.header)
                header:Show()
            else
                for k = 0, cols - 1 do
                    local entry = row.group.slots[row.from + k]
                    if not entry then break end
                    nSlots = nSlots + 1
                    local slot = self.slots[nSlots]
                    if not slot then
                        slot = MakeSlot(self, SLOT)
                        self.slots[nSlots] = slot
                    end
                    slot:ClearAllPoints()
                    slot:SetPoint("TOPLEFT", k * (SLOT + GAP), -y)
                    if entry.empty then
                        slot:SetEmpty()
                    else
                        slot:SetItem(entry.link or entry.id, entry.total)
                    end
                    slot:SetAlpha(entry.dim and 0.2 or 1)
                    slot:Show()
                end
            end
            y = y + row.height
        end
        for i = nSlots + 1, #self.slots do self.slots[i]:Hide() end
        for i = nHeaders + 1, #self.headers do self.headers[i]:Hide() end

        if self.after then self.after(groups, lastOffset > 0) end
    end

    -- deja ese grupo arriba del todo
    function grid:ScrollTo(key)
        for i, row in ipairs(self.rows or {}) do
            if row.header and row.header.key == key then
                self.offset = i - 1
                self:Refresh()
                return
            end
        end
    end
    return grid
end

-- reputacion

local function StandingLabel(reaction)
    return _G["FACTION_STANDING_LABEL" .. (reaction or 4)] or tostring(reaction)
end

local function StandingColor(reaction)
    local color = FACTION_BAR_COLORS and FACTION_BAR_COLORS[reaction or 4]
    if color then return format("|cff%02x%02x%02x", color.r * 255, color.g * 255, color.b * 255) end
    return "|cffffffff"
end

-- cabeceras en el orden del juego y sus facciones debajo
local function ReputationRows(c)
    local groups, order = {}, {}
    for id in pairs(c.reps or {}) do
        local faction = db.factions[id] or { name = tostring(id), order = 9999 }
        local key = faction.header or ""
        if not groups[key] then
            groups[key] = { name = key, first = faction.order, list = {} }
            table.insert(order, groups[key])
        end
        local group = groups[key]
        group.first = math.min(group.first, faction.order)
        table.insert(group.list, { id = id, name = faction.name, order = faction.order })
    end
    table.sort(order, function(a, b) return a.first < b.first end)
    local rows = {}
    for _, group in ipairs(order) do
        if group.name ~= "" then table.insert(rows, { header = group.name }) end
        table.sort(group.list, function(a, b) return a.order < b.order end)
        for _, faction in ipairs(group.list) do table.insert(rows, faction) end
    end
    return rows
end

local InfoRows

local SECTIONS = {
    { "items",      "Items",      "Interface\\Icons\\INV_Misc_Bag_08" },
    { "talents",    "Talents",    "Interface\\Icons\\Ability_Marksmanship" },
    { "legacy",     "Legacy",     "Interface\\Icons\\achievement_guildperk_everybodysfriend" },
    { "reps",       "Reputation", "Interface\\Icons\\INV_Shield_06" },
    { "skills",     "Skills",     "Interface\\Icons\\INV_Misc_Book_09" },
    { "pvp",        "PvE/PvP",    "Interface\\Icons\\Ability_DualWield" },
    { "currencies", "Currency",   "Interface\\Icons\\INV_Misc_Coin_01" },
    { "stats",      "Stats",      "Interface\\Icons\\Spell_Nature_Strength" },
    { "statistics", "Statistics", "Interface\\Icons\\INV_Scroll_03" },
}

function InfoRows(c, section)
    local rows = {}
    if section == "reps" then
        for _, entry in ipairs(ReputationRows(c)) do
            if entry.header then
                table.insert(rows, entry)
            else
                local rep = c.reps[entry.id]
                table.insert(rows, { entry.name, StandingColor(rep[1]) .. StandingLabel(rep[1]) .. "|r",
                    rep[3] > 0 and format("%d / %d", rep[2], rep[3]) or "" })
            end
        end
    elseif section == "skills" then
        for _, skill in ipairs(c.skills or {}) do
            if skill.header then
                table.insert(rows, skill)
            else
                local bonus = (skill[4] or 0) ~= 0 and format(" |cff40bf40%+d|r", skill[4]) or ""
                table.insert(rows, { skill[1], format("%d / %d", skill[2], skill[3]) .. bonus })
            end
        end
    elseif section == "currencies" then
        for _, currency in ipairs(c.currencies or {}) do
            if currency.header then
                table.insert(rows, currency)
            else
                local icon = currency[4] and format("|T%s:14:14|t ", currency[4]) or ""
                table.insert(rows, { icon .. currency[1], currency[2], currency[3] > 0 and format(L["max %d"], currency[3]) or "" })
            end
        end
    elseif section == "pvp" then
        if c.lockoutsSeen then
            table.insert(rows, { header = L["Saved instances"] })
            local any
            for _, lockout in ipairs(c.lockouts or {}) do
                local left = lockout[2] - time()
                if left > 0 then
                    any = true
                    local name = lockout[1] .. (lockout[3] and lockout[3] ~= "" and ("  |cff999999" .. lockout[3] .. "|r") or "")
                    table.insert(rows, { name, lockout[5] > 0 and format(L["%d/%d bosses"], lockout[4], lockout[5]) or "",
                        format(L["resets in %s"], Duration(left)) })
                end
            end
            if not any then table.insert(rows, { "|cff999999" .. L["No saved instances"] .. "|r" }) end
        end
        local pvp = c.pvp
        if not pvp then return rows end
        table.insert(rows, { header = L["Honourable kills"] })
        table.insert(rows, { L["Today"], pvp.session[1] or 0 })
        table.insert(rows, { L["Yesterday"], pvp.yesterday[1] or 0 })
        table.insert(rows, { L["Total"], pvp.lifetime[1] or 0 })
        if pvp.honor or pvp.honorLevel then
            table.insert(rows, { header = L["Honour"] })
            if pvp.honor then table.insert(rows, { L["Honour"], pvp.honor }) end
            if pvp.honorLevel then table.insert(rows, { L["Honour level"], pvp.honorLevel }) end
        end
    elseif section == "statistics" and c.statistics then
        local values, names, shown = c.statistics, {}, {}
        for _, category in ipairs(db.statCategories or {}) do names[category.id] = category end
        for _, category in ipairs(db.statCategories or {}) do
            local list = {}
            for _, id in ipairs(category.stats) do
                if values[id] then table.insert(list, { db.statNames[id] or ("#" .. id), values[id] }) end
            end
            if #list > 0 then
                -- la categoria madre aunque no tenga valores propios
                local parent = names[category.parent]
                if parent and not shown[parent.id] then
                    table.insert(rows, { header = parent.name })
                    shown[parent.id] = true
                end
                if not shown[category.id] then
                    table.insert(rows, { header = (parent and "   " or "") .. category.name })
                    shown[category.id] = true
                end
                for _, row in ipairs(list) do table.insert(rows, row) end
            end
        end
    elseif section == "stats" then
        rows = c.stats or rows
    elseif section == "ah" and c.auctionsSeen then
        local function Add(entry, status)
            local id, link, count = entry[1], entry[2], entry[3]
            local name = (link and link:match("%[(.-)%]")) or ItemName(id) or ("item:" .. id)
            local icon = C_Item.GetItemIconByID(id) or 134400
            local price = count > 1 and (Money(entry[4]) .. " " .. L["each"]) or Money(entry[4])
            table.insert(rows, { format("|T%s:14:14|t %s%s", icon, QualityColored(id, name), count > 1 and (" x" .. count) or ""),
                price, status, item = link or id })
        end
        table.insert(rows, { header = L["For sale"] .. "  |cff999999" .. format(L["(seen %s ago)"], Duration(time() - c.auctionsSeen)) .. "|r" })
        for _, auction in ipairs(c.auctions or {}) do
            local left = auction[5] - time()
            local status = auction[6] and ("|cff40bf40" .. L["sold"] .. "|r")
                or (left > 0 and Duration(left)) or ("|cff999999" .. L["ended"] .. "|r")
            Add(auction, status)
        end
        if #(c.bids or {}) > 0 then
            table.insert(rows, { header = L["Bids"] })
            for _, bid in ipairs(c.bids) do
                local left = bid[5] - time()
                Add(bid, left > 0 and Duration(left) or ("|cff999999" .. L["ended"] .. "|r"))
            end
        end
    end
    return rows
end

-- el reino solo hace falta con personajes en mas de uno
function ui.Realm(c)
    for _, other in pairs(db.chars) do
        if other.realm and other.realm ~= c.realm then return " - " .. (c.realm or "?") end
    end
    return ""
end

local function BuildCharacterPage(page)
    local name = forever.Display(page:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge"), 20)
    name:SetPoint("TOPLEFT", 16, -8)
    name:SetJustifyH("LEFT")
    name:SetWordWrap(false)

    local back = MakeButton(page, 100, L["Back"], function() window.ShowTab(window.lastTab or 1) end)
    back:SetPoint("TOPRIGHT", -12, -6)
    back:FitWidth(80)

    -- secciones como iconos junto al nombre, con borde dorado como los del minimapa
    local function SectionIcon(section)
        local btn = CreateFrame("Button", nil, page, "BackdropTemplate")
        btn:SetSize(26, 29)
        btn:SetBackdrop({ edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Gold-Border", edgeSize = 8 })
        btn.icon = btn:CreateTexture(nil, "ARTWORK")
        btn.icon:SetPoint("TOPLEFT", 3, -3)
        btn.icon:SetPoint("BOTTOMRIGHT", -3, 3)
        btn.icon:SetTexture(section[3])
        btn.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
        btn:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
        btn:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(L[section[2]])
            GameTooltip:Show()
        end)
        btn:SetScript("OnLeave", function() GameTooltip:Hide() end)
        btn:SetScript("OnClick", function()
            window.section = section[1]
            page.table.offset = 0
            page.info.offset = 0
            RefreshWindow()
        end)
        btn.key = section[1]
        return btn
    end

    page.sectionButtons = {}
    for i, section in ipairs(SECTIONS) do
        local btn = SectionIcon(section)
        if i == 1 then
            btn:SetPoint("LEFT", name, "RIGHT", 10, 2)
        else
            btn:SetPoint("LEFT", page.sectionButtons[i - 1], "RIGHT", 4, 0)
        end
        table.insert(page.sectionButtons, btn)
    end

    -- el mismo dibujo que los botones de la barra
    local function CopyMicroIcon(micro, icon)
        local source = micro and micro.GetNormalTexture and micro:GetNormalTexture()
        if not source then return end
        local atlas = source:GetAtlas()
        if atlas then
            icon:SetAtlas(atlas)
        elseif source:GetTexture() then
            icon:SetTexture(source:GetTexture())
            icon:SetTexCoord(source:GetTexCoord())
        end
    end
    CopyMicroIcon(TalentMicroButton or PlayerSpellsMicroButton, page.sectionButtons[2].icon)
    CopyMicroIcon(LegacyMicroButton, page.sectionButtons[3].icon)

    -- hueco para el nombre: lo que dejan los iconos antes de Volver
    local iconsWidth = #SECTIONS * 26 + (#SECTIONS - 1) * 4
    local nameRoom = ui.WIDTH - 16 - 10 - iconsWidth - 10 - back:GetWidth() - 12

    local info = Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"), "text")
    info:SetPoint("TOPLEFT", 16, -33)
    info:SetWidth(ui.WIDTH - 32)
    info:SetJustifyH("LEFT")
    info:SetWordWrap(false)

    -- oro, descanso, jugado y visto; el descanso explica su ritmo con el raton encima
    local stats = {}
    for i = 1, 4 do
        local piece = Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"), "text")
        if i == 1 then
            piece:SetPoint("TOPLEFT", 16, -48)
        else
            piece:SetPoint("LEFT", stats[i - 1], "RIGHT", 20, 0)
        end
        piece:SetWordWrap(false)
        stats[i] = piece
    end
    local restHover = CreateFrame("Frame", nil, page)
    restHover:SetPoint("TOPLEFT", stats[2], "TOPLEFT", 0, 3)
    restHover:SetPoint("BOTTOMRIGHT", stats[2], "BOTTOMRIGHT", 0, -3)
    restHover:EnableMouse(true)
    restHover:SetScript("OnEnter", function(self)
        if not Rested(window.detail) then return end
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
        rest.AddLines(window.detail)
        GameTooltip:Show()
    end)
    restHover:SetScript("OnLeave", function() GameTooltip:Hide() end)

    -- tan anchos como su texto, uno detras de otro, y la busqueda en lo que queda
    page.filterButtons = {}
    local x = 16
    for _, filter in ipairs(FILTERS) do
        local btn = MakeButton(page, 80, L[filter[2]], function()
            window.filter = filter[1]
            page.table.offset = 0
            page.auctions.offset = 0
            RefreshWindow()
        end)
        btn:FitWidth(80)
        btn:SetPoint("TOPLEFT", x, -64)
        x = x + btn:GetWidth() + 6
        btn.key = filter[1]
        table.insert(page.filterButtons, btn)
    end

    local search = CreateFrame("EditBox", nil, page, "InputBoxTemplate")
    search:SetSize(math.max(ui.WIDTH - 26 - (x + 12), 100), 20)
    search:SetPoint("TOPLEFT", x + 12, -65)
    search:SetAutoFocus(false)
    search:SetScript("OnEscapePressed", search.ClearFocus)
    search:SetScript("OnEnterPressed", search.ClearFocus)
    page.search = search

    local items = MakeGrid(page, -96, 17, 6 * (SLOT + GAP) + 36)

    local bagHint = Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormal"), "dim")
    bagHint:SetPoint("TOP", items, "TOP", 0, -60)
    bagHint:SetWidth(420)

    local function UpdateHint(c, filter)
        local hint
        if filter == "bank" and not (c.containers and c.containers[BANK[1]]) then
            hint = L["Open the bank with this character to see its bags."]
        elseif filter == "bags" and not next(c.bags or {}) and not (c.containers and c.containers[0]) then
            hint = L["Log in with this character once to see its bags."]
        end
        bagHint:SetText(hint or "")
        bagHint:SetShown(hint ~= nil)
    end

    local doll = CreateFrame("Frame", nil, page)
    doll:SetPoint("TOPLEFT", 0, -96)
    doll:SetPoint("BOTTOMRIGHT", 0, 30)
    doll.slots = {}
    local function AddDollSlot(slotName, x, y, side)
        local slot = MakeSlot(doll, DOLL_SLOT)
        slot:SetPoint("TOPLEFT", x, y)
        slot.id, slot.background = GetInventorySlotInfo(slotName)
        slot.label = _G[slotName:upper()] or slotName
        if side then
            slot.name = doll:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            slot.name:SetWidth(260)
            slot.name:SetWordWrap(false)
            slot.name:SetJustifyH(side)
            if side == "LEFT" then
                slot.name:SetPoint("LEFT", slot, "RIGHT", 8, 0)
            else
                slot.name:SetPoint("RIGHT", slot, "LEFT", -8, 0)
            end
        end
        table.insert(doll.slots, slot)
    end
    for i, slotName in ipairs(DOLL_LEFT) do
        AddDollSlot(slotName, 16, -(i - 1) * DOLL_STEP, "LEFT")
    end
    for i, slotName in ipairs(DOLL_RIGHT) do
        AddDollSlot(slotName, 740 - 16 - DOLL_SLOT, -(i - 1) * DOLL_STEP, "RIGHT")
    end
    for i, slotName in ipairs(DOLL_BOTTOM) do
        AddDollSlot(slotName, 370 - (#DOLL_BOTTOM * DOLL_STEP) / 2 + (i - 1) * DOLL_STEP, -#DOLL_LEFT * DOLL_STEP - 4)
    end

    local noGear = Skin(doll:CreateFontString(nil, "OVERLAY", "GameFontNormal"), "dim")
    noGear:SetPoint("CENTER", doll, "TOP", 0, -100)
    noGear:SetWidth(300)
    noGear:SetText(L["Log in with this character once to see its gear here."])

    -- lo que no encaja con la busqueda se apaga
    doll.Update = function(c, query)
        noGear:SetShown(not c.gear)
        query = strtrim(query or ""):lower()
        for _, slot in ipairs(doll.slots) do
            local link = c.gear and c.gear[slot.id]
            local alpha = 1
            if link then
                slot:SetItem(link)
                slot.empty = nil
                local id = tonumber(link:match("item:(%d+)"))
                local name = link:match("%[(.-)%]") or (id and ItemName(id)) or ""
                if slot.name then slot.name:SetText(id and QualityColored(id, name) or name) end
                if query ~= "" and not name:lower():find(query, 1, true) then alpha = 0.25 end
            else
                slot.item, slot.empty = nil, slot.label
                slot.icon:SetTexture(slot.background)
                slot.icon:SetDesaturated(true)
                slot.quality:Hide()
                slot.count:SetText("")
                if slot.name then slot.name:SetText("") end
                if query ~= "" then alpha = 0.25 end
            end
            slot:SetAlpha(alpha)
            if slot.name then slot.name:SetAlpha(alpha) end
        end
    end
    items.source = function() return CharacterGroups(window.detail, window.filter, search:GetText()) end
    search:SetScript("OnTextChanged", function()
        items.offset = 0
        RefreshWindow()
    end)

    local footer = Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"), "dim")
    footer:SetPoint("BOTTOMLEFT", 16, 14)
    items.after = function(groups, more)
        local c = window.detail
        local bank = c.bankSeen and format(L["%s ago"], Duration(time() - c.bankSeen)) or L["never"]
        local text = format(L["%d different items"], groups.unique) .. "    " .. L["Bank seen"] .. ": " .. bank
        if more then text = text .. "    " .. L["mouse wheel to see more"] end
        footer:SetText(text)
    end
    page.table = items

    local function InfoSection()
        if window.section == "items" then return "ah" end
        return window.section
    end
    local infoEmpty = Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormal"), "dim")
    infoEmpty:SetPoint("TOP", 0, -180)
    infoEmpty:SetWidth(520)
    local function InfoTable(top, rows)
        local t = MakeTable(page, {
            { key = "label", title = "", x = 4,   width = 330 },
            { key = "value", title = "", x = 340, width = 180 },
            { key = "extra", title = "", x = 526, width = 186, justify = "RIGHT" },
        }, top, rows)
        t.source = function() return InfoRows(window.detail, InfoSection()) end
        t.onEnter = function(entry)
            if type(entry.item) == "string" then
                GameTooltip:SetHyperlink(entry.item)
            elseif entry.item then
                GameTooltip:SetItemByID(entry.item)
            end
        end
        t.fill = function(cells, entry)
            if entry.header then
                local color = theme.header
                cells.label:SetText(format("|cff%02x%02x%02x%s|r", color[1] * 255, color[2] * 255, color[3] * 255, entry.header))
            else
                cells.label:SetText("  " .. entry[1])
                cells.value:SetText(entry[2] or "")
                cells.extra:SetText(entry[3] or "")
            end
        end
        t.after = function(list)
            infoEmpty:SetShown(#list == 0)
            if InfoSection() == "ah" then
                infoEmpty:SetText(L["Open the auction house with this character to read its auctions."])
            else
                infoEmpty:SetText(L["Log in with this character once to read this."])
            end
        end
        return t
    end
    local infoTable = InfoTable(-64, ROWS - 1)
    page.info = infoTable
    -- las subastas van debajo de los botones de Bolsas, Banco...
    local auctionTable = InfoTable(-96, ROWS - 3)
    page.auctions = auctionTable

    -- tres arboles de 4 columnas, como la ventana de talentos clasica
    -- source(c) da los arboles, los datos del pj y los nombres
    local TALENT_ICON, TALENT_X, TALENT_Y, TREE_WIDTH = 32, 50, 41, 236
    local function TreePanel(source)
        local talents = CreateFrame("Frame", nil, page)
        talents:SetPoint("TOPLEFT", 16, -64)
        talents:SetPoint("BOTTOMRIGHT", -16, 28)
        talents.trees = {}
        for t = 1, 3 do
            local tree = CreateFrame("Frame", nil, talents)
            tree:SetPoint("TOPLEFT", (t - 1) * TREE_WIDTH, 0)
            tree:SetPoint("BOTTOM")
            tree:SetWidth(TREE_WIDTH - 8)
            Border(tree, 1)
            tree.title = forever.Display(Skin(tree:CreateFontString(nil, "OVERLAY", "GameFontNormal"), "header"), 16)
            tree.title:SetPoint("TOP", 0, -6)
            tree.title:SetWidth(TREE_WIDTH - 20)
            tree.title:SetWordWrap(false)
            tree.slots, tree.lines = {}, {}
            talents.trees[t] = tree
        end

        local function TalentSlot(tree, i)
            local slot = tree.slots[i]
            if slot then return slot end
            slot = MakeSlot(tree, TALENT_ICON)
            slot.count:SetFontObject("NumberFontNormalSmall")
            slot.count:SetPoint("BOTTOMRIGHT", 2, -2)
            slot:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                -- con el rango del pj; sin puntos, lo que da el primero
                if self.entry and GameTooltip.SetTraitEntry then
                    GameTooltip:SetTraitEntry(self.entry, math.max(self.rank, 1))
                else
                    GameTooltip:SetSpellByID(self.spell)
                end
                GameTooltip:AddLine(format(L["Rank %d/%d"], self.rank, self.max), 1, 1, 1)
                GameTooltip:Show()
            end)
            slot:SetScript("OnClick", nil)
            tree.slots[i] = slot
            return slot
        end

        local function TalentLine(tree, i)
            local line = tree.lines[i]
            if line then return line end
            line = tree:CreateLine(nil, "ARTWORK")
            line:SetThickness(2)
            tree.lines[i] = line
            return line
        end

        local talentsEmpty = Skin(talents:CreateFontString(nil, "OVERLAY", "GameFontNormal"), "dim")
        talentsEmpty:SetPoint("TOP", 0, -86)
        talentsEmpty:SetWidth(520)
        talentsEmpty:SetText(L["Log in with this character once to read this."])
        local talentsFooter = Skin(talents:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"), "dim")
        talentsFooter:SetPoint("BOTTOMLEFT", page, "BOTTOMLEFT", 16, 14)

        talents.Update = function(c)
            local layout, data, names, free, total = source(c)
            talentsEmpty:SetShown(not layout)
            talentsFooter:SetShown(layout ~= nil)
            for t, tree in ipairs(talents.trees) do
                local list = layout and layout[t]
                tree:SetShown(list ~= nil)
                for _, slot in ipairs(tree.slots) do slot:Hide() end
                for _, line in ipairs(tree.lines) do line:Hide() end
                if list then
                    tree.title:SetText(format("%s (%d)", names[t] or (L["Tree"] .. " " .. t), data.spent[t] or 0))
                    local left = (TREE_WIDTH - 8 - 3 * TALENT_X - TALENT_ICON) / 2
                    local byID, lines = {}, 0
                    for i, talent in ipairs(list) do
                        local slot = TalentSlot(tree, i)
                        local rank = data.ranks[talent.id] or 0
                        slot:SetPoint("TOPLEFT", left + (talent.col - 1) * TALENT_X, -26 - (talent.tier - 1) * TALENT_Y)
                        slot.icon:SetTexture(talent.icon)
                        slot.icon:SetDesaturated(rank == 0)
                        slot.quality:Hide()
                        slot.spell, slot.entry, slot.rank, slot.max = talent.spell, talent.entry, rank, talent.max
                        local color = rank == 0 and "|cff999999" or (rank < talent.max and "|cff40ff40" or "|cffffd100")
                        slot.count:SetText(color .. rank .. "/" .. talent.max .. "|r")
                        slot:Show()
                        byID[talent.id] = { slot = slot, talent = talent, rank = rank }
                    end
                    -- del requisito al que lo necesita, dorada si esta completo
                    for _, entry in pairs(byID) do
                        local req = entry.talent.req and byID[entry.talent.req]
                        if req then
                            lines = lines + 1
                            local line = TalentLine(tree, lines)
                            if req.talent.tier == entry.talent.tier then
                                line:SetStartPoint(req.talent.col < entry.talent.col and "RIGHT" or "LEFT", req.slot)
                                line:SetEndPoint(req.talent.col < entry.talent.col and "LEFT" or "RIGHT", entry.slot)
                            else
                                line:SetStartPoint("BOTTOM", req.slot)
                                line:SetEndPoint("TOP", entry.slot)
                            end
                            if req.rank >= req.talent.max then
                                line:SetColorTexture(1, 0.82, 0, 1)
                            else
                                line:SetColorTexture(0.4, 0.4, 0.4, 1)
                            end
                            line:Show()
                        end
                    end
                end
            end
            if layout then
                local text = total and format(L["Unspent points: %d of %d"], free, total) or format(L["Unspent points: %d"], free or 0)
                if c ~= me and data.seen then text = text .. "    " .. format(L["(seen %s ago)"], Duration(time() - data.seen)) end
                talentsFooter:SetText(text)
            end
        end
        return talents
    end

    local talents = TreePanel(function(c)
        local data = c.talents
        local names = ns.trees[GetLocale()] or ns.trees.enUS
        local layout = data and db.talents[c.class]
        if layout and not RanksFit(layout, db.talentSigs[c.class], data) then layout = nil end
        return layout, data, names[c.class] or {}, data and data.free
    end)
    local legacy = TreePanel(function(c)
        local names = {}
        for t, entry in ipairs(LEGACY_TREES) do names[t] = _G[entry[2]] end
        local data, used = c.legacy, 0
        for _, points in ipairs(data and data.spent or {}) do used = used + points end
        local total = db.legacyPoints or used
        local layout = data and db.legacy
        if layout and not RanksFit(layout, db.legacySig, data) then layout = nil end
        return layout, data, names, math.max(total - used, 0), total
    end)
    page.talents = talents

    page.Update = function()
        local c = window.detail
        -- los iconos van detras del nombre: si no caben, el nombre acaba en ...
        name:SetText(ClassIcon(c) .. ClassColored(c, c.name .. ui.Realm(c)))
        name:SetWidth(math.min(math.ceil(ui.TextWidth(name)) + 1, nameRoom))
        local line = format(L["Level %d %s %s"], c.level or 0, c.race or "", c.className or "")
        local progress = LevelProgress(c)
        if progress then line = line .. format(" |cff8fb8ff(%d%%)|r", progress * 100) end
        if c.guild then line = line .. "  <" .. c.guild .. ">" end
        if c.zone then line = line .. "  -  " .. c.zone end
        info:SetText(line)
        local gold = Money(c.money)
        if (c.mailMoney or 0) > 0 then gold = gold .. "  " .. format(L["(+%s in mail)"], Money(c.mailMoney)) end
        local rested = RestedText(c)
        if Rested(c) then rested = rested .. "  |cff999999(" .. rest.RateText(c) .. ")|r" end
        stats[1]:SetText(L["Gold"] .. ": " .. gold)
        stats[2]:SetText(L["Rested"] .. ": " .. rested)
        stats[3]:SetText(L["Played"] .. ": " .. PlayedText(c))
        stats[4]:SetText(L["Last seen"] .. ": " .. SeenText(c))
        infoEmpty:Hide()
        for _, btn in ipairs(page.sectionButtons) do
            if btn.key == window.section then btn:LockHighlight() else btn:UnlockHighlight() end
        end
        local itemsShown = window.section == "items"
        local auctions = itemsShown and window.filter == "ah"
        local talentsShown = window.section == "talents"
        local legacyShown = window.section == "legacy"
        talents:SetShown(talentsShown)
        legacy:SetShown(legacyShown)
        if talentsShown or legacyShown then
            for _, btn in ipairs(page.filterButtons) do btn:Hide() end
            search:Hide()
            footer:Hide()
            infoTable:Hide()
            auctionTable:Hide()
            items:Hide()
            doll:Hide()
            bagHint:Hide()
            if talentsShown then talents.Update(c) else legacy.Update(c) end
            return
        end
        for _, btn in ipairs(page.filterButtons) do btn:SetShown(itemsShown) end
        search:SetShown(itemsShown and not auctions)
        footer:SetShown(itemsShown and not auctions)
        infoTable:SetShown(not itemsShown)
        auctionTable:SetShown(auctions)
        if not itemsShown or auctions then
            for _, btn in ipairs(page.filterButtons) do
                SetSelected(btn, btn.key == window.filter)
            end
            items:Hide()
            doll:Hide()
            bagHint:Hide()
            if auctions then auctionTable:Refresh() else infoTable:Refresh() end
            return
        end

        local worn = window.filter == "worn"
        items:SetShown(not worn)
        doll:SetShown(worn)
        UpdateHint(c, window.filter)
        if worn then bagHint:Hide() end
        if worn then
            if c == me then ScanWorn() end
            doll.Update(c, search:GetText())
        end
        for _, btn in ipairs(page.filterButtons) do
            SetSelected(btn, btn.key == window.filter)
        end
    end
end

-- recetas de una profesion

local function RecipeList(c, skillLine, query)
    local list = {}
    query = strtrim(query or ""):lower()
    for id, difficulty in pairs(c.recipes and c.recipes[skillLine] or {}) do
        local recipe = db.recipes[id] or {}
        local name = recipe.name or C_Spell.GetSpellName(id) or ("spell:" .. id)
        local match = query == "" or name:lower():find(query, 1, true)
        -- tambien por material; el que coincide se marca en la columna
        local matched = {}
        if query ~= "" then
            for _, reagent in ipairs(recipe.reagents or {}) do
                local reagentName = ItemName(reagent[1])
                if reagentName and reagentName:lower():find(query, 1, true) then
                    matched[reagent[1]] = true
                    match = true
                end
            end
        end
        if match then
            table.insert(list, { id = id, name = name, icon = recipe.icon, item = recipe.item, reagents = recipe.reagents,
                matched = matched, difficulty = difficulty, ready = c.cooldowns and c.cooldowns[id] })
        end
    end
    table.sort(list, function(a, b)
        if a.difficulty ~= b.difficulty then return a.difficulty < b.difficulty end
        return a.name < b.name
    end)
    return list
end

local function BuildRecipesPage(page)
    local back = MakeButton(page, 100, L["Back"], function() window.ShowTab(window.lastTab or 2) end)
    back:SetPoint("TOPRIGHT", -12, -6)
    back:FitWidth(80)

    local name = forever.Display(page:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge"), 20)
    name:SetPoint("TOPLEFT", 16, -8)
    name:SetWidth(ui.WIDTH - 16 - 12 - back:GetWidth() - 12)
    name:SetJustifyH("LEFT")
    name:SetWordWrap(false)

    local search = CreateFrame("EditBox", nil, page, "InputBoxTemplate")
    search:SetSize(240, 20)
    search:SetPoint("TOPLEFT", 22, -66)
    search:SetAutoFocus(false)
    search:SetScript("OnEscapePressed", search.ClearFocus)
    search:SetScript("OnEnterPressed", search.ClearFocus)
    page.search = search

    -- un boton por profesion del personaje
    page.profButtons = {}
    for slot = 1, 5 do
        local btn = MakeButton(page, 136, "", function(self)
            window.recipesSkill = self.skillLine
            page.table.offset = 0
            RefreshWindow()
        end)
        btn:SetPoint("TOPLEFT", 16 + (slot - 1) * 142, -36)
        page.profButtons[slot] = btn
    end
    -- hasta el borde; si no cabe en una linea, en dos
    local hint = Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"), "dim")
    hint:SetPoint("LEFT", search, "RIGHT", 12, 0)
    hint:SetWidth(ui.WIDTH - 12 - (22 + 240 + 12))
    hint:SetJustifyH("LEFT")
    if hint.SetMaxLines then hint:SetMaxLines(2) end
    hint:SetText(L["Search by recipe or material.  Colour: skill-up chance when last opened"])

    local recipes = MakeTable(page, {
        { key = "name",     title = "Recipe",    x = 4,   width = 300 },
        { key = "reagents", title = "Materials", x = 310, width = 300 },
        { key = "cooldown", title = "Cooldown",  x = 616, width = 96, justify = "RIGHT" },
    }, -94, ROWS - 4)
    recipes.source = function() return RecipeList(window.recipesOf, window.recipesSkill, search:GetText()) end
    recipes.fill = function(cells, entry)
        local icon = entry.icon or (entry.item and C_Item.GetItemIconByID(entry.item)) or 134400
        cells.name:SetText(format("|T%s:14:14|t %s%s|r", icon, DIFFICULTY_COLORS[entry.difficulty] or "|cffffffff", entry.name))
        local mats = {}
        for _, reagent in ipairs(entry.reagents or {}) do
            local count = entry.matched[reagent[1]] and format("|cff40ff40[%d]|r", reagent[2]) or reagent[2]
            table.insert(mats, format("|T%s:14:14|t%s", C_Item.GetItemIconByID(reagent[1]) or 134400, count))
        end
        cells.reagents:SetText(entry.reagents and table.concat(mats, "  ") or "|cff808080?|r")
        if entry.ready then
            local left = entry.ready - GetServerTime()
            cells.cooldown:SetText(left > 0 and format(L["ready in %s"], Duration(left)) or ("|cff40bf40" .. L["ready"] .. "|r"))
        end
    end
    -- verde si este personaje tiene bastante entre bolsas y banco
    recipes.onEnter = function(entry)
        if entry.item then
            GameTooltip:SetItemByID(entry.item)
        else
            GameTooltip:SetSpellByID(entry.id)
        end
        local c = window.recipesOf
        GameTooltip:AddLine(" ")
        if not entry.reagents then
            GameTooltip:AddLine(L["Open the profession again to read the materials."], 0.6, 0.6, 0.6, true)
        else
            GameTooltip:AddLine(L["Materials"], theme.header[1], theme.header[2], theme.header[3])
            for _, reagent in ipairs(entry.reagents) do
                local id, need = reagent[1], reagent[2]
                local have = ((c.bags and c.bags[id]) or 0) + ((c.bank and c.bank[id]) or 0)
                local color = have >= need and "|cff40bf40" or "|cffff5050"
                GameTooltip:AddDoubleLine(format("|T%s:14:14|t %s x%d", C_Item.GetItemIconByID(id) or 134400, ItemName(id) or ("item:" .. id), need),
                    format(L["%shas %d|r"], color, have), 1, 1, 1, 1, 1, 1)
            end
        end
        GameTooltip:AddLine(L["Shift-click: link it in chat"], 0.6, 0.6, 0.6)
    end
    -- como en la ventana de la profesion: el objeto que sale, o la receta si no hace ninguno (encantamientos)
    recipes.onClick = function(entry)
        if not IsModifiedClick() then return end
        local link = entry.item and select(2, C_Item.GetItemInfo(entry.item))
        if link then
            HandleModifiedItemClick(link)
            return
        end
        -- de otro personaje puede que el juego no la sepa enlazar
        local ok, recipeLink = pcall(C_TradeSkillUI.GetRecipeLink, entry.id)
        link = (ok and recipeLink) or C_Spell.GetSpellLink(entry.id)
        if link and IsModifiedClick("CHATLINK") then ChatEdit_InsertLink(link) end
    end
    search:SetScript("OnTextChanged", function()
        recipes.offset = 0
        recipes:Refresh()
    end)

    local footer = Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"), "dim")
    footer:SetPoint("BOTTOMLEFT", 16, 14)
    recipes.after = function(list)
        local c, skillLine = window.recipesOf, window.recipesSkill
        local seen = c.recipesSeen and c.recipesSeen[skillLine]
        if not skillLine then
            footer:SetText(L["No professions"])
        elseif type(skillLine) == "string" then
            footer:SetText(L["Log in with this character once to update its professions."])
        elseif not (c.recipes and c.recipes[skillLine]) then
            footer:SetText(L["Open this profession with the character to read its recipes."])
        else
            footer:SetText(format(L["%d recipes"], #list) .. "    " .. format(L["read %s ago"], Duration(time() - (seen or time()))))
        end
    end
    page.table = recipes

    page.Update = function()
        local c = window.recipesOf
        name:SetText(ClassIcon(c) .. ClassColored(c))
        local profs = c.profs or {}
        -- cada boton tan ancho como su texto; si entre todos no caben, encogen a la par
        local shown, total = {}, 0
        for slot, btn in ipairs(page.profButtons) do
            local prof = profs[slot]
            if prof then
                btn.skillLine = SkillLineOf(prof) or ("?" .. prof.name)
                local color = prof.rank >= prof.max and "|cffff9933" or ""
                btn:SetLabel(format("|T%s:14:14|t %s %s%d/%d|r", prof.icon or 134400, prof.name, color, prof.rank, prof.max))
                total = total + btn:FitWidth()
                SetSelected(btn, btn.skillLine == window.recipesSkill)
                btn:Show()
                table.insert(shown, btn)
            else
                btn:Hide()
            end
        end
        local room = ui.WIDTH - 16 - 12 - (#shown - 1) * 6
        local shrink = total > room and room / total or 1
        local x = 16
        for _, btn in ipairs(shown) do
            btn:SetWidth(math.floor(btn:GetWidth() * shrink))
            btn:ClearAllPoints()
            btn:SetPoint("TOPLEFT", x, -36)
            x = x + btn:GetWidth() + 6
        end
    end
end

-- pestana de opciones

local HELP = {
    "|cffffd100/alts|r - opens or closes this window",
    "|cffffd100/alts tooltip|r - owners in item tooltips",
    "|cffffd100/alts button|r - shows or hides the minimap button",
    "|cffffd100/alts theme <name>|r - changes the colours",
    "|cffffd100/alts scale <0.6-1.6>|r - window size",
}

local UpdateMinimapButton

local function SetScale(value)
    value = math.floor(value * 10 + 0.5) / 10
    db.options.scale = math.max(MIN_SCALE, math.min(MAX_SCALE, value))
    if window then window:SetScale(db.options.scale) end
end

local function BuildOptionsTab(page)
    local header = forever.Display(Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormal"), "header"), 17)
    header:SetPoint("TOPLEFT", 16, -8)
    header:SetText(L["Options"])

    local function Check(label, key, x, y, onChange)
        MakeCheck(page, L[label], key, onChange):SetPoint("TOPLEFT", x, y)
    end
    Check("Minimap button", "button", 16, -32, function() UpdateMinimapButton() end)
    Check("Warn at login about mail that is about to expire", "mailWarning", 16, -56)
    Check("Warn when a profession cooldown is over", "cooldownWarning", 16, -80, CheckCooldowns)
    Check("Warn at login about sold or ended auctions", "auctionWarning", 16, -104)
    Check("Show hidden characters", "showHidden", 16, -128, function() RefreshWindow() end)

    -- tooltip a la derecha
    local tipHeader = forever.Display(Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormal"), "header"), 17)
    tipHeader:SetPoint("TOPLEFT", 400, -8)
    tipHeader:SetText(L["Item tooltips"])
    Check("Show who has each item in tooltips", "tooltip", 400, -32)
    Check("Leave out the current character", "tooltipSkipMe", 400, -56)
    Check("Only the total", "tooltipTotalOnly", 400, -80)
    Check("Where it is only with Shift held", "tooltipShift", 400, -104)
    Check("Show which alts know each recipe", "recipeTooltip", 400, -128)

    local sizeLabel = Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"), "text")
    sizeLabel:SetPoint("TOPLEFT", 16, -164)
    sizeLabel:SetText(L["Window size"])
    local minus = MakeButton(page, 22, "-", function()
        SetScale(db.options.scale - 0.1)
        RefreshWindow()
    end)
    minus:SetPoint("TOPLEFT", 200, -160)
    local sizeValue = Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"), "text")
    sizeValue:SetPoint("LEFT", minus, "RIGHT", 6, 0)
    sizeValue:SetWidth(32)
    page.sizeValue = sizeValue
    local plus = MakeButton(page, 22, "+", function()
        SetScale(db.options.scale + 0.1)
        RefreshWindow()
    end)
    plus:SetPoint("LEFT", sizeValue, "RIGHT", 6, 0)
    local reset = MakeButton(page, 100, L["Reset"], function()
        SetScale(1)
        db.options.point = nil
        window:ClearAllPoints()
        window:SetPoint("CENTER")
        RefreshWindow()
    end)
    reset:SetPoint("LEFT", plus, "RIGHT", 12, 0)
    reset:FitWidth(100)

    local alphaLabel = Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"), "text")
    alphaLabel:SetPoint("TOPLEFT", 16, -192)
    alphaLabel:SetText(L["Window opacity"])
    local function SetAlpha(value)
        db.options.bgAlpha = math.max(0.3, math.min(1, math.floor(value * 10 + 0.5) / 10))
        ApplyTheme(db.options.theme)
    end
    local alphaMinus = MakeButton(page, 22, "-", function() SetAlpha(db.options.bgAlpha - 0.1) end)
    alphaMinus:SetPoint("TOPLEFT", 200, -188)
    local alphaValue = Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"), "text")
    alphaValue:SetPoint("LEFT", alphaMinus, "RIGHT", 6, 0)
    alphaValue:SetWidth(32)
    page.alphaValue = alphaValue
    local alphaPlus = MakeButton(page, 22, "+", function() SetAlpha(db.options.bgAlpha + 0.1) end)
    alphaPlus:SetPoint("LEFT", alphaValue, "RIGHT", 6, 0)

    local themeHeader = forever.Display(Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormal"), "header"), 17)
    themeHeader:SetPoint("TOPLEFT", 16, -228)
    themeHeader:SetText(L["Theme"])

    page.themeButtons = {}
    for i, entry in ipairs(ns.themes) do
        local btn = MakeButton(page, 76, L[entry.name], function() ApplyTheme(entry.key) end)
        btn:SetPoint("TOPLEFT", 16 + (i - 1) * 79, -252)
        btn.key = entry.key
        table.insert(page.themeButtons, btn)
    end

    local commandsHeader = forever.Display(Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormal"), "header"), 17)
    commandsHeader:SetPoint("TOPLEFT", 16, -288)
    commandsHeader:SetText(L["Commands"])

    local lines = {}
    for _, line in ipairs(HELP) do table.insert(lines, L[line]) end
    local commands = Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"), "text")
    commands:SetPoint("TOPLEFT", 16, -310)
    commands:SetJustifyH("LEFT")
    commands:SetSpacing(4)
    commands:SetText(table.concat(lines, "\n"))
end

-- marco y pestanas

local TABS = { "Characters", "Professions", "Cooldowns", "Guild", "Search", "Options" }

-- ficha y recetas no tienen pestana
local function ShowTab(index)
    if window.tabs[index] then window.lastTab = index end
    local changed = window.tab ~= index
    window.tab = index
    for i, page in ipairs(window.pages) do
        page:SetShown(i == index)
        if i == index and changed and theme.forever then forever.FadeIn(page, 0.12) end
        if window.tabs[i] then
            SetSelected(window.tabs[i], i == window.lastTab)
        end
    end
    RefreshWindow()
end

local COOLDOWNS_PAGE, GUILD_PAGE, SEARCH_PAGE, OPTIONS_PAGE, CHARACTER_PAGE, RECIPES_PAGE = 3, 4, 5, 6, 7, 8

local function OpenCharacter(c)
    local page = window.pages[CHARACTER_PAGE]
    window.detail = c
    window.filter = "bags"
    window.section = "items"
    page.search:SetText("")
    page.table.offset = 0
    page.auctions.offset = 0
    ShowTab(CHARACTER_PAGE)
end

local function OpenRecipes(c, skillLine)
    local page = window.pages[RECIPES_PAGE]
    window.recipesOf, window.recipesSkill = c, skillLine
    page.search:SetText("")
    page.table.offset = 0
    ShowTab(RECIPES_PAGE)
end

function RefreshWindow()
    if not window or not window:IsShown() then return end
    local page = window.pages[window.tab]
    if page.Update then page.Update() end
    if page.table then page.table:Refresh() end
    if page.sizeValue then
        page.sizeValue:SetFormattedText("%.1f", db.options.scale)
        page.alphaValue:SetFormattedText("%d%%", db.options.bgAlpha * 100)
    end
    if page.themeButtons then
        for _, btn in ipairs(page.themeButtons) do
            SetSelected(btn, btn.key == theme.key)
        end
    end
end

-- banco de hermandad en la ventana

-- las hermandades guardadas, la del personaje primero
function guildBank.List()
    local list = {}
    for key, guild in pairs(db.guilds) do
        if guild.seen then
            guild.key = key
            table.insert(list, guild)
        end
    end
    local mine = me.guild and (me.guild .. "-" .. (me.realm or ""))
    table.sort(list, function(a, b)
        if (a.key == mine) ~= (b.key == mine) then return a.key == mine end
        return a.key < b.key
    end)
    return list
end

-- en Forever el "reino" es el conjunto de reglas (Normal, JcJ...): solo
-- se pone cuando otra hermandad guardada se llama igual
function guildBank.Label(guild)
    for _, other in pairs(db.guilds) do
        if other ~= guild and other.seen and other.name == guild.name then
            return format("%s (%s)", guild.name, guild.realm or "?")
        end
    end
    return guild.name
end

-- casillas en el orden del juego: siete columnas dobles de siete filas
function guildBank.Groups(guild, query)
    local groups, seen = {}, {}
    query = strtrim(query or ""):lower()
    local tabs = {}
    for tab in pairs(guild and guild.tabs or {}) do table.insert(tabs, tab) end
    table.sort(tabs)
    for _, tab in ipairs(tabs) do
        local data = guild.tabs[tab]
        local title = (data.name and data.name ~= "") and data.name or format(GUILDBANK_TAB_NUMBER or "Tab %d", tab)
        local group = { key = "gtab" .. tab, title = title, icon = data.icon, slots = {} }
        local used = 0
        for row = 0, 6 do
            for col = 0, 13 do
                local item = data.slots[math.floor(col / 2) * 14 + (col % 2) * 7 + row + 1]
                if item then
                    used = used + 1
                    seen[item[1]] = true
                    table.insert(group.slots, { id = item[1], total = item[2], link = item[3], dim = not Matches(item[1], query) })
                else
                    table.insert(group.slots, { empty = true })
                end
            end
        end
        group.count = format("%d/%d", used, guildBank.slots)
        group.info = { free = guildBank.slots - used, size = guildBank.slots }
        table.insert(groups, group)
    end
    local unique = 0
    for _ in pairs(seen) do unique = unique + 1 end
    groups.unique = unique
    return groups
end

function guildBank.BuildPage(page)
    -- el nombre llega hasta los botones de hermandad, y la linea de debajo hasta la busqueda
    local title = forever.Display(page:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge"), 20)
    title:SetPoint("TOPLEFT", 16, -8)
    title:SetJustifyH("LEFT")
    title:SetWordWrap(false)
    local info = Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"), "text")
    info:SetPoint("TOPLEFT", 16, -33)
    info:SetWidth(ui.WIDTH - 60 - 170 - 16 - 16)
    info:SetJustifyH("LEFT")
    info:SetWordWrap(false)

    local search = CreateFrame("EditBox", nil, page, "InputBoxTemplate")
    search:SetSize(170, 20)
    search:SetPoint("TOPRIGHT", -60, -31)
    search:SetAutoFocus(false)
    search:SetScript("OnEscapePressed", search.ClearFocus)
    search:SetScript("OnEnterPressed", search.ClearFocus)

    local grid = MakeGrid(page, -58, 14, 322)
    search:SetScript("OnTextChanged", function()
        grid.offset = 0
        grid:Refresh()
    end)

    local empty = Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormal"), "dim")
    empty:SetPoint("TOP", 0, -120)
    empty:SetWidth(440)
    empty:SetText(L["Open the guild bank with a character to see it here."])

    local footer = Skin(page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"), "dim")
    footer:SetPoint("BOTTOMLEFT", 16, 14)

    StaticPopupDialogs.ALTERSFOREVER_FORGET_GUILD = {
        text = L["Forget the saved guild bank of %s?"],
        button1 = L["Forget"],
        button2 = CANCEL,
        OnAccept = function(_, key)
            db.guilds[key] = nil
            RefreshWindow()
        end,
        timeout = 0,
        whileDead = true,
        hideOnEscape = true,
    }

    local menu
    local function Choose(key, mouse)
        if menu then menu:Hide() end
        local guild = db.guilds[key]
        if not guild then return end
        if mouse == "RightButton" then
            StaticPopup_Show("ALTERSFOREVER_FORGET_GUILD", guildBank.Label(guild), nil, key)
            return
        end
        window.guildKey = key
        grid.offset = 0
        RefreshWindow()
    end

    local function GuildTooltip(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText(self.tip or "")
        if self.list then
            GameTooltip:AddLine(L["Click: choose another guild"], 0.6, 0.6, 0.6)
        end
        GameTooltip:AddLine(L["Right click: forget this guild bank"], 0.6, 0.6, 0.6)
        GameTooltip:Show()
    end

    -- hasta tres, un boton por hermandad; con mas, una lista
    local guildButtons = {}
    local function GuildButton(i)
        if not guildButtons[i] then
            local btn = MakeButton(page, 110, "", function(self, mouse)
                if self.list and mouse ~= "RightButton" then
                    if menu:IsShown() then menu:Hide() else menu.Open(self) end
                    return
                end
                Choose(self.key, mouse)
            end)
            for _, frame in ipairs({ btn, btn.native }) do
                frame:RegisterForClicks("LeftButtonUp", "RightButtonUp")
                frame:HookScript("OnEnter", function() GuildTooltip(btn) end)
                frame:HookScript("OnLeave", function() GameTooltip:Hide() end)
            end
            if i == 1 then
                btn:SetPoint("TOPRIGHT", -12, -6)
            else
                btn:SetPoint("RIGHT", guildButtons[i - 1], "LEFT", -6, 0)
            end
            guildButtons[i] = btn
        end
        return guildButtons[i]
    end

    menu = CreateFrame("Frame", nil, page, "BackdropTemplate")
    menu:SetFrameStrata("FULLSCREEN_DIALOG")
    menu:SetBackdrop({
        bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 16,
        insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    menu:SetBackdropColor(0, 0, 0, 0.92)
    menu:EnableMouse(true)
    menu:Hide()
    page:HookScript("OnHide", function() menu:Hide() end)
    menu.rows = {}
    menu.Open = function(anchor)
        local list = guildBank.List()
        local width = 160
        for i, guild in ipairs(list) do
            local row = menu.rows[i]
            if not row then
                row = CreateFrame("Button", nil, menu)
                row:SetHeight(20)
                row:SetPoint("TOPLEFT", 8, -8 - (i - 1) * 20)
                row:SetPoint("RIGHT", -8, 0)
                row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
                row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
                row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                row.text:SetPoint("LEFT", 4, 0)
                row:SetScript("OnClick", function(self, mouse) Choose(self.key, mouse) end)
                row:SetScript("OnEnter", function(self)
                    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                    GameTooltip:SetText(self.tip)
                    GameTooltip:AddLine(L["Right click: forget this guild bank"], 0.6, 0.6, 0.6)
                    GameTooltip:Show()
                end)
                row:SetScript("OnLeave", function() GameTooltip:Hide() end)
                menu.rows[i] = row
            end
            row.key = guild.key
            row.tip = guildBank.Label(guild)
            local mark = guild.key == window.guildKey and "|cffffd100> |r" or "   "
            row.text:SetText(mark .. "|cff99ff99<" .. row.tip .. ">|r")
            width = math.max(width, row.text:GetStringWidth() + 24)
            row:Show()
        end
        for i = #list + 1, #menu.rows do menu.rows[i]:Hide() end
        menu:SetSize(width, #list * 20 + 16)
        menu:ClearAllPoints()
        menu:SetPoint("TOPRIGHT", anchor, "BOTTOMRIGHT", 0, -2)
        menu:Show()
    end

    -- pestanas a la derecha, como en el banco del juego
    local tabIcons = {}
    local function TabIcon(i)
        if tabIcons[i] then return tabIcons[i] end
        local btn = CreateFrame("Button", nil, page, "BackdropTemplate")
        btn:SetSize(30, 30)
        btn:SetPoint("TOPRIGHT", -16, -58 - (i - 1) * 36)
        btn:SetBackdrop({ edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Gold-Border", edgeSize = 8 })
        btn.icon = btn:CreateTexture(nil, "ARTWORK")
        btn.icon:SetPoint("TOPLEFT", 3, -3)
        btn.icon:SetPoint("BOTTOMRIGHT", -3, 3)
        btn.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
        btn:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
        btn:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(self.group.title)
            GameTooltip:AddLine(format(L["%d of %d slots free"], self.group.info.free, self.group.info.size), 1, 1, 1)
            GameTooltip:Show()
        end)
        btn:SetScript("OnLeave", function() GameTooltip:Hide() end)
        btn:SetScript("OnClick", function(self)
            db.options.collapsed[self.group.key] = nil
            grid:ScrollTo(self.group.key)
        end)
        tabIcons[i] = btn
        return btn
    end

    page.Update = function()
        local list = guildBank.List()
        local guild = list[1]
        for _, entry in ipairs(list) do
            if entry.key == window.guildKey then guild = entry end
        end
        window.guildKey = guild and guild.key
        page.guild = guild

        for _, btn in ipairs(guildButtons) do btn:Hide() end
        if #list > 3 then
            local btn = GuildButton(1)
            btn.key, btn.list = guild.key, true
            btn.tip = guildBank.Label(guild)
            btn:SetLabel(format(L["Guilds (%d)"], #list))
            SetSelected(btn, false)
            btn:Show()
        else
            for i, entry in ipairs(list) do
                local btn = GuildButton(i)
                btn.key, btn.list = entry.key, nil
                btn.tip = guildBank.Label(entry)
                btn:SetLabel(entry.name)
                SetSelected(btn, entry == guild)
                btn:Show()
            end
        end

        local buttons = #list > 3 and 1 or #list
        title:SetWidth(ui.WIDTH - 16 - 12 - (12 + buttons * 110 + math.max(buttons - 1, 0) * 6))
        if guild then
            title:SetText("|cff99ff99<" .. guildBank.Label(guild) .. ">|r")
            info:SetText(L["Gold"] .. ": " .. Money(guild.money) .. "     "
                .. format(L["Seen %s by %s"], format(L["%s ago"], Duration(time() - guild.seen)), guild.by or "?"))
        else
            title:SetText("")
            info:SetText("")
        end
        empty:SetShown(not guild)
        search:SetShown(guild ~= nil)
        footer:SetShown(guild ~= nil)
    end

    grid.source = function() return guildBank.Groups(page.guild, search:GetText()) end
    grid.after = function(groups, more)
        for i, group in ipairs(groups) do
            local btn = TabIcon(i)
            btn.group = group
            btn.icon:SetTexture(group.icon or 134400)
            if grid.topGroup == group then btn:LockHighlight() else btn:UnlockHighlight() end
            btn:Show()
        end
        for i = #groups + 1, #tabIcons do tabIcons[i]:Hide() end
        local text = format(L["%d different items"], groups.unique)
        if more then text = text .. "    " .. L["mouse wheel to see more"] end
        footer:SetText(text)
    end
    page.table = grid
end

local function BuildWindow()
    window = CreateFrame("Frame", "AltersForeverWindow", UIParent)
    window:SetSize(ui.WIDTH, 106 + 18 + ROWS * ROW_HEIGHT + 30)
    window:SetScale(db.options.scale)
    local point = db.options.point
    if point then
        window:SetPoint(point[1], UIParent, point[2], point[3], point[4])
    else
        window:SetPoint("CENTER")
    end
    window:SetFrameStrata("DIALOG")
    window:SetClampedToScreen(true)
    window:SetMovable(true)
    window:EnableMouse(true)
    window:RegisterForDrag("LeftButton")
    window:SetScript("OnDragStart", window.StartMoving)
    window:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local anchor, _, relative, x, y = self:GetPoint()
        db.options.point = { anchor, relative, x, y }
    end)
    window:SetScript("OnShow", RefreshWindow)
    window:Hide()
    table.insert(UISpecialFrames, "AltersForeverWindow")   -- se cierra con Esc

    Border(window, 2)
    local face = Skin(window:CreateTexture(nil, "BORDER"), "background")
    face:SetPoint("TOPLEFT", 2, -2)
    face:SetPoint("BOTTOMRIGHT", -2, 2)

    -- tema Forever: degradado, bordes oscuros, raya de bronce por dentro y brillo en el titulo
    local art = {}
    local function Add(t) table.insert(art, t); return t end
    local glass = Add(forever.Plain(window, "BORDER", 1))
    glass:SetPoint("TOPLEFT", 2, -2)
    glass:SetPoint("BOTTOMRIGHT", -2, 2)
    forever.Gradient(glass, "VERTICAL", 0, 0, 0, 0.30, 1, 0.90, 0.70, 0.05)
    local VIGNETTE = 48
    for _, side in ipairs({ "LEFT", "RIGHT", "TOP", "BOTTOM" }) do
        local v = Add(forever.Plain(window, "BORDER", 2))
        if side == "LEFT" or side == "RIGHT" then
            v:SetPoint("TOP" .. side, side == "LEFT" and 2 or -2, -2)
            v:SetPoint("BOTTOM" .. side, side == "LEFT" and 2 or -2, 2)
            v:SetWidth(VIGNETTE)
            if side == "LEFT" then forever.Gradient(v, "HORIZONTAL", 0, 0, 0, 0.40, 0, 0, 0, 0)
            else forever.Gradient(v, "HORIZONTAL", 0, 0, 0, 0, 0, 0, 0, 0.40) end
        else
            v:SetPoint(side .. "LEFT", 2, side == "TOP" and -2 or 2)
            v:SetPoint(side .. "RIGHT", -2, side == "TOP" and -2 or 2)
            v:SetHeight(VIGNETTE)
            if side == "TOP" then forever.Gradient(v, "VERTICAL", 0, 0, 0, 0, 0, 0, 0, 0.40)
            else forever.Gradient(v, "VERTICAL", 0, 0, 0, 0.40, 0, 0, 0, 0) end
        end
    end
    local inner = {
        { "TOPLEFT", 5, -5, "TOPRIGHT", -5, -5, "y" },
        { "BOTTOMLEFT", 5, 5, "BOTTOMRIGHT", -5, 5, "y" },
        { "TOPLEFT", 5, -5, "BOTTOMLEFT", 5, 5, "x" },
        { "TOPRIGHT", -5, -5, "BOTTOMRIGHT", -5, 5, "x" },
    }
    for _, e in ipairs(inner) do
        local line = Add(forever.Plain(window, "BORDER", 3))
        line:SetPoint(e[1], e[2], e[3])
        line:SetPoint(e[4], e[5], e[6])
        if e[7] == "y" then line:SetHeight(1) else line:SetWidth(1) end
        line:SetVertexColor(0.73, 0.57, 0.17, 0.30)
    end
    -- dos mitades para que se apague hacia los lados
    local function Fading(layer, y, width, height, alpha, add)
        for half = 1, 2 do
            local t = Add(forever.Plain(window, layer, 4))
            t:SetSize(width / 2, height)
            t:SetPoint(half == 1 and "TOPRIGHT" or "TOPLEFT", window, "TOP", 0, y)
            if add then t:SetBlendMode("ADD") end
            if half == 1 then forever.Gradient(t, "HORIZONTAL", 1, 0.82, 0, 0, 1, 0.82, 0, alpha)
            else forever.Gradient(t, "HORIZONTAL", 1, 0.82, 0, alpha, 1, 0.82, 0, 0) end
        end
    end
    Fading("BORDER", -6, 320, 26, 0.10, true)
    Fading("ARTWORK", -62, 716, 1, 0.55)

    window.title = forever.Display(window:CreateFontString(nil, "OVERLAY", "GameFontNormal"), 20)
    window.title:SetPoint("TOP", 0, -12)
    window.title:SetText(TitleText())
    window:HookScript("OnShow", function(self)
        if theme.forever then forever.FadeIn(self, 0.18, 0.97) end
    end)

    local close = MakeButton(window, 22, "x", function() window:Hide() end)
    close:SetPoint("TOPRIGHT", -8, -8)

    -- tema Blizzard, por debajo del contenido
    local ok, art = pcall(CreateFrame, "Frame", nil, window, "ButtonFrameTemplate")
    if ok and art then
        art:SetAllPoints()
        art:SetFrameStrata("HIGH")
        art:EnableMouse(false)
        pcall(ButtonFrameTemplate_HidePortrait, art)
        pcall(ButtonFrameTemplate_HideButtonBar, art)
        if type(art.CloseButton) == "table" then art.CloseButton:Hide() end
    end
    local nativeClose = CreateFrame("Button", nil, window, "UIPanelCloseButton")
    nativeClose:SetPoint("TOPRIGHT", 0, 0)
    nativeClose:SetScript("OnClick", function() window:Hide() end)
    window.SetNative = function(_, on)
        if ok and art then
            art:SetShown(on)
            art:SetAlpha(db.options.bgAlpha or 1)
        end
        nativeClose:SetShown(on)
        close:SetShown(not on)
        for _, t in ipairs(art) do t:SetShown(theme.forever and not on) end
        -- la barra de titulo del marco del juego es mas baja
        window.title:ClearAllPoints()
        window.title:SetPoint("TOP", 0, on and -5 or (theme.forever and -10 or -12))
    end
    window:SetNative(theme.native)
    table.insert(natives, window)

    window.tabs, window.pages = {}, {}
    window.ShowTab = ShowTab
    for i = 1, RECIPES_PAGE do
        if TABS[i] then
            local tab = MakeButton(window, 110, L[TABS[i]], function() ShowTab(i) end)
            tab:SetPoint("TOPLEFT", 12 + (i - 1) * 116, -36)
            window.tabs[i] = tab
        end

        local page = CreateFrame("Frame", nil, window)
        page:SetPoint("TOPLEFT", 0, -64)
        page:SetPoint("BOTTOMRIGHT")
        window.pages[i] = page
    end

    -- personajes
    local chars = MakeTable(window.pages[1], {
        { key = "name",   title = "Character", x = 4,   width = 150, sort = ByName },
        { key = "level",  title = "Lvl",       x = 158, width = 36, justify = "CENTER", sort = ByLevel, desc = true },
        { key = "zone",   title = "Zone",      x = 200, width = 160, sort = function(c) return (c.zone or ""):lower() end },
        { key = "money",  title = "Gold",      x = 366, width = 120, justify = "RIGHT", sort = function(c) return c.money or 0 end, desc = true },
        { key = "rested", title = "Rested",    x = 492, width = 72,  justify = "RIGHT", sort = function(c) return Rested(c) or -1 end, desc = true },
        { key = "played", title = "Played",    x = 570, width = 70,  justify = "RIGHT", sort = Played, desc = true },
        { key = "seen",   title = "Last seen", x = 646, width = 66,  justify = "RIGHT",
          sort = function(c) return c == me and 0 or time() - (c.lastSeen or 0) end },
    }, -8, ROWS)
    chars.id = "chars"
    chars.source = SortedChars
    chars.fill = FillCharacter
    chars.onEnter = CharacterTooltip
    chars.onClick = function(c, mouse)
        if mouse == "RightButton" then
            for guid, other in pairs(db.chars) do
                if other == c then
                    local key = (c.hidden and "ALTERSFOREVER_SHOW" or "ALTERSFOREVER_HIDE") .. (c == me and "_ME" or "")
                    StaticPopup_Show(key, c.name, nil, guid)
                end
            end
        else
            OpenCharacter(c)
        end
    end
    local total = Skin(window.pages[1]:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"), "text")
    total:SetPoint("BOTTOMRIGHT", -28, 14)
    local totalHover = CreateFrame("Frame", nil, window.pages[1])
    totalHover:SetPoint("TOPRIGHT", total, "TOPRIGHT", 0, 3)
    totalHover:SetPoint("BOTTOMRIGHT", total, "BOTTOMRIGHT", 0, -3)
    totalHover:SetWidth(1)
    totalHover:EnableMouse(true)
    chars.after = function(list)
        local money = 0
        for _, c in ipairs(list) do money = money + (c.money or 0) end
        local inMail = 0
        for _, c in ipairs(list) do inMail = inMail + (c.mailMoney or 0) end
        local today, week = 0, 0
        for _, c in ipairs(list) do
            today, week = today + GoldToday(c), week + GoldWeek(c)
        end
        local text = format(L["today %s, this week %s"], MoneyChange(today), MoneyChange(week)) .. "    "
            .. format(L["%d characters, total %s"], #list, Money(money))
        if inMail > 0 then text = text .. "  " .. format(L["(+%s in mail)"], Money(inMail)) end
        total:SetText(text)
        totalHover:SetWidth(total:GetStringWidth())
    end
    -- desde cuando cuentan hoy y la semana
    totalHover:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(L["Gold"])
        GameTooltip:AddLine(L["Gold today counts from midnight."], 1, 1, 1, true)
        local start, left = WeekStart()
        if start then
            local weekday = CALENDAR_WEEKDAY_NAMES and CALENDAR_WEEKDAY_NAMES[date("*t", start).wday] or ""
            GameTooltip:AddLine(format(L["Gold this week counts from the weekly reset: %s."],
                strtrim(weekday .. " " .. date("%d/%m %H:%M", start))), 1, 1, 1, true)
            GameTooltip:AddLine(format(L["Next reset in %s."], Duration(left)), 0.6, 0.6, 0.6)
        end
        GameTooltip:Show()
    end)
    totalHover:SetScript("OnLeave", function() GameTooltip:Hide() end)
    window.pages[1].table = chars

    -- profesiones
    local profs = MakeTable(window.pages[2], {
        { key = "name",  title = "Character",  x = 4,   width = 150, sort = ByName },
        { key = "level", title = "Lvl",        x = 158, width = 36, justify = "CENTER", sort = ByLevel, desc = true },
        { key = "p1",    title = "Profession", x = 200, width = 96,  sort = BySlot(1), desc = true },
        { key = "p2",    title = "Profession", x = 300, width = 96,  sort = BySlot(2), desc = true },
        { key = "p3",    title = "Cooking",    x = 400, width = 96,  sort = BySlot(3), desc = true },
        { key = "p4",    title = "Fishing",    x = 500, width = 96,  sort = BySlot(4), desc = true },
        { key = "p5",    title = "First Aid",  x = 600, width = 112, sort = BySlot(5), desc = true },
    }, -8, ROWS)
    profs.id = "profs"
    profs.source = SortedChars
    profs.fill = FillProfessions
    profs.onEnter = ProfessionsTooltip
    -- columna segun donde se pulse
    profs.onClick = function(c, mouse, row)
        if mouse ~= "LeftButton" then return end
        local x = GetCursorPosition() / row:GetEffectiveScale() - row:GetLeft()
        local slot = x >= 200 and math.min(math.floor((x - 200) / 100) + 1, 5)
        local prof = slot and c.profs and c.profs[slot]
        if not prof then
            for _, other in ipairs(c.profs or {}) do
                if other then prof = other break end
            end
        end
        OpenRecipes(c, prof and (SkillLineOf(prof) or ("?" .. prof.name)))
    end
    window.pages[2].table = profs

    -- busqueda
    local search = CreateFrame("EditBox", nil, window.pages[SEARCH_PAGE], "InputBoxTemplate")
    search:SetSize(240, 20)
    search:SetPoint("TOPLEFT", 22, -6)
    search:SetAutoFocus(false)
    search:SetScript("OnEscapePressed", search.ClearFocus)
    search:SetScript("OnEnterPressed", search.ClearFocus)
    local hint = Skin(window.pages[SEARCH_PAGE]:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"), "dim")
    hint:SetPoint("LEFT", search, "RIGHT", 12, 0)
    hint:SetWidth(ui.WIDTH - 12 - (22 + 240 + 12))
    hint:SetJustifyH("LEFT")
    hint:SetWordWrap(false)
    hint:SetText(L["Type part of an item name"])

    local found = MakeTable(window.pages[SEARCH_PAGE], {
        { key = "item",  title = "Item",       x = 4,   width = 300, sort = function(e) return e.name:lower() end },
        { key = "who",   title = "Who has it", x = 310, width = 330 },
        { key = "total", title = "Total",      x = 648, width = 64, justify = "RIGHT", sort = function(e) return e.total end, desc = true },
    }, -34, ROWS - 1)
    found.id = "search"
    found.source = function() return SearchResults(search:GetText()) end
    found.fill = FillSearch
    found.onEnter = function(entry) GameTooltip:SetItemByID(entry.id) end
    search:SetScript("OnTextChanged", function()
        found.offset = 0
        found:Refresh()
    end)
    window.pages[SEARCH_PAGE].table = found

    BuildOptionsTab(window.pages[OPTIONS_PAGE])

    guildBank.BuildPage(window.pages[GUILD_PAGE])

    -- esperas de todos los personajes, la mas cercana primero
    local cooldowns = MakeTable(window.pages[COOLDOWNS_PAGE], {
        { key = "name",   title = "Character",  x = 4,   width = 150, sort = function(e) return ByName(e.c) end },
        { key = "recipe", title = "Recipe",     x = 160, width = 300, sort = function(e) return (e.recipe.name or ""):lower() end },
        { key = "prof",   title = "Profession", x = 466, width = 140 },
        { key = "ready",  title = "Ready",      x = 612, width = 100, justify = "RIGHT", sort = function(e) return e.ready end },
    }, -8, ROWS)
    cooldowns.id = "cooldowns"
    cooldowns.source = function()
        local list = {}
        for _, c in ipairs(SortedChars()) do
            for id, ready in pairs(c.cooldowns or {}) do
                table.insert(list, { c = c, id = id, ready = ready, recipe = ns.CooldownSource(id) })
            end
        end
        table.sort(list, function(a, b) return a.ready < b.ready end)
        return list
    end
    cooldowns.fill = function(cells, entry)
        local recipe = entry.recipe
        local prof = recipe.skill and ProfessionOf(entry.c, recipe.skill)
        cells.name:SetText(ClassIcon(entry.c) .. ClassColored(entry.c))
        cells.recipe:SetText(format("|T%s:14:14|t %s", recipe.icon or C_Spell.GetSpellTexture(entry.id) or 134400,
            recipe.name or C_Spell.GetSpellName(entry.id) or entry.id))
        cells.prof:SetText(prof and prof.name or "")
        local left = entry.ready - GetServerTime()
        cells.ready:SetText(left > 0 and Duration(left) or ("|cff40bf40" .. L["ready"] .. "|r"))
    end
    cooldowns.onEnter = function(entry)
        if entry.recipe.item then
            GameTooltip:SetItemByID(entry.recipe.item)
        else
            GameTooltip:SetSpellByID(entry.id)
        end
        if entry.recipe.skill then
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine(L["Click: open the profession"], 0.6, 0.6, 0.6)
        end
    end
    cooldowns.onClick = function(entry, mouse)
        if mouse == "LeftButton" and entry.recipe.skill then OpenRecipes(entry.c, entry.recipe.skill) end
    end
    local empty = Skin(window.pages[COOLDOWNS_PAGE]:CreateFontString(nil, "OVERLAY", "GameFontNormal"), "dim")
    empty:SetPoint("TOP", 0, -120)
    empty:SetWidth(520)
    empty:SetText(format(L["Nothing on cooldown yet. Cooldowns show up here when a character crafts a recipe that has one (transmutes, mooncloth...) or uses %s or %s."],
        C_Spell.GetSpellName(19566) or "Salt Shaker", C_Spell.GetSpellName(1225469) or "Dedicated Study"))
    cooldowns.after = function(list) empty:SetShown(#list == 0) end
    window.pages[COOLDOWNS_PAGE].table = cooldowns
    BuildCharacterPage(window.pages[CHARACTER_PAGE])
    BuildRecipesPage(window.pages[RECIPES_PAGE])

    ShowTab(1)
end

local function ToggleWindow()
    if not window then BuildWindow() end
    window:SetShown(not window:IsShown())
end

-- ------------------------------------------------------- boton del minimapa

local function PlaceMinimapButton()
    local angle = math.rad(db.options.buttonAngle)
    local x, y = math.cos(angle), math.sin(angle)
    if GetMinimapShape and GetMinimapShape() == "SQUARE" then
        local reach = math.max(math.abs(x), math.abs(y))
        x, y = x / reach, y / reach
    end
    local radius = Minimap:GetWidth() / 2 + 5
    minimapButton:ClearAllPoints()
    minimapButton:SetPoint("CENTER", Minimap, "CENTER", x * radius, y * radius)
end

function UpdateMinimapButton()
    if not minimapButton then return end
    if db.options.button then
        PlaceMinimapButton()
        minimapButton:Show()
    else
        minimapButton:Hide()
    end
end

local function FollowCursor()
    local mx, my = Minimap:GetCenter()
    local px, py = GetCursorPosition()
    local scale = Minimap:GetEffectiveScale()
    db.options.buttonAngle = math.deg(math.atan2(py / scale - my, px / scale - mx)) % 360
    PlaceMinimapButton()
end

local function BuildMinimapButton()
    minimapButton = CreateFrame("Button", "AltersForeverMinimapButton", Minimap)
    minimapButton:SetSize(31, 31)
    minimapButton:SetFrameStrata("MEDIUM")
    minimapButton:SetFrameLevel(8)
    minimapButton:RegisterForDrag("LeftButton")
    minimapButton:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local background = minimapButton:CreateTexture(nil, "BACKGROUND")
    background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    background:SetSize(20, 20)
    background:SetPoint("TOPLEFT", 7, -5)

    local icon = minimapButton:CreateTexture(nil, "ARTWORK")
    icon:SetTexture("Interface\\Icons\\INV_Misc_Head_Human_01")
    icon:SetSize(17, 17)
    icon:SetPoint("TOPLEFT", 7, -6)
    icon:SetTexCoord(0.05, 0.95, 0.05, 0.95)

    local border = minimapButton:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT")

    minimapButton:SetScript("OnClick", ToggleWindow)
    minimapButton:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", FollowCursor)
        GameTooltip:Hide()
    end)
    minimapButton:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
    end)
    minimapButton:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("Alters Forever", theme.title[1], theme.title[2], theme.title[3])
        GameTooltip:AddLine(L["Click: open the window"], 1, 1, 1)
        GameTooltip:AddLine(L["Drag: move the button"], 0.8, 0.8, 0.8)
        GameTooltip:Show()
    end)
    minimapButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

    UpdateMinimapButton()
end

-- ------------------------------------------------------------ comandos

local function HandleSlash(msg)
    local command, rest = strtrim(msg or ""):match("^(%S*)%s*(.-)$")
    command = command:lower()

    if command == "" then
        ToggleWindow()
    elseif command == "tooltip" then
        db.options.tooltip = not db.options.tooltip
        Say(db.options.tooltip and "item tooltips: on." or "item tooltips: off.")
    elseif command == "button" then
        db.options.button = not db.options.button
        UpdateMinimapButton()
        Say(db.options.button and "minimap button: on." or "minimap button: off.")
    elseif command == "scale" then
        local value = tonumber((rest:gsub(",", ".")))
        if not value then
            Say("usage: |cffffd100/alts scale <0.6-1.6>|r")
            return
        end
        SetScale(value)
        Say("window size set to %.1f.", db.options.scale)
    elseif command == "theme" then
        rest = rest:lower()
        for _, entry in ipairs(ns.themes) do
            if rest == entry.key or rest == L[entry.name]:lower() then
                ApplyTheme(entry.key)
                Say("theme: %s.", L[entry.name])
                return
            end
        end
        local names = {}
        for _, entry in ipairs(ns.themes) do table.insert(names, entry.key) end
        Say("themes: %s.", table.concat(names, ", "))
    else
        Say("commands:")
        for _, line in ipairs(HELP) do
            DEFAULT_CHAT_FRAME:AddMessage("  " .. L[line])
        end
    end
    RefreshWindow()
end

-- ------------------------------------------------------------ arranque

local events = {}

function events.PLAYER_MONEY()
    me.money = GetMoney()
    MarkGold(me)
end
function events.PLAYER_XP_UPDATE()
    me.xp, me.xpMax = UnitXP("player"), UnitXPMax("player")
    me.rested = GetXPExhaustion() or 0
end
events.UPDATE_EXHAUSTION = events.PLAYER_XP_UPDATE
function events.PLAYER_LEVEL_UP(level)
    me.level = level
    events.PLAYER_XP_UPDATE()
end
function events.PLAYER_UPDATE_RESTING() me.resting = IsResting() and true or false end
function events.ZONE_CHANGED_NEW_AREA() me.zone = GetRealZoneText() end
function events.PLAYER_GUILD_UPDATE() me.guild = GetGuildInfo("player") end
function events.SKILL_LINES_CHANGED()
    if busy then return end
    ScanProfessions()
    ScanLater(ScanSkills)
end
function events.CURRENCY_DISPLAY_UPDATE() ScanLater(ScanCurrencies) end
function events.PLAYER_PVP_KILLS_CHANGED() ScanPvP() end
function events.UPDATE_INSTANCE_INFO() ScanLockouts() end
function events.BOSS_KILL() C_Timer.After(2, AskLockouts) end
function events.UNIT_STATS(unit) if unit == "player" then QueueStats() end end
events.UNIT_RESISTANCES = events.UNIT_STATS
events.UNIT_MAXHEALTH = events.UNIT_STATS
function events.PLAYER_DAMAGE_DONE_MODS() QueueStats() end
function events.PLAYER_REGEN_ENABLED() if statsWaiting then QueueStats() end end
function events.TRAIT_CONFIG_UPDATED() QueueTalents() end
events.PLAYER_TALENT_UPDATE = events.TRAIT_CONFIG_UPDATED
events.CHARACTER_POINTS_CHANGED = events.TRAIT_CONFIG_UPDATED
function events.UPDATE_FACTION() ScanLater(ScanReputations) end
function events.CRITERIA_UPDATE() QueueStatistics() end
function events.TRADE_SKILL_SHOW() C_Timer.After(0.3, ScanRecipes) end
function events.TRADE_SKILL_LIST_UPDATE()
    if scanTries == 0 then C_Timer.After(0.3, ScanRecipes) end
end
-- aprendida desde un patron, con la profesion cerrada
function events.NEW_RECIPE_LEARNED(id)
    local ok, line, _, parent = pcall(C_TradeSkillUI.GetTradeSkillLineForRecipe, id)
    if not ok then return end
    for _, skillLine in ipairs({ parent or false, line or false }) do
        if skillLine and me.recipes and me.recipes[skillLine] then
            me.recipes[skillLine][id] = me.recipes[skillLine][id] or 0
            db.recipes[id] = db.recipes[id] or { name = C_Spell.GetSpellName(id) }
            recipeIndex = nil
            return
        end
    end
end
function events.PLAYER_EQUIPMENT_CHANGED()
    ScanWorn()
    QueueStats()
end
-- en PLAYER_LOGIN el equipo aun no esta cargado
function events.PLAYER_ENTERING_WORLD() ScanWorn() end
function events.UNIT_INVENTORY_CHANGED(unit)
    if unit == "player" then ScanWorn() end
end

function events.BAG_UPDATE_DELAYED()
    ScanBags()
    if bankOpen then ScanBank() end
end
function events.BANKFRAME_OPENED()
    bankOpen = true
    ScanBank()
end
function events.BANKFRAME_CLOSED() bankOpen = false end
function events.PLAYERBANKSLOTS_CHANGED()
    if bankOpen then ScanBank() end
end

function events.GUILDBANKFRAME_OPENED() guildBank.OpenGuildBank() end
function events.GUILDBANKFRAME_CLOSED() guildBank.open = false end
-- en los clientes nuevos el banco llega por aqui
function events.PLAYER_INTERACTION_MANAGER_FRAME_SHOW(kind)
    if Enum.PlayerInteractionType and kind == Enum.PlayerInteractionType.GuildBanker then guildBank.OpenGuildBank() end
end
function events.PLAYER_INTERACTION_MANAGER_FRAME_HIDE(kind)
    if Enum.PlayerInteractionType and kind == Enum.PlayerInteractionType.GuildBanker then guildBank.open = false end
end
function events.GUILDBANK_UPDATE_TABS() if guildBank.open and not guildBank.pending then guildBank.ReadGuildBank() end end
function events.GUILDBANKBAGSLOTS_CHANGED() guildBank.GuildSlotsChanged() end
function events.GUILDBANK_UPDATE_MONEY()
    local guild = guildBank.open and guildBank.MyGuild()
    if guild then guild.money = GetGuildBankMoney() end
end

function events.MAIL_SHOW() mailOpen = true end
function events.AUCTION_HOUSE_SHOW() QueryAuctions() end
function events.AUCTION_HOUSE_AUCTION_CREATED() pcall(C_AuctionHouse.QueryOwnedAuctions, {}) end
function events.OWNED_AUCTIONS_UPDATED() ScanAuctions() end
function events.BIDS_UPDATED() ScanBids() end
function events.MAIL_SEND_SUCCESS()
    if outgoing then
        Deliver(outgoing.c, outgoing.items, outgoing.money)
        outgoing = nil
    end
end
function events.MAIL_FAILED() outgoing = nil end
function events.MAIL_CLOSED() mailOpen = false end
function events.MAIL_INBOX_UPDATE()
    if mailOpen then ScanMail() end
end

function events.TIME_PLAYED_MSG(total)
    me.played, me.playedAt = total, GetTime()
    for _, frame in ipairs(muted) do frame:RegisterEvent("TIME_PLAYED_MSG") end
    wipe(muted)
end

function events.GET_ITEM_INFO_RECEIVED() end

function events.PLAYER_LOGOUT()
    if me.playedAt then
        me.played = Played(me)
        me.playedAt = nil
    end
    me.zone = GetRealZoneText()
    -- el descanso no se lee aqui: en PLAYER_LOGOUT el juego ya da nil y "sin descansar" (visto en Forever
    -- el 23/11 en Ventormenta). Vale lo ultimo que dieron UPDATE_EXHAUSTION y PLAYER_UPDATE_RESTING
    me.lastSeen = time()
end

local refreshQueued
local function QueueRefresh()
    if refreshQueued then return end
    refreshQueued = true
    C_Timer.After(0.2, function()
        refreshQueued = false
        RefreshWindow()
    end)
end

local loader = CreateFrame("Frame")
loader:RegisterEvent("PLAYER_LOGIN")
loader:SetScript("OnEvent", function(self, event, ...)
    if event ~= "PLAYER_LOGIN" then
        events[event](...)
        QueueRefresh()
        return
    end

    AltersForeverDB = AltersForeverDB or {}
    db = AltersForeverDB
    db.chars = db.chars or {}
    db.names = db.names or {}
    db.recipes = db.recipes or {}
    db.skillLines = db.skillLines or {}
    db.factions = db.factions or {}
    db.talents = db.talents or {}
    db.talentSigs = db.talentSigs or {}
    db.statNames = db.statNames or {}
    db.guilds = db.guilds or {}
    db.probe = nil
    for _, c in pairs(db.chars) do
        for _, prof in ipairs(c.profs or {}) do
            if prof and prof.skillLine then db.skillLines[prof.name] = prof.skillLine end
        end
    end
    db.options = db.options or {}
    for key, value in pairs(OPTIONS) do
        if db.options[key] == nil then db.options[key] = value end
    end
    db.maxLevel = GetMaxPlayerLevel and GetMaxPlayerLevel() or 60
    theme = FindTheme(db.options.theme)

    if (db.version or 0) < 1 then
        for _, c in pairs(db.chars) do c.guid = nil end
    end
    if (db.version or 0) < 2 then
        for _, c in pairs(db.chars) do ForgetFakeCooldowns(c) end
    end
    -- hasta 1.34 se salia con descanso 0 y fuera de posada: lo guardado se queda corto hasta volver a entrar
    if (db.version or 0) < 3 then
        for _, c in pairs(db.chars) do c.restedUnsure = true end
    end
    -- hasta 1.36 la espera se le pedia al juego, que tras reiniciar el PC daba 49,7 dias de mas (2^32 ms).
    -- Se quitan tambien las que no son esperas de verdad segun Cooldowns.lua
    if (db.version or 0) < 4 then
        local now = GetServerTime()
        for _, c in pairs(db.chars) do
            for id, ready in pairs(c.cooldowns or {}) do
                local cooldown = ns.cooldowns[id]
                if cooldown and ready > now + cooldown[1] then ready = math.floor(ready - 2 ^ 32 / 1000) end
                c.cooldowns[id] = cooldown and ready <= now + cooldown[1] and ready or nil
            end
        end
    end
    db.version = DATA_VERSION

    -- por GUID: en Forever el nombre llega tarde y sin reino
    myGUID = UnitGUID("player")
    db.chars[myGUID] = db.chars[myGUID] or {}
    me = db.chars[myGUID]
    me.playedAt = nil

    ScanPlayer()
    ScanProfessions()
    ScanBags()
    ScanWorn()

    -- nombres de objetos que ya no tiene nadie
    local owned = {}
    for _, c in pairs(db.chars) do
        for _, place in ipairs(PLACES) do
            for id in pairs(c[place[1]] or {}) do owned[id] = true end
        end
    end
    for _, guild in pairs(db.guilds) do
        for id in pairs(guild.items or {}) do owned[id] = true end
    end
    for id in pairs(db.names) do
        if not owned[id] then db.names[id] = nil end
    end

    HookTooltips()
    WatchMail()
    BuildMinimapButton()

    -- al fabricar se apunta cuando estara lista: hora del servidor + lo que dura (Cooldowns.lua). No se le
    -- pregunta al juego: su cronometro cuenta desde que se encendio el PC y falla si se reinicia
    local crafted = CreateFrame("Frame")
    crafted:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
    crafted:SetScript("OnEvent", function(_, _, _, _, id)
        if not id or (issecretvalue and issecretvalue(id)) then return end
        local cooldown = ns.cooldowns[id]
        if not cooldown then return end
        me.cooldowns = me.cooldowns or {}
        -- las que comparten espera (transmutaciones) se quedan en una: la ultima fabricada
        if cooldown[2] then
            for other in pairs(me.cooldowns) do
                if ns.cooldowns[other] and ns.cooldowns[other][2] == cooldown[2] then me.cooldowns[other] = nil end
            end
        end
        me.cooldowns[id] = GetServerTime() + cooldown[1]
        QueueRefresh()
    end)

    for name in pairs(events) do
        pcall(self.RegisterEvent, self, name)
    end
    C_Timer.After(5, AskPlayed)
    C_Timer.After(3, ScanWorn)
    C_Timer.After(8, WarnMail)
    C_Timer.After(9, WarnAuctions)
    C_Timer.After(10, CheckCooldowns)
    C_Timer.After(11, AskLockouts)
    -- de una en una, separadas
    for i, scan in ipairs({ ScanReputations, ScanSkills, ScanPvP, ScanCurrencies, ScanStats, ScanTalents, ScanLegacy, ScanStatistics }) do
        C_Timer.After(2 + i, function() RunScan(scan) end)
    end
    C_Timer.NewTicker(60, CheckCooldowns)

    SLASH_ALTERSFOREVER1 = "/alts"
    SLASH_ALTERSFOREVER2 = "/af"
    SLASH_ALTERSFOREVER3 = "/alters"
    SlashCmdList.ALTERSFOREVER = HandleSlash
end)
