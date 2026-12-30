---The part that touches every file. Runs on worker threads, where neither the
---editor API nor other modules exist, so it stands on its own.
local M = {}

local uv = vim.uv
local byte, concat = string.byte, table.concat
local band, bxor, lshift, rshift, tobit = bit.band, bit.bxor, bit.lshift, bit.rshift, bit.tobit

---Bytes a fingerprint takes per line, the newline included. Being lines of text
---themselves, fingerprints can be compared by the same diff as any other text.
M.WIDTH = 9
---First byte of the fingerprint of a file that counts as one place.
M.WHOLE = '!'

-- Larger files are told apart by a sample from either end.
local SAMPLE = 65536

local ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
local PAIRS = {}
for i = 0, 4095 do
  local high, low = math.floor(i / 64) + 1, i % 64 + 1
  PAIRS[i] = ALPHABET:sub(high, high) .. ALPHABET:sub(low, low)
end

---One fixed size fingerprint per line. Two independent 24 bit hashes: plenty to
---tell the lines of one file apart, and of no use for reading them.
---@param text string
---@param seed_a integer
---@param seed_b integer
---@return string
function M.fingerprint(text, seed_a, seed_b)
  local out, n, size = {}, 0, #text
  local a, b, dirty = tobit(seed_a), tobit(seed_b), false
  for i = 1, size + 1 do
    local c = i <= size and byte(text, i) or 10
    if c == 10 then
      if i <= size or dirty then
        a = tobit(a + lshift(a, 3))
        a = bxor(a, rshift(a, 11))
        a = tobit(a + lshift(a, 15))
        b = bxor(b, rshift(b, 15))
        n = n + 1
        out[n] = PAIRS[band(a, 4095)]
          .. PAIRS[band(rshift(a, 12), 4095)]
          .. PAIRS[band(b, 4095)]
          .. PAIRS[band(rshift(b, 12), 4095)]
          .. '\n'
      end
      a, b, dirty = tobit(seed_a), tobit(seed_b), false
    elseif c ~= 13 or (i < size and byte(text, i + 1) ~= 10) then
      a = tobit(a + c)
      a = tobit(a + lshift(a, 10))
      a = bxor(a, rshift(a, 6))
      -- The factor stays below 2^19, where the product is still exact.
      b = tobit(bxor(b, c) * 403597)
      dirty = true
    end
  end
  return concat(out)
end

---@param stat table
---@return string identity of a file's content, as far as that can be told without reading it
function M.stamp(stat)
  return ('%x:%x.%x:%x'):format(stat.size, stat.mtime.sec, stat.mtime.nsec, stat.ino)
end

---Lists directories. Links are left out, what they point to counts where it
---is, and so are nested repositories, which are projects of their own.
---@param root string
---@param dirs string[] relative, with a trailing slash, '' for the root
---@param flat boolean whether to stay out of subdirectories
---@return table<string, { [1]: string, [2]: string[], [3]: integer }> entries `name\0stamp\0` in order of name,
---subdirectories, and how many files
function M.list(root, dirs, flat)
  local out = {}
  for _, dir in ipairs(dirs) do
    local at = root .. '/' .. dir
    local scan = uv.fs_scandir(at)
    local names, below = {}, {}
    while scan do
      local name, kind = uv.fs_scandir_next(scan)
      if not name then
        break
      elseif name ~= '.git' then
        if kind == 'unknown' or kind == nil then
          kind = (uv.fs_lstat(at .. name) or {}).type
        end
        if kind == 'file' then
          names[#names + 1] = name
        -- A nested repository is a project of its own; a cache (cargo's target, and anything else
        -- tagged with CACHEDIR.TAG) changes by the thousand on every build and nobody explores it.
        elseif kind == 'directory' and not flat and not uv.fs_lstat(at .. name .. '/.git') and not uv.fs_lstat(at .. name .. '/CACHEDIR.TAG') then
          below[#below + 1] = dir .. name .. '/'
        end
      end
    end
    table.sort(names)
    local entries, n = {}, 0
    for _, name in ipairs(names) do
      local stat = uv.fs_lstat(at .. name)
      if stat and stat.type == 'file' then
        entries[n + 1], entries[n + 2], n = name, M.stamp(stat), n + 2
      end
    end
    entries[n + 1] = ''
    out[dir] = { concat(entries, '\0'), below, n / 2 }
  end
  return out
end

---Fingerprints files. Binaries, empty files and those over `max_size` have no
---lines worth telling apart and get a single fingerprint marked as whole.
---@param root string
---@param paths string[]
---@param max_size integer
---@param seed_a integer
---@param seed_b integer
---@return table<string, { [1]: string, [2]: string }> stamp and fingerprint, nothing for what cannot be read
function M.read(root, paths, max_size, seed_a, seed_b)
  local out = {}
  for _, path in ipairs(paths) do
    local full = root .. '/' .. path
    local stat = uv.fs_lstat(full)
    local fd = stat and stat.type == 'file' and uv.fs_open(full, 'r', 0)
    if fd then
      local text
      if stat.size <= max_size then
        text = uv.fs_read(fd, stat.size, 0)
      else
        text = (uv.fs_read(fd, SAMPLE, 0) or '') .. (uv.fs_read(fd, SAMPLE, stat.size - SAMPLE) or '') .. M.stamp(stat)
      end
      uv.fs_close(fd)
      if text then
        if text:sub(1, 3) == '\239\187\191' then
          text = text:sub(4)
        end
        local whole = text == '' or stat.size > max_size or text:sub(1, 8000):find('\0', 1, true)
        out[path] = {
          M.stamp(stat),
          whole and M.WHOLE .. M.fingerprint((text:gsub('[\r\n]', '\1')) .. '\2', seed_a, seed_b)
            or M.fingerprint(text, seed_a, seed_b),
        }
      end
    end
  end
  return out
end

return M
