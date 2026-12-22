-- BagBuddy: whose turn it is to skin. When two or more skinners in the group run BagBuddy, a
-- banner on screen says who skins the corpse you're targeting or pointing at. The game itself lets
-- anyone skin a looted corpse, so the turns are an agreement between the BagBuddies:
--   Free For All          anyone
--   every other loot rule turns: whoever has gone longest without one, among the skinners nearby
--
-- One BagBuddy decides for everyone (the "keeper": the skinner online with the lowest GUID), so
-- two banners can't disagree. The others ask it, ask again until they hear back, and say they're
-- checking until then; they never work out a turn themselves.
--
-- Messages to the group, on a prefix of their own so bag data can't hold them up. Players are told
-- apart by GUID, since Forever's names can change spelling:
--   K:<ask>:<player>:<skill>:<class>:<last>:<seq>  "I skin" (skill 0: no longer); ask 1 wants answers
--   Q:<keeper>:<corpse>:<level>:<player>,<player>  "whose is this?", with the skinners near it
--   T:<keeper>:<corpse>:<skinner>:<seq>:<age>      the keeper's answer; age in seconds
--   U:<corpse>:<skinner>:<seq>                     "I skinned it"
local _, ns = ...

local SKINNING_LINE = 393
local SKINNING_SPELL = 8613
local OPEN_AFTER = 60      -- seconds a corpse waits for its skinner before anyone may take it
local FORGET_AFTER = 600   -- seconds to remember a corpse
local LINGER = 1.5         -- seconds the banner stays after you look away
local ASK_GAP = 1.5        -- seconds between questions about a corpse until the keeper answers
local RECHECK = 5          -- seconds before asking again about a corpse we're still looking at
local HEARTBEAT = 30       -- seconds between "I skin" messages, in case one was missed

local me                   -- our GUID
local members = {}         -- [player GUID] = { name, class, skill }: the other skinners
local last = {}            -- [player GUID] = seq of their latest turn
local seq = 0
local corpses = {}         -- [corpse GUID] = { skinner, seq, time, seen, line, done, asked, heard, since }

---------------------------------------------------------------------------
-- Reading the game
---------------------------------------------------------------------------

-- What a unit function says, or nil when it's missing, fails or is a secret
local function Ask(fn, ...)
	if not fn then return nil end
	local ok, value = pcall(fn, ...)
	if ok and ns.Usable(value) then return value end
	return nil
end

local function MySkill()
	if not (GetProfessions and GetProfessionInfo) then return 0 end
	for _, index in pairs({ GetProfessions() }) do
		local ok, _, _, rank, _, _, _, line, bonus = pcall(GetProfessionInfo, index)
		if ok and ns.Usable(line) and line == SKINNING_LINE then
			return (tonumber(rank) or 0) + (tonumber(bonus) or 0)
		end
	end
	return 0
end

-- Skill a corpse needs (Classic's rule), or 0 when its level isn't known
local function SkillNeeded(level)
	if not level or level <= 10 then return level and level > 0 and 1 or 0 end
	if level <= 20 then return level * 10 - 100 end
	return level * 5
end

local function FreeForAll()
	if C_PartyInfo and C_PartyInfo.GetLootMethod then
		local method = Ask(C_PartyInfo.GetLootMethod)
		return method ~= nil and method == (Enum.LootMethod and Enum.LootMethod.Freeforall or 0)
	end
	return Ask(GetLootMethod) == "freeforall"
end

-- { [player GUID] = unit } for the others in the group, and whether every one could be read
local function GroupUnits()
	local units, complete = {}, true
	local raid = IsInRaid()
	for i = 1, raid and 40 or 4 do
		local unit = (raid and "raid" or "party") .. i
		if UnitExists(unit) then
			local guid = Ask(UnitGUID, unit)
			if guid then units[guid] = unit else complete = false end
		end
	end
	return units, complete
end

-- Whether the tooltip says "Skinnable": true or false, or nil when it can't be read
local function SkinnableLine(unit)
	local data = C_TooltipInfo and C_TooltipInfo.GetUnit and Ask(C_TooltipInfo.GetUnit, unit)
	if type(data) ~= "table" or type(data.lines) ~= "table" then return nil end
	local want = UNIT_SKINNABLE_LEATHER or "Skinnable"
	for _, line in ipairs(data.lines) do
		local text = line.leftText
		if text ~= nil and not ns.Usable(text) then return nil end
		if type(text) == "string" and text:find(want, 1, true) then return true end
	end
	return false
end

local function IsCreature(guid)
	return type(guid) == "string" and guid:match("^Creature%-") ~= nil
end

local function NpcID(guid)
	return tonumber((select(6, strsplit("-", guid))))
end

-- The GUID of a dead creature our group may skin, or nil
local function CorpseOf(unit)
	if not Ask(UnitExists, unit) or not Ask(UnitIsDead, unit) then return nil end
	if Ask(UnitPlayerControlled, unit) or Ask(UnitIsTapDenied, unit) then return nil end
	local guid = Ask(UnitGUID, unit)
	return IsCreature(guid) and guid or nil
end

---------------------------------------------------------------------------
-- Turns
---------------------------------------------------------------------------

local function Bump(player, n)
	seq = math.max(seq, n)
	last[player] = math.max(last[player] or 0, n)
end

local function Corpse(guid)
	local c = corpses[guid]
	if not c then
		c = {}
		corpses[guid] = c
	end
	c.seen = GetTime()
	return c
end

local function Known(player)
	return player == me or members[player] ~= nil
end

-- The skinner whose BagBuddy decides: the lowest GUID among those online
local function Keeper()
	local units = GroupUnits()
	local keeper = me
	for id in pairs(members) do
		local unit = units[id]
		if id < keeper and not (unit and Ask(UnitIsConnected, unit) == false) then keeper = id end
	end
	return keeper
end

-- The skinners near us, ourselves included
local function Nearby()
	local units = GroupUnits()
	local here = { me }
	for id in pairs(members) do
		local unit = units[id]
		if not unit or (Ask(UnitIsConnected, unit) ~= false and Ask(UnitIsVisible, unit) ~= false) then
			table.insert(here, id)
		end
	end
	return here
end

-- Of these players, who gets a corpse: with enough skill, the one whose last turn is furthest back
local function NextSkinner(level, here)
	local all, able, needed = {}, {}, SkillNeeded(level)
	for _, id in ipairs(here) do
		if Known(id) then
			table.insert(all, id)
			if (id == me and MySkill() or members[id].skill) >= needed then table.insert(able, id) end
		end
	end
	if #able == 0 then able = all end
	table.sort(able, function(a, b)
		local la, lb = last[a] or 0, last[b] or 0
		if la ~= lb then return la < lb end
		return a < b
	end)
	return able[1]
end

local function SendTurn(guid, c)
	ns.SendSkin(("T:%s:%s:%s:%d:%d"):format(me, guid, c.skinner, c.seq, GetTime() - c.time))
end

local function SendSkinned(guid, c)
	ns.SendSkin(("U:%s:%s:%d"):format(guid, c.done, c.doneSeq))
end

-- Keeper only: gives a corpse out, unless it already is (to someone still with us)
local function Decide(guid, level, here)
	local c = Corpse(guid)
	if c.done or (c.skinner and Known(c.skinner)) then return c end
	c.skinner = NextSkinner(level, here)
	if c.skinner then
		c.seq, c.time = seq + 1, GetTime()
		Bump(c.skinner, c.seq)
		SendTurn(guid, c)
	end
	return c
end

-- The state of a corpse we're looking at. As keeper we decide; otherwise we ask the keeper, now
-- and every so often while we look, so a lost message or a keeper's /reload puts itself right.
local function Assign(guid, level)
	local c = Corpse(guid)
	if c.done then return c end
	local here = Nearby()
	local keeper = Keeper()
	if keeper == me then
		if #here > 1 then Decide(guid, level, here) end
		return c
	end
	if c.skinner and not Known(c.skinner) then c.skinner, c.since = nil, nil end
	if #here < 2 and not c.skinner then return c end
	local now = GetTime()
	c.since = c.since or now
	local answered = c.skinner and c.heard and now - c.heard < RECHECK
	if not answered and now - (c.asked or -ASK_GAP) >= ASK_GAP then
		c.asked = now
		while #here > 6 do table.remove(here) end   -- a message holds 255 characters
		ns.SendSkin(("Q:%s:%s:%d:%s"):format(keeper, guid, level or 0, table.concat(here, ",")))
	end
	return c
end

local function MarkSkinned(guid)
	local c = Corpse(guid)
	if c.done then return end
	c.done = me
	local npc = NpcID(guid)
	if npc then ns.db.skinnable[npc] = true end
	-- Taking your own turn was already counted when the corpse was given to you
	c.doneSeq = c.skinner == me and c.seq or seq + 1
	Bump(me, c.doneSeq)
	if next(members) == nil then return end
	SendSkinned(guid, c)
	C_Timer.After(3, function() SendSkinned(guid, c) end)   -- once more, in case it was missed
end

---------------------------------------------------------------------------
-- Who skins
---------------------------------------------------------------------------

local told   -- the last K we sent, without its ask flag

local function Announce(ask, force)
	me = me or Ask(UnitGUID, "player")
	if not me or not ns.db then return end
	if not IsInGroup() then told = nil; return end
	local skill = ns.db.skinning and MySkill() or 0
	if skill == 0 and not told and not force then return end
	local _, class = UnitClass("player")
	local key = skill .. ":" .. (class or "")
	if key == told and not force then return end
	told = skill > 0 and key or nil
	ns.SendSkin(("K:%d:%s:%s:%d:%d"):format(ask and 1 or 0, me, key, last[me] or 0, seq))
end

-- Called by Comm.lua for our kinds of message
function ns.OnSkinMessage(sender, msg)
	me = me or Ask(UnitGUID, "player")
	if not me then return end
	local kind, rest = msg:sub(1, 1), msg:sub(3)
	if kind == "K" then
		local ask, id, skill, class, theirLast, theirSeq = rest:match("^(%d):([^:]+):(%d+):([^:]*):(%d+):(%d+)$")
		if not id or id == me then return end
		skill = tonumber(skill)
		members[id] = skill > 0 and { name = ns.Short(sender), class = class, skill = skill } or nil
		Bump(id, tonumber(theirLast))
		seq = math.max(seq, tonumber(theirSeq))
		if ask == "1" then Announce(false, true) end
	elseif kind == "Q" then
		local keeper, guid, level, here = rest:match("^([^:]+):([^:]+):(%-?%d+):([^:]+)$")
		if keeper ~= me then return end
		if Keeper() ~= me then
			-- We disagree about who is here: compare notes, and they'll ask again
			return Announce(true, true)
		end
		local ids = {}
		for id in here:gmatch("[^,]+") do table.insert(ids, id) end
		local before = corpses[guid]
		local had = before and before.skinner
		local c = Decide(guid, tonumber(level), ids)
		if c.done then
			SendSkinned(guid, c)
		elseif c.skinner and c.skinner == had then
			SendTurn(guid, c)   -- a new turn was already sent
		end
	elseif kind == "T" then
		local keeper, guid, skinner, n, age = rest:match("^([^:]+):([^:]+):([^:]+):(%d+):(%d+)$")
		if not keeper or keeper == me or keeper ~= Keeper() then return end
		n = tonumber(n)
		Bump(skinner, n)
		if not Known(skinner) then return Announce(true, true) end
		local c = corpses[guid] or Corpse(guid)
		c.skinner, c.seq, c.heard = skinner, n, GetTime()
		c.time = c.heard - tonumber(age)
	elseif kind == "U" then
		local guid, skinner, n = rest:match("^([^:]+):([^:]+):(%d+)$")
		if guid and skinner ~= me then
			local c = Corpse(guid)
			c.done, c.doneSeq = skinner, tonumber(n)
			local npc = NpcID(guid)
			if npc then ns.db.skinnable[npc] = true end
			Bump(skinner, c.doneSeq)
		end
	end
end

local rosterTimer
local function RosterChanged()
	if not IsInGroup() then
		wipe(members); wipe(last); wipe(corpses)
		seq, told = 0, nil
		return
	end
	local units, complete = GroupUnits()
	if complete then
		for id in pairs(members) do
			if not units[id] then members[id] = nil end
		end
	end
	if rosterTimer then return end
	rosterTimer = C_Timer.NewTimer(2, function()
		rosterTimer = nil
		Announce(true, true)
	end)
end
ns.On("GROUP_ROSTER_UPDATE", RosterChanged)
ns.On("SKILL_LINES_CHANGED", function() Announce(false) end)

---------------------------------------------------------------------------
-- Noticing our own skinning. The loot window that follows names the corpse; if it doesn't, it's
-- the one under the mouse or targeted when the cast began.
---------------------------------------------------------------------------

local cast   -- { id = castGUID, corpse = GUID or nil, done = bool }

local function IsSkinning(spellID)
	if not ns.Usable(spellID) then return false end
	if spellID == SKINNING_SPELL then return true end
	local GetName = C_Spell and C_Spell.GetSpellName
	local name = Ask(GetName, spellID)
	return name ~= nil and name == Ask(GetName, SKINNING_SPELL)
end

ns.On("UNIT_SPELLCAST_SENT", function(unit, _, castGUID, spellID)
	if not ns.Usable(unit) or unit ~= "player" or not ns.Usable(castGUID) or not IsSkinning(spellID) then return end
	cast = { id = castGUID, corpse = CorpseOf("mouseover") or CorpseOf("softinteract") or CorpseOf("target") }
end)

ns.On("UNIT_SPELLCAST_SUCCEEDED", function(unit, castGUID)
	if not cast or not ns.Usable(unit) or unit ~= "player" or not ns.Usable(castGUID) or castGUID ~= cast.id then return end
	local this = cast
	this.done = true
	C_Timer.After(1.5, function()
		if cast ~= this then return end
		cast = nil
		if this.corpse then MarkSkinned(this.corpse) end
	end)
end)

ns.On("LOOT_READY", function()
	if not (cast and cast.done and GetLootSourceInfo) then return end
	for slot = 1, GetNumLootItems() or 0 do
		local guid = Ask(GetLootSourceInfo, slot)
		if IsCreature(guid) then
			cast = nil
			return MarkSkinned(guid)
		end
	end
end)

---------------------------------------------------------------------------
-- The banner
---------------------------------------------------------------------------

local banner, moving, shownUntil

local function Place()
	local p = ns.db.skinPoint
	banner:ClearAllPoints()
	if p then
		banner:SetPoint(p[1], UIParent, p[1], p[2], p[3])
	else
		banner:SetPoint("TOP", UIParent, "TOP", 0, -160)
	end
end

local function Build()
	banner = CreateFrame("Frame", "BagBuddySkinBanner", UIParent)
	banner:SetSize(300, 52)
	banner:SetFrameStrata("HIGH")
	banner:SetClampedToScreen(true)
	banner:SetMovable(true)
	banner:RegisterForDrag("LeftButton")
	-- Clicks go through to the world, except while it's being moved
	banner:EnableMouse(false)
	local bg = banner:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	bg:SetColorTexture(0.06, 0.06, 0.07, 0.9)
	banner.bar = banner:CreateTexture(nil, "BORDER")
	banner.bar:SetPoint("TOPLEFT")
	banner.bar:SetPoint("BOTTOMLEFT")
	banner.bar:SetWidth(5)
	banner.icon = banner:CreateTexture(nil, "ARTWORK")
	banner.icon:SetSize(36, 36)
	banner.icon:SetPoint("LEFT", 13, 0)
	banner.icon:SetTexture("Interface\\Icons\\INV_Misc_Pelt_Wolf_01")
	banner.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
	banner.title = banner:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	banner.title:SetPoint("TOPLEFT", banner.icon, "TOPRIGHT", 10, -1)
	banner.text = banner:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	banner.text:SetPoint("BOTTOMLEFT", banner.icon, "BOTTOMRIGHT", 10, 2)
	banner:SetScript("OnDragStart", banner.StartMoving)
	banner:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		local point, _, _, x, y = self:GetPoint(1)
		-- Dragging anchors to UIParent by the same point it reports
		ns.db.skinPoint = { point, x, y }
		Place()
	end)
	banner:Hide()
	Place()
end

local GREEN, RED, BLUE, GRAY = { 0.13, 1, 0.13 }, { 1, 0.3, 0.2 }, { 0.4, 0.73, 1 }, { 0.7, 0.7, 0.7 }

local function Show(color, title, text)
	if not banner then Build() end
	banner.bar:SetColorTexture(color[1], color[2], color[3], 1)
	banner.title:SetTextColor(color[1], color[2], color[3])
	banner.title:SetText(title)
	banner.text:SetText(text)
	banner:SetWidth(math.max(banner.title:GetStringWidth(), banner.text:GetStringWidth()) + 75)
	banner:Show()
	shownUntil = GetTime() + LINGER
end

-- Shows whose corpse this unit is. Returns true when it had something to say.
local function ShowFor(unit)
	local guid = CorpseOf(unit)
	if not guid then return false end
	local known = corpses[guid]
	if known and known.done then return false end
	local line = SkinnableLine(unit)
	local npc = NpcID(guid)
	if line then
		if npc then ns.db.skinnable[npc] = true end
	elseif known and known.line and line == false then
		return false   -- it was skinnable and isn't now: someone skinned it
	elseif not (npc and ns.db.skinnable[npc]) then
		return false   -- not skinnable, or never seen one like it looted
	end
	local name = Ask(UnitName, unit) or "This corpse"
	local hint = line == false and " |cffffd100(loot it first)|r" or ""
	if FreeForAll() then
		Corpse(guid).line = line or (known and known.line)
		Show(BLUE, "Anyone can skin this", name .. hint .. " |cff999999- Free For All|r")
		return true
	end
	local c = Assign(guid, Ask(UnitLevel, unit))
	c.line = line or c.line
	if c.done then return false end
	if not c.skinner then
		if not c.since then return false end
		-- Waiting for the keeper; most answers come before this shows
		if GetTime() - c.since > 0.4 then
			local keeper = members[Keeper()]
			Show(GRAY, "Checking whose turn...", name .. hint .. (keeper and " |cff999999- asking " .. keeper.name .. "|r" or ""))
		end
		return true
	end
	if GetTime() - c.time > OPEN_AFTER then
		Show(BLUE, "Anyone can skin this", name .. hint .. " |cff999999- its turn ran out|r")
	elseif c.skinner == me then
		Show(GREEN, "Your turn to skin", name .. hint)
	else
		local who = members[c.skinner]
		if not who then return false end
		Show(RED, ns.ClassColor(who.class) .. who.name .. "|r skins this one", name .. hint .. " |cff999999- leave it for them|r")
	end
	return true
end

local function Tick()
	if moving then return end
	if ns.db.skinning and me and next(members) and told and IsInGroup() then
		if ShowFor("mouseover") or ShowFor("target") then return end
		-- A corpse that was just skinned: take the banner down now
		local guid = CorpseOf("target")
		if guid and corpses[guid] and corpses[guid].done then shownUntil = 0 end
	else
		shownUntil = 0
	end
	if banner and banner:IsShown() and GetTime() >= (shownUntil or 0) then banner:Hide() end
end

local function Prune()
	local now = GetTime()
	for guid, c in pairs(corpses) do
		if now - c.seen > FORGET_AFTER then corpses[guid] = nil end
	end
end

ns.OnLogin(function()
	me = Ask(UnitGUID, "player")
	C_Timer.After(4, function() Announce(true, true) end)
	C_Timer.NewTicker(0.25, Tick)
	C_Timer.NewTicker(60, Prune)
	C_Timer.NewTicker(HEARTBEAT, function()
		if told then Announce(false, true) end
	end)
end)

-- /bud skin, /bud skin move
function ns.SkinCommand(arg)
	if arg == "move" then
		moving = not moving
		if moving then
			Show(GREEN, "Your turn to skin", "Drag me, then /bud skin move again")
		else
			banner:Hide()
		end
		banner:EnableMouse(moving)
		return
	end
	ns.db.skinning = not ns.db.skinning
	Announce(true, true)
	return true
end
