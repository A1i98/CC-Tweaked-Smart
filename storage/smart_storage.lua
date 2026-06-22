local VERSION = "3.0"
local CONFIG_FILE = "smart_storage_config"

local CONFIG = {
  scanCacheSeconds = 1.5,
  refreshIntervalSeconds = 2,
  defaultPageSize = 12,
  monitorTextScale = 0.5,
  dashboardTopItems = 8,
  monitorItemRows = 9,
  monitorInventoryRows = 9,
  monitorLocationRows = 6,
}

local state = {
  inventories = {},
  inventoryByName = {},
  items = {},
  itemByName = {},
  totalSlots = 0,
  usedSlots = 0,
  totalItems = 0,
  percent = 0,
  warnings = {},
  status = "Ready.",
  lastScanClock = nil,
  lastScanStamp = "never",
  displayNameCache = {},
  monitorName = nil,
  monitor = nil,
  running = true,
  config = nil,
  ui = {
    page = "dashboard",
    itemPage = 1,
    inventoryPage = 1,
    locationPage = 1,
    moveInventoryPage = 1,
    selectedItemName = nil,
    selectedDestinationName = nil,
    selectedSourceName = nil,
    amountModeIndex = 4,
    actionMode = "move",
    searchQuery = "",
    keyboardQuery = "",
    dumpSelectMode = "source",
    hotzones = {},
  },
}

local AMOUNT_MODES = {1, 16, 64, "all"}

local function defaultConfig()
  return {
    aliases = {},
    roles = {},
    sortRules = {},
  }
end

local function saveConfig()
  local handle = fs.open(CONFIG_FILE, "w")
  if not handle then
    setStatus("Cannot write config file.")
    return false
  end

  handle.write(textutils.serialize(state.config or defaultConfig()))
  handle.close()
  return true
end

local function loadConfig()
  if not fs.exists(CONFIG_FILE) then
    state.config = defaultConfig()
    return
  end

  local handle = fs.open(CONFIG_FILE, "r")
  if not handle then
    state.config = defaultConfig()
    return
  end

  local raw = handle.readAll()
  handle.close()
  local parsed = textutils.unserialize(raw)
  if type(parsed) ~= "table" then
    state.config = defaultConfig()
    return
  end

  parsed.aliases = type(parsed.aliases) == "table" and parsed.aliases or {}
  parsed.roles = type(parsed.roles) == "table" and parsed.roles or {}
  parsed.sortRules = type(parsed.sortRules) == "table" and parsed.sortRules or {}
  state.config = parsed
end

local function getAlias(name)
  return state.config and state.config.aliases[name] or nil
end

local function setAlias(name, alias)
  if alias == "" then
    state.config.aliases[name] = nil
  else
    state.config.aliases[name] = alias
  end
  saveConfig()
end

local function getRole(name)
  return state.config and state.config.roles[name] or "normal"
end

local function setRole(name, role)
  if role == "normal" then
    state.config.roles[name] = nil
  else
    state.config.roles[name] = role
  end
  saveConfig()
end

local function inventoryLabel(name)
  return getAlias(name) or name
end

local function findInventoryByRole(role)
  for name, configuredRole in pairs(state.config.roles) do
    if configuredRole == role then
      return name
    end
  end
  return nil
end

local function getOutputChestName()
  return findInventoryByRole("output")
end

local function getOverflowChestName()
  return findInventoryByRole("overflow")
end

local function getInputChestNames()
  local names = {}
  for name, role in pairs(state.config.roles) do
    if role == "input" then
      table.insert(names, name)
    end
  end
  table.sort(names)
  return names
end

local function classifyItemName(itemName)
  local name = string.lower(itemName or "")
  local categories = {}

  if string.find(name, "_ore", 1, true) or string.find(name, "raw_", 1, true) then
    table.insert(categories, "ore")
  end
  if string.find(name, "_ingot", 1, true) then
    table.insert(categories, "ingot")
  end
  if string.find(name, "_nugget", 1, true) then
    table.insert(categories, "nugget")
  end
  if string.find(name, "_gem", 1, true) or string.find(name, "diamond", 1, true) or string.find(name, "emerald", 1, true) or string.find(name, "lapis", 1, true) then
    table.insert(categories, "gem")
  end
  if string.find(name, "cobblestone", 1, true) or string.find(name, "stone", 1, true) or string.find(name, "deepslate", 1, true) then
    table.insert(categories, "stone")
  end
  if string.find(name, "_log", 1, true) or string.find(name, "_planks", 1, true) or string.find(name, "_wood", 1, true) then
    table.insert(categories, "wood")
  end
  if string.find(name, "coal", 1, true) or string.find(name, "charcoal", 1, true) or string.find(name, "lava_bucket", 1, true) then
    table.insert(categories, "fuel")
  end
  if string.find(name, "seeds", 1, true) or string.find(name, "wheat", 1, true) or string.find(name, "potato", 1, true) or string.find(name, "carrot", 1, true) then
    table.insert(categories, "crop")
  end
  if string.find(name, "string", 1, true) or string.find(name, "bone", 1, true) or string.find(name, "gunpowder", 1, true) or string.find(name, "rotten_flesh", 1, true) or string.find(name, "spider_eye", 1, true) then
    table.insert(categories, "mob_drop")
  end
  if string.find(name, "_block", 1, true) then
    table.insert(categories, "block")
  end

  if #categories == 0 then
    table.insert(categories, "misc")
  end

  return categories
end

local function resolveRuleDestination(itemName)
  local lowerName = string.lower(itemName or "")
  local categories = classifyItemName(lowerName)

  for _, rule in ipairs(state.config.sortRules) do
    local pattern = string.lower(rule.pattern or "")
    if string.sub(pattern, 1, 9) == "category:" then
      local wanted = string.sub(pattern, 10)
      for _, category in ipairs(categories) do
        if category == wanted then
          return rule.destination, pattern
        end
      end
    elseif pattern ~= "" and string.find(lowerName, pattern, 1, true) then
      return rule.destination, pattern
    end
  end

  return getOverflowChestName(), nil
end

local function getChestCategoryHint(invName)
  local label = string.lower((getAlias(invName) or invName or ""))
  local hints = {
    ore = {"ore", "ores", "metal", "raw"},
    ingot = {"ingot", "ingots", "metal", "smelt"},
    nugget = {"nugget", "nuggets"},
    gem = {"gem", "gems", "diamond", "lapis", "emerald", "redstone"},
    stone = {"stone", "cobble", "deepslate", "rock"},
    wood = {"wood", "log", "plank", "tree"},
    fuel = {"fuel", "coal", "charcoal", "lava"},
    crop = {"crop", "farm", "seed", "food"},
    mob_drop = {"mob", "drop", "loot"},
    block = {"block", "build", "material"},
    misc = {"misc", "junk", "other", "store"},
  }

  for category, patterns in pairs(hints) do
    for _, pattern in ipairs(patterns) do
      if string.find(label, pattern, 1, true) then
        return category
      end
    end
  end

  return nil
end

local function buildCategoryDestinations()
  local destinations = {}
  for _, inv in ipairs(state.inventories) do
    if getRole(inv.name) ~= "input" then
      local hint = getChestCategoryHint(inv.name)
      if hint and not destinations[hint] then
        destinations[hint] = inv.name
      end
    end
  end
  return destinations
end

local function nowClock()
  return os.clock and os.clock() or 0
end

local function short(text, maxLen)
  text = tostring(text or "")
  if #text <= maxLen then
    return text
  end
  if maxLen <= 3 then
    return text:sub(1, maxLen)
  end
  return text:sub(1, maxLen - 3) .. "..."
end

local function cleanName(name)
  return tostring(name or ""):gsub("^minecraft:", "")
end

local function clearTerm()
  term.clear()
  term.setCursorPos(1, 1)
end

local function setStatus(message)
  state.status = tostring(message or "")
end

local function resetWarnings()
  state.warnings = {}
end

local function addWarning(message)
  table.insert(state.warnings, tostring(message))
end

local function safePeripheralCall(name, fnName, ...)
  local wrapped = peripheral.wrap(name)
  if not wrapped then
    return nil, "Peripheral missing: " .. tostring(name)
  end

  local fn = wrapped[fnName]
  if type(fn) ~= "function" then
    return nil, "Peripheral " .. tostring(name) .. " has no method " .. tostring(fnName)
  end

  local ok, a, b, c = pcall(fn, ...)
  if not ok then
    return nil, "Peripheral " .. tostring(name) .. " " .. tostring(fnName) .. " failed: " .. tostring(a)
  end

  return a, b, c
end

local function isInventory(name)
  local wrapped = peripheral.wrap(name)
  if not wrapped then
    return false
  end

  return type(wrapped.list) == "function"
    and type(wrapped.size) == "function"
    and type(wrapped.pushItems) == "function"
end

local function refreshMonitorReference()
  state.monitor = nil
  state.monitorName = nil

  for _, name in ipairs(peripheral.getNames()) do
    if peripheral.getType(name) == "monitor" then
      state.monitorName = name
      state.monitor = peripheral.wrap(name)
      return
    end
  end
end

local function cacheDisplayName(itemName, invName, slot)
  if state.displayNameCache[itemName] then
    return state.displayNameCache[itemName]
  end

  local detail = safePeripheralCall(invName, "getItemDetail", slot)
  local display = cleanName(itemName)
  if type(detail) == "table" and detail.displayName then
    display = detail.displayName
  end

  state.displayNameCache[itemName] = display
  return display
end

local function buildSnapshot()
  local inventories = {}
  local inventoryByName = {}
  local itemMap = {}
  local items = {}
  local totalSlots = 0
  local usedSlots = 0
  local totalItems = 0

  for _, name in ipairs(peripheral.getNames()) do
    if isInventory(name) then
      local size, sizeErr = safePeripheralCall(name, "size")
      if size then
        local list, listErr = safePeripheralCall(name, "list")
        if list then
          local chestUsed = 0

          for slot, item in pairs(list) do
            chestUsed = chestUsed + 1
            totalItems = totalItems + item.count

            local bucket = itemMap[item.name]
            if not bucket then
              bucket = {
                name = item.name,
                display = cacheDisplayName(item.name, name, slot),
                total = 0,
                locations = {},
              }
              itemMap[item.name] = bucket
            end

            bucket.total = bucket.total + item.count
            table.insert(bucket.locations, {
              chestName = name,
              slot = slot,
              count = item.count,
              itemName = item.name,
            })
          end

          local percent = 0
          if size > 0 then
            percent = math.floor((chestUsed / size) * 100)
          end

          local invData = {
            name = name,
            label = inventoryLabel(name),
            role = getRole(name),
            size = size,
            usedSlots = chestUsed,
            percent = percent,
            slotMap = list,
          }

          table.insert(inventories, invData)
          inventoryByName[name] = invData
          totalSlots = totalSlots + size
          usedSlots = usedSlots + chestUsed
        else
          addWarning(listErr)
        end
      else
        addWarning(sizeErr)
      end
    end
  end

  for _, item in pairs(itemMap) do
    table.sort(item.locations, function(a, b)
      if a.chestName == b.chestName then
        return a.slot < b.slot
      end
      return a.chestName < b.chestName
    end)
    table.insert(items, item)
  end

  table.sort(inventories, function(a, b)
    return a.name < b.name
  end)

  table.sort(items, function(a, b)
    if a.total == b.total then
      if a.display == b.display then
        return a.name < b.name
      end
      return a.display < b.display
    end
    return a.total > b.total
  end)

  local itemByName = {}
  for _, item in ipairs(items) do
    itemByName[item.name] = item
  end

  local percent = 0
  if totalSlots > 0 then
    percent = math.floor((usedSlots / totalSlots) * 100)
  end

  state.inventories = inventories
  state.inventoryByName = inventoryByName
  state.items = items
  state.itemByName = itemByName
  state.totalSlots = totalSlots
  state.usedSlots = usedSlots
  state.totalItems = totalItems
  state.percent = percent
  state.lastScanClock = nowClock()
  state.lastScanStamp = textutils.formatTime(os.time(), true)

  if #inventories == 0 then
    setStatus("No inventories found.")
  elseif #state.warnings > 0 then
    setStatus("Scan completed with warnings.")
  else
    setStatus("Scan completed.")
  end
end

local function refreshState(force)
  if not state.config then
    loadConfig()
  end

  if not force and state.lastScanClock and (nowClock() - state.lastScanClock) < CONFIG.scanCacheSeconds then
    return state
  end

  resetWarnings()
  refreshMonitorReference()
  buildSnapshot()
  return state
end

local function currentAmountMode()
  return AMOUNT_MODES[state.ui.amountModeIndex] or "all"
end

local function currentSelectedItem()
  return state.ui.selectedItemName and state.itemByName[state.ui.selectedItemName] or nil
end

local function setSelectedItem(name)
  state.ui.selectedItemName = name
  state.ui.locationPage = 1
  state.ui.moveInventoryPage = 1
end

local function queueStop()
  state.running = false
  os.queueEvent("smart_storage_stop")
end

local function resetHotzones()
  state.ui.hotzones = {}
end

local function addHotzone(id, x1, y1, x2, y2, data)
  table.insert(state.ui.hotzones, {
    id = id,
    x1 = x1,
    y1 = y1,
    x2 = x2,
    y2 = y2,
    data = data,
  })
end

local function findHotzone(x, y)
  for _, zone in ipairs(state.ui.hotzones) do
    if x >= zone.x1 and x <= zone.x2 and y >= zone.y1 and y <= zone.y2 then
      return zone
    end
  end
  return nil
end

local function writeAt(target, x, y, text)
  target.setCursorPos(x, y)
  target.write(text)
end

local function isColorTarget(target)
  return target.isColor and target.isColor()
end

local function setTheme(target, bg, fg)
  if isColorTarget(target) then
    target.setBackgroundColor(bg)
    target.setTextColor(fg)
  end
end

local function resetTheme(target)
  if isColorTarget(target) then
    target.setBackgroundColor(colors.black)
    target.setTextColor(colors.white)
  end
end

local function fillLine(target, y, width, bg, fg, text)
  setTheme(target, bg, fg)
  writeAt(target, 1, y, string.rep(" ", width))
  if text then
    writeAt(target, 1, y, short(text, width))
  end
  resetTheme(target)
end

local function drawButton(target, x, y, width, label, id, data, opts)
  opts = opts or {}
  local text = "[" .. short(label, math.max(1, width - 2)) .. "]"
  if isColorTarget(target) then
    setTheme(target, opts.bg or colors.gray, opts.fg or colors.black)
    writeAt(target, x, y, string.rep(" ", width))
  end
  writeAt(target, x, y, short(text, width))
  resetTheme(target)
  addHotzone(id, x, y, x + width - 1, y, data)
end

local function drawHeader(target, w)
  fillLine(target, 1, w, colors.blue, colors.white, " Smart Storage v" .. VERSION)
  fillLine(target, 2, w, colors.lightBlue, colors.black, " Inv " .. #state.inventories .. "  Slots " .. state.usedSlots .. "/" .. state.totalSlots)
  fillLine(target, 3, w, colors.cyan, colors.black, " Items " .. state.totalItems .. "  Full " .. state.percent .. "%")
end

local function drawFooter(target, w, h)
  fillLine(target, h, w, colors.gray, colors.white, " " .. state.status)
end

local function getFilteredItems()
  local query = string.lower(state.ui.searchQuery or "")
  if query == "" then
    return state.items
  end

  local filtered = {}
  for _, item in ipairs(state.items) do
    local display = string.lower(item.display)
    local name = string.lower(item.name)
    if string.find(display, query, 1, true) or string.find(name, query, 1, true) then
      table.insert(filtered, item)
    end
  end
  return filtered
end

local function drawDashboardPage(target, w, h)
  fillLine(target, 5, w, colors.black, colors.yellow, " Dashboard")
  drawButton(target, 1, 6, 8, "Items", "page_items", nil, {bg = colors.green, fg = colors.black})
  drawButton(target, 10, 6, 8, "Chests", "page_inventories", nil, {bg = colors.orange, fg = colors.black})
  drawButton(target, 19, 6, 10, "Refresh", "refresh", nil, {bg = colors.lime, fg = colors.black})
  drawButton(target, 30, 6, 8, "Dump", "page_dump", nil, {bg = colors.red, fg = colors.white})
  drawButton(target, 39, 6, 8, "Sort", "autosort_inputs", nil, {bg = colors.purple, fg = colors.white})
  drawButton(target, 48, 6, 8, "Rules", "show_sort_help", nil, {bg = colors.blue, fg = colors.white})

  local line = 8
  fillLine(target, line, w, colors.black, colors.lightBlue, " Top Items")
  line = line + 1

  for i = 1, math.min(#state.items, math.max(0, h - line - 2)) do
    local item = state.items[i]
    local label = short(item.display, math.max(1, w - 10)) .. " x" .. item.total
    fillLine(target, line, w, colors.black, i % 2 == 0 and colors.white or colors.lightGray, label)
    addHotzone("select_item", 1, line, w, line, {itemName = item.name})
    line = line + 1
  end
end

local function drawItemsPage(target, w, h)
  local filtered = getFilteredItems()
  local startIndex = ((state.ui.itemPage - 1) * CONFIG.monitorItemRows) + 1
  local endIndex = math.min(#filtered, startIndex + CONFIG.monitorItemRows - 1)
  local totalPages = math.max(1, math.ceil(#filtered / CONFIG.monitorItemRows))

  fillLine(target, 5, w, colors.black, colors.yellow, " Items Page " .. state.ui.itemPage .. "/" .. totalPages)
  fillLine(target, 6, w, colors.black, colors.cyan, " Search: " .. (state.ui.searchQuery == "" and "<all>" or state.ui.searchQuery))
  drawButton(target, 1, 7, 8, "Back", "page_dashboard", nil, {bg = colors.gray, fg = colors.white})
  drawButton(target, 10, 7, 8, "Prev", "items_prev", nil, {bg = colors.gray, fg = colors.white})
  drawButton(target, 19, 7, 8, "Next", "items_next", nil, {bg = colors.gray, fg = colors.white})
  drawButton(target, 28, 7, 8, "Find", "prompt_search", nil, {bg = colors.purple, fg = colors.white})
  drawButton(target, 37, 7, 10, "Clear", "clear_search", nil, {bg = colors.brown, fg = colors.white})

  local line = 9
  for index = startIndex, endIndex do
    local item = filtered[index]
    local label = short(item.display, math.max(1, w - 10)) .. " x" .. item.total
    fillLine(target, line, w, colors.black, index % 2 == 0 and colors.white or colors.lightGray, label)
    addHotzone("select_item", 1, line, w, line, {itemName = item.name})
    line = line + 1
  end
end

local function drawInventoriesPage(target, w, h)
  local startIndex = ((state.ui.inventoryPage - 1) * CONFIG.monitorInventoryRows) + 1
  local endIndex = math.min(#state.inventories, startIndex + CONFIG.monitorInventoryRows - 1)
  local totalPages = math.max(1, math.ceil(#state.inventories / CONFIG.monitorInventoryRows))

  fillLine(target, 5, w, colors.black, colors.yellow, " Chests Page " .. state.ui.inventoryPage .. "/" .. totalPages)
  drawButton(target, 1, 6, 8, "Back", "page_dashboard", nil, {bg = colors.gray, fg = colors.white})
  drawButton(target, 10, 6, 8, "Prev", "inv_prev", nil, {bg = colors.gray, fg = colors.white})
  drawButton(target, 19, 6, 8, "Next", "inv_next", nil, {bg = colors.gray, fg = colors.white})
  drawButton(target, 28, 6, 8, "Dump", "page_dump", nil, {bg = colors.red, fg = colors.white})

  local line = 8
  for index = startIndex, endIndex do
    local inv = state.inventories[index]
    local label = inv.label .. " [" .. inv.role .. "] " .. inv.usedSlots .. "/" .. inv.size .. " " .. inv.percent .. "%"
    fillLine(target, line, w, colors.black, index % 2 == 0 and colors.white or colors.lightGray, label)
    line = line + 1
  end
end

local function drawItemDetailPage(target, w, h)
  local item = currentSelectedItem()
  if not item then
    state.ui.page = "items"
    drawItemsPage(target, w, h)
    return
  end

  local totalPages = math.max(1, math.ceil(#item.locations / CONFIG.monitorLocationRows))
  local startIndex = ((state.ui.locationPage - 1) * CONFIG.monitorLocationRows) + 1
  local endIndex = math.min(#item.locations, startIndex + CONFIG.monitorLocationRows - 1)

  fillLine(target, 5, w, colors.black, colors.yellow, " " .. item.display)
  fillLine(target, 6, w, colors.black, colors.cyan, " Total x" .. item.total .. "  Loc " .. #item.locations)
  drawButton(target, 1, 7, 8, "Back", "page_items", nil, {bg = colors.gray, fg = colors.white})
  drawButton(target, 10, 7, 8, "Prev", "loc_prev", nil, {bg = colors.gray, fg = colors.white})
  drawButton(target, 19, 7, 8, "Next", "loc_next", nil, {bg = colors.gray, fg = colors.white})
  drawButton(target, 28, 7, 8, "Move", "page_move", nil, {bg = colors.green, fg = colors.black})
  drawButton(target, 37, 7, 12, "Collect", "quick_collect", nil, {bg = colors.lime, fg = colors.black})
  drawButton(target, 50, 7, 10, "Request", "quick_request", nil, {bg = colors.blue, fg = colors.white})

  local line = 9
  for index = startIndex, endIndex do
    local loc = item.locations[index]
    local label = inventoryLabel(loc.chestName) .. " s" .. loc.slot .. " x" .. loc.count
    fillLine(target, line, w, colors.black, index % 2 == 0 and colors.white or colors.lightGray, label)
    line = line + 1
  end

  fillLine(target, h - 1, w, colors.black, colors.orange, " Locations " .. state.ui.locationPage .. "/" .. totalPages)
end

local function drawMovePage(target, w, h)
  local item = currentSelectedItem()
  if not item then
    state.ui.page = "items"
    drawItemsPage(target, w, h)
    return
  end

  local totalPages = math.max(1, math.ceil(#state.inventories / CONFIG.monitorInventoryRows))
  local startIndex = ((state.ui.moveInventoryPage - 1) * CONFIG.monitorInventoryRows) + 1
  local endIndex = math.min(#state.inventories, startIndex + CONFIG.monitorInventoryRows - 1)
  local amountText = tostring(currentAmountMode())

  fillLine(target, 5, w, colors.black, colors.yellow, " Move " .. short(item.display, 18))
  local destinationLabel = state.ui.actionMode == "request" and (getOutputChestName() and inventoryLabel(getOutputChestName()) or "<no output>") or tostring(state.ui.selectedDestinationName or "-")
  fillLine(target, 6, w, colors.black, colors.cyan, " Mode " .. state.ui.actionMode .. "  Amount " .. amountText .. "  To " .. destinationLabel)
  drawButton(target, 1, 7, 8, "Back", "page_item", nil, {bg = colors.gray, fg = colors.white})
  drawButton(target, 10, 7, 8, "Prev", "move_prev", nil, {bg = colors.gray, fg = colors.white})
  drawButton(target, 19, 7, 8, "Next", "move_next", nil, {bg = colors.gray, fg = colors.white})
  drawButton(target, 28, 7, 10, "Amount", "cycle_amount", nil, {bg = colors.orange, fg = colors.black})
  drawButton(target, 39, 7, 8, "Mode", "toggle_mode", nil, {bg = colors.purple, fg = colors.white})
  drawButton(target, 48, 7, 8, "Do", "execute_move", nil, {bg = colors.green, fg = colors.black})

  local line = 9
  for index = startIndex, endIndex do
    local inv = state.inventories[index]
    local selectedMark = inv.name == state.ui.selectedDestinationName and "*" or " "
    local label = selectedMark .. " " .. inv.label .. " [" .. inv.role .. "] " .. inv.usedSlots .. "/" .. inv.size
    local fg = inv.name == state.ui.selectedDestinationName and colors.lime or (index % 2 == 0 and colors.white or colors.lightGray)
    fillLine(target, line, w, colors.black, fg, label)
    addHotzone("select_destination", 1, line, w, line, {destination = inv.name})
    line = line + 1
  end

  fillLine(target, h - 1, w, colors.black, colors.orange, " Dest page " .. state.ui.moveInventoryPage .. "/" .. totalPages)
end

local function drawSearchKeyboardPage(target, w, h)
  local rows = {
    {"a","b","c","d","e","f","g","h","i"},
    {"j","k","l","m","n","o","p","q","r"},
    {"s","t","u","v","w","x","y","z","_"},
  }

  fillLine(target, 5, w, colors.black, colors.yellow, " Monitor Search")
  fillLine(target, 6, w, colors.black, colors.cyan, " Query: " .. (state.ui.keyboardQuery == "" and "<empty>" or state.ui.keyboardQuery))
  drawButton(target, 1, 7, 8, "Cancel", "kb_cancel", nil, {bg = colors.gray, fg = colors.white})
  drawButton(target, 10, 7, 8, "Back", "kb_back", nil, {bg = colors.orange, fg = colors.black})
  drawButton(target, 19, 7, 8, "Space", "kb_space", nil, {bg = colors.lightBlue, fg = colors.black})
  drawButton(target, 28, 7, 8, "Clear", "kb_clear", nil, {bg = colors.brown, fg = colors.white})
  drawButton(target, 37, 7, 8, "Apply", "kb_apply", nil, {bg = colors.lime, fg = colors.black})

  local keyWidth = 3
  local gap = 1
  local startX = 2
  local line = 9

  for _, chars in ipairs(rows) do
    local x = startX
    for _, ch in ipairs(chars) do
      drawButton(target, x, line, keyWidth, ch, "kb_char", {char = ch}, {bg = colors.purple, fg = colors.white})
      x = x + keyWidth + gap
    end
    line = line + 2
  end

  local numberRow = {"0","1","2","3","4","5","6","7","8","9"}
  local x = 1
  for _, ch in ipairs(numberRow) do
    drawButton(target, x, line, 3, ch, "kb_char", {char = ch}, {bg = colors.gray, fg = colors.black})
    x = x + 4
    if x + 2 > w then
      break
    end
  end

  fillLine(target, h - 1, w, colors.black, colors.lightGray, " Touch letters to build search text")
end

local function drawDumpPage(target, w, h)
  local totalPages = math.max(1, math.ceil(#state.inventories / CONFIG.monitorInventoryRows))
  local startIndex = ((state.ui.inventoryPage - 1) * CONFIG.monitorInventoryRows) + 1
  local endIndex = math.min(#state.inventories, startIndex + CONFIG.monitorInventoryRows - 1)

  fillLine(target, 5, w, colors.black, colors.yellow, " Dump Chest")
  fillLine(target, 6, w, colors.black, colors.cyan, " Pick " .. state.ui.dumpSelectMode .. " | S:" .. tostring(state.ui.selectedSourceName or "-") .. " D:" .. tostring(state.ui.selectedDestinationName or "-"))
  drawButton(target, 1, 7, 8, "Back", "page_inventories", nil, {bg = colors.gray, fg = colors.white})
  drawButton(target, 10, 7, 8, "Prev", "inv_prev", nil, {bg = colors.gray, fg = colors.white})
  drawButton(target, 19, 7, 8, "Next", "inv_next", nil, {bg = colors.gray, fg = colors.white})
  drawButton(target, 28, 7, 10, "Pick", "toggle_dump_pick", nil, {bg = colors.orange, fg = colors.black})
  drawButton(target, 39, 7, 8, "Dump", "execute_dump", nil, {bg = colors.red, fg = colors.white})

  local line = 9
  for index = startIndex, endIndex do
    local inv = state.inventories[index]
    local prefix = " "
    local fg = index % 2 == 0 and colors.white or colors.lightGray
    if inv.name == state.ui.selectedSourceName then
      prefix = "S"
      fg = colors.yellow
    elseif inv.name == state.ui.selectedDestinationName then
      prefix = "D"
      fg = colors.lime
    end
    local label = prefix .. " " .. inv.label .. " [" .. inv.role .. "] " .. inv.usedSlots .. "/" .. inv.size
    fillLine(target, line, w, colors.black, fg, label)
    addHotzone("select_dump_inventory", 1, line, w, line, {name = inv.name})
    line = line + 1
  end

  fillLine(target, h - 1, w, colors.black, colors.orange, " Chests page " .. state.ui.inventoryPage .. "/" .. totalPages)
end

local function drawMonitorUI()
  if not state.monitor then
    return false, "No monitor found."
  end

  local ok = pcall(function()
    local monitor = state.monitor
    monitor.setTextScale(CONFIG.monitorTextScale)
    monitor.clear()
    resetHotzones()

    local w, h = monitor.getSize()
    drawHeader(monitor, w)

    if state.ui.page == "dashboard" then
      drawDashboardPage(monitor, w, h)
    elseif state.ui.page == "items" then
      drawItemsPage(monitor, w, h)
    elseif state.ui.page == "inventories" then
      drawInventoriesPage(monitor, w, h)
    elseif state.ui.page == "item" then
      drawItemDetailPage(monitor, w, h)
    elseif state.ui.page == "move" then
      drawMovePage(monitor, w, h)
    elseif state.ui.page == "search" then
      drawSearchKeyboardPage(monitor, w, h)
    elseif state.ui.page == "dump" then
      drawDumpPage(monitor, w, h)
    else
      state.ui.page = "dashboard"
      drawDashboardPage(monitor, w, h)
    end

    drawFooter(monitor, w, h)
  end)

  if not ok then
    return false, "Monitor render failed."
  end

  return true
end

local function dumpChestByName(sourceName, destinationName)
  refreshState(true)
  if not sourceName or not destinationName then
    return false, "Select source and destination."
  end
  if sourceName == destinationName then
    return false, "Source and destination cannot match."
  end

  local source = state.inventoryByName[sourceName]
  local destination = state.inventoryByName[destinationName]
  if not source or not destination then
    return false, "Source or destination not found."
  end

  local sourceList, err = safePeripheralCall(sourceName, "list")
  if not sourceList then
    return false, err
  end

  local movedTotal = 0
  local failures = {}
  for slot, item in pairs(sourceList) do
    local moved, moveErr = safePeripheralCall(sourceName, "pushItems", destinationName, slot, item.count)
    if moved then
      movedTotal = movedTotal + moved
      if moved < item.count then
        table.insert(failures, "Partial slot " .. slot)
      end
    else
      table.insert(failures, moveErr or ("Failed slot " .. slot))
    end
  end

  refreshState(true)
  if movedTotal > 0 then
    setStatus("Dumped " .. movedTotal .. " items from " .. sourceName .. " to " .. destinationName)
  else
    setStatus("Dump failed from " .. sourceName)
  end
  if #failures > 0 then
    addWarning(table.concat(failures, " | "))
  end
  return true, {moved = movedTotal, failures = failures}
end

local function moveItemByName(itemName, destinationName, requestedAmount)
  refreshState(true)

  local item = state.itemByName[itemName]
  if not item then
    return false, "Item not found."
  end

  local destination = state.inventoryByName[destinationName]
  if not destination then
    return false, "Destination not found."
  end

  local amount = requestedAmount
  if amount == "all" or amount > item.total then
    amount = item.total
  end

  local remaining = amount
  local movedTotal = 0
  local failures = {}

  for _, loc in ipairs(item.locations) do
    if remaining <= 0 then
      break
    end

    if loc.chestName ~= destinationName then
      local sourceList, listErr = safePeripheralCall(loc.chestName, "list")
      if not sourceList then
        table.insert(failures, listErr or ("Cannot read " .. loc.chestName))
      else
        local current = sourceList[loc.slot]
        if current and current.name == item.name then
          local moveCount = math.min(remaining, current.count)
          local moved, moveErr = safePeripheralCall(loc.chestName, "pushItems", destinationName, loc.slot, moveCount)
          if moved then
            movedTotal = movedTotal + moved
            remaining = remaining - moved
            if moved < moveCount then
              table.insert(failures, "Partial move from " .. loc.chestName .. " slot " .. loc.slot)
            end
          else
            table.insert(failures, moveErr or ("Move failed from " .. loc.chestName))
          end
        else
          table.insert(failures, "Item changed in " .. loc.chestName .. " slot " .. loc.slot)
        end
      end
    end
  end

  refreshState(true)

  if movedTotal > 0 then
    setStatus("Moved " .. movedTotal .. " of " .. item.display .. " to " .. destinationName)
  else
    setStatus("Move failed for " .. item.display)
  end

  if #failures > 0 then
    addWarning(table.concat(failures, " | "))
  end

  return true, {
    moved = movedTotal,
    remaining = remaining,
    failures = failures,
  }
end

local function executeMovePlan(plan)
  local movedTotal = 0
  local failures = {}

  for _, step in ipairs(plan) do
    local sourceList, listErr = safePeripheralCall(step.sourceName, "list")
    if not sourceList then
      table.insert(failures, listErr or ("Cannot read " .. step.sourceName))
    else
      local current = sourceList[step.slot]
      if current and current.name == step.itemName then
        local moveCount = math.min(step.count, current.count)
        if moveCount > 0 then
          local moved, moveErr = safePeripheralCall(step.sourceName, "pushItems", step.destinationName, step.slot, moveCount)
          if moved then
            movedTotal = movedTotal + moved
            if moved < moveCount then
              table.insert(failures, "Partial move from " .. step.sourceName .. " slot " .. step.slot)
            end
          else
            table.insert(failures, moveErr or ("Move failed from " .. step.sourceName))
          end
        end
      else
        table.insert(failures, "Item changed in " .. step.sourceName .. " slot " .. step.slot)
      end
    end
  end

  return movedTotal, failures
end

local function requestItemByName(itemName, requestedAmount)
  local outputName = getOutputChestName()
  if not outputName then
    return false, "No output chest configured."
  end
  return moveItemByName(itemName, outputName, requestedAmount)
end

local function autoSortChestByRules(sourceName)
  refreshState(true)

  local source = state.inventoryByName[sourceName]
  if not source then
    return false, "Source chest not found."
  end

  local sourceList, err = safePeripheralCall(sourceName, "list")
  if not sourceList then
    return false, err
  end

  local movedTotal = 0
  local failures = {}

  for slot, item in pairs(sourceList) do
    local destinationName = resolveRuleDestination(item.name)
    if destinationName and destinationName ~= sourceName and state.inventoryByName[destinationName] then
      local moved, moveErr = safePeripheralCall(sourceName, "pushItems", destinationName, slot, item.count)
      if moved then
        movedTotal = movedTotal + moved
        if moved < item.count then
          table.insert(failures, "Partial route for " .. item.name .. " slot " .. slot)
        end
      else
        table.insert(failures, moveErr or ("Failed route for " .. item.name))
      end
    end
  end

  refreshState(true)
  if movedTotal > 0 then
    setStatus("Auto-sorted " .. movedTotal .. " items from " .. inventoryLabel(sourceName))
  else
    setStatus("No routed items in " .. inventoryLabel(sourceName))
  end
  if #failures > 0 then
    addWarning(table.concat(failures, " | "))
  end

  return true, {moved = movedTotal, failures = failures}
end

local function autoSortInputs()
  refreshState(true)
  local inputNames = getInputChestNames()
  if #inputNames == 0 then
    return false, "No input chests configured."
  end

  local totalMoved = 0
  local failures = {}
  for _, name in ipairs(inputNames) do
    if state.inventoryByName[name] then
      local ok, resultOrErr = autoSortChestByRules(name)
      if ok then
        totalMoved = totalMoved + (resultOrErr.moved or 0)
        for _, failure in ipairs(resultOrErr.failures or {}) do
          table.insert(failures, failure)
        end
      else
        table.insert(failures, resultOrErr)
      end
    end
  end

  if totalMoved > 0 then
    setStatus("Auto-sorted inputs: " .. totalMoved .. " items")
  else
    setStatus("Auto-sort completed with no moved items.")
  end
  if #failures > 0 then
    addWarning(table.concat(failures, " | "))
  end

  return true, {moved = totalMoved, failures = failures}
end

local function consolidateAllItems()
  refreshState(true)

  local categoryDestinations = buildCategoryDestinations()
  local plan = {}

  for _, item in ipairs(state.items) do
    local destinationName = nil
    local ruleDestination, matchedRule = resolveRuleDestination(item.name)

    if matchedRule then
      destinationName = ruleDestination
    else
      local categories = classifyItemName(item.name)
      for _, category in ipairs(categories) do
        if categoryDestinations[category] then
          destinationName = categoryDestinations[category]
          break
        end
      end
    end

    if not destinationName then
      local maxCount = -1
      for _, loc in ipairs(item.locations) do
        if loc.count > maxCount then
          maxCount = loc.count
          destinationName = loc.chestName
        end
      end
    end

    if destinationName then
      for _, loc in ipairs(item.locations) do
        if loc.chestName ~= destinationName then
          table.insert(plan, {
            sourceName = loc.chestName,
            destinationName = destinationName,
            slot = loc.slot,
            count = loc.count,
            itemName = item.name,
          })
        end
      end
    end
  end

  local movedTotal, failures = executeMovePlan(plan)

  refreshState(true)
  if movedTotal > 0 then
    setStatus("Sorted " .. movedTotal .. " items")
  else
    setStatus("Sort completed. No moves were needed.")
  end
  if #failures > 0 then
    addWarning(table.concat(failures, " | "))
  end

  return true, {moved = movedTotal, failures = failures, planned = #plan}
end

local function smartAutoSort()
  refreshState(true)
  local inputNames = getInputChestNames()
  local hasRules = state.config and #state.config.sortRules > 0

  if #inputNames > 0 and hasRules then
    return autoSortInputs()
  end

  return consolidateAllItems()
end

local function handleAction(zone)
  local id = zone.id

  if id == "page_items" then
    state.ui.page = "items"
  elseif id == "page_dashboard" then
    state.ui.page = "dashboard"
  elseif id == "page_inventories" then
    state.ui.page = "inventories"
  elseif id == "page_dump" then
    state.ui.page = "dump"
  elseif id == "page_item" then
    state.ui.page = "item"
  elseif id == "page_move" then
    state.ui.page = "move"
    state.ui.actionMode = "move"
  elseif id == "autosort_inputs" then
    local ok, err = smartAutoSort()
    if not ok then
      setStatus(err)
    end
  elseif id == "refresh" then
    refreshState(true)
  elseif id == "items_prev" then
    state.ui.itemPage = math.max(1, state.ui.itemPage - 1)
  elseif id == "items_next" then
    local totalPages = math.max(1, math.ceil(#getFilteredItems() / CONFIG.monitorItemRows))
    state.ui.itemPage = math.min(totalPages, state.ui.itemPage + 1)
  elseif id == "inv_prev" then
    state.ui.inventoryPage = math.max(1, state.ui.inventoryPage - 1)
  elseif id == "inv_next" then
    local totalPages = math.max(1, math.ceil(#state.inventories / CONFIG.monitorInventoryRows))
    state.ui.inventoryPage = math.min(totalPages, state.ui.inventoryPage + 1)
  elseif id == "loc_prev" then
    state.ui.locationPage = math.max(1, state.ui.locationPage - 1)
  elseif id == "loc_next" then
    local item = currentSelectedItem()
    local totalPages = item and math.max(1, math.ceil(#item.locations / 6)) or 1
    state.ui.locationPage = math.min(totalPages, state.ui.locationPage + 1)
  elseif id == "move_prev" then
    state.ui.moveInventoryPage = math.max(1, state.ui.moveInventoryPage - 1)
  elseif id == "move_next" then
    local totalPages = math.max(1, math.ceil(#state.inventories / CONFIG.monitorInventoryRows))
    state.ui.moveInventoryPage = math.min(totalPages, state.ui.moveInventoryPage + 1)
  elseif id == "cycle_amount" then
    state.ui.amountModeIndex = (state.ui.amountModeIndex % #AMOUNT_MODES) + 1
  elseif id == "toggle_mode" then
    if state.ui.actionMode == "move" then
      state.ui.actionMode = "collect"
      state.ui.amountModeIndex = #AMOUNT_MODES
    elseif state.ui.actionMode == "collect" then
      state.ui.actionMode = "request"
    else
      state.ui.actionMode = "move"
    end
  elseif id == "select_item" then
    setSelectedItem(zone.data.itemName)
    state.ui.page = "item"
  elseif id == "select_destination" then
    state.ui.selectedDestinationName = zone.data.destination
  elseif id == "select_dump_inventory" then
    if state.ui.dumpSelectMode == "source" then
      state.ui.selectedSourceName = zone.data.name
    else
      state.ui.selectedDestinationName = zone.data.name
    end
  elseif id == "quick_collect" then
    state.ui.page = "move"
    state.ui.actionMode = "collect"
    state.ui.amountModeIndex = #AMOUNT_MODES
  elseif id == "quick_request" then
    state.ui.page = "move"
    state.ui.actionMode = "request"
  elseif id == "toggle_dump_pick" then
    state.ui.dumpSelectMode = state.ui.dumpSelectMode == "source" and "destination" or "source"
  elseif id == "execute_dump" then
    local ok, err = dumpChestByName(state.ui.selectedSourceName, state.ui.selectedDestinationName)
    if not ok then
      setStatus(err)
    end
  elseif id == "prompt_search" then
    state.ui.keyboardQuery = state.ui.searchQuery or ""
    state.ui.page = "search"
  elseif id == "show_sort_help" then
    if state.config and #state.config.sortRules > 0 then
      setStatus("Sort: rules+input chests if configured, otherwise consolidate all items.")
    else
      setStatus("Sort: consolidate all matching items. Add roles/rules in terminal config for advanced auto-sort.")
    end
  elseif id == "clear_search" then
    state.ui.searchQuery = ""
    state.ui.itemPage = 1
  elseif id == "kb_char" then
    state.ui.keyboardQuery = (state.ui.keyboardQuery or "") .. tostring(zone.data.char or "")
  elseif id == "kb_back" then
    local query = state.ui.keyboardQuery or ""
    state.ui.keyboardQuery = string.sub(query, 1, math.max(0, #query - 1))
  elseif id == "kb_space" then
    state.ui.keyboardQuery = (state.ui.keyboardQuery or "") .. " "
  elseif id == "kb_clear" then
    state.ui.keyboardQuery = ""
  elseif id == "kb_cancel" then
    state.ui.page = "items"
  elseif id == "kb_apply" then
    state.ui.searchQuery = string.lower(state.ui.keyboardQuery or "")
    state.ui.itemPage = 1
    state.ui.page = "items"
  elseif id == "execute_move" then
    local item = currentSelectedItem()
    local destinationName = state.ui.selectedDestinationName
    if not item then
      setStatus("Select item first.")
    else
      local amount = currentAmountMode()
      if state.ui.actionMode == "collect" then
        if not destinationName then
          setStatus("Select destination first.")
          return
        end
        amount = "all"
        moveItemByName(item.name, destinationName, amount)
      elseif state.ui.actionMode == "request" then
        local ok, err = requestItemByName(item.name, amount)
        if not ok then
          setStatus(err)
        end
      else
        if not destinationName then
          setStatus("Select destination first.")
          return
        end
        moveItemByName(item.name, destinationName, amount)
      end
    end
  end
end

local function printWarnings()
  if #state.warnings == 0 then
    return
  end

  print("")
  print("Warnings:")
  for _, warning in ipairs(state.warnings) do
    print("- " .. warning)
  end
end

local function printSummary()
  clearTerm()
  refreshState(false)

  print("=== Smart Storage v" .. VERSION .. " ===")
  print("")
  print("Inventories: " .. #state.inventories)
  print("Slots: " .. state.usedSlots .. "/" .. state.totalSlots)
  print("Full: " .. state.percent .. "%")
  print("Total item count: " .. state.totalItems)
  print("Last scan: " .. state.lastScanStamp)
  print("Monitor: " .. (state.monitorName or "not found"))
  print("Status: " .. state.status)
  printWarnings()
  print("")
  print("Terminal commands:")
  print("r = refresh | i = items | m = move | p = request | a = autosort")
  print("c = chests | s = search | d = dump | o = config | q = quit")
  if state.monitorName then
    print("Monitor touch UI is active on " .. state.monitorName .. ".")
  end
end

local function terminalSelectItem()
  refreshState(true)
  if #state.items == 0 then
    print("No items found.")
    read()
    return
  end

  local page = 1
  local perPage = CONFIG.defaultPageSize
  local totalPages = math.max(1, math.ceil(#state.items / perPage))

  while true do
    clearTerm()
    print("=== Items ===")
    print("Page " .. page .. "/" .. totalPages)
    print("")

    local startIndex = ((page - 1) * perPage) + 1
    local endIndex = math.min(#state.items, startIndex + perPage - 1)
    for index = startIndex, endIndex do
      local item = state.items[index]
      print(index .. ") " .. item.display .. " x" .. item.total)
    end

    print("")
    print("Enter item number, n, p, or q")
    write("> ")
    local input = read()
    if input == "n" and page < totalPages then
      page = page + 1
    elseif input == "p" and page > 1 then
      page = page - 1
    elseif input == "q" then
      return
    else
      local index = tonumber(input)
      if index and state.items[index] then
        setSelectedItem(state.items[index].name)
        state.ui.page = "item"
        return
      end
    end
  end
end

local function terminalSearch()
  clearTerm()
  refreshState(true)
  print("=== Search ===")
  write("Query: ")
  local query = string.lower(read() or "")
  state.ui.searchQuery = query
  state.ui.itemPage = 1
  local results = getFilteredItems()

  clearTerm()
  print("=== Results ===")
  print("")
  if #results == 0 then
    print("No results.")
    read()
    return
  end

  local page = 1
  local perPage = CONFIG.defaultPageSize
  local totalPages = math.max(1, math.ceil(#results / perPage))
  while true do
    clearTerm()
    print("=== Results ===")
    print("Query: " .. query)
    print("Page " .. page .. "/" .. totalPages)
    print("")
    local startIndex = ((page - 1) * perPage) + 1
    local endIndex = math.min(#results, startIndex + perPage - 1)
    for index = startIndex, endIndex do
      local item = results[index]
      print(index .. ") " .. item.display .. " x" .. item.total)
    end
    print("")
    print("Enter item number, n, p, c(clear), or q")
    write("> ")
    local input = read()
    if input == "n" and page < totalPages then
      page = page + 1
    elseif input == "p" and page > 1 then
      page = page - 1
    elseif input == "c" then
      state.ui.searchQuery = ""
      return
    elseif input == "q" then
      return
    else
      local index = tonumber(input)
      if index and results[index] then
        setSelectedItem(results[index].name)
        state.ui.page = "item"
        return
      end
    end
  end
end

local function terminalListInventories()
  clearTerm()
  refreshState(true)
  print("=== Inventories ===")
  print("")
  if #state.inventories == 0 then
    print("No inventories found.")
  else
    for _, inv in ipairs(state.inventories) do
      print(inv.label .. " | " .. inv.name .. " | role=" .. inv.role .. " | " .. inv.usedSlots .. "/" .. inv.size .. " | " .. inv.percent .. "%")
    end
  end
  print("")
  print("Press Enter...")
  read()
end

local function terminalConfigureStorage()
  while true do
    clearTerm()
    refreshState(true)
    print("=== Storage Config ===")
    print("")
    print("1) Set chest alias")
    print("2) Set chest role")
    print("3) Add sort rule")
    print("4) List sort rules")
    print("5) Remove sort rule")
    print("0) Back")
    print("")
    write("> ")
    local input = read()

    if input == "0" then
      return
    elseif input == "1" then
      clearTerm()
      print("Select chest for alias:")
      for index, inv in ipairs(state.inventories) do
        print(index .. ") " .. inv.label .. " | " .. inv.name)
      end
      write("> ")
      local index = tonumber(read())
      local inv = state.inventories[index]
      if inv then
        write("Alias (empty to clear): ")
        local alias = read() or ""
        setAlias(inv.name, alias)
      end
    elseif input == "2" then
      clearTerm()
      print("Select chest for role:")
      for index, inv in ipairs(state.inventories) do
        print(index .. ") " .. inv.label .. " | " .. inv.name .. " | current=" .. inv.role)
      end
      write("> ")
      local index = tonumber(read())
      local inv = state.inventories[index]
      if inv then
        print("Roles: normal, input, output, overflow")
        write("Role: ")
        local role = string.lower(read() or "normal")
        if role ~= "normal" and role ~= "input" and role ~= "output" and role ~= "overflow" then
          role = "normal"
        end
        setRole(inv.name, role)
      end
    elseif input == "3" then
      clearTerm()
      print("Add sort rule")
      print("Pattern examples:")
      print("- cobblestone")
      print("- iron")
      print("- category:ore")
      print("- category:ingot")
      print("- category:mob_drop")
      write("Pattern: ")
      local pattern = string.lower(read() or "")
      if pattern ~= "" then
        print("")
        print("Destination chest:")
        for index, inv in ipairs(state.inventories) do
          print(index .. ") " .. inv.label .. " | " .. inv.name)
        end
        write("> ")
        local index = tonumber(read())
        local inv = state.inventories[index]
        if inv then
          table.insert(state.config.sortRules, {
            pattern = pattern,
            destination = inv.name,
          })
          saveConfig()
        end
      end
    elseif input == "4" then
      clearTerm()
      print("=== Sort Rules ===")
      print("")
      if #state.config.sortRules == 0 then
        print("No rules configured.")
      else
        for index, rule in ipairs(state.config.sortRules) do
          print(index .. ") " .. rule.pattern .. " -> " .. inventoryLabel(rule.destination))
        end
      end
      print("")
      print("Press Enter...")
      read()
    elseif input == "5" then
      clearTerm()
      print("=== Remove Sort Rule ===")
      print("")
      for index, rule in ipairs(state.config.sortRules) do
        print(index .. ") " .. rule.pattern .. " -> " .. inventoryLabel(rule.destination))
      end
      print("")
      write("> ")
      local index = tonumber(read())
      if index and state.config.sortRules[index] then
        table.remove(state.config.sortRules, index)
        saveConfig()
      end
    end
  end
end

local function terminalRequestItem()
  clearTerm()
  refreshState(true)
  local outputName = getOutputChestName()
  if not outputName then
    print("No output chest configured.")
    print("Use config menu first.")
    read()
    return
  end

  write("Search query (empty = all): ")
  local query = string.lower(read() or "")
  state.ui.searchQuery = query
  local results = getFilteredItems()
  if #results == 0 then
    print("No matching items.")
    read()
    return
  end

  clearTerm()
  print("=== Request Item ===")
  print("Output: " .. inventoryLabel(outputName))
  print("")
  local page = 1
  local perPage = CONFIG.defaultPageSize
  local totalPages = math.max(1, math.ceil(#results / perPage))
  local selectedItem = nil

  while not selectedItem do
    clearTerm()
    print("=== Request Item ===")
    print("Output: " .. inventoryLabel(outputName))
    print("Page " .. page .. "/" .. totalPages)
    print("")
    local startIndex = ((page - 1) * perPage) + 1
    local endIndex = math.min(#results, startIndex + perPage - 1)
    for index = startIndex, endIndex do
      local item = results[index]
      print(index .. ") " .. item.display .. " x" .. item.total)
    end
    print("")
    print("Enter item number, n, p, or q")
    write("> ")
    local input = read()
    if input == "n" and page < totalPages then
      page = page + 1
    elseif input == "p" and page > 1 then
      page = page - 1
    elseif input == "q" then
      return
    else
      local index = tonumber(input)
      if index and results[index] then
        selectedItem = results[index]
      end
    end
  end

  print("")
  print("Amount:")
  print("1) 1")
  print("2) 16")
  print("3) 64")
  print("4) all")
  write("> ")
  local amountInput = read()
  local amount = amountInput == "1" and 1 or amountInput == "2" and 16 or amountInput == "3" and 64 or "all"

  print("")
  print("Request " .. selectedItem.display .. " -> " .. inventoryLabel(outputName) .. " amount " .. tostring(amount))
  write("Type YES to confirm: ")
  if read() ~= "YES" then
    return
  end

  local ok, resultOrErr = requestItemByName(selectedItem.name, amount)
  clearTerm()
  if ok then
    print("Requested.")
    print("Moved: " .. tostring(resultOrErr.moved))
  else
    print("Request failed: " .. tostring(resultOrErr))
  end
  print("")
  print("Press Enter...")
  read()
end

local function terminalAutoSort()
  clearTerm()
  refreshState(true)
  print("=== Auto Sort ===")
  print("")
  print("1) Sort now (consolidate all items)")
  print("2) Sort one chest by rules")
  print("3) Sort all input chests")
  print("0) Back")
  print("")
  write("> ")
  local input = read()
  if input == "0" then
    return
  elseif input == "1" then
    local ok, resultOrErr = consolidateAllItems()
    clearTerm()
    if ok then
      print("Sort complete.")
      print("Moved: " .. tostring(resultOrErr.moved))
    else
      print("Sort failed: " .. tostring(resultOrErr))
    end
    print("")
    print("Press Enter...")
    read()
  elseif input == "2" then
    clearTerm()
    print("Select source chest:")
    for index, inv in ipairs(state.inventories) do
      print(index .. ") " .. inv.label .. " | " .. inv.name .. " | role=" .. inv.role)
    end
    write("> ")
    local index = tonumber(read())
    local inv = state.inventories[index]
    if not inv then
      return
    end
    local ok, resultOrErr = autoSortChestByRules(inv.name)
    clearTerm()
    if ok then
      print("Auto-sort complete.")
      print("Moved: " .. tostring(resultOrErr.moved))
    else
      print("Auto-sort failed: " .. tostring(resultOrErr))
    end
    print("")
    print("Press Enter...")
    read()
  elseif input == "3" then
    local ok, resultOrErr = autoSortInputs()
    clearTerm()
    if ok then
      print("Input auto-sort complete.")
      print("Moved: " .. tostring(resultOrErr.moved))
    else
      print("Auto-sort failed: " .. tostring(resultOrErr))
    end
    print("")
    print("Press Enter...")
    read()
  end
end

local function terminalMoveItem()
  clearTerm()
  refreshState(true)
  print("=== Move / Collect Item ===")
  print("")

  if #state.inventories < 2 then
    print("Need at least 2 inventories.")
    read()
    return
  end

  write("Search query (empty = all): ")
  local query = string.lower(read() or "")
  state.ui.searchQuery = query
  state.ui.itemPage = 1

  local results = getFilteredItems()
  if #results == 0 then
    print("")
    print("No matching items.")
    read()
    return
  end

  local page = 1
  local perPage = CONFIG.defaultPageSize
  local totalPages = math.max(1, math.ceil(#results / perPage))
  local selectedItem = nil

  while not selectedItem do
    clearTerm()
    print("=== Select Item ===")
    print("Query: " .. (query == "" and "<all>" or query))
    print("Page " .. page .. "/" .. totalPages)
    print("")

    local startIndex = ((page - 1) * perPage) + 1
    local endIndex = math.min(#results, startIndex + perPage - 1)
    for index = startIndex, endIndex do
      local item = results[index]
      print(index .. ") " .. item.display .. " x" .. item.total)
    end

    print("")
    print("Enter item number, n, p, or q")
    write("> ")
    local input = read()

    if input == "n" and page < totalPages then
      page = page + 1
    elseif input == "p" and page > 1 then
      page = page - 1
    elseif input == "q" then
      return
    else
      local index = tonumber(input)
      if index and results[index] then
        selectedItem = results[index]
      end
    end
  end

  clearTerm()
  print("Selected: " .. selectedItem.display .. " x" .. selectedItem.total)
  print("")
  print("Operation:")
  print("1) Move amount")
  print("2) Collect all to one chest")
  write("> ")
  local modeInput = read()
  local collectMode = modeInput == "2"

  clearTerm()
  print("=== Select Destination ===")
  print("")
  for index, inv in ipairs(state.inventories) do
    print(index .. ") " .. inv.name .. " | " .. inv.usedSlots .. "/" .. inv.size)
  end
  print("")
  write("Destination number: ")
  local destinationIndex = tonumber(read())
  local destination = state.inventories[destinationIndex]
  if not destination then
    print("Invalid destination.")
    read()
    return
  end

  local amount = "all"
  if not collectMode then
    print("")
    print("Amount:")
    print("1) 1")
    print("2) 16")
    print("3) 64")
    print("4) all")
    write("> ")
    local amountInput = read()
    if amountInput == "1" then
      amount = 1
    elseif amountInput == "2" then
      amount = 16
    elseif amountInput == "3" then
      amount = 64
    else
      amount = "all"
    end
  end

  print("")
  print((collectMode and "Collect" or "Move") .. ": " .. selectedItem.display)
  print("Destination: " .. destination.name)
  print("Amount: " .. tostring(amount))
  write("Type YES to confirm: ")
  if read() ~= "YES" then
    return
  end

  local ok, resultOrErr = moveItemByName(selectedItem.name, destination.name, amount)
  clearTerm()
  if ok then
    print("Done.")
    print("Moved: " .. tostring(resultOrErr.moved))
    if resultOrErr.remaining and resultOrErr.remaining > 0 then
      print("Remaining: " .. tostring(resultOrErr.remaining))
    end
    if resultOrErr.failures and #resultOrErr.failures > 0 then
      print("")
      print("Warnings:")
      for _, failure in ipairs(resultOrErr.failures) do
        print("- " .. failure)
      end
    end
  else
    print("Move failed: " .. tostring(resultOrErr))
  end
  print("")
  print("Press Enter...")
  read()
end

local function terminalDumpChest()
  clearTerm()
  refreshState(true)
  print("=== Dump Chest ===")
  print("")
  if #state.inventories < 2 then
    print("Need at least 2 inventories.")
    read()
    return
  end

  for index, inv in ipairs(state.inventories) do
    print(index .. ") " .. inv.name .. " | " .. inv.usedSlots .. "/" .. inv.size)
  end

  print("")
  write("Source number: ")
  local sourceIndex = tonumber(read())
  write("Destination number: ")
  local destinationIndex = tonumber(read())
  local source = state.inventories[sourceIndex]
  local destination = state.inventories[destinationIndex]
  if not source or not destination then
    print("Invalid selection.")
    read()
    return
  end
  if source.name == destination.name then
    print("Source and destination cannot match.")
    read()
    return
  end

  write("Type YES to dump: ")
  if read() ~= "YES" then
    return
  end

  local ok, resultOrErr = dumpChestByName(source.name, destination.name)
  if ok then
    print("Dump complete. Moved: " .. tostring(resultOrErr.moved))
  else
    print("Dump failed: " .. tostring(resultOrErr))
  end
  print("")
  print("Press Enter...")
  read()
end

local function terminalLoop()
  while state.running do
    printSummary()
    write("> ")
    local input = read()

    if input == "q" then
      queueStop()
      return
    elseif input == "r" then
      refreshState(true)
      drawMonitorUI()
    elseif input == "i" then
      terminalSelectItem()
      drawMonitorUI()
    elseif input == "m" then
      terminalMoveItem()
      drawMonitorUI()
    elseif input == "p" then
      terminalRequestItem()
      drawMonitorUI()
    elseif input == "a" then
      terminalAutoSort()
      drawMonitorUI()
    elseif input == "c" then
      terminalListInventories()
      drawMonitorUI()
    elseif input == "s" then
      terminalSearch()
      drawMonitorUI()
    elseif input == "d" then
      terminalDumpChest()
      drawMonitorUI()
    elseif input == "o" then
      terminalConfigureStorage()
      refreshState(true)
      drawMonitorUI()
    end
  end
end

local function monitorLoop()
  refreshState(true)
  drawMonitorUI()
  local timer = os.startTimer(CONFIG.refreshIntervalSeconds)

  while state.running do
    local event, a, b, c = os.pullEvent()

    if event == "smart_storage_stop" then
      return
    elseif event == "timer" and a == timer then
      refreshState(false)
      drawMonitorUI()
      timer = os.startTimer(CONFIG.refreshIntervalSeconds)
    elseif event == "monitor_touch" then
      local side, x, y = a, b, c
      if side == state.monitorName then
        local zone = findHotzone(x, y)
        if zone then
          handleAction(zone)
          drawMonitorUI()
        end
      end
    elseif event == "peripheral" or event == "peripheral_detach" or event == "monitor_resize" then
      refreshState(true)
      drawMonitorUI()
    end
  end
end

loadConfig()
refreshState(true)

if state.monitor then
  parallel.waitForAny(terminalLoop, monitorLoop)
else
  terminalLoop()
end
