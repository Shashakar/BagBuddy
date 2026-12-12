-- BagBuddy: the window. Pick a buddy, see what they wear and carry, or which of your own items
-- would be upgrades for them.
local _, ns = ...

local WIDTH, HEIGHT = 500, 560          -- first-time size; drag the corner to resize
local MIN_W, MIN_H, MAX_W, MAX_H = 420, 240, 900, 1100
local HEADER, TABS, FOOTER = 28, 26, 20
local SIZE, GAP, PER_ROW = 34, 4, 11

local SLOT_NAMES = { "Head", "Neck", "Shoulder", "Shirt", "Chest", "Waist", "Legs", "Feet", "Wrist", "Hands",
	"Ring", "Ring", "Trinket", "Trinket", "Back", "Main Hand", "Off Hand", "Ranged", "Tabard" }
local SLOT_ORDER = { 1, 2, 3, 15, 5, 9, 10, 6, 7, 8, 11, 12, 13, 14, 16, 17, 18, 4, 19 }

local frame, scroll, content, title, footer, search, modeButtons, emptyText, summary, collapseButton
local peerButtons, itemButtons, rows, labels, recipeRows, questRows = {}, {}, {}, {}, {}, {}
local selected, mode = nil, "theirs"

---------------------------------------------------------------------------
-- Pieces
---------------------------------------------------------------------------

local function InsertLink(link)
	if not link then return end
	if ChatEdit_InsertLink then
		pcall(ChatEdit_InsertLink, link)
	elseif ChatFrameUtil and ChatFrameUtil.InsertLink then
		pcall(ChatFrameUtil.InsertLink, link)
	end
end

local function SetArrow(button)
	local arrow = button:CreateTexture(nil, "OVERLAY", nil, 2)
	arrow:SetSize(14, 14)
	arrow:SetPoint("TOPLEFT", -2, 2)
	local ok, set = pcall(arrow.SetAtlas, arrow, "bags-greenarrow")
	if not ok or set == false then
		arrow:Hide()
		arrow = button:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
		arrow:SetPoint("TOPLEFT", 1, -1)
		arrow:SetText("|cff20ff20+|r")
	end
	button.arrow = arrow
end

local function ItemButton(i)
	local button = itemButtons[i]
	if button then return button end
	button = CreateFrame("Button", nil, content)
	button:SetFrameLevel(content:GetFrameLevel() + 3)
	button:SetSize(SIZE, SIZE)
	button.bg = button:CreateTexture(nil, "BACKGROUND")
	button.bg:SetAllPoints()
	button.bg:SetColorTexture(0, 0, 0, 0.5)
	button.icon = button:CreateTexture(nil, "ARTWORK")
	button.icon:SetPoint("TOPLEFT", 2, -2)
	button.icon:SetPoint("BOTTOMRIGHT", -2, 2)
	button.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
	button.border = button:CreateTexture(nil, "OVERLAY")
	button.border:SetAllPoints()
	button.border:SetTexture("Interface\\Buttons\\WHITE8x8")
	button.border:SetDrawLayer("BORDER")
	button.count = button:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
	button.count:SetPoint("BOTTOMRIGHT", -2, 2)
	SetArrow(button)
	button:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
	button:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		if self.item then
			GameTooltip:SetHyperlink(self.item)
			if self.bound then GameTooltip:AddLine("|cffff8080Soulbound to " .. (self.boundTo or "them") .. "|r") end
			if self.wear then
				local color = self.wear == 0 and "|cffff2020" or (self.wear < 25 and "|cffff8c00" or "|cffffffff")
				GameTooltip:AddLine(("Their durability: %s%d%%|r"):format(color, self.wear))
			end
		elseif self.slotName then
			GameTooltip:SetText(self.slotName)
			GameTooltip:AddLine("Empty", 0.6, 0.6, 0.6)
		end
		GameTooltip:Show()
	end)
	button:SetScript("OnLeave", function() GameTooltip:Hide() end)
	button:SetScript("OnClick", function(self)
		if self.item and IsModifiedClick and IsModifiedClick("CHATLINK") then
			local itemInfo = ns.ItemInfo(self.item)
			InsertLink(itemInfo and itemInfo.link)
		end
	end)
	itemButtons[i] = button
	return button
end

-- Fills a button with an item (or an empty slot) and dims it when it doesn't match the search
local function ShowItem(button, item, count, opts)
	opts = opts or {}
	button.item, button.slotName, button.bound, button.boundTo = item, opts.slotName, opts.bound, opts.boundTo
	if item then
		button.icon:SetTexture(ns.ItemIcon(item))
		local itemInfo = ns.ItemInfo(item)
		local r, g, b = 0.3, 0.3, 0.3
		if itemInfo and itemInfo.quality and itemInfo.quality > 1 and C_Item.GetItemQualityColor then
			r, g, b = C_Item.GetItemQualityColor(itemInfo.quality)
		end
		button.border:SetVertexColor(r, g, b, 1)
		button.border:Show()
	else
		button.icon:SetTexture(opts.emptyTexture)
		button.icon:SetDesaturated(not opts.emptyBag)
		button.border:SetVertexColor(0.45, 0.45, 0.45, 1)
		button.border:SetShown(opts.emptyBag and true or false)
	end
	if item then button.icon:SetDesaturated(false) end
	button:SetSize(opts.size or SIZE, opts.size or SIZE)
	button.wear = opts.wear
	if opts.wear and opts.wear < 25 then
		-- Broken or nearly: red or orange, like the game's armor figure
		if opts.wear == 0 then button.border:SetVertexColor(1, 0.1, 0.1, 1) else button.border:SetVertexColor(1, 0.55, 0, 1) end
		button.border:Show()
	end
	button.count:SetText(count and count > 1 and count or "")
	button.arrow:SetShown(opts.upgrade and true or false)
	button:SetAlpha(opts.dim and 0.25 or 1)
	button:Show()
end

local function Label(i, text, y, x, font)
	local label = labels[i]
	if not label then
		if not content.labelLayer then
			-- Above the bag panel and the item buttons
			content.labelLayer = CreateFrame("Frame", nil, content)
			content.labelLayer:SetAllPoints()
			content.labelLayer:SetFrameLevel(content:GetFrameLevel() + 5)
		end
		label = content.labelLayer:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		labels[i] = label
	end
	label:SetFontObject(font or "GameFontNormal")
	label:SetWidth(0)
	label:SetWordWrap(true)
	label:ClearAllPoints()
	label:SetPoint("TOPLEFT", x or 4, y)
	label:SetJustifyH("LEFT")
	label:SetText(text)
	label:Show()
	return y - 18, label
end

local function Row(i)
	local row = rows[i]
	if row then return row end
	row = CreateFrame("Frame", nil, content)
	row:SetSize(200, SIZE)
	row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	row.text:SetPoint("LEFT", SIZE + 8, 0)
	row.text:SetPoint("RIGHT", 0, 0)
	row.text:SetJustifyH("LEFT")
	rows[i] = row
	return row
end

local function Matches(item)
	local text = search and search:GetText() or ""
	if text == "" then return true end
	local itemInfo = ns.ItemInfo(item)
	if not itemInfo then return true end
	return itemInfo.name:lower():find(text:lower(), 1, true) ~= nil
end

---------------------------------------------------------------------------
-- Drawing
---------------------------------------------------------------------------

local function HideAll()
	for _, r in ipairs(recipeRows) do r:Hide() end
	for _, r in ipairs(questRows) do r:Hide() end
	if content.bagPanel then content.bagPanel:Hide() end
	for _, b in ipairs(itemButtons) do b:Hide() end
	for _, r in ipairs(rows) do r:Hide() end
	for _, l in ipairs(labels) do l:Hide() end
end

local function Grid(startIndex, y, count, place)
	for n = 1, count do
		local button = ItemButton(startIndex + n - 1)
		button:ClearAllPoints()
		button:SetPoint("TOPLEFT", 4 + ((n - 1) % PER_ROW) * (SIZE + GAP), y - math.floor((n - 1) / PER_ROW) * (SIZE + GAP))
		place(button, n)
	end
	return y - math.ceil(count / PER_ROW) * (SIZE + GAP) - 6
end

-- The character window's layout: slot, column (1 left, 2 right, 3 bottom row), row
local PAPERDOLL = {
	{ 1, 1, 1, "HeadSlot" }, { 2, 1, 2, "NeckSlot" }, { 3, 1, 3, "ShoulderSlot" }, { 15, 1, 4, "BackSlot" },
	{ 5, 1, 5, "ChestSlot" }, { 4, 1, 6, "ShirtSlot" }, { 19, 1, 7, "TabardSlot" }, { 9, 1, 8, "WristSlot" },
	{ 10, 2, 1, "HandsSlot" }, { 6, 2, 2, "WaistSlot" }, { 7, 2, 3, "LegsSlot" }, { 8, 2, 4, "FeetSlot" },
	{ 11, 2, 5, "Finger0Slot" }, { 12, 2, 6, "Finger1Slot" }, { 13, 2, 7, "Trinket0Slot" }, { 14, 2, 8, "Trinket1Slot" },
	{ 16, 3, 1, "MainHandSlot" }, { 17, 3, 2, "SecondaryHandSlot" }, { 18, 3, 3, "RangedSlot" },
}

local slotTextures = {}
local function SlotTexture(slotName)
	if slotTextures[slotName] == nil then
		local ok, _, texture = pcall(GetInventorySlotInfo, slotName)
		slotTextures[slotName] = ok and texture or false
	end
	return slotTextures[slotName] or nil
end

local function BagName(container)
	if container.merged then return "All bags |cffff9933(they need BagBuddy 1.1 to show each bag)|r" end
	if container.bag == 0 then return "Backpack" end
	local bagInfo = container.item and ns.ItemInfo(container.item)
	if bagInfo then return bagInfo.name end
	if container.bag == 5 then return "Reagent Bag" end
	return "Bag " .. container.bag
end

local function AverageItemLevel(snap)
	local total, count = 0, 0
	for slot, item in pairs(snap.equip) do
		if slot ~= 4 and slot ~= 19 then
			local itemInfo = ns.ItemInfo(item)
			if itemInfo then total, count = total + itemInfo.ilvl, count + 1 end
		end
	end
	return count > 0 and total / count or nil
end

local function DrawTheirs(key)
	local snap = ns.db.peers[key].snap
	local name = ns.Short(key)
	local width = content:GetWidth()
	local step = SIZE + GAP
	local nButton, nLabel = 0, 0
	local function NextButton() nButton = nButton + 1; return ItemButton(nButton) end
	local function NextLabel(...) nLabel = nLabel + 1; return Label(nLabel, ...) end

	-- Character window: two columns of slots, weapons along the bottom, who they are between
	for _, place in ipairs(PAPERDOLL) do
		local slot, column, row, slotName = place[1], place[2], place[3], place[4]
		local x, y
		if column == 1 then
			x, y = 4, -4 - (row - 1) * step
		elseif column == 2 then
			x, y = width - SIZE - 4, -4 - (row - 1) * step
		else
			x, y = width / 2 - (3 * step - GAP) / 2 + (row - 1) * step, -4 - 8 * step - 4
		end
		local button = NextButton()
		button:ClearAllPoints()
		button:SetPoint("TOPLEFT", x, y)
		local item = snap.equip[slot]
		local wear = item and snap.dura and snap.dura[slot]
		ShowItem(button, item, 1, { slotName = SLOT_NAMES[slot], emptyTexture = SlotTexture(slotName),
			dim = item and not Matches(item), wear = wear })
	end
	local cx = SIZE + 20
	local y = -24
	local _, label = NextLabel(ns.ClassColor(snap.class) .. name .. "|r", y, cx, "GameFontNormalHuge")
	y = y - 30
	y = NextLabel(("Level %d %s"):format(snap.level or 0, ns.ClassName(snap.class)), y, cx, "GameFontHighlight")
	y = NextLabel("|cff999999" .. ns.RoleName(key) .. "|r", y, cx, "GameFontHighlightSmall")
	y = y - 10
	local ilvl = AverageItemLevel(snap)
	if ilvl then y = NextLabel(("Average item level |cffffffff%.1f|r"):format(ilvl), y, cx, "GameFontNormalSmall") end
	y = NextLabel("Gold " .. ns.Money(snap.money), y, cx, "GameFontNormalSmall")
	y = NextLabel(("Bag space |cffffffff%d of %d free|r"):format(snap.free or 0, snap.total or 0), y, cx, "GameFontNormalSmall")
	y = NextLabel("|cff999999Updated " .. ns.Ago(ns.db.peers[key].time) .. "|r", y, cx, "GameFontHighlightSmall")

	-- Gear checkup: what needs fixing, in a few words
	y = y - 10
	local function Wrapped(text)
		local _, l = NextLabel(text, y, cx, "GameFontHighlightSmall")
		l:SetWidth(width - 2 * cx)
		y = y - math.max(14, l:GetStringHeight() + 4)
	end
	local issues = 0
	if snap.dura then
		local broken, low = {}, {}
		for _, place in ipairs(PAPERDOLL) do
			local pct = snap.dura[place[1]]
			if pct == 0 then table.insert(broken, SLOT_NAMES[place[1]])
			elseif pct and pct < 25 then table.insert(low, ("%s %d%%"):format(SLOT_NAMES[place[1]], pct)) end
		end
		if #broken > 0 then Wrapped("|cffff2020Broken:|r " .. table.concat(broken, ", ")); issues = issues + 1 end
		if #low > 0 then Wrapped("|cffff8c00Needs repair:|r " .. table.concat(low, ", ")); issues = issues + 1 end
		local empty = {}
		for _, place in ipairs(PAPERDOLL) do
			local slot = place[1]
			if slot ~= 4 and slot ~= 19 and not snap.equip[slot] then
				if not (slot == 17 and snap.equip[16] and ns.ItemInfo(snap.equip[16])
					and ns.ItemInfo(snap.equip[16]).equipLoc == "INVTYPE_2HWEAPON") then
					table.insert(empty, SLOT_NAMES[slot])
				end
			end
		end
		if #empty > 0 then Wrapped("|cffffd100Empty:|r " .. table.concat(empty, ", ")); issues = issues + 1 end
		if (snap.unspent or 0) > 0 then
			Wrapped(("|cffffd100%d unspent talent point%s|r"):format(snap.unspent, snap.unspent == 1 and "" or "s"))
			issues = issues + 1
		end
		if snap.unplaced and #snap.unplaced > 0 then
			local names = {}
			for _, id in ipairs(snap.unplaced) do
				local name, icon = ns.SpellName(id)
				table.insert(names, icon and ("|T%s:14|t %s"):format(icon, name) or name)
			end
			Wrapped("|cffffd100Not on action bars:|r " .. table.concat(names, ", "))
			issues = issues + 1
		end
		if issues == 0 then Wrapped("|cff20ff20Gear checkup: all good|r") end
	end
	local centerBottom = y

	-- Each bag with its slots, empty ones too, on a panel of their own
	y = math.min(-4 - 9 * step - 16, centerBottom - 12)
	local panelTop = y + 8
	local containers = snap.containers
	if not containers then
		local bags = snap.bags or {}
		containers = { { bag = 0, slots = math.max(#bags, snap.total or 0), contents = bags, merged = true } }
	end
	local perRow = math.floor((width - 4) / step)
	for _, container in ipairs(containers) do
		local free = 0
		for slot = 1, container.slots do
			if not container.contents[slot] then free = free + 1 end
		end
		if container.item then
			local bagButton = NextButton()
			bagButton:ClearAllPoints()
			bagButton:SetPoint("TOPLEFT", 4, y + 2)
			ShowItem(bagButton, container.item, 1, { size = 20 })
		end
		local tx = container.item and 30 or 4
		NextLabel(("%s  |cff999999%d slots, %d free|r"):format(BagName(container), container.slots, free), y - 2, tx)
		y = y - 24
		for slot = 1, container.slots do
			local button = NextButton()
			button:ClearAllPoints()
			button:SetPoint("TOPLEFT", 4 + ((slot - 1) % perRow) * step, y - math.floor((slot - 1) / perRow) * step)
			local entry = container.contents[slot]
			if entry then
				local result = ns.Compare(entry[1], key)
				ShowItem(button, entry[1], entry[2], {
					bound = entry[3], boundTo = name, dim = not Matches(entry[1]),
					upgrade = result and result.status == "upgrade" and not result.level,
				})
			else
				ShowItem(button, nil, nil, { emptyTexture = "Interface\\PaperDoll\\UI-Backpack-EmptySlot", emptyBag = true,
					dim = (search and search:GetText() or "") ~= "" })
			end
		end
		y = y - math.ceil(container.slots / perRow) * step - 10
	end
	if not content.bagPanel then
		local panel = CreateFrame("Frame", nil, content, BackdropTemplateMixin and "BackdropTemplate" or nil)
		panel:SetFrameLevel(content:GetFrameLevel() + 1)
		if panel.SetBackdrop then
			panel:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Buttons\\WHITE8x8", edgeSize = 1 })
			panel:SetBackdropColor(1, 1, 1, 0.03)
			panel:SetBackdropBorderColor(1, 1, 1, 0.1)
		else
			local bg = panel:CreateTexture(nil, "BACKGROUND")
			bg:SetAllPoints()
			bg:SetColorTexture(1, 1, 1, 0.03)
		end
		content.bagPanel = panel
	end
	local panel = content.bagPanel
	panel:ClearAllPoints()
	panel:SetPoint("TOPLEFT", -2, panelTop)
	panel:SetPoint("RIGHT", content, "RIGHT", 2, 0)
	panel:SetHeight(panelTop - y)
	panel:Show()
	content:SetHeight(-y + 10)
end

-- Items in my bags that would be upgrades for them, best first. Soulbound ones can't be handed
-- over, so they're no use to anyone else.
local function MyUpgrades(key, filtered)
	local mine = ns.ReadSelf()
	local list = {}
	for _, entry in ipairs(mine.bags) do
		local result = ns.Compare(entry[1], key)
		if not entry[3] and result and (result.status == "upgrade" or result.status == "pending")
			and (not filtered or Matches(entry[1])) then
			table.insert(list, { entry = entry, result = result })
		end
	end
	table.sort(list, function(a, b)
		return (a.result.percent or 1000) > (b.result.percent or 1000)
	end)
	return list
end

local function DrawMine(key)
	local list = MyUpgrades(key, true)
	local y = Label(1, ("Items in your bags that would be upgrades for %s"):format(ns.Short(key)), -4)
	if #list == 0 then
		y = Label(2, "|cff999999Nothing right now. Gear you pick up shows here when it would help them.|r", y)
	end
	for n, row in ipairs(list) do
		local frameRow = Row(n)
		frameRow:ClearAllPoints()
		frameRow:SetPoint("TOPLEFT", 4, y)
		frameRow:SetWidth(content:GetWidth() - 8)
		local button = ItemButton(n)
		button:ClearAllPoints()
		button:SetPoint("LEFT", frameRow, "LEFT", 0, 0)
		ShowItem(button, row.entry[1], row.entry[2], { bound = row.entry[3], boundTo = "you", upgrade = true })
		local itemInfo = ns.ItemInfo(row.entry[1])
		local text = ns.VerdictText(key, row.entry[1]) or ""
		text = text:gsub("^.-|r: ", "")
		frameRow.text:SetText((itemInfo and itemInfo.link or "...") .. "\n" .. text)
		frameRow:Show()
		y = y - SIZE - GAP
	end
	content:SetHeight(-y + 10)
end

local function QuestColor(level)
	if GetQuestDifficultyColor and level and level > 0 then
		local ok, c = pcall(GetQuestDifficultyColor, level)
		if ok and type(c) == "table" and c.r then
			return ("|cff%02x%02x%02x"):format(c.r * 255, c.g * 255, c.b * 255)
		end
	end
	return "|cffffd100"
end

local function QuestMatches(q)
	local text = search and search:GetText() or ""
	return text == "" or q.title:lower():find(text:lower(), 1, true) ~= nil
end

-- Addons can't open a browser, so show the Wowhead link in a box ready to copy (Ctrl+C)
local WOWHEAD = "https://www.wowhead.com/classic/quest=%d"
-- Never assign the StaticPopupDialogs global itself: that taints Blizzard code reading it
local LINK_POPUP = {
	text = "%s\n|cff999999Press Ctrl+C to copy, then paste it in your browser.|r",
	button1 = OKAY or "OK",
	hasEditBox = true,
	editBoxWidth = 320,
	OnShow = function(self, data)
		local box = self.editBox or self.EditBox or (self.GetEditBox and self:GetEditBox())
		if box then
			box:SetText(data or "")
			box:SetFocus()
			box:HighlightText()
		end
	end,
	EditBoxOnEscapePressed = function(box) box:GetParent():Hide() end,
	EditBoxOnEnterPressed = function(box) box:GetParent():Hide() end,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	preferredIndex = 3,
}
if StaticPopupDialogs then StaticPopupDialogs.BAGBUDDY_LINK = LINK_POPUP end

local function ShowQuestLink(id, title)
	local url = WOWHEAD:format(id)
	StaticPopup_Show("BAGBUDDY_LINK", title or ("Quest " .. id), nil, url)
end

-- One quest line, with an Ignore (or Unignore) button on the right. Click the line for its
-- Wowhead link.
local function QuestRow(i)
	local row = questRows[i]
	if row then return row end
	row = CreateFrame("Button", nil, content)
	row:SetFrameLevel(content:GetFrameLevel() + 3)
	row:SetHeight(18)
	row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
	row:SetScript("OnClick", function(self)
		if self.questID then ShowQuestLink(self.questID, self.title) end
	end)
	row:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(self.title or "")
		GameTooltip:AddLine("Click for its Wowhead link", 0.6, 0.6, 0.6)
		GameTooltip:Show()
	end)
	row:SetScript("OnLeave", function() GameTooltip:Hide() end)
	row.toggle = CreateFrame("Button", nil, row)
	row.toggle:SetSize(64, 16)
	row.toggle:SetPoint("RIGHT", -2, 0)
	row.toggle:SetNormalFontObject("GameFontDisableSmall")
	row.toggle:SetHighlightFontObject("GameFontHighlightSmall")
	row.toggle:SetText("ignore")
	row.toggle:GetFontString():SetJustifyH("RIGHT")
	row.toggle:GetFontString():SetPoint("RIGHT")
	row.toggle:SetScript("OnClick", function(self)
		local id = self:GetParent().questID
		if not id then return end
		ns.db.ignoredQuests[id] = not ns.db.ignoredQuests[id] or nil
		ns.RefreshViewer(true)
	end)
	row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	row.text:SetPoint("LEFT", 0, 0)
	row.text:SetPoint("RIGHT", row.toggle, "LEFT", -6, 0)
	row.text:SetJustifyH("LEFT")
	row.text:SetWordWrap(false)
	questRows[i] = row
	return row
end

local function DrawQuests(key)
	local snap = ns.db.peers[key].snap
	local name = ns.Short(key)
	local width = content:GetWidth() - 16
	local n, r = 0, 0
	local ignored = ns.db.ignoredQuests
	local function Line(text, y, x, font)
		n = n + 1
		local nextY, label = Label(n, text, y, x, font)
		label:SetWidth(width - (x or 4) + 4)
		label:SetWordWrap(false)
		return nextY
	end
	local function Quest(q, y, extra, toggleText)
		local text = ("%s[%s]|r %s"):format(QuestColor(q.level), q.level and q.level > 0 and q.level or "?", q.title)
		if extra then text = text .. "  " .. extra end
		if q.where then text = text .. "  |cff999999" .. q.where .. "|r" end
		r = r + 1
		local row = QuestRow(r)
		row.questID, row.title = q.id, q.title
		row.text:SetText(text)
		row.toggle:SetText(toggleText or "ignore")
		row:ClearAllPoints()
		row:SetPoint("TOPLEFT", 14, y + 2)
		row:SetWidth(width - 10)
		row:Show()
		return y - 18
	end
	local y = -4
	local theirs, mine = ns.CompareQuests(key)
	if not theirs then
		y = Line(("|cff999999%s's BagBuddy is too old to share quests. Send them version 1.2 or newer.|r"):format(name), y)
		content:SetHeight(-y + 10)
		return
	end
	local hidden = {}
	local function Section(header, list, extraFor)
		local visible = {}
		for _, q in ipairs(list) do
			if ignored[q.id] then table.insert(hidden, q) else table.insert(visible, q) end
		end
		y = Line(("%s  |cff999999(%d)|r"):format(header, #visible), y, 4, "GameFontNormalLarge") - 4
		local shown = 0
		for _, q in ipairs(visible) do
			if QuestMatches(q) then y = Quest(q, y, extraFor and extraFor(q)); shown = shown + 1 end
		end
		if shown == 0 then y = Line("|cff999999None.|r", y, 14) end
		y = y - 14
	end
	-- Quests done and waiting to be turned in come first, and only once
	local ready = ns.ReadyToTurnIn(key) or {}
	local isReady = {}
	for _, q in ipairs(ready) do isReady[q.id] = true end
	local rest = {}
	for _, q in ipairs(theirs) do
		if not isReady[q.id] then table.insert(rest, q) end
	end
	if #ready > 0 then
		Section(("|cff20ff20%s can turn in (you already did)|r"):format(name), ready)
	end
	Section(("Quests %s has that you don't"):format(name), rest)
	Section(("Your quests %s still needs"):format(name), mine, function(q)
		return q.tooLow and ("|cffff9933at level %d|r"):format(q.minLevel) or nil
	end)
	if #hidden > 0 then
		y = Line(("Ignored  |cff999999(%d)|r"):format(#hidden), y, 4, "GameFontNormal") - 2
		for _, q in ipairs(hidden) do
			if QuestMatches(q) then y = Quest(q, y, nil, "unignore") end
		end
		y = y - 10
	end
	if not LibQuestieDB then
		y = Line("|cff999999Install QuestieDB to see where each quest starts.|r", y, 4, "GameFontHighlightSmall")
	end
	content:SetHeight(-y + 10)
end

---------------------------------------------------------------------------
-- Professions
---------------------------------------------------------------------------

local function ItemName(id)
	local name = C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)
	if not name and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, id) end
	return name or ("item " .. id)
end

local function RecipeRow(i)
	local row = recipeRows[i]
	if row then return row end
	row = CreateFrame("Button", nil, content)
	row:SetFrameLevel(content:GetFrameLevel() + 3)
	row:SetHeight(16)
	row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
	row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	row.name:SetPoint("LEFT", 4, 0)
	row.name:SetJustifyH("LEFT")
	row.status = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	row.status:SetPoint("RIGHT", -4, 0)
	row.status:SetJustifyH("RIGHT")
	row.name:SetPoint("RIGHT", row.status, "LEFT", -8, 0)
	row:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		local r = self.recipe
		if r.out then GameTooltip:SetHyperlink("item:" .. r.out) else GameTooltip:SetText(r.name) end
		GameTooltip:AddLine(" ")
		GameTooltip:AddLine("Reagents in " .. (self.who or "their") .. " bags:")
		for _, reagent in ipairs(r.reagents) do
			local have = self.counts[reagent[1]] or 0
			local color = have >= reagent[2] and "|cff20ff20" or "|cffff4040"
			GameTooltip:AddDoubleLine(ItemName(reagent[1]), ("%s%d / %d|r"):format(color, have, reagent[2]), 1, 1, 1)
		end
		GameTooltip:Show()
	end)
	row:SetScript("OnLeave", function() GameTooltip:Hide() end)
	recipeRows[i] = row
	return row
end

local GATHERING = { Herbalism = true, Skinning = true, Fishing = true }

local function DrawProfessions(key)
	local peer = ns.db.peers[key]
	local snap = peer.snap
	local name = ns.Short(key)
	local width = content:GetWidth()
	local counts = ns.ItemCounts(snap)
	local text = search and search:GetText() or ""
	local n, nRow = 0, 0
	local function Line(t, y, x, font)
		n = n + 1
		return (Label(n, t, y, x, font))
	end
	local y = -4
	local recipes = peer.recipes or {}
	local order, seen = {}, {}
	for _, skill in ipairs(snap.skills or {}) do
		table.insert(order, { skill[1], skill[2], skill[3] })
		seen[skill[1]] = true
	end
	for profName in pairs(recipes) do
		if not seen[profName] then table.insert(order, { profName }) end
	end
	if #order == 0 then
		y = Line(("|cff999999No professions from %s yet. They need BagBuddy 1.3 or newer.|r"):format(name), y)
	end
	for _, prof in ipairs(order) do
		local profName, rank, max = prof[1], prof[2], prof[3]
		local header = profName
		if rank then header = ("%s  |cffffffff%d / %d|r"):format(profName, rank, max or 0) end
		y = Line(header, y, 4, "GameFontNormalLarge") - 2
		local data = recipes[profName]
		if data and #data.list > 0 then
			local list, makeable = {}, 0
			for _, r in ipairs(data.list) do
				local times, missing = ns.CanMake(r, counts)
				if times > 0 then makeable = makeable + 1 end
				if text == "" or r.name:lower():find(text:lower(), 1, true) then
					table.insert(list, { r = r, times = times, missing = missing })
				end
			end
			table.sort(list, function(a, b)
				if (a.r.diff or 3) ~= (b.r.diff or 3) then return (a.r.diff or 3) < (b.r.diff or 3) end
				return a.r.name < b.r.name
			end)
			y = Line(("|cff999999%d recipes, %d %s can make now. Recipes updated %s.|r"):format(#data.list, makeable, name,
				ns.Ago(data.time)), y, 8, "GameFontHighlightSmall") - 2
			for _, entry in ipairs(list) do
				nRow = nRow + 1
				local row = RecipeRow(nRow)
				row:ClearAllPoints()
				row:SetPoint("TOPLEFT", 4, y)
				row:SetWidth(width - 8)
				row.recipe, row.counts, row.who = entry.r, counts, name .. "'s"
				row.name:SetText(ns.RecipeColor(entry.r.diff) .. entry.r.name .. "|r")
				if entry.times > 0 then
					row.status:SetText(("|cff20ff20can make %d|r"):format(entry.times))
				elseif #entry.r.reagents == 0 then
					row.status:SetText("")
				else
					local first = entry.missing[1]
					local more = #entry.missing > 1 and (" +%d more"):format(#entry.missing - 1) or ""
					row.status:SetText(("|cff999999needs %d %s%s|r"):format(first[2], ItemName(first[1]), more))
				end
				row:Show()
				y = y - 16
			end
		elseif not GATHERING[profName] then
			y = Line(("|cff999999Recipes show up here once %s opens their %s window.|r"):format(name, profName), y, 8,
				"GameFontHighlightSmall")
		end
		y = y - 10
	end
	content:SetHeight(-y + 10)
end

---------------------------------------------------------------------------
-- Header (who), tabs (what), footer (when)
---------------------------------------------------------------------------

local TAB_ORDER = { "theirs", "mine", "quests", "professions" }
local TAB_NAMES = { theirs = "Gear & Bags", mine = "Upgrades", quests = "Quests", professions = "Professions" }

local function ClassRGB(class)
	local c = RAID_CLASS_COLORS and RAID_CLASS_COLORS[class or ""]
	if c then return c.r, c.g, c.b end
	return 0.4, 0.73, 1
end

-- A flat text button: a faint highlight on hover, an underline when it's the one picked
local function Flat(parent, font)
	local b = CreateFrame("Button", nil, parent)
	b:SetHeight(22)
	b.bg = b:CreateTexture(nil, "BACKGROUND")
	b.bg:SetAllPoints()
	b.bg:SetColorTexture(1, 1, 1, 0)
	local hl = b:CreateTexture(nil, "HIGHLIGHT")
	hl:SetAllPoints()
	hl:SetColorTexture(1, 1, 1, 0.07)
	b.line = b:CreateTexture(nil, "ARTWORK")
	b.line:SetHeight(2)
	b.line:SetPoint("BOTTOMLEFT", 4, 0)
	b.line:SetPoint("BOTTOMRIGHT", -4, 0)
	b.line:Hide()
	b.label = b:CreateFontString(nil, "OVERLAY", font or "GameFontNormal")
	b.label:SetPoint("CENTER", 0, 1)
	b.SetLabel = function(self, text)
		self.label:SetText(text)
		self:SetWidth(math.ceil(self.label:GetStringWidth()) + 18)
	end
	b.SetActive = function(self, on, r, g, bl)
		self.line:SetShown(on and true or false)
		self.line:SetColorTexture(r or 1, g or 0.82, bl or 0, 1)
		self.bg:SetColorTexture(1, 1, 1, on and 0.06 or 0)
	end
	return b
end

local function UpgradeCount(key)
	local n = 0
	for _, row in ipairs(MyUpgrades(key)) do
		if row.result.status == "upgrade" and not row.result.level then n = n + 1 end
	end
	return n
end

local function ReadyCount(key)
	local n = 0
	for _, q in ipairs(ns.ReadyToTurnIn(key) or {}) do
		if not ns.db.ignoredQuests[q.id] then n = n + 1 end
	end
	return n
end

-- One chip per buddy in the group, in their class color; the picked one is underlined
local function DrawPeers()
	local list = ns.PeerList()
	local valid = false
	for _, key in ipairs(list) do
		if key == selected then valid = true end
	end
	if not valid then selected = list[1] end
	local anchor = title
	for i, key in ipairs(list) do
		local chip = peerButtons[i]
		if not chip then
			chip = Flat(frame.header, "GameFontNormal")
			chip:SetScript("OnClick", function(self)
				selected = self.key
				scroll:SetVerticalScroll(0)
				ns.RefreshViewer(true)
			end)
			chip:SetScript("OnEnter", function(self)
				local peer = ns.db.peers[self.key]
				local snap = peer and peer.snap
				if not snap then return end
				GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
				GameTooltip:SetText(ns.ClassColor(snap.class) .. ns.Short(self.key) .. "|r")
				GameTooltip:AddLine(("Level %d %s, judged as %s"):format(snap.level or 0, ns.ClassName(snap.class),
					ns.RoleName(self.key)), 1, 1, 1)
				GameTooltip:AddLine("Updated " .. ns.Ago(peer.time), 0.6, 0.6, 0.6)
				GameTooltip:Show()
			end)
			chip:SetScript("OnLeave", function() GameTooltip:Hide() end)
			peerButtons[i] = chip
		end
		chip.key = key
		local snap = ns.db.peers[key].snap
		local r, g, b = ClassRGB(snap.class)
		chip:SetLabel(ns.Short(key))
		chip.label:SetTextColor(r, g, b)
		chip:SetActive(key == selected and #list > 1, r, g, b)
		chip:SetAlpha((key == selected or #list == 1) and 1 or 0.6)
		chip:ClearAllPoints()
		chip:SetPoint("LEFT", anchor, "RIGHT", anchor == title and 10 or 2, 0)
		chip:Show()
		anchor = chip
	end
	for i = #list + 1, #peerButtons do peerButtons[i]:Hide() end
	return #list, anchor
end

local function DrawTabs(upgrades, ready)
	local anchor
	for _, m in ipairs(TAB_ORDER) do
		local tab = modeButtons[m]
		local text = TAB_NAMES[m]
		if m == "mine" and upgrades > 0 then text = text .. ("  |cff20ff20%d|r"):format(upgrades) end
		if m == "quests" and ready > 0 then text = text .. ("  |cff20ff20%d|r"):format(ready) end
		tab:SetLabel(text)
		tab:SetActive(m == mode)
		if m == mode then tab.label:SetTextColor(1, 1, 1) else tab.label:SetTextColor(0.65, 0.65, 0.65) end
		tab:ClearAllPoints()
		if anchor then tab:SetPoint("LEFT", anchor, "RIGHT", 2, 0) else tab:SetPoint("LEFT", 6, 0) end
		anchor = tab
	end
end

local function Plural(n, word)
	return ("%d %s%s"):format(n, word, n == 1 and "" or "s")
end

local function Draw()
	if not frame or not frame:IsShown() then return end
	HideAll()
	content:SetWidth(math.max(100, scroll:GetWidth()))
	local count, lastChip = DrawPeers()
	local grouped = IsInGroup and IsInGroup()
	local upgrades = selected and UpgradeCount(selected) or 0
	local ready = selected and ReadyCount(selected) or 0

	-- The bar you see when the window is shrunk: what's worth a look, in a few words
	summary:ClearAllPoints()
	summary:SetPoint("LEFT", lastChip, "RIGHT", 10, 0)
	summary:SetPoint("RIGHT", collapseButton, "LEFT", -6, 0)
	if not grouped then
		summary:SetText("|cff999999not grouped|r")
	elseif count == 0 then
		summary:SetText("|cff999999no buddies in your group|r")
	else
		local parts = {}
		if upgrades > 0 then table.insert(parts, "|cff20ff20" .. Plural(upgrades, "upgrade") .. "|r") end
		if ready > 0 then table.insert(parts, "|cff20ff20" .. ready .. " to turn in|r") end
		summary:SetText(#parts > 0 and table.concat(parts, "  ") or "|cff999999nothing new|r")
	end
	summary:SetShown(ns.db.collapsed and true or false)
	if ns.db.collapsed then
		emptyText:Hide()
		return
	end

	if count == 0 then
		local saved = ns.SavedCount()
		if grouped then
			emptyText:SetText("No one in your group has shared their bags yet.\n\n|cff999999They need BagBuddy installed too. "
				.. "Their gear, bags and quests show up here a few seconds after you group.|r")
		else
			local text = "You're not in a group.\n\n|cff999999BagBuddy shows a buddy's gear, upgrades and quests "
				.. "(here and in tooltips) only while you're grouped with them."
			if saved > 0 then
				text = text .. (" You have bags saved for %s, so they show up as soon as you group, even before "
					.. "they log in again."):format(saved == 1 and "1 buddy" or (saved .. " buddies"))
			end
			emptyText:SetText(text .. "|r")
		end
		emptyText:Show()
		frame.tabs:Hide()
		scroll:Hide()
		footer:SetText("")
		content:SetHeight(10)
		return
	end
	emptyText:Hide()
	frame.tabs:Show()
	scroll:Show()
	DrawTabs(upgrades, ready)
	local peer = ns.db.peers[selected]
	local snap = peer.snap
	footer:SetText(("%sLevel %d %s|r  |cff999999%s, updated %s|r"):format(ns.ClassColor(snap.class), snap.level or 0,
		ns.ClassName(snap.class), ns.RoleName(selected), ns.Ago(peer.time)))
	if mode == "mine" then
		DrawMine(selected)
	elseif mode == "quests" then
		DrawQuests(selected)
	elseif mode == "professions" then
		DrawProfessions(selected)
	else
		DrawTheirs(selected)
	end
end

---------------------------------------------------------------------------
-- The frame: small, flat, movable, resizable, and it shrinks to a one-line bar
---------------------------------------------------------------------------

local grip

-- Keep the top-left corner where it is, so shrinking and growing don't move the window
local function SavePlace()
	local left, top = frame:GetLeft(), frame:GetTop()
	if not (left and top) then return end
	frame:ClearAllPoints()
	frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
	ns.db.pos = { left, top }
	if not ns.db.collapsed then ns.db.size = { frame:GetWidth(), frame:GetHeight() } end
end

local function SetBounds(minH)
	if frame.SetResizeBounds then
		frame:SetResizeBounds(MIN_W, minH, MAX_W, MAX_H)
	elseif frame.SetMinResize then
		frame:SetMinResize(MIN_W, minH)
		if frame.SetMaxResize then frame:SetMaxResize(MAX_W, MAX_H) end
	end
end

local function ApplyCollapsed()
	local c = ns.db.collapsed and true or false
	SetBounds(c and HEADER or MIN_H)
	frame.tabs:SetShown(not c)
	scroll:SetShown(not c)
	footer:SetShown(not c)
	grip:SetShown(not c)
	if c then emptyText:Hide() end
	collapseButton:SetLabel(c and "+" or "-")
	frame:SetHeight(c and HEADER or (ns.db.size and ns.db.size[2] or HEIGHT))
	ns.RefreshViewer(true)
end

local function Create()
	local f = CreateFrame("Frame", "BagBuddyFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
	frame = f
	if f.SetBackdrop then
		f:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Buttons\\WHITE8x8", edgeSize = 1 })
		f:SetBackdropColor(0.06, 0.06, 0.07, 0.94)
		f:SetBackdropBorderColor(0.28, 0.28, 0.32, 1)
	else
		local bg = f:CreateTexture(nil, "BACKGROUND")
		bg:SetAllPoints()
		bg:SetColorTexture(0.06, 0.06, 0.07, 0.94)
	end
	local size = ns.db.size
	f:SetSize(size and size[1] or WIDTH, size and size[2] or HEIGHT)
	-- Same layer as bags and the character window, and it comes to the front when clicked
	f:SetFrameStrata("MEDIUM")
	f:SetToplevel(true)
	f:SetClampedToScreen(true)
	f:SetMovable(true)
	f:SetResizable(true)
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", f.StartMoving)
	f:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		SavePlace()
	end)
	local pos = ns.db.pos
	if pos then f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", pos[1], pos[2]) else f:SetPoint("CENTER") end
	table.insert(UISpecialFrames, "BagBuddyFrame")

	-- Header: bag icon and name, a chip per buddy, then shrink and close
	local header = CreateFrame("Frame", nil, f)
	f.header = header
	header:SetPoint("TOPLEFT", 1, -1)
	header:SetPoint("TOPRIGHT", -1, -1)
	header:SetHeight(HEADER - 2)
	header:EnableMouse(true)
	header:RegisterForDrag("LeftButton")
	header:SetScript("OnDragStart", function() f:StartMoving() end)
	header:SetScript("OnDragStop", function()
		f:StopMovingOrSizing()
		SavePlace()
	end)
	local headerBg = header:CreateTexture(nil, "BACKGROUND")
	headerBg:SetAllPoints()
	headerBg:SetColorTexture(1, 1, 1, 0.04)

	local icon = header:CreateTexture(nil, "ARTWORK")
	icon:SetSize(16, 16)
	icon:SetPoint("LEFT", 7, 0)
	icon:SetTexture("Interface\\Icons\\INV_Misc_Bag_10")
	icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	title = header:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	title:SetPoint("LEFT", icon, "RIGHT", 5, 0)
	title:SetText("BagBuddy")
	title:SetTextColor(0.75, 0.68, 0.5)

	local close = Flat(header, "GameFontHighlight")
	close:SetLabel("x")
	close:SetWidth(24)
	close:SetPoint("RIGHT", -2, 0)
	close:SetScript("OnClick", function() f:Hide() end)
	close:SetScript("OnEnter", function(self) self.label:SetTextColor(1, 0.3, 0.3) end)
	close:SetScript("OnLeave", function(self) self.label:SetTextColor(1, 1, 1) end)

	collapseButton = Flat(header, "GameFontHighlight")
	collapseButton:SetLabel("-")
	collapseButton:SetWidth(24)
	collapseButton:SetPoint("RIGHT", close, "LEFT", 0, 0)
	collapseButton:SetScript("OnClick", function()
		SavePlace()
		ns.db.collapsed = not ns.db.collapsed or nil
		ApplyCollapsed()
	end)
	collapseButton:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
		GameTooltip:SetText(ns.db.collapsed and "Show the whole window" or "Shrink to a bar")
		if not ns.db.collapsed then
			GameTooltip:AddLine("The bar still tells you about new upgrades and turn-ins.", 0.6, 0.6, 0.6, true)
		end
		GameTooltip:Show()
	end)
	collapseButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

	summary = header:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	summary:SetJustifyH("LEFT")
	summary:SetWordWrap(false)

	-- Tabs and search
	local tabs = CreateFrame("Frame", nil, f)
	f.tabs = tabs
	tabs:SetPoint("TOPLEFT", 1, -HEADER)
	tabs:SetPoint("TOPRIGHT", -1, -HEADER)
	tabs:SetHeight(TABS)
	local rule = tabs:CreateTexture(nil, "BORDER")
	rule:SetHeight(1)
	rule:SetPoint("BOTTOMLEFT")
	rule:SetPoint("BOTTOMRIGHT")
	rule:SetColorTexture(1, 1, 1, 0.08)
	modeButtons = {}
	for _, m in ipairs(TAB_ORDER) do
		local tab = Flat(tabs, "GameFontNormalSmall")
		tab:SetScript("OnClick", function()
			mode = m
			ns.db.tab = m
			scroll:SetVerticalScroll(0)
			ns.RefreshViewer(true)
		end)
		modeButtons[m] = tab
	end

	search = CreateFrame("EditBox", nil, tabs, "InputBoxTemplate")
	search:SetSize(100, 18)
	search:SetPoint("RIGHT", -8, 0)
	search:SetAutoFocus(false)
	search:SetScript("OnTextChanged", function() ns.RefreshViewer(true) end)
	search:SetScript("OnEscapePressed", function(self)
		self:SetText("")
		self:ClearFocus()
	end)
	search:SetScript("OnEnterPressed", search.ClearFocus)
	local hint = search:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	hint:SetPoint("LEFT", 2, 0)
	hint:SetText("Search")
	search:HookScript("OnEditFocusGained", function() hint:Hide() end)
	search:HookScript("OnEditFocusLost", function(self) hint:SetShown(self:GetText() == "") end)

	-- The page
	local okScroll, s = pcall(CreateFrame, "ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
	local barRoom = 26
	if not okScroll then
		-- No scroll bar template: scroll with the mouse wheel
		s = CreateFrame("ScrollFrame", nil, f)
		barRoom = 8
		s:EnableMouseWheel(true)
		s:SetScript("OnMouseWheel", function(self, delta)
			local max = math.max(0, content:GetHeight() - self:GetHeight())
			self:SetVerticalScroll(math.min(max, math.max(0, self:GetVerticalScroll() - delta * 40)))
		end)
	end
	scroll = s
	scroll:SetPoint("TOPLEFT", 8, -(HEADER + TABS + 6))
	scroll:SetPoint("BOTTOMRIGHT", -barRoom, FOOTER + 2)
	content = CreateFrame("Frame", nil, scroll)
	content:SetSize(WIDTH - 8 - barRoom, 10)
	scroll:SetScrollChild(content)

	-- Footer: who they are and how fresh, and the resize corner
	footer = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	footer:SetPoint("BOTTOMLEFT", 9, 5)
	footer:SetPoint("RIGHT", -24, 0)
	footer:SetJustifyH("LEFT")
	footer:SetWordWrap(false)

	grip = CreateFrame("Button", nil, f)
	grip:SetSize(16, 16)
	grip:SetPoint("BOTTOMRIGHT", -2, 2)
	grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
	grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
	grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
	grip:SetScript("OnMouseDown", function()
		SavePlace()
		f:StartSizing("BOTTOMRIGHT")
	end)
	grip:SetScript("OnMouseUp", function()
		f:StopMovingOrSizing()
		SavePlace()
		ns.RefreshViewer(true)
	end)
	f:SetScript("OnSizeChanged", function()
		if content and scroll then content:SetWidth(math.max(100, scroll:GetWidth())) end
		ns.RefreshViewer()
	end)

	emptyText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	emptyText:SetPoint("TOPLEFT", 18, -(HEADER + 18))
	emptyText:SetPoint("RIGHT", -18, 0)
	emptyText:SetJustifyH("LEFT")
	emptyText:SetSpacing(4)

	mode = TAB_NAMES[ns.db.tab or ""] and ns.db.tab or "theirs"
	f:SetScript("OnShow", Draw)
	ApplyCollapsed()
end

local redraw = false
function ns.RefreshViewer(now)
	if not frame or not frame:IsShown() then return end
	if now then return Draw() end
	if redraw then return end
	redraw = true
	C_Timer.After(0.2, function()
		redraw = false
		Draw()
	end)
end

function ns.ToggleViewer()
	if not frame then
		Create()
		frame:Hide()
		frame:Show()
		return
	end
	frame:SetShown(not frame:IsShown())
end

-- Key Bindings > AddOns > BagBuddy
BINDING_HEADER_BAGBUDDY = "BagBuddy"
BINDING_NAME_BAGBUDDY_TOGGLE = "Show or hide BagBuddy"
function BagBuddy_Toggle()
	if ns.db then ns.ToggleViewer() end
end
