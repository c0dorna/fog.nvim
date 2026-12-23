---Pure line bookkeeping: which lines of one text are already accounted for in
---another, and what that makes them. No editor state is read or written here.
---
---Texts are strings of lines that each end in a newline. In practice they are
---fingerprints, see `worker.fingerprint`.
local M = {}

M.KNOWN, M.UNSEEN, M.SEEN = 0, 1, 2

---What is remembered about a line. A line without a mark is known, and nothing
---else can be told about it.
---@class FogMark
---@field s integer 0 known, 1 undiscovered, 2 discovered
---@field a? string author, nil while nobody looked it up
---@field n? integer when it was found
---@field d? integer when it was discovered
---@field k? integer when it was acknowledged
---@field w? integer when it was written in this editor
---@field t? string the announcement it was written under
---@field u? number when its discovery was taken back
local FIELDS = { 's', 'a', 'n', 'd', 'k', 'w', 't', 'u' }

local diff = vim.text and vim.text.diff or vim.diff

---A match against an older version only counts inside a run this long. A short
---run is usually a lone `end` or `}` that happens to line up.
local MIN_RUN = 3

---@param text string
---@return integer lines
function M.count(text)
  return select(2, text:gsub('\n', ''))
end

---Maps each line of `b` to the line of `a` it came from, or nil when new.
---@param a string
---@param b string
---@return table<integer, integer>
function M.map(a, b)
  local map, ia, ib = {}, 1, 1
  local function equal_until(stop)
    while ib <= stop do
      map[ib] = ia
      ia, ib = ia + 1, ib + 1
    end
  end
  for _, hunk in ipairs(a ~= b and diff(a, b, { result_type = 'indices', algorithm = 'histogram' }) or {}) do
    local start_a, count_a, start_b, count_b = unpack(hunk)
    -- An empty side names the line before the gap, not the first line of it.
    equal_until(count_b > 0 and start_b - 1 or start_b)
    ia, ib = (count_a > 0 and start_a or start_a + 1) + count_a, ib + count_b
  end
  equal_until(M.count(b))
  return map
end

---Drops matches that sit in runs shorter than MIN_RUN.
---@param map table<integer, integer>
---@param count integer
local function drop_short_runs(map, count)
  local start = 1
  while start <= count do
    local stop = start
    while map[start] and map[stop + 1] == map[stop] + 1 do
      stop = stop + 1
    end
    if map[start] and stop - start + 1 < math.min(MIN_RUN, count) then
      for l = start, stop do
        map[l] = nil
      end
    end
    start = stop + 1
  end
end

---How much a mark reveals: known, then discovered, then undiscovered.
---@param mark FogMark|false
---@return integer
local function rank(mark)
  return (not mark or mark.s == M.KNOWN) and 3 or mark.s
end

---Works out the marks for `text` given every remembered version of the file.
---When versions disagree the most revealed state wins, so a line acknowledged
---on one branch stays acknowledged when it arrives through another.
---@param versions { text: string, marks: table<integer, FogMark> }[] oldest first
---@param text string
---@param foreign? FogMark for lines nobody accounted for, nil leaves them known
---@param edit? { from: string, mark: FogMark } for lines an edit in this editor added to `from`
---@return table<integer, FogMark> marks
function M.resolve(versions, text, foreign, edit)
  local best, count = {}, M.count(text)
  for i, version in ipairs(versions) do
    local map = M.map(version.text, text)
    if i < #versions then
      drop_short_runs(map, count)
    end
    for l, from in pairs(map) do
      local mark, current = version.marks[from] or false, best[l]
      if
        current == nil
        or rank(mark) > rank(current)
        or (rank(mark) == rank(current) and mark and (not current or (mark.a and not current.a)))
      then
        best[l] = mark
      end
    end
  end

  if edit then
    local from_edit = M.map(edit.from, text)
    for l = 1, count do
      if not from_edit[l] then
        best[l] = edit.mark
      end
    end
  end

  local marks = {}
  for l = 1, count do
    -- A line the edit started from, yet in no version, was not typed here.
    if best[l] == nil then
      marks[l] = foreign
    else
      marks[l] = best[l] or nil
    end
  end
  return marks
end

---@class FogHunk
---@field first integer
---@field last integer
---@field s integer
---@field a string|nil
---@field n number|nil when it was found, which tells its batch

---Groups rows that follow each other and satisfy `same`.
---@param marks table<integer, FogMark>
---@param same fun(a: FogMark, b: FogMark): boolean
---@return { first: integer, last: integer, mark: FogMark }[]
local function group(marks, same)
  local rows, out = vim.tbl_keys(marks), {}
  table.sort(rows)
  for _, l in ipairs(rows) do
    local mark, tail = marks[l], out[#out]
    if tail and tail.last == l - 1 and (tail.mark == mark or same(tail.mark, mark)) then
      tail.last = l
    else
      out[#out + 1] = { first = l, last = l, mark = mark }
    end
  end
  return out
end

---Consecutive lines in the fog sharing a state, an author and when they were
---found, in order.
---@param marks table<integer, FogMark>
---@param known? boolean also lines that are out of the fog
---@return FogHunk[]
function M.hunks(marks, known)
  local out = {}
  for _, run in
    ipairs(group(marks, function(a, b)
      return a.s == b.s and a.a == b.a and a.n == b.n
    end))
  do
    if known or run.mark.s ~= M.KNOWN then
      out[#out + 1] = { first = run.first, last = run.last, s = run.mark.s, a = run.mark.a, n = run.mark.n }
    end
  end
  return out
end

---Consecutive lines with everything in common.
---@param marks table<integer, FogMark>
---@return { first: integer, last: integer, mark: FogMark }[]
function M.runs(marks)
  return group(marks, function(a, b)
    for _, field in ipairs(FIELDS) do
      if a[field] ~= b[field] then
        return false
      end
    end
    return true
  end)
end

---@param marks table<integer, FogMark>
---@return table[] runs `{ first, count, ... }` with a 0 for every field without a value
function M.encode(marks)
  return vim.tbl_map(function(run)
    local out, last = { run.first, run.last - run.first + 1 }, 2
    for i, field in ipairs(FIELDS) do
      out[i + 2] = run.mark[field] or 0
      last = run.mark[field] and i + 2 or last
    end
    return vim.list_slice(out, 1, math.max(last, 3))
  end, M.runs(marks))
end

---@param runs table[]
---@return table<integer, FogMark>
function M.decode(runs)
  local marks = {}
  for _, run in ipairs(runs) do
    local mark = { s = run[3] }
    for i = 2, #FIELDS do
      local value = run[i + 2]
      mark[FIELDS[i]] = value ~= 0 and value or nil
    end
    for l = run[1], run[1] + run[2] - 1 do
      marks[l] = mark
    end
  end
  return marks
end

---A copy of a mark with some fields changed.
---@param mark FogMark
---@param fields table false removes one
---@return FogMark
function M.with(mark, fields)
  local out = vim.tbl_extend('force', mark, fields)
  for field, value in pairs(fields) do
    out[field] = value or nil
  end
  return out
end

---Whether anything in `encode`d marks was acknowledged at a given time.
---@param runs table[]
---@param time number
---@return boolean
function M.acknowledged_at(runs, time)
  for _, run in ipairs(runs) do
    if run[7] == time then
      return true
    end
  end
  return false
end

return M
