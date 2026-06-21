-- branch_miner.lua
--
-- Usage:
--   branch_miner start <main_length> <branch_length> [branch_spacing]
--   branch_miner resume
--   branch_miner status
--   branch_miner reset
--
-- Assumptions:
-- - Place the turtle at "home", facing into the main tunnel direction.
-- - Put a chest or other inventory adjacent to home. Preferred side order for
--   unload/refuel is back, down, up, front, left, right.
-- - Slot 16 is reserved for fuel handling when possible.
-- - GPS is optional. If available, the turtle will use world coordinates and
--   calibrate its heading. Otherwise it falls back to local dead reckoning.

local STATE_FILE = "branch_miner_state"
local VERSION = 1

local CONFIG = {
  reservedFuelSlot = 16,
  inventoryReserveSlots = {
    [16] = true,
  },
  movementRetryCount = 8,
  movementRetryDelay = 0.2,
  safetyFuelMargin = 24,
  gpsTimeout = 2,
  statusSyncEveryMoves = 48,
  inventoryCheckEveryMoves = 12,
  fuelCheckEveryMoves = 8,
  stateFlushEveryMoves = 16,
}

local SIDES = {"back", "down", "up", "front", "left", "right"}

local state = {
  version = VERSION,
  usesGps = false,
  home = {x = 0, y = 0, z = 0},
  pos = {x = 0, y = 0, z = 0},
  heading = 0,
  homeHeading = 0,
  status = "idle",
  lastError = "",
  moveCount = 0,
  stats = {
    returnsHome = 0,
    deposits = 0,
    refuels = 0,
  },
  config = nil,
  job = nil,
  dirty = false,
  lastInventoryCheckMove = 0,
  lastFuelCheckMove = 0,
  cachedInventoryFree = true,
}

local function clonePosition(pos)
  return {x = pos.x, y = pos.y, z = pos.z}
end

local function saveState()
  state.dirty = false
  local handle = fs.open(STATE_FILE, "w")
  if not handle then
    error("Cannot open state file for writing: " .. STATE_FILE)
  end

  handle.write(textutils.serialize(state))
  handle.close()
end

local function loadState()
  if not fs.exists(STATE_FILE) then
    return false
  end

  local handle = fs.open(STATE_FILE, "r")
  if not handle then
    error("Cannot open state file for reading: " .. STATE_FILE)
  end

  local raw = handle.readAll()
  handle.close()

  local loaded = textutils.unserialize(raw)
  if type(loaded) ~= "table" then
    error("Invalid state file.")
  end

  state = loaded
  state.dirty = false
  state.lastInventoryCheckMove = state.lastInventoryCheckMove or 0
  state.lastFuelCheckMove = state.lastFuelCheckMove or 0
  if state.cachedInventoryFree == nil then
    state.cachedInventoryFree = true
  end
  return true
end

local function markDirty()
  state.dirty = true
end

local function flushState(force)
  if force or state.dirty then
    saveState()
  end
end

local function deleteState()
  if fs.exists(STATE_FILE) then
    fs.delete(STATE_FILE)
  end
end

local function setError(message)
  state.lastError = tostring(message or "")
  state.status = "error"
  flushState(true)
end

local function clearError()
  state.lastError = ""
end

local function fuelValue()
  local fuel = turtle.getFuelLevel()
  if fuel == "unlimited" then
    return math.huge
  end
  return fuel
end

local function locateGps()
  local x, y, z = gps.locate(CONFIG.gpsTimeout)
  if not x then
    return nil
  end

  return {
    x = math.floor(x + 0.5),
    y = math.floor(y + 0.5),
    z = math.floor(z + 0.5),
  }
end

local function syncGpsPosition()
  if not state.usesGps then
    return false
  end

  local pos = locateGps()
  if not pos then
    return false
  end

  state.pos = pos
  markDirty()
  return true
end

local function deltaForHeading(heading)
  if heading == 0 then
    return 0, 0, -1
  elseif heading == 1 then
    return 1, 0, 0
  elseif heading == 2 then
    return 0, 0, 1
  else
    return -1, 0, 0
  end
end

local function positionAfterForward(pos, heading)
  local dx, dy, dz = deltaForHeading(heading)
  return {
    x = pos.x + dx,
    y = pos.y + dy,
    z = pos.z + dz,
  }
end

local function positionAfterUp(pos)
  return {x = pos.x, y = pos.y + 1, z = pos.z}
end

local function positionAfterDown(pos)
  return {x = pos.x, y = pos.y - 1, z = pos.z}
end

local function distanceBetween(a, b)
  return math.abs(a.x - b.x) + math.abs(a.y - b.y) + math.abs(a.z - b.z)
end

local function distanceHomeFrom(pos)
  return distanceBetween(pos, state.home)
end

local function inventoryHasFreeMiningSlot()
  for slot = 1, 16 do
    if not CONFIG.inventoryReserveSlots[slot] and turtle.getItemCount(slot) == 0 then
      return true
    end
  end

  return false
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
  if consumed > 0 then
    state.stats.refuels = state.stats.refuels + consumed
    markDirty()
  end
end

local function withFacingSide(side, fn)
  if side == "front" then
    return fn()
  elseif side == "back" then
    turtle.turnLeft()
    turtle.turnLeft()
    local result = fn()
    turtle.turnLeft()
    turtle.turnLeft()
    return result
  elseif side == "left" then
    turtle.turnLeft()
    local result = fn()
    turtle.turnRight()
    return result
  elseif side == "right" then
    turtle.turnRight()
    local result = fn()
    turtle.turnLeft()
    return result
  elseif side == "up" then
    return fn("up")
  elseif side == "down" then
    return fn("down")
  end

  return nil
end

local function getAdjacentInventorySide()
  for _, side in ipairs(SIDES) do
    local wrapped = peripheral.wrap(side)
    if wrapped and type(wrapped.list) == "function" and type(wrapped.size) == "function" then
      return side
    end
  end

  return nil
end

local function dropSelectedToSide(side)
  return withFacingSide(side, function(vertical)
    if vertical == "up" then
      return turtle.dropUp()
    elseif vertical == "down" then
      return turtle.dropDown()
    end
    return turtle.drop()
  end)
end

local function suckFromSide(side, amount)
  return withFacingSide(side, function(vertical)
    if vertical == "up" then
      return turtle.suckUp(amount)
    elseif vertical == "down" then
      return turtle.suckDown(amount)
    end
    return turtle.suck(amount)
  end)
end

local function depositInventory()
  local side = getAdjacentInventorySide()
  if not side then
    return false, "No adjacent home inventory found for unload."
  end

  refuelFromInventory()

  local oldSlot = turtle.getSelectedSlot()
  for slot = 1, 16 do
    turtle.select(slot)

    if turtle.getItemCount(slot) > 0 then
      local shouldKeep = CONFIG.inventoryReserveSlots[slot] and turtle.refuel(0)
      if not shouldKeep then
        dropSelectedToSide(side)
      end
    end
  end

  turtle.select(oldSlot)
  state.stats.deposits = state.stats.deposits + 1
  markDirty()
  return true
end

local function refuelFromHomeInventory(minFuelNeeded)
  local side = getAdjacentInventorySide()
  if not side then
    return false
  end

  local oldSlot = turtle.getSelectedSlot()
  turtle.select(CONFIG.reservedFuelSlot)

  while fuelValue() < minFuelNeeded do
    if turtle.getItemCount(CONFIG.reservedFuelSlot) > 0 and not turtle.refuel(0) then
      dropSelectedToSide(side)
    end

    if turtle.getItemCount(CONFIG.reservedFuelSlot) == 0 then
      local sucked = suckFromSide(side, 16)
      if not sucked then
        break
      end
    end

    if turtle.getItemCount(CONFIG.reservedFuelSlot) > 0 and turtle.refuel(0) then
      turtle.refuel()
      state.stats.refuels = state.stats.refuels + 1
      markDirty()
    else
      if turtle.getItemCount(CONFIG.reservedFuelSlot) > 0 then
        dropSelectedToSide(side)
      end
      break
    end
  end

  turtle.select(oldSlot)
  return fuelValue() >= minFuelNeeded
end

local function digForward()
  while turtle.detect() do
    turtle.dig()
    turtle.attack()
    sleep(CONFIG.movementRetryDelay)
  end
end

local function digUp()
  while turtle.detectUp() do
    turtle.digUp()
    turtle.attackUp()
    sleep(CONFIG.movementRetryDelay)
  end
end

local function digDown()
  while turtle.detectDown() do
    turtle.digDown()
    turtle.attackDown()
    sleep(CONFIG.movementRetryDelay)
  end
end

local function noteMove()
  state.moveCount = (state.moveCount or 0) + 1
  markDirty()
  if state.usesGps and (state.moveCount % CONFIG.statusSyncEveryMoves == 0) then
    syncGpsPosition()
  end
  if state.moveCount % CONFIG.stateFlushEveryMoves == 0 then
    flushState(false)
  end
end

local function turnLeft()
  turtle.turnLeft()
  state.heading = (state.heading + 3) % 4
  noteMove()
end

local function turnRight()
  turtle.turnRight()
  state.heading = (state.heading + 1) % 4
  noteMove()
end

local function turnAround()
  turtle.turnLeft()
  turtle.turnLeft()
  state.heading = (state.heading + 2) % 4
  noteMove()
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

local function calibrateHeadingFromGps()
  if not state.usesGps then
    return false
  end

  local p1 = locateGps()
  if not p1 then
    return false
  end

  digForward()
  for _ = 1, CONFIG.movementRetryCount do
    if turtle.forward() then
      local p2 = locateGps()
      if p2 then
        local dx = p2.x - p1.x
        local dz = p2.z - p1.z

        if dx == 1 then state.heading = 1 end
        if dx == -1 then state.heading = 3 end
        if dz == 1 then state.heading = 2 end
        if dz == -1 then state.heading = 0 end

        state.pos = p2
        markDirty()

        turnAround()
        digForward()
        turtle.forward()
        state.pos = p1
        turnAround()
        flushState(true)
        return true
      end
      break
    end

    turtle.attack()
    sleep(CONFIG.movementRetryDelay)
    digForward()
  end

  return false
end

local function safeForward()
  digForward()
  digUp()

  for _ = 1, CONFIG.movementRetryCount do
    if turtle.forward() then
      state.pos = positionAfterForward(state.pos, state.heading)
      noteMove()
      digUp()
      return true
    end

    turtle.attack()
    digForward()
    sleep(CONFIG.movementRetryDelay)
  end

  return false, "Cannot move forward."
end

local function safeUp()
  digUp()

  for _ = 1, CONFIG.movementRetryCount do
    if turtle.up() then
      state.pos = positionAfterUp(state.pos)
      noteMove()
      return true
    end

    turtle.attackUp()
    digUp()
    sleep(CONFIG.movementRetryDelay)
  end

  return false, "Cannot move up."
end

local function safeDown()
  digDown()

  for _ = 1, CONFIG.movementRetryCount do
    if turtle.down() then
      state.pos = positionAfterDown(state.pos)
      noteMove()
      return true
    end

    turtle.attackDown()
    digDown()
    sleep(CONFIG.movementRetryDelay)
  end

  return false, "Cannot move down."
end

local function ensureFuelForProjectedPosition(projectedPos)
  local fuel = fuelValue()
  if fuel == math.huge then
    return true
  end

  local needed = distanceHomeFrom(projectedPos) + CONFIG.safetyFuelMargin
  if fuel > needed then
    return true
  end

  refuelFromInventory()
  fuel = fuelValue()
  return fuel > needed, needed
end

local function goToPosition(target)
  while state.pos.y < target.y do
    local ok, err = safeUp()
    if not ok then
      return false, err
    end
  end

  while state.pos.y > target.y do
    local ok, err = safeDown()
    if not ok then
      return false, err
    end
  end

  while state.pos.x < target.x do
    face(1)
    local ok, err = safeForward()
    if not ok then
      return false, err
    end
  end

  while state.pos.x > target.x do
    face(3)
    local ok, err = safeForward()
    if not ok then
      return false, err
    end
  end

  while state.pos.z < target.z do
    face(2)
    local ok, err = safeForward()
    if not ok then
      return false, err
    end
  end

  while state.pos.z > target.z do
    face(0)
    local ok, err = safeForward()
    if not ok then
      return false, err
    end
  end

  return true
end

local function serviceAtHome(reason)
  local returnPos = clonePosition(state.pos)
  local returnHeading = state.heading

  state.status = "returning_home_for_" .. reason
  flushState(true)

  local ok, err = goToPosition(state.home)
  if not ok then
    return false, err
  end

  face(state.homeHeading)
  state.stats.returnsHome = state.stats.returnsHome + 1
  flushState(true)

  local depositOk, depositErr = depositInventory()
  if not depositOk then
    return false, depositErr
  end

  local minimumFuel = distanceBetween(returnPos, state.home) + CONFIG.safetyFuelMargin
  refuelFromInventory()
  if fuelValue() < minimumFuel then
    refuelFromHomeInventory(minimumFuel)
  end

  if fuelValue() < minimumFuel then
    return false, "Not enough fuel to resume safely. Need at least " .. minimumFuel .. "."
  end

  state.status = "resuming_from_home"
  flushState(true)

  ok, err = goToPosition(returnPos)
  if not ok then
    return false, err
  end

  face(returnHeading)
  state.status = "mining"
  flushState(true)
  return true
end

local function shouldRunFuelCheck()
  return (state.moveCount - (state.lastFuelCheckMove or 0)) >= CONFIG.fuelCheckEveryMoves
end

local function shouldRunInventoryCheck()
  return (state.moveCount - (state.lastInventoryCheckMove or 0)) >= CONFIG.inventoryCheckEveryMoves
end

local function ensureOperationalReadiness(projectedPos, forceChecks)
  local runFuelCheck = forceChecks or shouldRunFuelCheck()
  local runInventoryCheck = forceChecks or shouldRunInventoryCheck()

  if runFuelCheck then
    state.lastFuelCheckMove = state.moveCount
    refuelFromInventory()
  end

  local enoughFuel = true
  if runFuelCheck then
    enoughFuel = ensureFuelForProjectedPosition(projectedPos)
  end
  if not enoughFuel then
    local ok, err = serviceAtHome("low_fuel")
    if not ok then
      return false, err
    end

    local safe = ensureFuelForProjectedPosition(projectedPos)
    if not safe then
      return false, "Still not enough fuel after returning home."
    end
  end

  if runInventoryCheck then
    state.lastInventoryCheckMove = state.moveCount
    state.cachedInventoryFree = inventoryHasFreeMiningSlot()
    markDirty()
  end

  if not state.cachedInventoryFree then
    local ok, err = serviceAtHome("full_inventory")
    if not ok then
      return false, err
    end
    state.cachedInventoryFree = true
    markDirty()
  end

  return true
end

local function mineTunnelStep()
  local projected = positionAfterForward(state.pos, state.heading)
  local ok, err = ensureOperationalReadiness(projected, false)
  if not ok then
    return false, err
  end

  digForward()
  digUp()
  return safeForward()
end

local function initialiseJob(mainLength, branchLength, branchSpacing)
  local gpsPos = locateGps()
  state.usesGps = gpsPos ~= nil
  state.pos = gpsPos or {x = 0, y = 0, z = 0}
  state.home = clonePosition(state.pos)
  state.heading = 0
  state.homeHeading = 0
  state.status = "initialising"
  clearError()

  if state.usesGps then
    calibrateHeadingFromGps()
    state.home = clonePosition(state.pos)
    state.homeHeading = state.heading
  end

  state.config = {
    mainLength = mainLength,
    branchLength = branchLength,
    branchSpacing = branchSpacing,
  }

  state.job = {
    active = true,
    mainStep = 0,
    stage = "main_forward",
    branchSide = nil,
    branchProgress = 0,
  }

  flushState(true)
end

local function runJob()
  if not state.job or not state.job.active then
    return false, "No active job."
  end

  while state.job and state.job.active do
    local job = state.job
    local cfg = state.config
    state.status = "mining"
    markDirty()

    if job.stage == "main_forward" then
      if job.mainStep >= cfg.mainLength then
        job.stage = "complete"
        flushState(true)
      else
        local ok, err = mineTunnelStep()
        if not ok then
          return false, err
        end

        job.mainStep = job.mainStep + 1
        if job.mainStep % 4 == 0 then
          flushState(false)
        else
          markDirty()
        end

        if cfg.branchSpacing > 0 and job.mainStep % cfg.branchSpacing == 0 then
          job.stage = "branch_prepare"
          job.branchSide = "left"
          job.branchProgress = 0
          flushState(true)
        end
      end

    elseif job.stage == "branch_prepare" then
      if job.branchSide == "left" then
        turnLeft()
      else
        turnRight()
      end

      job.stage = "branch_out"
      job.branchProgress = 0
      flushState(true)

    elseif job.stage == "branch_out" then
      if job.branchProgress >= cfg.branchLength then
        turnAround()
        job.stage = "branch_back"
        flushState(true)
      else
        local ok, err = mineTunnelStep()
        if not ok then
          return false, err
        end

        job.branchProgress = job.branchProgress + 1
        markDirty()
      end

    elseif job.stage == "branch_back" then
      if job.branchProgress <= 0 then
        if job.branchSide == "left" then
          turnLeft()
          job.branchSide = "right"
          job.stage = "branch_prepare"
        else
          turnRight()
          job.branchSide = nil
          job.stage = "main_forward"
        end
        flushState(true)
      else
        local projected = positionAfterForward(state.pos, state.heading)
        local ok, err = ensureOperationalReadiness(projected, false)
        if not ok then
          return false, err
        end

        local moved, moveErr = safeForward()
        if not moved then
          return false, moveErr
        end

        job.branchProgress = job.branchProgress - 1
        markDirty()
      end

    elseif job.stage == "complete" then
      state.status = "returning_home_final"
      flushState(true)

      local ok, err = goToPosition(state.home)
      if not ok then
        return false, err
      end

      face(state.homeHeading)
      depositInventory()
      refuelFromInventory()

      state.job.active = false
      state.status = "done"
      clearError()
      flushState(true)
      return true

    else
      return false, "Unknown job stage: " .. tostring(job.stage)
    end
  end

  return true
end

local function printUsage()
  print("Usage:")
  print("  branch_miner start <main_length> <branch_length> [branch_spacing]")
  print("  branch_miner resume")
  print("  branch_miner status")
  print("  branch_miner reset")
end

local function printStatus()
  print("=== Branch Miner Status ===")
  print("State file: " .. (fs.exists(STATE_FILE) and "present" or "missing"))
  print("Status: " .. tostring(state.status))
  print("Uses GPS: " .. tostring(state.usesGps))
  print("Pos: " .. state.pos.x .. ", " .. state.pos.y .. ", " .. state.pos.z)
  print("Home: " .. state.home.x .. ", " .. state.home.y .. ", " .. state.home.z)
  print("Heading: " .. tostring(state.heading))
  print("Home heading: " .. tostring(state.homeHeading))
  print("Fuel: " .. tostring(turtle.getFuelLevel()))
  print("Last error: " .. tostring(state.lastError))

  if state.config then
    print("Main length: " .. tostring(state.config.mainLength))
    print("Branch length: " .. tostring(state.config.branchLength))
    print("Branch spacing: " .. tostring(state.config.branchSpacing))
  end

  if state.job then
    print("Job active: " .. tostring(state.job.active))
    print("Main step: " .. tostring(state.job.mainStep))
    print("Stage: " .. tostring(state.job.stage))
    print("Branch side: " .. tostring(state.job.branchSide))
    print("Branch progress: " .. tostring(state.job.branchProgress))
  end
end

local args = {...}

if #args == 0 then
  printUsage()
  return
end

local command = args[1]

if command == "start" then
  local mainLength = tonumber(args[2])
  local branchLength = tonumber(args[3])
  local branchSpacing = tonumber(args[4]) or 4

  if not mainLength or not branchLength or mainLength <= 0 or branchLength < 0 or branchSpacing <= 0 then
    printUsage()
    return
  end

  initialiseJob(mainLength, branchLength, branchSpacing)
  print("Branch miner started.")
  print("Main length: " .. mainLength)
  print("Branch length: " .. branchLength)
  print("Branch spacing: " .. branchSpacing)

  local ok, err = runJob()
  if not ok then
    setError(err)
    print("Error: " .. tostring(err))
  else
    print("Done.")
  end

elseif command == "resume" then
  if not loadState() then
    print("No saved state found.")
    return
  end

  syncGpsPosition()
  print("Resuming branch miner.")

  local ok, err = runJob()
  if not ok then
    setError(err)
    print("Error: " .. tostring(err))
  else
    print("Done.")
  end

elseif command == "status" then
  if loadState() then
    syncGpsPosition()
  end
  printStatus()

elseif command == "reset" then
  deleteState()
  print("State reset.")

else
  printUsage()
end
