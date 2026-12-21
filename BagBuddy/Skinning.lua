-- BagBuddy: whose turn it is to skin. When two or more skinners in the group run BagBuddy, a
-- banner on screen says who skins the corpse you're targeting or pointing at. The game itself lets
-- anyone skin a looted corpse, so the turns are an agreement between the BagBuddies:
--   Free For All          anyone
--   every other loot rule turns: whoever has gone longest without one, among the skinners nearby
--
-- Group messages (players are told apart by GUID, since Forever's names can change spelling):
--   K:<ask>:<player>:<skill>:<class>:<last>:<seq>   "I skin" (skill 0: no longer); ask 1 wants answers
--   T:<corpse>:<skinner>:<proposer>:<seq>           "this corpse is <skinner>'s"
--   U:<corpse>:<skinner>:<seq>                      "I skinned it"
-- Whoever sees a corpse first gives it out. When two do so at once, everyone keeps the same one:
-- the lower seq, then the lower proposer GUID.
local _, ns = ...

local SKINNING_LINE = 393
local SKINNING_SPELL = 8613
local OPEN_AFTER = 60      -- seconds a corpse waits for its skinner before anyone may take it
local FORGET_AFTER = 600   -- seconds to remember a corpse
local LINGER = 1.5         -- seconds the banner stays after you look away

local me                   -- our GUID
local members = {}         -- [player GUID] = { name, class, skill }: the other skinners
local last = {}            -- [player GUID] = seq of their latest turn
local seq = 0
local corpses = {}         -- [corpse GUID] = { skinner, proposer, seq, time, seen, line, done }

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

-- Who gets this corpse: of the skinners here with enough skill, the one whose last turn is
-- furthest back. nil when we're the only skinner around.
local function NextSkinner(level)
	local units = GroupUnits()
	local here = { { id = me, skill = MySkill() } }
	for id, member in pairs(members) do
		local unit = units[id]
		if not unit or (Ask(UnitIsConnected, unit) ~= false and Ask(UnitIsVisible, unit) ~= false) then
			table.insert(here, { id = id, skill = member.skill })
		end
	end
	if #here < 2 then return nil end
	local able, needed = {}, SkillNeeded(level)
	for _, who in ipairs(here) do
		if who.skill >= needed then table.insert(able, who) end
	end
	if #able == 0 then able = here end
	table.sort(able, function(a, b)
		local la, lb = last[a.id] or 0, last[b.id] or 0
		if la ~= lb then return la < lb end
		return a.id < b.id
	end)
	return able[1].id
end

local function SendTurn(guid, c)
	ns.SendGroup(("T:%s:%s:%s:%d"):format(guid, c.skinner, c.proposer, c.seq))
end

-- Gives a corpse out, unless someone already did (and is still with us)
local function Assign(guid, level)
	local c = Corpse(guid)
	if c.done or (c.skinner and Known(c.skinner)) then return c end
	c.skinner = NextSkinner(level)
	if c.skinner then
		c.proposer, c.seq, c.time = me, seq + 1, GetTime()
		Bump(c.skinner, c.seq)
		SendTurn(guid, c)
	end
	return c
end

local function OnTurn(guid, skinner, proposer, n)
	Bump(skinner, n)
	local c = Corpse(guid)
	if c.skinner and Known(c.skinner) then
		if c.seq < n or (c.seq == n and c.proposer < proposer) then
			SendTurn(guid, c)   -- they missed ours (a /reload, or both at once): ours stands
			return
		elseif c.seq == n and c.proposer == proposer then
			return
		end
	end
	-- Swapping one live turn for another keeps its clock; a turn whose skinner left starts over
	c.time = c.skinner and Known(c.skinner) and c.time or GetTime()
	c.skinner, c.proposer, c.seq = skinner, proposer, n
end

local function MarkSkinned(guid)
	local c = Corpse(guid)
	if c.done then return end
	c.done = true
	local npc = NpcID(guid)
	if npc then ns.db.skinnable[npc] = true end
	if next(members) == nil then return end
	-- Taking your own turn was already counted when the corpse was given to you
	local n = c.skinner == me and c.seq or seq + 1
	Bump(me, n)
	ns.SendGroup(("U:%s:%s:%d"):format(guid, me, n))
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
	if skill == 0 and not told then return end
	local _, class = UnitClass("player")
	local key = skill .. ":" .. (class or "")
	if key == told and not force then return end
	told = skill > 0 and key or nil
	ns.SendGroup(("K:%d:%s:%s:%d:%d"):format(ask and 1 or 0, me, key, last[me] or 0, seq))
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
	elseif kind == "T" then
		local guid, skinner, proposer, n = rest:match("^([^:]+):([^:]+):([^:]+):(%d+)$")
		if guid then OnTurn(guid, skinner, proposer, tonumber(n)) end
	elseif kind == "U" then
		local guid, skinner, n = rest:match("^([^:]+):([^:]+):(%d+)$")
		if guid and skinner ~= me then
			Corpse(guid).done = true
			local npc = NpcID(guid)
			if npc then ns.db.skinnable[npc] = true end
			Bump(skinner, tonumber(n))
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

local GREEN, RED, BLUE = { 0.13, 1, 0.13 }, { 1, 0.3, 0.2 }, { 0.4, 0.73, 1 }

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
	if not c.skinner then return false end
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
