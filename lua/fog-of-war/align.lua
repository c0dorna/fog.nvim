---Pure line bookkeeping: which lines of one text are already accounted for in
---another, and what that makes them. No editor state is read or written here.
---
---A mark is `{ s = 1|2, a = author }`: 1 is undiscovered, 2 is discovered but
---not acknowledged. A line without a mark is simply part of the code.
local M = {}

M.UNSEEN, M.SEEN = 1, 2

local diff = vim.text and vim.text.diff or vim.diff

---A match against an older version only counts inside a run this long. A short
---run is usually a lone `end` or `}` that happens to line up.
local MIN_RUN = 3

---@param lines string[]
---@return string
local function join(lines)
  return #lines == 0 and '' or table.concat(lines, '\n') .. '\n'
end

---Maps each line of `b` to the line of `a` it came from, or nil when new.
---@param a string[]
---@param b string[]
---@return table<integer, integer>
function M.map(a, b)
  local map, ia, ib = {}, 1, 1
  local function equal_until(stop)
    while ib <= stop do
      map[ib] = ia
      ia, ib = ia + 1, ib + 1
    end
  end
  for _, hunk in ipairs(diff(join(a), join(b), { result_type = 'indices', algorithm = 'histogram' })) do
    local start_a, count_a, start_b, count_b = unpack(hunk)
    -- An empty side names the line before the gap, not the first line of it.
    equal_until(count_b > 0 and start_b - 1 or start_b)
    ia, ib = (count_a > 0 and start_a or start_a + 1) + count_a, ib + count_b
  end
  equal_until(#b)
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

---Works out the marks for `lines` given every remembered version of the file.
---When versions disagree the most revealed state wins, so a line acknowledged
---on one branch stays acknowledged when it arrives through another.
---@param versions { lines?: string[], marks: table }[] oldest first
---@param lines string[]
---@param opts { external: boolean, prev?: string[] } `prev` is the text an in-editor edit started from
---@return table<integer, table> marks
function M.resolve(versions, lines, opts)
  local best = {}
  for i, version in ipairs(versions) do
    if version.lines then
      local map = M.map(version.lines, lines)
      if i < #versions then
        drop_short_runs(map, #lines)
      end
      for l, from in pairs(map) do
        local mark, current = version.marks[from] or false, best[l]
        if
          current == nil
          or (current and (not mark or mark.s > current.s or (mark.s == current.s and not current.a)))
        then
          best[l] = mark
        end
      end
    end
  end

  if opts.prev then
    local from_prev = M.map(opts.prev, lines)
    for l = 1, #lines do
      if not from_prev[l] then
        best[l] = false
      end
    end
  end

  local marks = {}
  for l = 1, #lines do
    if best[l] == nil then
      -- A line the edit started from, yet in no version, was not typed here.
      marks[l] = (opts.external or opts.prev) and { s = M.UNSEEN } or nil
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

---Consecutive lines sharing a state and an author, in order.
---@param marks table<integer, table>
---@return FogHunk[]
function M.hunks(marks)
  local rows, out = vim.tbl_keys(marks), {}
  table.sort(rows)
  for _, l in ipairs(rows) do
    local mark, tail = marks[l], out[#out]
    if tail and tail.last == l - 1 and tail.s == mark.s and tail.a == mark.a then
      tail.last = l
    else
      out[#out + 1] = { first = l, last = l, s = mark.s, a = mark.a }
    end
  end
  return out
end

---@param marks table<integer, table>
---@return table[] runs `{ first, count, state, author|0 }`
function M.encode(marks)
  return vim.tbl_map(function(h)
    return { h.first, h.last - h.first + 1, h.s, h.a or 0 }
  end, M.hunks(marks))
end

---@param runs table[]
---@return table<integer, table>
function M.decode(runs)
  local marks = {}
  for _, run in ipairs(runs) do
    local mark = { s = run[3], a = run[4] ~= 0 and run[4] or nil }
    for l = run[1], run[1] + run[2] - 1 do
      marks[l] = mark
    end
  end
  return marks
end

return M
