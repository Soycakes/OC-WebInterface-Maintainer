local component = require("component")
local computer = require("computer")
local ME = component.me_interface

local ae2 = {}

local craftableCache = {}
local stacks = { item = {}, fluid = {} }
local cacheTime = 0
local CACHE_TTL = 600

local craftingCache = nil
local freeCpuCache = 0
local pending = {}
local craftingCacheTime = 0
local CRAFTING_CACHE_TTL = 30

local queryCount = 0

function ae2.getQueryCount()
  return queryCount
end

function ae2.resetQueryCount()
  queryCount = 0
end

local function dropMissing(cache)
  for name, cached in pairs(cache) do
    if not cached then cache[name] = nil end
  end
end

local function getCraftable(name)
  local now = computer.uptime()
  if now - cacheTime >= CACHE_TTL then
    craftableCache = {}
    dropMissing(stacks.item)
    dropMissing(stacks.fluid)
    cacheTime = now
  end
  local cached = craftableCache[name]
  if cached == nil then
    queryCount = queryCount + 1
    cached = ME.getCraftables({ ["label"] = name })[1] or false
    craftableCache[name] = cached
  end
  return cached or nil
end

function ae2.forgetMissing()
  dropMissing(craftableCache)
  dropMissing(stacks.item)
  dropMissing(stacks.fluid)
end

-- getItemsInNetwork(filter) converts every item in the network server-side on each call,
-- so it's only used once to find an uncraftable item's id. Counts use the direct lookups.
local function findStack(label, kind)
  local cache = stacks[kind]
  if cache[label] == nil then
    local stack
    local craftable = getCraftable(label)
    if craftable then
      queryCount = queryCount + 1
      stack = (craftable.getStack or craftable.getItemStack)(craftable)
    elseif kind == "item" then
      queryCount = queryCount + 1
      local list = ME.getItemsInNetwork({ label = label })
      stack = list and list[1]
    end
    cache[label] = stack and stack.name and { name = stack.name, damage = stack.damage or 0, hasTag = stack.hasTag } or false
  end
  return cache[label] or nil
end

local function countByLabel(label)
  queryCount = queryCount + 1
  local list, reason = ME.getItemsInNetwork({ label = label })
  if not list then error("can't read ME network: " .. tostring(reason or "interface offline"), 0) end
  local count, craftable
  for _, item in ipairs(list) do
    if count == nil or item.isCraftable and not craftable then
      count, craftable = item.size or 0, item.isCraftable
    end
  end
  return count or 0
end

function ae2.getItemCounts(labels)
  local counts = {}
  for label in pairs(labels) do
    local stack = findStack(label, "item")
    if stack and stack.hasTag then
      counts[label] = countByLabel(label)
    elseif stack then
      queryCount = queryCount + 1
      local found = ME.getItemInNetwork(stack.name, stack.damage)
      counts[label] = found and found.size or 0
    else
      counts[label] = 0
    end
  end
  return counts
end

function ae2.getFluidCounts(labels)
  local counts = {}
  if not ME.getFluidInNetwork then return counts end
  local unknown = {}
  for label in pairs(labels) do
    if stacks.fluid[label] == nil and not findStack(label, "fluid") then unknown[label] = true end
  end
  if next(unknown) and ME.getFluidsInNetwork then
    queryCount = queryCount + 1
    for _, fluid in ipairs(ME.getFluidsInNetwork() or {}) do
      if unknown[fluid.label] and fluid.name then stacks.fluid[fluid.label] = { name = fluid.name } end
    end
  end
  for label in pairs(labels) do
    local stack = findStack(label, "fluid")
    if stack then
      queryCount = queryCount + 1
      local fluid = ME.getFluidInNetwork(stack.name)
      counts[label] = fluid and (fluid.size or fluid.amount) or 0
    end
  end
  return counts
end

function ae2.request(name, batch, unit)
  local craftable = getCraftable(name)
  if not craftable then
    return false, name .. " is not craftable"
  end
  queryCount = queryCount + 1
  local craft, reason = craftable.request(batch)
  if not craft then
    craftableCache[name] = nil
    return false, name .. " x " .. batch .. unit .. ": " .. tostring(reason or "request failed")
  end
  while craft.isComputing() do os.sleep(0.1) end
  local failed, failReason = craft.hasFailed()
  if failed then
    if failReason == "request failed (missing resources?)" then
      failReason = "missing resources, or no idle CPU big enough"
    end
    return false, name .. " x " .. batch .. unit .. ": " .. (failReason or "request failed")
  end
  pending[name] = { craft = craft, batch = batch }
  return true, "requested " .. name .. " x " .. batch .. unit
end

-- finalOutput needs a Crafting Monitor in the CPU, so jobs this script started are also tracked directly.
local function stillPending(name)
  local job = pending[name]
  queryCount = queryCount + 1
  if job.craft.isDone() then
    pending[name] = nil
    return false
  end
  queryCount = queryCount + 1
  if job.craft.isCanceled() then
    pending[name] = nil
    return false
  end
  return true
end

function ae2.crafting()
  local now = computer.uptime()
  if not craftingCache or now - craftingCacheTime >= CRAFTING_CACHE_TTL then
    queryCount = queryCount + 1
    local cpus = ME.getCpus()
    local active = {}
    local free = 0
    for _, v in pairs(cpus) do
      if v.busy then
        queryCount = queryCount + 1
        local output = v.cpu.finalOutput()
        if output then active[output.label] = output.size or 1 end
      else
        free = free + 1
      end
    end
    craftingCache = active
    freeCpuCache = free
    craftingCacheTime = now
  end
  local copy = {}
  for k, v in pairs(craftingCache) do copy[k] = v end
  for name, job in pairs(pending) do
    if not copy[name] and stillPending(name) then copy[name] = job.batch end
  end
  return copy, freeCpuCache
end

function ae2.clearCraftingCache()
  craftingCache = nil
  craftingCacheTime = 0
end

return ae2
