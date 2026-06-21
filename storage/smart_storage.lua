local VERSION = "2.0"

local CONFIG = {
  scanCacheSeconds = 2,
  defaultPageSize = 12,
  monitorTextScale = 0.5,
  monitorTopItems = 8,
  monitorBarWidth = 20,
}

local state = {
  inventories = {},
  items = {},
  itemMap = {},
  totalSlots = 0,
  usedSlots = 0,
  totalItems = 0,
  percent = 0,
  warnings = {},
  lastScanClock = nil,
  status = "Ready.",
}

local function cleanName(name)
  return tostring(name or ""):gsub("^minecraft:", "")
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

local function clearTerm()
  term.clear()
  term.setCursorPos(1, 1)
end

local function pause(message)
  print("")
  print(message or "Press Enter...")
  read()
end

local function setStatus(message)
  state.status = tostring(message or "")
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

  local ok, resultA, resultB, resultC = pcall(fn, wrapped, ...)
  if not ok then
    return nil, "Peripheral " .. tostring(name) .. " " .. tostring(fnName) .. " failed: " .. tostring(resultA)
  end

  return resultA, resultB, resultC
end

local function getNowClock()
  if os.clock then
    return os.clock()
  end

  return nil
end

local function hasFreshScan()
  local now = getNowClock()
  if not now or not state.lastScanClock then
    return false
  end

  return (now - state.lastScanClock) < CONFIG.scanCacheSeconds
end

local function choose(title, options)
  print("")
  print(title)

  for i, opt in ipairs(options) do
    print(i .. ") " .. opt)
  end

  write("> ")
  return tonumber(read())
end

local function paginateList(items, renderItem, title, emptyMessage)
  if #items == 0 then
    print(emptyMessage or "No entries.")
    pause()
    return
  end

  local page = 1
  local totalPages = math.max(1, math.ceil(#items / CONFIG.defaultPageSize))

  while true do
    clearTerm()
    print(title)
    print("Page " .. page .. "/" .. totalPages)
    print("")

    local startIndex = ((page - 1) * CONFIG.defaultPageSize) + 1
    local endIndex = math.min(startIndex + CONFIG.defaultPageSize - 1, #items)

    for i = startIndex, endIndex do
      print(renderItem(items[i], i))
    end

    print("")
    print("n = next | p = prev | q = back")
    write("> ")

    local input = read()
    if input == "n" and page < totalPages then
      page = page + 1
    elseif input == "p" and page > 1 then
      page = page - 1
    elseif input == "q" then
      return
    end
  end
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

local function discoverMonitorName()
  for _, name in ipairs(peripheral.getNames()) do
    if peripheral.getType(name) == "monitor" then
      return name
    end
  end

  return nil
end

local function getMonitor()
  local name = discoverMonitorName()
  if not name then
    return nil, nil
  end

  return peripheral.wrap(name), name
end

local function getItemDisplay(invName, slot, fallback)
  local detail = safePeripheralCall(invName, "getItemDetail", slot)
  if type(detail) == "table" and detail.displayName then
    return detail.displayName
  end

  return cleanName(fallback)
end

local function discoverInventories()
  local inventories = {}

  for _, name in ipairs(peripheral.getNames()) do
    if isInventory(name) then
      local size, err = safePeripheralCall(name, "size")
      if size then
        table.insert(inventories, {
          name = name,
          size = size,
        })
      else
        addWarning(err)
      end
    end
  end

  table.sort(inventories, function(a, b)
    return a.name < b.name
  end)

  return inventories
end

local function getUsedSlotsFromList(list)
  local used = 0
  for _, _ in pairs(list) do
    used = used + 1
  end
  return used
end

local function buildStorageState(inventories)
  local itemMap = {}
  local totalSlots = 0
  local usedSlots = 0
  local totalItems = 0

  for _, invData in ipairs(inventories) do
    totalSlots = totalSlots + invData.size

    local list, err = safePeripheralCall(invData.name, "list")
    if not list then
      addWarning(err)
    else
      invData.usedSlots = getUsedSlotsFromList(list)
      usedSlots = usedSlots + invData.usedSlots

      for slot, item in pairs(list) do
        totalItems = totalItems + item.count

        local bucket = itemMap[item.name]
        if not bucket then
          bucket = {
            name = item.name,
            display = getItemDisplay(invData.name, slot, item.name),
            total = 0,
            locations = {},
          }
          itemMap[item.name] = bucket
        end

        bucket.total = bucket.total + item.count
        table.insert(bucket.locations, {
          chestName = invData.name,
          slot = slot,
          count = item.count,
        })
      end
    end
  end

  local items = {}
  for _, item in pairs(itemMap) do
    table.insert(items, item)
  end

  table.sort(items, function(a, b)
    if a.display == b.display then
      return a.name < b.name
    end
    return a.display < b.display
  end)

  local percent = 0
  if totalSlots > 0 then
    percent = math.floor((usedSlots / totalSlots) * 100)
  end

  return {
    inventories = inventories,
    items = items,
    itemMap = itemMap,
    totalSlots = totalSlots,
    usedSlots = usedSlots,
    totalItems = totalItems,
    percent = percent,
  }
end

local function refreshState(force)
  if not force and hasFreshScan() then
    return state
  end

  state.warnings = {}

  local inventories = discoverInventories()
  local snapshot = buildStorageState(inventories)

  state.inventories = snapshot.inventories
  state.items = snapshot.items
  state.itemMap = snapshot.itemMap
  state.totalSlots = snapshot.totalSlots
  state.usedSlots = snapshot.usedSlots
  state.totalItems = snapshot.totalItems
  state.percent = snapshot.percent
  state.lastScanClock = getNowClock()

  if #inventories == 0 then
    setStatus("No inventories found.")
  elseif #state.warnings > 0 then
    setStatus("Scan completed with warnings.")
  else
    setStatus("Scan completed.")
  end

  return state
end

local function getInventoryPercent(invName, size)
  local list = safePeripheralCall(invName, "list")
  if not list then
    return 0, 0, size or 0
  end

  local total = size or 0
  local used = getUsedSlotsFromList(list)
  if total <= 0 then
    return 0, used, total
  end

  return math.floor((used / total) * 100), used, total
end

local function drawBar(target, x, y, width, percent)
  local usableWidth = math.max(1, width)
  local filled = math.floor((math.max(0, math.min(100, percent)) / 100) * usableWidth)
  local parts = {}

  for i = 1, usableWidth do
    if i <= filled then
      parts[i] = "#"
    else
      parts[i] = "-"
    end
  end

  target.setCursorPos(x, y)
  target.write("[" .. table.concat(parts) .. "] " .. percent .. "%")
end

local function drawMonitorDashboard()
  local monitor, monitorName = getMonitor()
  if not monitor then
    return false, "No monitor found."
  end

  refreshState(false)

  local ok = pcall(function()
    monitor.setTextScale(CONFIG.monitorTextScale)
    monitor.clear()

    local w, h = monitor.getSize()
    local barWidth = math.max(1, math.min(CONFIG.monitorBarWidth, w - 8))

    monitor.setCursorPos(1, 1)
    monitor.write("=== Smart Storage v" .. VERSION .. " ===")

    monitor.setCursorPos(1, 2)
    monitor.write("Monitor: " .. short(monitorName, math.max(1, w - 10)))

    monitor.setCursorPos(1, 3)
    monitor.write("Inv: " .. #state.inventories .. "  Slots: " .. state.usedSlots .. "/" .. state.totalSlots)

    monitor.setCursorPos(1, 4)
    monitor.write("Items: " .. state.totalItems .. "  Warn: " .. #state.warnings)

    drawBar(monitor, 1, 5, barWidth, state.percent)

    local line = 7
    monitor.setCursorPos(1, line)
    monitor.write("-- Chest Fill --")
    line = line + 1

    for _, invData in ipairs(state.inventories) do
      if line > h then
        return
      end

      local percent, used, total = getInventoryPercent(invData.name, invData.size)
      monitor.setCursorPos(1, line)
      monitor.write(short(invData.name, math.max(1, w - 12)) .. " " .. used .. "/" .. total .. " " .. percent .. "%")
      line = line + 1
    end

    if line + 1 <= h then
      line = line + 1
      monitor.setCursorPos(1, line)
      monitor.write("-- Top Items --")
      line = line + 1
    end

    local topItems = {}
    for _, item in ipairs(state.items) do
      table.insert(topItems, item)
    end

    table.sort(topItems, function(a, b)
      if a.total == b.total then
        return a.display < b.display
      end
      return a.total > b.total
    end)

    for i = 1, math.min(#topItems, CONFIG.monitorTopItems) do
      if line > h then
        break
      end

      local item = topItems[i]
      monitor.setCursorPos(1, line)
      monitor.write(short(item.display, math.max(1, w - 8)) .. " x" .. item.total)
      line = line + 1
    end
  end)

  if not ok then
    return false, "Monitor render failed."
  end

  return true
end

local function printWarnings()
  if #state.warnings == 0 then
    return
  end

  print("")
  print("Warnings:")
  for _, message in ipairs(state.warnings) do
    print("- " .. message)
  end
end

local function renderTerminalSummary()
  refreshState(false)

  print("=== Smart Storage v" .. VERSION .. " ===")
  print("")
  print("Inventories: " .. #state.inventories)
  print("Slots: " .. state.usedSlots .. "/" .. state.totalSlots)
  print("Full: " .. state.percent .. "%")
  print("Total item count: " .. state.totalItems)
  print("Monitor: " .. (discoverMonitorName() or "not found"))
  print("Status: " .. state.status)
  if state.lastScanClock then
    print("Scan cache: fresh")
  end
  printWarnings()
end

local function listInventories()
  clearTerm()
  refreshState(true)

  print("=== Inventories ===")
  print("")

  if #state.inventories == 0 then
    print("No inventories found.")
    pause()
    return
  end

  for i, invData in ipairs(state.inventories) do
    local percent, used, total = getInventoryPercent(invData.name, invData.size)
    print(i .. ") " .. invData.name)
    print("   Slots: " .. used .. "/" .. total .. " | Full: " .. percent .. "%")
  end

  printWarnings()
  pause()
end

local function viewChest()
  clearTerm()
  refreshState(true)

  if #state.inventories == 0 then
    print("No inventories found.")
    pause()
    return
  end

  local options = {}
  for _, invData in ipairs(state.inventories) do
    local percent, used, total = getInventoryPercent(invData.name, invData.size)
    table.insert(options, invData.name .. " [" .. used .. "/" .. total .. " - " .. percent .. "%]")
  end

  local index = choose("Select chest to view:", options)
  local selected = state.inventories[index]
  if not selected then
    print("Invalid chest.")
    pause()
    return
  end

  local list, err = safePeripheralCall(selected.name, "list")
  if not list then
    print(err)
    pause()
    return
  end

  local slots = {}
  for slot, item in pairs(list) do
    table.insert(slots, {
      slot = slot,
      name = item.name,
      display = getItemDisplay(selected.name, slot, item.name),
      count = item.count,
    })
  end

  table.sort(slots, function(a, b)
    return a.slot < b.slot
  end)

  clearTerm()
  print("=== Chest Contents ===")
  print(selected.name)
  print("")

  if #slots == 0 then
    print("Empty chest.")
    pause()
    return
  end

  paginateList(slots, function(item)
    return "Slot " .. item.slot .. ": " .. item.display .. " x" .. item.count
  end, "=== " .. selected.name .. " ===", "Empty chest.")
end

local function showSummary()
  clearTerm()
  refreshState(true)

  renderTerminalSummary()
  print("")

  if #state.items == 0 then
    print("No items found.")
    pause()
    return
  end

  paginateList(state.items, function(item)
    return item.display .. " x" .. item.total
  end, "=== All Items ===", "No items found.")
end

local function findItemsByQuery(query)
  local results = {}
  local needle = string.lower(query or "")

  for _, item in ipairs(state.items) do
    local display = string.lower(item.display)
    local name = string.lower(item.name)
    if needle == "" or string.find(display, needle, 1, true) or string.find(name, needle, 1, true) then
      table.insert(results, item)
    end
  end

  return results
end

local function chooseItemFromResults(results, title)
  if #results == 0 then
    return nil
  end

  while true do
    local page = 1
    local totalPages = math.max(1, math.ceil(#results / CONFIG.defaultPageSize))

    while true do
      clearTerm()
      print(title)
      print("Page " .. page .. "/" .. totalPages)
      print("")

      local startIndex = ((page - 1) * CONFIG.defaultPageSize) + 1
      local endIndex = math.min(startIndex + CONFIG.defaultPageSize - 1, #results)

      for i = startIndex, endIndex do
        local item = results[i]
        print(i .. ") " .. item.display .. " x" .. item.total)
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
        return nil
      else
        local index = tonumber(input)
        if index and results[index] then
          return results[index]
        end
      end
    end
  end
end

local function searchItem()
  clearTerm()
  refreshState(true)

  print("=== Search Item ===")
  write("Search: ")
  local query = read() or ""
  local results = findItemsByQuery(query)

  if #results == 0 then
    print("")
    print("No results.")
    pause()
    return
  end

  local selected = chooseItemFromResults(results, "=== Search Results ===")
  if not selected then
    return
  end

  clearTerm()
  print("=== Item Locations ===")
  print(selected.display .. " x" .. selected.total)
  print("")

  for _, loc in ipairs(selected.locations) do
    print(loc.chestName .. " | slot " .. loc.slot .. " | x" .. loc.count)
  end

  pause()
end

local function moveLocationsToDestination(locations, destinationName, requestedAmount)
  local remaining = requestedAmount
  local movedTotal = 0
  local failures = {}

  for _, loc in ipairs(locations) do
    if remaining <= 0 then
      break
    end

    if loc.chestName ~= destinationName then
      local sourceList = safePeripheralCall(loc.chestName, "list")
      if not sourceList then
        table.insert(failures, "Cannot read " .. loc.chestName)
      else
        local currentItem = sourceList[loc.slot]
        if currentItem and currentItem.name == loc.nameOrFallback then
          local moveCount = math.min(remaining, currentItem.count)
          local moved, err = safePeripheralCall(loc.chestName, "pushItems", destinationName, loc.slot, moveCount)
          if moved then
            movedTotal = movedTotal + moved
            remaining = remaining - moved
            if moved < moveCount then
              table.insert(failures, "Partial move from " .. loc.chestName .. " slot " .. loc.slot)
            end
          else
            table.insert(failures, err or ("Move failed from " .. loc.chestName))
          end
        else
          table.insert(failures, "Item changed in " .. loc.chestName .. " slot " .. loc.slot)
        end
      end
    end
  end

  return movedTotal, remaining, failures
end

local function chooseDestination()
  if #state.inventories < 2 then
    return nil, "Need at least 2 inventories."
  end

  local options = {}
  for _, invData in ipairs(state.inventories) do
    local percent, used, total = getInventoryPercent(invData.name, invData.size)
    table.insert(options, invData.name .. " [" .. used .. "/" .. total .. " - " .. percent .. "%]")
  end

  local index = choose("Select destination chest:", options)
  local selected = state.inventories[index]
  if not selected then
    return nil, "Invalid destination."
  end

  return selected
end

local function moveItemWizard()
  clearTerm()
  refreshState(true)

  local destination, err = chooseDestination()
  if not destination then
    print(err)
    pause()
    return
  end

  print("")
  print("Search item name or empty to list all:")
  write("> ")
  local query = read() or ""
  local candidates = findItemsByQuery(query)

  local filtered = {}
  for _, item in ipairs(candidates) do
    local locations = {}
    for _, loc in ipairs(item.locations) do
      if loc.chestName ~= destination.name then
        table.insert(locations, {
          chestName = loc.chestName,
          slot = loc.slot,
          count = loc.count,
          nameOrFallback = item.name,
        })
      end
    end

    if #locations > 0 then
      table.insert(filtered, {
        name = item.name,
        display = item.display,
        total = item.total,
        locations = locations,
      })
    end
  end

  if #filtered == 0 then
    print("No items available to move.")
    pause()
    return
  end

  local selected = chooseItemFromResults(filtered, "=== Select Item ===")
  if not selected then
    return
  end

  print("")
  print("Selected: " .. selected.display)
  print("Available: " .. selected.total)
  write("Amount or all: ")
  local input = read()

  local amount
  if input == "all" then
    amount = selected.total
  else
    amount = tonumber(input)
  end

  if not amount or amount <= 0 then
    print("Invalid amount.")
    pause()
    return
  end

  local movedTotal, remaining, failures = moveLocationsToDestination(selected.locations, destination.name, amount)
  refreshState(true)
  drawMonitorDashboard()

  print("")
  print("Moved: " .. movedTotal)
  print("Item: " .. selected.display)
  print("To: " .. destination.name)
  if remaining > 0 then
    print("Not moved: " .. remaining)
  end
  if #failures > 0 then
    print("")
    print("Warnings:")
    for _, failure in ipairs(failures) do
      print("- " .. failure)
    end
  end

  pause()
end

local function collectOneItem()
  clearTerm()
  refreshState(true)

  if #state.inventories < 2 then
    print("Need at least 2 inventories.")
    pause()
    return
  end

  print("=== Collect Item To One Chest ===")
  print("This moves all of one selected item to one destination.")

  local destination, err = chooseDestination()
  if not destination then
    print(err)
    pause()
    return
  end

  print("")
  print("Search item:")
  write("> ")
  local query = read() or ""
  local results = findItemsByQuery(query)

  local filtered = {}
  for _, item in ipairs(results) do
    local locations = {}
    local total = 0

    for _, loc in ipairs(item.locations) do
      if loc.chestName ~= destination.name then
        total = total + loc.count
        table.insert(locations, {
          chestName = loc.chestName,
          slot = loc.slot,
          count = loc.count,
          nameOrFallback = item.name,
        })
      end
    end

    if total > 0 then
      table.insert(filtered, {
        name = item.name,
        display = item.display,
        total = total,
        locations = locations,
      })
    end
  end

  if #filtered == 0 then
    print("No items found outside the destination chest.")
    pause()
    return
  end

  local selected = chooseItemFromResults(filtered, "=== Select Item To Collect ===")
  if not selected then
    return
  end

  local movedTotal, remaining, failures = moveLocationsToDestination(selected.locations, destination.name, selected.total)
  refreshState(true)
  drawMonitorDashboard()

  print("")
  print("Collected: " .. movedTotal .. "x " .. selected.display)
  print("To: " .. destination.name)
  if remaining > 0 then
    print("Not moved: " .. remaining)
  end
  if #failures > 0 then
    print("")
    print("Warnings:")
    for _, failure in ipairs(failures) do
      print("- " .. failure)
    end
  end

  pause()
end

local function dumpChest()
  clearTerm()
  refreshState(true)

  if #state.inventories < 2 then
    print("Need at least 2 inventories.")
    pause()
    return
  end

  local sourceOptions = {}
  for _, invData in ipairs(state.inventories) do
    table.insert(sourceOptions, invData.name)
  end

  local sourceIndex = choose("Select source chest:", sourceOptions)
  local source = state.inventories[sourceIndex]
  if not source then
    print("Invalid source.")
    pause()
    return
  end

  local destinationOptions = {}
  local destinationMap = {}
  for _, invData in ipairs(state.inventories) do
    if invData.name ~= source.name then
      table.insert(destinationOptions, invData.name)
      table.insert(destinationMap, invData)
    end
  end

  local destinationIndex = choose("Select destination chest:", destinationOptions)
  local destination = destinationMap[destinationIndex]
  if not destination then
    print("Invalid destination.")
    pause()
    return
  end

  print("")
  print("Moving all items from:")
  print(source.name)
  print("To:")
  print(destination.name)
  print("")
  write("Type YES to confirm: ")

  if read() ~= "YES" then
    print("Cancelled.")
    pause()
    return
  end

  local sourceList, err = safePeripheralCall(source.name, "list")
  if not sourceList then
    print(err)
    pause()
    return
  end

  local movedTotal = 0
  local failures = {}

  for slot, item in pairs(sourceList) do
    local moved, moveErr = safePeripheralCall(source.name, "pushItems", destination.name, slot, item.count)
    if moved then
      movedTotal = movedTotal + moved
      if moved < item.count then
        table.insert(failures, "Partial move from slot " .. slot)
      end
    else
      table.insert(failures, moveErr or ("Failed moving slot " .. slot))
    end
  end

  refreshState(true)
  drawMonitorDashboard()

  print("")
  print("Moved total items: " .. movedTotal)
  if #failures > 0 then
    print("")
    print("Warnings:")
    for _, failure in ipairs(failures) do
      print("- " .. failure)
    end
  end

  pause()
end

local function refreshMonitorOnce()
  refreshState(true)
  local ok, err = drawMonitorDashboard()
  if ok then
    print("Monitor refreshed.")
  else
    print(err)
  end
  pause()
end

local function autoRefreshMonitor()
  clearTerm()
  print("Auto-refresh mode.")
  print("Works with or without a monitor.")
  print("Press q to stop.")
  print("")

  local timer = os.startTimer(0)

  while true do
    local event, a = os.pullEvent()

    if event == "timer" and a == timer then
      refreshState(true)
      local ok = drawMonitorDashboard()
      clearTerm()
      renderTerminalSummary()
      print("")
      if ok then
        print("Monitor dashboard updated.")
      else
        print("No monitor found. Terminal summary only.")
      end
      print("")
      print("Press q to stop.")
      timer = os.startTimer(CONFIG.scanCacheSeconds)
    elseif event == "char" and a == "q" then
      return
    elseif event == "peripheral" or event == "peripheral_detach" or event == "monitor_resize" then
      timer = os.startTimer(0)
    end
  end
end

local function mainMenu()
  while true do
    clearTerm()
    refreshState(false)
    drawMonitorDashboard()
    renderTerminalSummary()
    print("")
    print("1) Storage summary")
    print("2) View chest contents")
    print("3) Search item")
    print("4) Move item")
    print("5) Collect one item to chest")
    print("6) Dump one chest to another")
    print("7) List inventories")
    print("8) Refresh monitor/dashboard")
    print("9) Auto-refresh mode")
    print("r) Force rescan")
    print("0) Exit")
    print("")

    write("> ")
    local choice = read()

    if choice == "1" then
      showSummary()
    elseif choice == "2" then
      viewChest()
    elseif choice == "3" then
      searchItem()
    elseif choice == "4" then
      moveItemWizard()
    elseif choice == "5" then
      collectOneItem()
    elseif choice == "6" then
      dumpChest()
    elseif choice == "7" then
      listInventories()
    elseif choice == "8" then
      clearTerm()
      refreshMonitorOnce()
    elseif choice == "9" then
      autoRefreshMonitor()
    elseif choice == "r" then
      refreshState(true)
      setStatus("Forced rescan completed.")
    elseif choice == "0" then
      clearTerm()
      print("Bye.")
      return
    else
      print("Invalid option.")
      sleep(1)
    end
  end
end

mainMenu()
