-- BagBuddy: whose turn it is to skin. When two or more skinners in the group run BagBuddy, a
-- banner on screen says who skins the corpse you're targeting or pointing at. The game itself lets
-- anyone skin a looted corpse, so the turns are an agreement between the BagBuddies:
--   Free For All          anyone
--   every other loot rule turns: whoever has gone longest without one, among the skinners nearby
--
-- Turns belong to players, not to corpses. Forever scrambles creature GUIDs differently for every
-- player (1.60.1, against layer detection), so two BagBuddies can't tell whether they mean the same
-- corpse. Instead there is one queue: whoever is first skins next, whichever corpse that is, and
-- goes to the back when they've skinned. Creature GUIDs must never be sent or compared.
--
-- One BagBuddy keeps the queue for everyone (the "keeper": the skinner online with the lowest
-- player GUID). To keep two banners from contradicting each other:
--   - the others only show a queue they heard within FRESH seconds, and say they're checking otherwise
--   - after a change, the keeper shows nothing new until the others confirm it, or until what they
--     knew before is too old for them to show
--
-- Messages to the group, on a prefix of their own so bag data can't hold them up. Players are told
-- apart by GUID (those are the same for everyone), since Forever's names can change spelling:
--   K:<ask>:<player>:<skill>:<class>:<last>:<seq>  "I skin" (skill 0: no longer); ask 1 wants answers
--   Q:<keeper>:<level>:<looted>                    "whose turn?", looking at a corpse of this level
--   S:<keeper>:<version>:<token>:<player>=<skill>=<last>,...   the queue; token is the last U in it
--   A:<keeper>:<player>:<version>                  "got it"
--   U:<player>:<token>                             "I skinned one"; repeated until an S has the token
local _, ns = ...

local SKINNING_LINE = 393
local SKINNING_SPELL = 8613
local PASS_AFTER = 60      -- seconds a looted corpse waits for its skinner before the turn passes on
local LOOK_GAP = 15        -- seconds without anyone looking at one that start that wait over
local FORGET_AFTER = 600   -- seconds to remember a corpse
local LINGER = 1.5         -- seconds the banner stays after you look away
local FRESH = 10           -- seconds the others may show a queue after hearing it
local RECHECK = 4          -- seconds before asking again while looking at a corpse
local RETRY = 1.5          -- seconds between tries of a message that wants an answer
local HEARTBEAT = 30       -- seconds between "I skin" messages, in case one was missed
local MAX_SKINNERS = 6     -- in one S message, which holds 255 characters

local me                   -- our GUID
local members = {}         -- [player GUID] = { name, class, skill }: the other skinners
local last = {}            -- [player GUID] = seq of their latest turn
local seq = 0
local corpses = {}         -- [corpse GUID] = { seen, line, done }: ours alone, never shared

-- The queue as last sent (keeper) or heard (everyone else): list = { { id, skill, last }, ... }
local queue = { list = {} }  -- also: from, version, text, heard
local waiting = nil        -- keeper: { [player GUID] = true } still to confirm, and `until_`, `sent`
local handled = {}         -- keeper: [player GUID] = token of their latest U
local lastToken = "-"
local look = {}            -- keeper: { start, latest }: how long a looted corpse has been waiting
local asked = 0            -- when we last sent a Q
local skinned = nil        -- { token, sent, start }: our U the keeper hasn't confirmed
local skinCount = 0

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

-- The skinner whose BagBuddy keeps the queue: the lowest GUID among those online
local function Keeper()
	local units = GroupUnits()
	local keeper = me
	for id in pairs(members) do
		local unit = units[id]
		if id < keeper and not (unit and Ask(UnitIsConnected, unit) == false) then keeper = id end
	end
	return keeper
end

-- Whether a player is close enough to skin what we're looking at
local function Near(id, units)
	if id == me then return true end
	local unit = units[id]
	return not unit or (Ask(UnitIsConnected, unit) ~= false and Ask(UnitIsVisible, unit) ~= false)
end

-- Whose turn the queue says it is for a corpse of this level, among the skinners near us with
-- enough skill for it. nil when we're the only skinner around.
local function First(level)
	local units, here, able = GroupUnits(), {}, {}
	local needed = SkillNeeded(level)
	for _, who in ipairs(queue.list) do
		if Near(who.id, units) then
			table.insert(here, who)
			if who.skill >= needed then table.insert(able, who) end
		end
	end
	if #here < 2 then return nil end
	return (able[1] or here[1]).id
end

local function SortQueue(list)
	table.sort(list, function(a, b)
		if a.last ~= b.last then return a.last < b.last end
		return a.id < b.id
	end)
end

local function SendQueue()
	ns.SendSkin(("S:%s:%d:%s:%s"):format(me, queue.version, lastToken, queue.text))
end

-- Keeper: works the queue out again and, when it changed, sends it and waits for the others
local function Publish()
	local list = { { id = me, skill = MySkill(), last = last[me] or 0 } }
	for id, member in pairs(members) do
		table.insert(list, { id = id, skill = member.skill, last = last[id] or 0 })
	end
	SortQueue(list)
	while #list > MAX_SKINNERS do table.remove(list) end
	local parts = {}
	for _, who in ipairs(list) do table.insert(parts, ("%s=%d=%d"):format(who.id, who.skill, who.last)) end
	local text = table.concat(parts, ",")
	if queue.from == me and queue.text == text then return end
	local now = GetTime()
	queue = { from = me, version = (queue.version or 0) + 1, text = text, list = list }
	waiting = { players = {}, sent = now, until_ = now + FRESH + 2 }
	for id in pairs(members) do waiting.players[id] = true end
	look = {}
	SendQueue()
end

-- Keeper: sends a player to the back of the queue
local function Moved(player)
	Bump(player, seq + 1)
	Publish()
end

-- Keeper: someone is looking at a corpse. A looted one that keeps waiting passes the turn on.
local function Looking(level, looted)
	if not looted or FreeForAll() then return end
	local now = GetTime()
	if not look.latest or now - look.latest > LOOK_GAP then look.start = now end
	look.latest = now
	if now - look.start > PASS_AFTER then
		local holder = First(level)
		if holder then Moved(holder) end
	end
end

-- Whether what we know is good to show now. Asks the keeper when it isn't, or soon won't be.
local function Settled(level, looted)
	local now = GetTime()
	local keeper = Keeper()
	if keeper == me then
		if queue.from ~= me then Publish() end
		Looking(level, looted)
		return waiting == nil
	end
	local good = queue.from == keeper and queue.heard and not skinned
	local age = good and now - queue.heard or math.huge
	if age > RECHECK and now - asked >= RETRY then
		asked = now
		ns.SendSkin(("Q:%s:%d:%d"):format(keeper, level or 0, looted and 1 or 0))
	end
	return age < FRESH
end

-- Sends again what hasn't been confirmed yet
local function Retry()
	local now = GetTime()
	if waiting then
		local units = GroupUnits()
		for id in pairs(waiting.players) do
			local unit = units[id]
			if not members[id] or (unit and Ask(UnitIsConnected, unit) == false) then waiting.players[id] = nil end
		end
		if next(waiting.players) == nil or now >= waiting.until_ then
			waiting = nil
		elseif now - waiting.sent >= RETRY then
			waiting.sent = now
			SendQueue()
		end
	end
	if skinned then
		if now - skinned.start > 30 then
			skinned = nil
		elseif now - skinned.sent >= RETRY then
			skinned.sent = now
			ns.SendSkin(("U:%s:%s"):format(me, skinned.token))
		end
	end
end

local function MarkSkinned(guid)
	local c = Corpse(guid)
	if c.done then return end
	c.done = true
	local npc = NpcID(guid)
	if npc then ns.db.skinnable[npc] = true end
	if next(members) == nil then return end
	if Keeper() == me then return Moved(me) end
	skinCount = skinCount + 1
	local now = GetTime()
	skinned = { token = ns.session .. "." .. skinCount, sent = now, start = now }
	ns.SendSkin(("U:%s:%s"):format(me, skinned.token))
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
		if Keeper() == me and next(members) then Publish() end
	elseif kind == "Q" then
		local keeper, level, looted = rest:match("^([^:]+):(%-?%d+):(%d)$")
		if keeper ~= me then return end
		-- Not the keeper after all: we disagree about who is here. Compare notes; they'll ask again.
		if Keeper() ~= me or next(members) == nil then return Announce(true, true) end
		local version = queue.from == me and queue.version
		if queue.from ~= me then Publish() end
		Looking(tonumber(level), looted == "1")
		if queue.version == version then SendQueue() end   -- a new one was already sent
	elseif kind == "S" then
		local keeper, version, token, text = rest:match("^([^:]+):(%d+):([^:]+):(.+)$")
		if not keeper or keeper == me then return end
		if keeper ~= Keeper() then
			if not members[keeper] then Announce(true, true) end
			return
		end
		local list = {}
		for id, skill, theirLast in text:gmatch("([^=,]+)=(%d+)=(%d+)") do
			table.insert(list, { id = id, skill = tonumber(skill), last = tonumber(theirLast) })
			Bump(id, tonumber(theirLast))
		end
		queue = { from = keeper, version = tonumber(version), text = text, list = list, heard = GetTime() }
		waiting = nil
		if skinned and skinned.token == token then skinned = nil end
		ns.SendSkin(("A:%s:%s:%s"):format(keeper, me, version))
	elseif kind == "A" then
		local keeper, id, version = rest:match("^([^:]+):([^:]+):(%d+)$")
		if keeper == me and waiting and tonumber(version) == queue.version then
			waiting.players[id] = nil
			if next(waiting.players) == nil then waiting = nil end
		end
	elseif kind == "U" then
		local id, token = rest:match("^([^:]+):([^:]+)$")
		if not id or id == me or Keeper() ~= me or not members[id] then return end
		lastToken = token
		if handled[id] == token then
			SendQueue()   -- they missed our answer
		else
			handled[id] = token
			Moved(id)
		end
	end
end

local rosterTimer
local function RosterChanged()
	if not IsInGroup() then
		wipe(members); wipe(last); wipe(corpses); wipe(handled)
		seq, told, queue, waiting, skinned, look = 0, nil, { list = {} }, nil, nil, {}
		return
	end
	local units, complete = GroupUnits()
	if complete then
		for id in pairs(members) do
			if not units[id] then members[id] = nil end
		end
		if me and next(members) and Keeper() == me then Publish() end
	end
	if rosterTimer then return end
	rosterTimer = C_Timer.NewTimer(2, function()
		rosterTimer = nil
		Announce(true, true)
	end)
end
ns.On("GROUP_ROSTER_UPDATE", RosterChanged)
ns.On("SKILL_LINES_CHANGED", function()
	Announce(false)
	if me and told and next(members) and Keeper() == me then Publish() end
end)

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

local banner, moving, shownUntil, unsettled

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
	local c = Corpse(guid)
	c.line = line or c.line
	local level = Ask(UnitLevel, unit)
	if not Settled(level, line) then
		-- Take an old answer down at once; say we're checking only if it takes a moment
		local units, near = GroupUnits(), false
		for id in pairs(members) do near = near or Near(id, units) end
		if not near then return false end
		unsettled = unsettled or GetTime()
		if GetTime() - unsettled > 0.4 then
			Show(GRAY, "Checking whose turn...", name .. hint)
		elseif banner then
			banner:Hide()
		end
		return true
	end
	unsettled = nil
	local first = First(level)
	if not first then return false end
	if first == me then
		Show(GREEN, "Your turn to skin", name .. hint)
	else
		local who = members[first]
		if not who then return false end
		Show(RED, ns.ClassColor(who.class) .. who.name .. "|r skins next", name .. hint .. " |cff999999- leave it for them|r")
	end
	return true
end

local function Tick()
	Retry()
	if moving then return end
	if ns.db.skinning and me and next(members) and told and IsInGroup() then
		if ShowFor("mouseover") or ShowFor("target") then return end
		unsettled = nil
		-- The turn may have moved on since the banner went up, or the corpse was just skinned
		local guid = CorpseOf("target")
		if waiting or skinned or (guid and corpses[guid] and corpses[guid].done) then shownUntil = 0 end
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
