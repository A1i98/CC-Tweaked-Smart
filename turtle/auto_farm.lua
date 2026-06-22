-- auto_farm.lua
--
-- Automatic crop farming turtle for CC:Tweaked.
--
-- Setup:
-- - Place the turtle one block above the farm, at a corner tile.
-- - Face it along the first row of the field.
-- - Put a chest behind the turtle at the home position.
-- - Keep seeds/crops/fuel in the turtle and optionally extra supplies in the chest.
--
-- Usage:
--   auto_farm once <width> <length>
--   auto_farm start <width> <length> [minutes_between_passes]
--
-- Notes:
-- - Supports common vanilla crops by default.
-- - The turtle harvests mature crops, replants immediately, returns home,
--   drops produce in the chest behind it, and waits for the next cycle.
-- - width = number of farm rows (side-to-side).
-- - length = number of crop tiles in each row (forward distance).

local VERSION = "1.0"
local DEFAULT_INTERVAL_MINUTES = 15
local MIN_SEED_KEEP = 16
local MIN_FUEL_TO_START = 200
local MOVE_RETRY_COUNT = 8
local MOVE_RETRY_DELAY = 0.2

local CROP_DEFS = {
  ["minecraft:wheat"] = {
    maxAge = 7,
    seeds = {"minecraft:wheat_seeds"},
    keepCount = 16,
  },
  ["minecraft:carrots"] = {
    maxAge = 7,
    seeds = {"minecraft:carrot"},
    keepCount = 4,
  },
  ["minecraft:potatoes"] = {
    maxAge = 7,
    seeds = {"minecraft:potato"},
    keepCount = 4,
  },
  ["minecraft:beetroots"] = {
    maxAge = 3,
    seeds = {"minecraft:beetroot_seeds"},
    keepCount = 16,
  },
  ["minecraft:nether_wart"] = {
    maxAge = 3,
    seeds = {"minecraft:nether_wart"},
    keepCount = 4,
  },
}

local state = {
  x = 0,
  z = 0,
  heading = 0, -- 0 east, 1 south, 2 west, 3 north
  homeInventorySide = nil,
  homeInventoryType = nil,
}

local function printUsage()
  print("auto_farm " .. VERSION)
  print("Usage:")
  print("  auto_farm once <width> <length>")
  print("  auto_farm start <width> <length> [minutes_between_passes]")
  print("")
  print("width  = row count")
  print("length = forward tiles per row")
end

local function fuelValue()
  local fuel = turtle.getFuelLevel()
  if fuel == "unlimited" then
    return math.huge
  end
  return fuel
end

local function refuelFromInventory()
  local oldSlot = turtle.getSelectedSlot()
  local consumed = 0

  for slot = 1, 16 do
    turtle.select(slot)
    if turtle.getItemCount(slot) > 0 and turtle.refuel(0) then
      turtle.refuel()
      consumed = consumed + 1
    end
  end

  turtle.select(oldSlot)
  return consumed
end

local function turnLeft()
  turtle.turnLeft()
  state.heading = (state.heading + 3) % 4
end

local function turnRight()
  turtle.turnRight()
  state.heading = (state.heading + 1) % 4
end

local function turnAround()
  turtle.turnLeft()
  turtle.turnLeft()
  state.heading = (state.heading + 2) % 4
end

local function face(targetHeading)
  while state.heading ~= targetHeading do
    local diff = (targetHeading - state.heading) % 4
    if diff == 1 then
      turnRight()
    elseif diff == 2 then
      turnAround()
    else
      turnLeft()
    end
  end
end

local function digForward()
  while turtle.detect() do
    turtle.dig()
    turtle.attack()
    sleep(MOVE_RETRY_DELAY)
  end
end

local function safeForward()
  if fuelValue() ~= math.huge and fuelValue() <= 0 then
    refuelFromInventory()
  end

  for _ = 1, MOVE_RETRY_COUNT do
    digForward()
    local ok = turtle.forward()
    if ok then
      if state.heading == 0 then
        state.x = state.x + 1
      elseif state.heading == 1 then
        state.z = state.z + 1
      elseif state.heading == 2 then
        state.x = state.x - 1
      else
        state.z = state.z - 1
      end
      return true
    end

    turtle.attack()
    sleep(MOVE_RETRY_DELAY)
  end

  return false, "Cannot move forward."
end

local function interactWithSide(side, action)
  if side == "front" then
    return action()
  elseif side == "back" then
    turnAround()
    local resultA, resultB = action()
    turnAround()
    return resultA, resultB
  elseif side == "left" then
    turnLeft()
    local resultA, resultB = action()
    turnRight()
    return resultA, resultB
  elseif side == "right" then
    turnRight()
    local resultA, resultB = action()
    turnLeft()
    return resultA, resultB
  elseif side == "up" then
    return action("up")
  elseif side == "down" then
    return action("down")
  end
  return false, "Unknown side"
end

local function withHomeInventory(action)
  local side = state.homeInventorySide
  local kind = state.homeInventoryType
  if not side then
    side, kind = detectAndCacheHomeInventory()
  end

  if not side then
    return false, "No adjacent inventory found at home.", nil
  end

  local ok, err = interactWithSide(side, action)
  return ok, err, kind
end

local function findAdjacentInventory()
  local sides = {"back", "front", "left", "right", "up", "down"}
  for _, side in ipairs(sides) do
    local wrapped = peripheral.wrap(side)
    if wrapped and type(wrapped.list) == "function" and type(wrapped.size) == "function" then
      return side, peripheral.getType(side)
    end
  end
  return nil, nil
end

local function detectAndCacheHomeInventory()
  local side, kind = findAdjacentInventory()
  state.homeInventorySide = side
  state.homeInventoryType = kind
  return side, kind
end

local function countItemByName(itemName)
  local total = 0
  for slot = 1, 16 do
    local detail = turtle.getItemDetail(slot)
    if detail and detail.name == itemName then
      total = total + detail.count
    end
  end
  return total
end

local function findSeedSlot(seedNames)
  for _, seedName in ipairs(seedNames) do
    for slot = 1, 16 do
      local detail = turtle.getItemDetail(slot)
      if detail and detail.name == seedName then
        return slot
      end
    end
  end
  return nil
end

local function isAtHome()
  return state.x == 0 and state.z == 0
end

local function maybeSuckSeeds(seedNames)
  return
end

local function detectCropDown()
  local ok, data = turtle.inspectDown()
  if not ok or type(data) ~= "table" then
    return nil
  end

  local def = CROP_DEFS[data.name]
  if not def then
    return nil
  end

  return data, def
end

local function isMatureCrop(block, def)
  local age = block.state and block.state.age
  if type(age) ~= "number" then
    return false
  end
  return age >= def.maxAge
end

local function replant(def)
  local slot = findSeedSlot(def.seeds)
  if not slot then
    return false, "No seeds available for replant."
  end

  turtle.select(slot)
  local ok, err = turtle.placeDown()
  if ok then
    return true
  end
  return false, err or "Cannot replant."
end

local function harvestCurrentTile()
  local block, def = detectCropDown()
  if not block or not def then
    return
  end

  if not isMatureCrop(block, def) then
    return
  end

  turtle.digDown()
  sleep(0.1)
  local ok, err = replant(def)
  if not ok then
    print("Replant warning: " .. tostring(err))
  end
end

local function estimateFuelNeeded(width, length)
  local tiles = width * length
  local travel = math.max(0, tiles - 1)
  local returnTrip = width + length + 10
  return travel + returnTrip
end

local function ensureFuel(width, length)
  if fuelValue() == math.huge then
    return true
  end

  refuelFromInventory()
  local needed = math.max(MIN_FUEL_TO_START, estimateFuelNeeded(width, length))
  if fuelValue() >= needed then
    return true
  end

  local oldSlot = turtle.getSelectedSlot()
  turtle.select(16)
  withHomeInventory(function(vertical)
    if vertical == "up" then
      return turtle.suckUp(64)
    elseif vertical == "down" then
      return turtle.suckDown(64)
    end
    return turtle.suck(64)
  end)
  turtle.select(oldSlot)
  refuelFromInventory()
  return fuelValue() >= needed
end

local function goHome()
  while state.x > 0 do
    face(2)
    local ok, err = safeForward()
    if not ok then
      return false, err
    end
  end

  while state.x < 0 do
    face(0)
    local ok, err = safeForward()
    if not ok then
      return false, err
    end
  end

  while state.z > 0 do
    face(3)
    local ok, err = safeForward()
    if not ok then
      return false, err
    end
  end

  while state.z < 0 do
    face(1)
    local ok, err = safeForward()
    if not ok then
      return false, err
    end
  end

  face(0)
  return true
end

local function keepSlotItem(slot, detail, dropFn)
  if not detail then
    return false
  end

  for _, def in pairs(CROP_DEFS) do
    for _, seedName in ipairs(def.seeds) do
      if detail.name == seedName then
        local keepCount = def.keepCount or MIN_SEED_KEEP
        if detail.count <= keepCount then
          return true
        end
        turtle.select(slot)
        local ok = dropFn(detail.count - keepCount)
        if not ok then
          return true
        end
        return true
      end
    end
  end

  turtle.select(slot)
  if turtle.refuel(0) then
    return true
  end

  return false
end

local function depositProduce()
  local oldSlot = turtle.getSelectedSlot()
  local droppedAny = false
  local failures = {}

  local ok, err, chestType = withHomeInventory(function(vertical)
    local function dropCurrent(count)
      if vertical == "up" then
        return turtle.dropUp(count)
      elseif vertical == "down" then
        return turtle.dropDown(count)
      end
      return turtle.drop(count)
    end

    for slot = 1, 16 do
      local detail = turtle.getItemDetail(slot)
      if detail then
        local keep = keepSlotItem(slot, detail, dropCurrent)
        if not keep then
          turtle.select(slot)
          local dropOk, dropErr = dropCurrent()
          if dropOk then
            droppedAny = true
          else
            table.insert(failures, "Slot " .. slot .. " (" .. detail.name .. "): " .. tostring(dropErr or "drop failed"))
          end
        end
      end
    end
    return true
  end)

  turtle.select(oldSlot)
  if not ok then
    return false, tostring(err)
  end
  if #failures > 0 then
    return false, table.concat(failures, " | ")
  end

  return true, droppedAny and ("Dropped items into " .. chestType) or "Nothing to drop."
end

local function stepToNextRow(goSouth)
  if goSouth then
    turnRight()
    local ok, err = safeForward()
    if not ok then
      return false, err
    end
    turnRight()
  else
    turnLeft()
    local ok, err = safeForward()
    if not ok then
      return false, err
    end
    turnLeft()
  end
  return true
end

local function runFarmPass(width, length)
  if not ensureFuel(width, length) then
    return false, "Not enough fuel to start."
  end

  print("Starting farm pass rows=" .. width .. " length=" .. length)
  for row = 1, width do
    for col = 1, length do
      harvestCurrentTile()
      if col < length then
        local ok, err = safeForward()
        if not ok then
          return false, err
        end
      end
    end

    if row < width then
      local movingEast = (row % 2 == 1)
      local ok, err = stepToNextRow(movingEast)
      if not ok then
        return false, err
      end
    end
  end

  local ok, err = goHome()
  if not ok then
    return false, err
  end

  local depositOk, depositErr = depositProduce()
  if not depositOk then
    return false, depositErr
  end
  maybeSuckSeeds({"minecraft:wheat_seeds", "minecraft:carrot", "minecraft:potato", "minecraft:beetroot_seeds", "minecraft:nether_wart"})
  refuelFromInventory()
  print("Farm pass complete. " .. tostring(depositErr))
  return true
end

local function sleepMinutes(minutes)
  local seconds = math.max(1, math.floor(minutes * 60))
  while seconds > 0 do
    local chunk = math.min(seconds, 30)
    sleep(chunk)
    seconds = seconds - chunk
  end
end

local args = {...}
local command = args[1]
local width = tonumber(args[2])
local length = tonumber(args[3])

if not command then
  printUsage()
  return
end

if command ~= "once" and command ~= "start" then
  printUsage()
  return
end

if not width or not length or width <= 0 or length <= 0 then
  printUsage()
  return
end

print("auto_farm " .. VERSION)
print("Rows (width): " .. width)
print("Forward length: " .. length)
local detectedSide = detectAndCacheHomeInventory()
print("Home inventory side: " .. tostring(detectedSide or "not found"))

if command == "once" then
  local ok, err = runFarmPass(width, length)
  if not ok then
    print("Error: " .. tostring(err))
  end
  return
end

local intervalMinutes = tonumber(args[4]) or DEFAULT_INTERVAL_MINUTES
print("Interval: " .. intervalMinutes .. " minute(s)")
print("Press Ctrl+T to stop.")

while true do
  local ok, err = runFarmPass(width, length)
  if not ok then
    print("Error: " .. tostring(err))
  end
  print("Waiting " .. intervalMinutes .. " minute(s) before next pass...")
  sleepMinutes(intervalMinutes)
end
