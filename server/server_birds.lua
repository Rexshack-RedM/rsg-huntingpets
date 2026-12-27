-- rsg-huntingpets: Bird Server (rewritten - unified schema)
local RSGCore = exports['rsg-core']:GetCoreObject()

-- ═══════════════════════════════════════════════════════════
-- HUNT REWARD WHITELIST
-- Loot/XP awarded after a hunt is reported by the client, so build the set
-- of legitimate values from the config once at startup and check every
-- report against it instead of trusting whatever the client sends.
-- ═══════════════════════════════════════════════════════════
local ScavengerItemsByName = {}
for _, item in pairs(Config.ScavengerItems) do
    ScavengerItemsByName[item.name] = item
end

local ValidHuntXp = {}
local function RegisterHuntXp(xp)
    if xp and xp > 0 then ValidHuntXp[xp] = true end
end
for _, item in pairs(Config.ScavengerItems) do RegisterHuntXp(item.xp) end
for _, item in pairs(Config.FishItems) do RegisterHuntXp(item.xp) end
local function RegisterAreaPreyXp(areas)
    for _, area in pairs(areas) do
        local preyList = area[5]
        if type(preyList) == 'table' then
            for _, prey in pairs(preyList) do
                RegisterHuntXp(prey.xp)
            end
        end
    end
end
RegisterAreaPreyXp(Config.Areas)
RegisterAreaPreyXp(Config.Districts)
RegisterAreaPreyXp(Config.Districts2)

-- Each hunt started via checkhunt pays out one XP reward and one item, and
-- only once the bird has had time to fly out, hunt and come back.
local ActiveHunts = {} -- [src] = { startedAt, xp = claimed?, item = claimed? }
local HuntMinSeconds = math.max(0, (Config.BirdGoForHuntTimer or 0) + (Config.HuntingTimer or 0) - 2)
local HuntMaxSeconds = HuntMinSeconds + 120

local function StartHunt(src)
    ActiveHunts[src] = { startedAt = os.time() }
    TriggerClientEvent("rsg-huntingpets:starthunt", src)
end

local function ClaimHuntReward(src, kind)
    local hunt = ActiveHunts[src]
    if not hunt or hunt[kind] then return false end
    local elapsed = os.time() - hunt.startedAt
    if elapsed < HuntMinSeconds or elapsed > HuntMaxSeconds then return false end
    hunt[kind] = true
    return true
end

-- Birds offered to other players, keyed by bird id
local SellPoints = {}

local function ClearSellPoint(id)
    local point = SellPoints[id]
    if not point then return end
    SellPoints[id] = nil
    TriggerClientEvent("rsg-huntingpets:sell:updatepoints1", -1, id)
end

-- ═══════════════════════════════════════════════════════════
-- BUY BIRD (from NUI shop)
-- ═══════════════════════════════════════════════════════════
-- Look up a bird's authoritative price/model from the config so the client
-- can never dictate what it pays (was previously fully client-controlled).
local function GetBirdShopEntry(model, preset)
    local modelNum = tonumber(model)
    local presetNum = tonumber(preset) or 0
    for _, category in ipairs(Config.Birds) do
        for _, variant in ipairs(category.variants) do
            if tonumber(variant.model) == modelNum and variant.preset == presetNum then
                return variant
            end
        end
    end
    return nil
end

RegisterServerEvent('rsg-huntingpets:server:buyBird')
AddEventHandler('rsg-huntingpets:server:buyBird', function(model, preset)
    local src = source
    local Player = RSGCore.Functions.GetPlayer(src)
    if not Player then return end
    local cid = Player.PlayerData.citizenid
    local charid = GetCharId(Player)

    local entry = GetBirdShopEntry(model, preset)
    if not entry then
        TriggerClientEvent('RSGCore:Client:Notify', src, {title = locale('notif_title_pets'), description = locale('notif_not_for_sale_bird'), duration = 5000, type = 'error'})
        return
    end
    local price = entry.price

    if Player.PlayerData.money.cash < price then
        TriggerClientEvent('RSGCore:Client:Notify', src, {title = locale('notif_title_pets'), description = locale('notif_not_enough_money'), duration = 5000, type = 'error'})
        return
    end

    if not charid then return end
    if not Player.Functions.RemoveMoney('cash', price, 'rsg-huntingpets-buy-bird') then return end
    MySQL.insert('INSERT INTO player_birds (identifier, charid, model, preset, xp, price) VALUES (?, ?, ?, ?, 0, ?)', {cid, charid, tostring(entry.model), entry.preset, price})
    TriggerClientEvent('RSGCore:Client:Notify', src, {title = locale('notif_title_pets'), description = locale('notif_bird_purchased'), duration = 5000, type = 'success'})
end)

-- ═══════════════════════════════════════════════════════════
-- SELL BIRD (by row id)
-- ═══════════════════════════════════════════════════════════
RegisterServerEvent('rsg-huntingpets:server:sellBird')
AddEventHandler('rsg-huntingpets:server:sellBird', function(birdId)
    local src = source
    local Player = RSGCore.Functions.GetPlayer(src)
    if not Player then return end
    local cid = Player.PlayerData.citizenid
    local charid = GetCharId(Player)

    local result = MySQL.query.await('SELECT * FROM player_birds WHERE id = ? AND identifier = ? AND charid = ?', {birdId, cid, charid})
    if result and result[1] then
        local sellPrice = math.floor(result[1].price * 0.5)
        -- atomic: only the request that actually deletes the row gets paid (stops spam double-sells)
        local deleted = MySQL.update.await('DELETE FROM player_birds WHERE id = ? AND identifier = ? AND charid = ?', {birdId, cid, charid})
        if not deleted or deleted < 1 then return end
        ClearSellPoint(result[1].id)
        Player.Functions.AddMoney('cash', sellPrice, 'rsg-huntingpets-sell')
        TriggerClientEvent('rsg-huntingpets:client:birdSold', src)
        TriggerClientEvent('RSGCore:Client:Notify', src, {title = locale('notif_title_pets'), description = locale('notif_bird_sold', sellPrice), duration = 5000, type = 'success'})
    end
end)

-- ═══════════════════════════════════════════════════════════
-- CALL BIRD (by row id - sends data to client to spawn)
-- ═══════════════════════════════════════════════════════════
RegisterServerEvent('rsg-huntingpets:server:callBird')
AddEventHandler('rsg-huntingpets:server:callBird', function(birdId)
    local src = source
    local Player = RSGCore.Functions.GetPlayer(src)
    if not Player then return end
    local cid = Player.PlayerData.citizenid
    local charid = GetCharId(Player)

    local result = MySQL.query.await('SELECT * FROM player_birds WHERE id = ? AND identifier = ? AND charid = ?', {birdId, cid, charid})
    if result and result[1] then
        local modelNum = tonumber(result[1].model)
        TriggerClientEvent('rsg-huntingpets:client:spawnBird', src, result[1].id, modelNum, result[1].preset, result[1].xp)
    else
        TriggerClientEvent('RSGCore:Client:Notify', src, {title = locale('notif_title_pets'), description = locale('notif_no_bird_found'), duration = 5000, type = 'error'})
    end
end)

-- ═══════════════════════════════════════════════════════════
-- LOAD BIRD (callbird command - spawns selected bird)
-- ═══════════════════════════════════════════════════════════
RegisterServerEvent('rsg-huntingpets:server:loadBird')
AddEventHandler('rsg-huntingpets:server:loadBird', function()
    local src = source
    local Player = RSGCore.Functions.GetPlayer(src)
    if not Player then return end
    local cid = Player.PlayerData.citizenid
    local charid = GetCharId(Player)

    local sel = MySQL.query.await('SELECT selected_bird FROM player_selected_pets WHERE identifier = ? AND charid = ?', {cid, charid})
    if not sel or not sel[1] or not sel[1].selected_bird then
        TriggerClientEvent('RSGCore:Client:Notify', src, {title = locale('notif_title_pets'), description = locale('notif_no_bird_selected'), duration = 5000, type = 'error'})
        return
    end

    local birdId = sel[1].selected_bird
    local result = MySQL.query.await('SELECT * FROM player_birds WHERE id = ? AND identifier = ? AND charid = ?', {birdId, cid, charid})
    if result and result[1] then
        local modelNum = tonumber(result[1].model)
        TriggerClientEvent('rsg-huntingpets:client:spawnBird', src, result[1].id, modelNum, result[1].preset, result[1].xp)
    else
        TriggerClientEvent('RSGCore:Client:Notify', src, {title = locale('notif_title_pets'), description = locale('notif_bird_no_longer_exists'), duration = 5000, type = 'error'})
        MySQL.execute('UPDATE player_selected_pets SET selected_bird = NULL WHERE identifier = ? AND charid = ?', {cid, charid})
    end
end)

-- ═══════════════════════════════════════════════════════════
-- BIRD GAMEPLAY EVENTS (hunting, XP, scavenging)
-- ═══════════════════════════════════════════════════════════

-- Check if player job allows hunting
RegisterServerEvent("rsg-huntingpets:checkhunt")
AddEventHandler("rsg-huntingpets:checkhunt", function()
    local src = source
    if Config.Hunting.jobrequired then
        local User = RSGCore.Functions.GetPlayer(src)
        if not User then return end
        local u_job = User.PlayerData.job.name
        for _, v in pairs(Config.Hunting.jobs) do
            if u_job == v then
                StartHunt(src)
                return
            end
        end
        TriggerClientEvent('RSGCore:Client:Notify', src, {title = locale('notif_title_hunting_birds'), description = Config.Texts.NoJob, duration = 5000, type = 'error'})
    else
        StartHunt(src)
    end
end)

-- Add XP to a bird
RegisterServerEvent('rsg-huntingpets:addxp')
AddEventHandler('rsg-huntingpets:addxp', function(xp, id)
    local src = source
    local Player = RSGCore.Functions.GetPlayer(src)
    if not Player then return end
    local cid = Player.PlayerData.citizenid
    local charid = GetCharId(Player)
    local _xp = tonumber(xp)
    local _id = tonumber(id)
    if not _xp or not _id then return end

    -- Only accept an XP report that matches a real hunt reward and that
    -- follows an actual checkhunt call, instead of trusting the client's
    -- number outright (was previously unbounded).
    if not ValidHuntXp[_xp] or not ClaimHuntReward(src, 'xp') then return end

    if Config.Hunting.extra_XP and Config.Hunting.jobs then
        for _, v in pairs(Config.Hunting.jobs) do
            if Player.PlayerData.job.name == v then
                _xp = _xp + Config.Hunting.extra_XP
                break
            end
        end
    end

    local result = MySQL.query.await('SELECT xp FROM player_birds WHERE id = ? AND identifier = ? AND charid = ?', {_id, cid, charid})
    if result and result[1] then
        local newxp = math.min(result[1].xp + _xp, Config.MaxBirdXP)
        MySQL.execute('UPDATE player_birds SET xp = ? WHERE id = ?', {newxp, _id})
    end
end)

-- Add scavenged item to player inventory
RegisterServerEvent('rsg-huntingpets:addscavengeditem')
AddEventHandler('rsg-huntingpets:addscavengeditem', function(name, am)
    local src = source
    local Player = RSGCore.Functions.GetPlayer(src)
    if not Player then return end

    -- The item name/amount must match a configured scavenger reward and can
    -- only be claimed after an actual checkhunt call. The client-supplied
    -- amount is ignored entirely - the configured amount is always used, so
    -- the client can no longer pick an arbitrary item or quantity.
    local item = ScavengerItemsByName[tostring(name)]
    if not item or not ClaimHuntReward(src, 'item') then return end

    if not Player.Functions.AddItem(item.name, item.amount, nil, nil, 'rsg-huntingpets-scavenge') then return end
    TriggerClientEvent('RSGCore:Client:Notify', src, {title = locale('notif_title_hunting_birds'), description = Config.Texts.FoundScavItem, duration = 5000, type = 'success'})
end)

-- Check job for selling birds
RegisterServerEvent("rsg-huntingpets:check_sell")
AddEventHandler("rsg-huntingpets:check_sell", function()
    local src = source
    local User = RSGCore.Functions.GetPlayer(src)
    if User then
        local go = true
        if Config.SellingBirdJob then
            go = false
            for _, v in pairs(Config.SellingBirdJob) do
                if User.PlayerData.job.name == v then go = true break end
            end
        end
        if go then
            TriggerClientEvent("rsg-huntingpets:start_sell", src)
        else
        TriggerClientEvent('RSGCore:Client:Notify', src, {title = Config.Texts.Bird, description = Config.Texts.NoJob, duration = 5000, type = 'error'})
        end
    end
end)

-- Player-to-player bird selling
local MAX_SELL_PRICE = 99999 -- the price box takes five digits
local MAX_BUY_DISTANCE = 6.0

AddEventHandler('playerDropped', function()
    local _source = source
    ActiveHunts[_source] = nil
    for i, v in pairs(SellPoints) do
        if v.owner == _source then
            TriggerClientEvent("rsg-huntingpets:sell:updatepoints", -1, nil, i, tonumber(v.pedid))
            SellPoints[i] = nil
        end
    end
end)

RegisterServerEvent("rsg-huntingpets:sell:create")
AddEventHandler("rsg-huntingpets:sell:create", function(id, price, _coords, _pid, pedid)
    local src = source
    local Player = RSGCore.Functions.GetPlayer(src)
    if not Player then return end
    local cid = Player.PlayerData.citizenid
    local charid = GetCharId(Player)
    local _id = tonumber(id)
    price = tonumber(price)
    if not _id or not price or not (price >= 0 and price <= MAX_SELL_PRICE) then return end
    price = math.floor(price * 100) / 100
    local result = MySQL.query.await('SELECT id, model, preset, xp, price FROM player_birds WHERE id = ? AND identifier = ? AND charid = ?', {_id, cid, charid})
    if result and result[1] then
        local point = result[1]
        point.sellprice = price
        point.owner = src
        point.sellcoords = GetEntityCoords(GetPlayerPed(src))
        point.pedid = tonumber(pedid)
        SellPoints[_id] = point
        TriggerClientEvent("rsg-huntingpets:sell:updatepoints", -1, point, _id, nil)
    end
end)

RegisterServerEvent("rsg-huntingpets:sell:stop")
AddEventHandler("rsg-huntingpets:sell:stop", function(id)
    local point = SellPoints[tonumber(id)]
    if point and point.owner == source then ClearSellPoint(point.id) end
end)

RegisterServerEvent("rsg-huntingpets:sell:getpoints")
AddEventHandler("rsg-huntingpets:sell:getpoints", function()
    TriggerClientEvent("rsg-huntingpets:sell:gotpoints_c", source, SellPoints)
end)

RegisterServerEvent("rsg-huntingpets:sell:buyoffer")
AddEventHandler("rsg-huntingpets:sell:buyoffer", function(_, _, _id)
    _id = tonumber(_id)
    local src = source
    local Player = RSGCore.Functions.GetPlayer(src)
    if not Player then return end
    local cid = Player.PlayerData.citizenid
    local charid = GetCharId(Player)

    local sellData = SellPoints[_id]
    if not sellData or not charid then return end
    if #(GetEntityCoords(GetPlayerPed(src)) - sellData.sellcoords) > MAX_BUY_DISTANCE then return end

    -- The price and the seller are read from the listing the server itself
    -- stored at `sell:create`, never from the buyer's own event parameters
    -- (which previously let a buyer name their own price and recipient).
    local owner = sellData.owner
    local price = tonumber(sellData.sellprice) or 0
    if owner == src then return end

    local OwnerPlayer = RSGCore.Functions.GetPlayer(owner)
    if not OwnerPlayer then
        TriggerClientEvent('RSGCore:Client:Notify', src, {title = Config.Texts.PlayerBuyBird, description = locale('notif_no_bird_found'), duration = 5000, type = 'error'})
        SellPoints[_id] = nil
        TriggerClientEvent("rsg-huntingpets:sell:updatepoints", -1, nil, _id, sellData.pedid)
        return
    end

    if Player.PlayerData.money.cash < price then
        TriggerClientEvent('RSGCore:Client:Notify', src, {title = Config.Texts.PlayerBuyBird, description = Config.Texts.PlayerBuyNoMoney, duration = 5000, type = 'error'})
        TriggerClientEvent('RSGCore:Client:Notify', owner, {title = Config.Texts.PlayerBuyBird, description = Config.Texts.PlayerBuyNoMoneyAtBuyer, duration = 5000, type = 'error'})
        return
    end

    SellPoints[_id] = nil -- claim the listing before paying out
    if not Player.Functions.RemoveMoney('cash', price, 'rsg-huntingpets-buy-bird') then
        SellPoints[_id] = sellData
        return
    end

    -- Transfer the bird only if the seller still owns it (it may have been
    -- sold to the shop since it was listed); otherwise refund the buyer.
    local deleted = MySQL.update.await('DELETE FROM player_birds WHERE id = ? AND identifier = ?', {_id, OwnerPlayer.PlayerData.citizenid})
    if not deleted or deleted < 1 then
        Player.Functions.AddMoney('cash', price, 'rsg-huntingpets-refund')
        TriggerClientEvent("rsg-huntingpets:sell:updatepoints1", -1, _id)
        TriggerClientEvent('RSGCore:Client:Notify', src, {title = Config.Texts.PlayerBuyBird, description = locale('notif_no_bird_found'), duration = 5000, type = 'error'})
        return
    end
    OwnerPlayer.Functions.AddMoney('cash', price, 'rsg-huntingpets-sold-bird')
    MySQL.insert('INSERT INTO player_birds (identifier, charid, model, preset, xp, price) VALUES (?, ?, ?, ?, ?, ?)', {
        cid, charid, tostring(sellData.model), sellData.preset, sellData.xp, sellData.price or 0
    })

    TriggerClientEvent("rsg-huntingpets:sell:finishsell", owner)
    TriggerClientEvent("rsg-huntingpets:sell:updatepoints", -1, nil, _id, sellData.pedid)
    TriggerClientEvent('RSGCore:Client:Notify', src, {title = Config.Texts.PlayerBuyBird, description = Config.Texts.PlayerBoughtBird, duration = 5000, type = 'success'})
    TriggerClientEvent('RSGCore:Client:Notify', owner, {title = Config.Texts.PlayerBuyBird, description = Config.Texts.PlayerSoldBird, duration = 5000, type = 'success'})
end)
