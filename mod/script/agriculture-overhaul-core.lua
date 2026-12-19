-- Shared core of Agriculture Overhaul and Mining Overhaul: finds the trading posts and puts the
-- grade items into them, and reports what the map dealt. Source: _tools/land-core.lua. Each mod
-- ships it under a module name of its own (both mods' modules share one Lua state), and
-- Agriculture also copies it into the script files the settling triggers run, because those run
-- in a Lua state of their own that cannot reach the modules ("Lua: Action" in the game log, the
-- modules run in "Lua: Console").
--
-- What an island grows at which grade is dealt by the map (see the generators). A dealt grade
-- only shows; the yield comes from two items in the trading post: an island item that gives the
-- island the base game's fertility (socket p for product p) and, below Rich, a productivity item
-- that lowers the product's buildings' productivity by the grade's shortfall (socket p + the
-- number of products). Items stay in the savegame (tested). Every player's posts are equipped,
-- AI included (Ivan, 2026-11-26).
--
-- Provinces (Agriculture 0.15.0): a product table may list provinces, each with its trading post
-- GUIDs and its products in socket order (PRODUCTS.provinces); a flat table, as Mining Overhaul
-- still has, is Latium's. A product names the research capstone that works its land one grade better
-- (product.capstone, Agriculture 0.16.0); without one, a province marked capstone uses the table's.
--
-- Every call to the game is guarded: a failure is written to the game log under the given
-- prefix, and the rest goes on.

--- A core for the given product table, writing log lines with the given prefix.
return function(PRODUCTS, prefix)
    local Core = {}
    -- Latium's trading posts are Harbor Warehouse Roman 01 to 03.
    local PROVINCES = PRODUCTS.provinces or { { name = "Latium", posts = { 3402, 3403, 3406 }, products = PRODUCTS, capstone = true } }
    local ALL = {} -- every province's products, for the island reports
    for _, province in ipairs(PROVINCES) do
        for _, product in ipairs(province.products) do
            ALL[#ALL + 1] = product
        end
    end
    local logged = {}

    --- Writes a log line, only when the text under this key changed.
    function Core.say(key, text)
        if logged[key] ~= text then
            logged[key] = text
            print(prefix .. key .. ": " .. text)
        end
    end

    function Core.try(label, fn)
        local ok, result = pcall(fn)
        if not ok then
            Core.say("FAILED " .. label, tostring(result))
            return nil
        end
        return result
    end
    local try = Core.try

    function Core.asSet(list)
        local set = {}
        if type(list) == "table" then
            for _, value in pairs(list) do
                set[value] = true
            end
        end
        return set
    end

    --- What an island has of a product: "Rich" (the base game's own fertility), a grade, or nil.
    function Core.gradeOf(product, fertilities)
        if fertilities[product.rich] then
            return "Rich"
        end
        for _, grade in ipairs(product.grades) do
            if fertilities[grade.fertility] then
                return grade
            end
        end
        return nil
    end

    function Core.describeIsland(fertilities)
        local parts = {}
        for _, product in ipairs(ALL) do
            local grade = Core.gradeOf(product, fertilities)
            if grade then
                parts[#parts + 1] = product.key .. " " .. (grade == "Rich" and "Rich" or grade.word)
            end
        end
        return table.concat(parts, ", ")
    end

    --- Every trading post of every province, whoever owns it, with its province.
    function Core.tradingPosts()
        local posts = {}
        for _, province in ipairs(PROVINCES) do
            for _, guid in ipairs(province.posts) do
                local found = try("find trading posts " .. guid, function()
                    return rdgs.ObjectMatcher():WithGUID(guid):Match()
                end)
                if found then
                    try("walk trading posts " .. guid, function()
                        for index in found do
                            posts[#posts + 1] = { post = found[index], province = province }
                        end
                    end)
                end
            end
        end
        return posts
    end

    --- Whether the island's land is worked one grade better: the research capstone (Agriculture
    --- Overhaul) is researched and the island belongs to the player at the controls, whose
    --- research the game reports.
    local function improved(area, areaId, province, product)
        local tech = product.capstone or (province.capstone and PRODUCTS.capstoneTech)
        if not tech then
            return false
        end
        local progress = try("capstone progress " .. tech, function() return TechHandler:GetTechProgress(tech) end)
        if type(progress) ~= "number" or progress < 1 then
            return false
        end
        return try("owner of " .. areaId .. " is the player", function() return area.IsOwnedByCurrentParticipant end) == true
    end

    --- The grade the land is worked at: after the capstone, Poor as Average and Average as Good.
    local function worked(product, grade, isImproved)
        if not isImproved or (grade.word ~= "Poor" and grade.word ~= "Average") then
            return grade
        end
        for index, candidate in ipairs(product.grades) do
            if candidate == grade then
                return product.grades[index - 1]
            end
        end
        return grade
    end

    --- Puts every item the island's grades call for into the trading post. Returns the items placed
    --- in empty sockets, the items that replaced another one, and the replacements still waiting.
    function Core.equip(post, province)
        local area = try("area of trading post", function() return post.Area end)
        local areaId = tostring(try("area id", function() return area.ID end))
        local fertilities = Core.asSet(try("fertilities of " .. areaId, function() return area.Fertilities end))
        local container = try("item container of " .. areaId, function() return post.ItemContainer end)
        if not container then
            return 0, 0, 0
        end
        local placed, refused, swapped, waiting = 0, {}, {}, {}
        --- Places an item; when the socket still holds `replaces`, takes that one out first.
        local function place(label, item, socket, replaces)
            local check = function() return container:ItemAlreadyEquipped(item) end
            if try("check " .. label .. " on " .. areaId, check) ~= false then
                return
            end
            -- 0.11.0 test: an item cannot be put over another one, and taking items out through one
            -- shared slot let only one out per pass. Each socket now empties into its own slot (the
            -- trading post has as many slots as sockets); what is not in yet waits for the next pass.
            local hadOld = replaces and try("check old " .. label .. " on " .. areaId, function() return container:ItemAlreadyEquipped(replaces) end)
            if hadOld then
                try("unequip " .. label .. " on " .. areaId, function() container:UnequipSocket(socket, socket, true) end)
                try("clear slot " .. label .. " on " .. areaId, function() container:ClearSlot(socket) end)
                if try("old gone " .. label .. " on " .. areaId, function() return container:ItemAlreadyEquipped(replaces) end) ~= false then
                    waiting[#waiting + 1] = label
                    return
                end
            end
            try("place " .. label .. " on " .. areaId, function() container:CheatItemInSocket(item, socket) end)
            -- The game may refuse an item without an error, so the socket is looked at again.
            if try("recheck " .. label .. " on " .. areaId, check) then
                if hadOld or replaces then
                    swapped[#swapped + 1] = label
                else
                    placed = placed + 1
                end
            elseif replaces then
                waiting[#waiting + 1] = label
            else
                refused[#refused + 1] = label
            end
        end
        local products = province.products
        for _, product in ipairs(products) do
            local isImproved = improved(area, areaId, province, product)
            local grade = Core.gradeOf(product, fertilities)
            if type(grade) == "table" then
                place(product.key .. " " .. grade.word, grade.item, product.socket)
                local work = worked(product, grade, isImproved)
                if work.malusItem then
                    place(product.key .. " " .. work.word .. " productivity", work.malusItem, product.socket + #products, work ~= grade and grade.malusItem or nil)
                end
            end
        end
        if placed > 0 or #swapped > 0 or #waiting > 0 or #refused > 0 then
            Core.say("island " .. areaId, string.format("owner %s: %s; placed %d items%s%s%s",
                tostring(try("owner of " .. areaId, function() return area.Owner end)), Core.describeIsland(fertilities), placed,
                #swapped > 0 and ("; worked one grade better: " .. table.concat(swapped, ", ")) or "",
                #waiting > 0 and ("; waiting for the old item to leave: " .. table.concat(waiting, ", ")) or "",
                #refused > 0 and ("; REFUSED: " .. table.concat(refused, ", ")) or ""))
        end
        return placed, #swapped, #waiting
    end

    --- Equips every trading post. Returns the number of posts, the items placed in empty sockets,
    --- the items that replaced another one, and the replacements still waiting.
    function Core.equipAll()
        local posts = Core.tradingPosts()
        local placed, swapped, waiting = 0, 0, 0
        for _, entry in ipairs(posts) do
            local ok, p, s, w = pcall(Core.equip, entry.post, entry.province)
            if ok then
                placed, swapped, waiting = placed + p, swapped + s, waiting + w
            else
                Core.say("FAILED equip trading post", tostring(p))
            end
        end
        return #posts, placed, swapped, waiting
    end

    --- Registers a settling trigger again (a trigger fires once).
    function Core.arm(trigger)
        try("register trigger " .. trigger, function() Conditions:RegisterTriggerForCurrentParticipantNet(trigger) end)
    end

    -- Area ids have the form 64 k + 1 (seen in every test game); used only for the island report.
    local AREA_ID_STEP = 64
    local AREA_ID_TRIES = 4096

    --- Every island's products and grades, and a count per grade, so the lottery's chances
    --- can be checked against the generator's table.
    function Core.reportIslands()
        local count = {}
        local islands = 0
        for k = 0, AREA_ID_TRIES - 1 do
            local areaId = AREA_ID_STEP * k + 1
            local ok, list = pcall(function() return Area:AreaFromID(areaId).Fertilities end)
            if ok and type(list) == "table" and next(list) ~= nil then
                islands = islands + 1
                local fertilities = Core.asSet(list)
                Core.say("map island " .. areaId, Core.describeIsland(fertilities))
                for _, product in ipairs(ALL) do
                    local grade = Core.gradeOf(product, fertilities)
                    local word = grade == nil and "none" or (grade == "Rich" and "Rich" or grade.word)
                    local key = product.key .. " " .. word
                    count[key] = (count[key] or 0) + 1
                end
            end
        end
        local parts = {}
        for _, product in ipairs(ALL) do
            local words = {}
            for _, word in ipairs({ "Rich", "Good", "Average", "Poor", "none" }) do
                local n = count[product.key .. " " .. word]
                if n then
                    words[#words + 1] = word .. " " .. n
                end
            end
            parts[#parts + 1] = product.key .. " (" .. table.concat(words, ", ") .. ")"
        end
        Core.say("map summary", islands .. " islands with fertilities: " .. table.concat(parts, "; "))
    end

    return Core
end
