---Hands jobs to worker threads and awaits what comes back.
local M = {}

local git = require('fog-of-war.git')
local store = require('fog-of-war.store')
local worker = require('fog-of-war.worker')

local uv = vim.uv
local SOURCE = debug.getinfo(1, 'S').source:sub(2):gsub('pool%.lua$', 'worker.lua')

-- As many as libuv has threads, so nothing queues up behind a job.
local THREADS = 4
local LIST_CHUNK, READ_CHUNK = 64, 50

-- Threads outlive a reload of the plugin, so they are told which one they need.
local VERSION = store.stamp(SOURCE) or ''

local work, pending, ids = nil, {}, 0

---@param name string a function of `worker`
---@param args table
---@param done fun(ok: boolean, result: any)
local function queue(name, args, done)
  work = work
    or uv.new_work(function(source, version, id, job, packed)
      -- luacheck: globals fog_worker fog_worker_version
      local ok, result = pcall(function()
        if fog_worker_version ~= version then
          fog_worker, fog_worker_version = dofile(source), version
        end
        return vim.mpack.encode(fog_worker[job](unpack(vim.mpack.decode(packed))))
      end)
      return id, ok, result
    end, function(id, ok, result)
      local callback = pending[id]
      pending[id] = nil
      vim.schedule(function()
        callback(ok, ok and vim.mpack.decode(result) or result)
      end)
    end)
  ids = ids + 1
  pending[ids] = done
  work:queue(SOURCE, VERSION, ids, name, vim.mpack.encode(args))
end

---Awaits every job of a list that may grow while it is worked on.
---@param name string
---@param jobs table[] arguments, one set per job
---@param each fun(result: any, job: table) may append to `jobs`
local function run(name, jobs, each)
  local failed = git.await(function(resume)
    local running, next_job, failure = 0, 1, nil
    local function pump()
      while not failure and running < THREADS and jobs[next_job] do
        local job = jobs[next_job]
        running, next_job = running + 1, next_job + 1
        queue(name, job, function(ok, result)
          running = running - 1
          if ok then
            git.clock()
            ok, result = xpcall(each, debug.traceback, result, job)
            git.held()
          end
          failure = failure or (not ok and result) or nil
          pump()
        end)
      end
      if running == 0 then
        resume(failure)
      end
    end
    pump()
  end)
  if failed then
    error(failed, 0)
  end
end

---Awaits a listing of everything below a directory.
---@param root string
---@param flat boolean only the directory itself
---@param each fun(dir: string, entries: string, files: integer)
function M.walk(root, flat, each)
  local jobs = { { root, { '' }, flat } }
  run('list', jobs, function(result)
    local found = {}
    for dir, entry in pairs(result) do
      each(dir, entry[1], entry[3])
      vim.list_extend(found, entry[2])
    end
    for start = 1, #found, LIST_CHUNK do
      jobs[#jobs + 1] = { root, vim.list_slice(found, start, start + LIST_CHUNK - 1), flat }
    end
  end)
end

local seeds

---Two numbers only this machine knows, so that fingerprints cannot be looked up
---in a list of common lines.
---@return integer, integer
function M.seeds()
  local path = require('fog-of-war.config').options.data .. '/key'
  if not seeds or seeds.path ~= path then
    local raw = store.read(path)
    if not raw then
      local random = uv.random(8)
      local function number(at)
        local a, b, c, d = random:byte(at, at + 3)
        return a + b * 256 + c * 65536 + d * 16777216
      end
      raw = { number(1), number(5) }
      vim.fn.mkdir(vim.fs.dirname(path), 'p')
      store.write(path, raw)
      -- Two editors starting at once have to agree on one.
      raw = store.read(path) or raw
    end
    seeds = { path = path, a = raw[1], b = raw[2] }
  end
  return seeds.a, seeds.b
end

---Awaits the fingerprints of files, in chunks.
---@param root string
---@param paths string[]
---@param max_size integer
---@param each fun(chunk: table<string, { [1]: string, [2]: string }>, asked: string[])
function M.read(root, paths, max_size, each)
  local a, b = M.seeds()
  local jobs = {}
  for start = 1, #paths, READ_CHUNK do
    jobs[#jobs + 1] = { root, vim.list_slice(paths, start, start + READ_CHUNK - 1), max_size, a, b }
  end
  if #jobs > 0 then
    run('read', jobs, function(chunk, job)
      each(chunk, job[2])
    end)
  end
end

---@param lines string[]
---@return string
function M.fingerprint(lines)
  return worker.fingerprint(table.concat(lines, '\n') .. '\n', M.seeds())
end

return M
