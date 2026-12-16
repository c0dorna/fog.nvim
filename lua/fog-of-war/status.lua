---What the fog knows about a line or a selection, put into words.
local M = {}

local align = require('fog-of-war.align')
local authors = require('fog-of-war.authors')
local config = require('fog-of-war.config')
local git = require('fog-of-war.git')
local paint = require('fog-of-war.paint')
local popup = require('fog-of-war.popup')
local view = require('fog-of-war.view')
local writers = require('fog-of-war.writers')

local api = vim.api

local NAMES = { [align.UNSEEN] = 'undiscovered', [align.SEEN] = 'discovered' }

---@param count integer
---@param noun string
---@return string
function M.plural(count, noun)
  return ('%d %s%s'):format(count, noun, count == 1 and '' or 's')
end

---@param first integer
---@param last integer
---@return string
local function span(first, last)
  return first == last and tostring(first) or first .. '-' .. last
end

---@param label string
---@param ... any chunks
local function field(label, ...)
  return { { ('%-8s'):format(label), 'Comment' }, ... }
end

---Awaits why a file can never hold any fog, if there is such a reason.
---@param project FogProject
---@param rel string
---@return string|nil
local function exempt(project, rel)
  local stat = vim.uv.fs_stat(project.root .. '/' .. rel)
  if not stat then
    return 'Not followed yet: this file was never saved'
  elseif stat.size > config.options.max_file_size then
    return 'Never fogged: this file is larger than max_file_size'
  elseif git.try(project.root, { 'check-ignore', '-q', '--', rel }, { env = project.env }) then
    return 'Never fogged: git ignores this file'
  end
end

---Awaits the commit behind each of the given rows.
---@param attached FogBuffer
---@param lines string[] the buffer
---@param rows integer[]
---@return table<integer, FogCommit|false> commits false when not committed yet
---@return table<integer, integer> origin row on disk per row of the buffer
local function commits(attached, lines, rows)
  local project, rel = attached.project, attached.rel
  local version = project:latest(rel)
  -- Blame reads the file, and unsaved edits shift every row below them.
  local origin = align.map(version and project.blobs[version.sha] or attached.text, lines)
  local wanted, out = {}, {}
  for _, row in ipairs(rows) do
    if origin[row] then
      wanted[origin[row]] = { s = 0 }
    end
  end
  local found = next(wanted) and project:blame_lines(rel, align.hunks(wanted)) or {}
  for _, row in ipairs(rows) do
    out[row] = origin[row] and found[origin[row]] or false
  end
  return out, origin
end

---@param project FogProject
---@param commit FogCommit
---@return string
local function person(project, commit)
  return commit.name .. (project.own[authors.normalize(commit.email)] and ' (you)' or '')
end

---@param commit FogCommit
---@return string
local function reference(commit)
  return ('%s %s, %s'):format(commit.sha:sub(1, 8), commit.summary, os.date('%Y-%m-%d', commit.time))
end

---Awaits everything there is to say about some rows of a buffer.
---@param buf integer
---@param first integer
---@param last integer
---@return table[] lines chunks, as `popup.show` takes them
function M.describe(buf, first, last)
  local attached = view.buffers[buf]
  local project, rel = attached.project, attached.rel
  project:load(rel)
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local marks = project:marks(rel, lines)
  local hunks, out = align.hunks(marks), {}

  local rows, counts = {}, { 0, 0 }
  for row = first, last do
    if marks[row] then
      counts[marks[row].s] = counts[marks[row].s] + 1
    end
    if marks[row] or first == last then
      rows[#rows + 1] = row
    end
  end
  local by, origin = commits(attached, lines, rows)
  local reason = #hunks == 0 and (exempt(project, rel) or not project.ready and 'Still surveying this project') or nil

  local index
  if reason then
    out[1] = { { reason } }
  elseif first == last then
    local mark, commit = marks[first], by[first]
    if not mark then
      out[1] = { { 'Known', 'Title' }, { origin[first] and ': nothing to do here' or ': typed here, not saved yet' } }
    else
      local glyph, group = paint.sign(mark.a, mark.s)
      local seen = mark.s == align.SEEN
      out[1] = {
        { glyph .. (seen and ' Discovered' or ' Undiscovered'), group },
        { seen and ': seen, not acknowledged yet' or ': new, not looked at yet' },
      }
    end
    if commit then
      out[#out + 1] = field(
        'By',
        { person(project, commit), mark and paint.groups(mark.a).sign },
        { ' <' .. commit.email .. '>', 'Comment' }
      )
      out[#out + 1] = field('Commit', { reference(commit) })
    else
      out[#out + 1] = field('Commit', { mark and 'none yet, so the author is unknown' or 'none yet' })
    end
    for i, hunk in ipairs(hunks) do
      if hunk.first <= first and first <= hunk.last then
        index = i
        local size = M.plural(hunk.last - hunk.first + 1, 'line')
        out[#out + 1] = field('Block', { ('%s, %s'):format(span(hunk.first, hunk.last), size) })
      end
    end
  else
    out[1] = { { M.plural(last - first + 1, 'line') .. ': ', 'Title' } }
    for state = align.UNSEEN, align.SEEN do
      if counts[state] > 0 then
        local glyph = config.options.signs[NAMES[state]]
        table.insert(out[1], { ('%s %d %s, '):format(glyph, counts[state], NAMES[state]) })
      end
    end
    table.insert(out[1], { (last - first + 1 - #rows) .. ' known' })

    local place
    for _, row in ipairs(rows) do
      local mark, commit = marks[row], by[row]
      if place and place.last == row - 1 and place.s == mark.s and place.commit == commit then
        place.last = row
      else
        place = { first = row, last = row, s = mark.s, a = mark.a, commit = commit }
        out[#out + 1] = place
      end
    end
    for i = 2, #out do
      local commit = out[i].commit
      local glyph, group = paint.sign(out[i].a, out[i].s)
      out[i] = {
        { ('%s %s'):format(glyph, span(out[i].first, out[i].last)), group },
        { '  ' .. (commit and person(project, commit) or 'not committed yet') },
        { commit and '  ' .. reference(commit) or '', 'Comment' },
      }
    end
  end

  local total = #hunks
  for _, file in ipairs(project:fog()) do
    total = total + (file.path == rel and 0 or #file.hunks)
  end
  local here = index and ('place %d of %d in this file'):format(index, #hunks)
    or M.plural(#hunks, 'place') .. ' in this file'
  out[#out + 1] = field('Left', { ('%s, %d in the project'):format(here, total) })

  if counts[align.UNSEEN] > 0 then
    out[#out + 1] = field('Next', { ('%g s on screen discovers it'):format(config.options.delay / 1000) })
  end
  if #hunks > 0 and counts[align.UNSEEN] + counts[align.SEEN] > 0 then
    local command = first == last and ':Fog ack' or (':%d,%dFog ack'):format(first, last)
    out[#out + 1] = field(counts[align.UNSEEN] > 0 and '' or 'Next', { command, 'Function' }, { ' makes it known' })
  end
  if project.writing then
    out[#out + 1] = field('Note', { ':Fog write is on, so what you save here is new content' })
  elseif writers.active(project.root) then
    out[#out + 1] = field('Note', { 'something outside Neovim is writing in this project' })
  end
  return out
end

---@param buf integer
---@param first integer
---@param last integer
function M.show(buf, first, last)
  git.spawn(function()
    local lines = M.describe(buf, first, last)
    -- The answer took a moment; it is of no use over another file.
    if api.nvim_get_current_buf() == buf then
      popup.show('fog ' .. span(first, last), lines)
    end
  end)
end

return M
