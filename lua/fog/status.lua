---What the fog knows about a line or a selection, put into words, and what it is
---doing in the background. Kept up to date for as long as it is on screen.
local M = {}

local align = require('fog.align')
local authors = require('fog.authors')
local config = require('fog.config')
local git = require('fog.git')
local paint = require('fog.paint')
local popup = require('fog.popup')
local view = require('fog.view')
local writers = require('fog.writers')

local api = vim.api

-- Milliseconds between two looks at how far the background work is.
local INTERVAL = 100
local BAR = 12
-- How many changes of a batch are listed around the one in question.
local LISTED = 12
-- And how far from the cursor lines are pointed out.
local AROUND = 500

local NAMES = { [align.UNSEEN] = 'undiscovered', [align.SEEN] = 'discovered' }

---@param count integer
---@param noun string
---@return string
function M.plural(count, noun)
  return ('%d %s%s'):format(count, noun, count == 1 and '' or 's')
end

---What `FogProject:acknowledge` did, in words.
---@param result table
---@return string
function M.acknowledged(result)
  local left = {}
  if result.left_lines > 0 then
    left[1] = M.plural(result.left_lines, 'line') .. ' not seen yet'
  end
  if result.left_files > 0 then
    left[#left + 1] = M.plural(result.left_files, 'file') .. ' never opened'
  end
  return ('acknowledged %s%s%s'):format(
    M.plural(result.lines, 'line'),
    result.files > 0 and ' and ' .. M.plural(result.files, 'unopened file') or '',
    #left > 0 and ', left ' .. table.concat(left, ' and ') or ''
  )
end

---@param time number
---@return string
function M.date(time)
  return tostring(os.date('%Y-%m-%d %H:%M', math.floor(time)))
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

---@param progress FogProgress
---@param noun string
---@return table chunk
local function bar(progress, noun)
  local done, total = progress.done, progress.total
  if not total or total == 0 then
    return { ('%d %s so far'):format(done, noun) }
  end
  local share = math.min(1, done / total)
  local full = math.floor(share * BAR + 0.5)
  local signs = config.options.signs
  return {
    ('%s%s %3d%%  %d of %d %s'):format(
      signs.undiscovered:rep(full),
      signs.discovered:rep(BAR - full),
      math.floor(share * 100),
      done,
      total,
      noun
    ),
  }
end

---@param ms number
---@return string
local function duration(ms)
  return ms < 1000 and ('%d ms'):format(math.ceil(ms)) or ('%.1f s'):format(ms / 1000)
end

---What happens in the background, and what came of it last time.
---@param project FogProject
---@return table[] lines
function M.progress(project)
  local work, out, files = project.work, {}, project.files or project.state.files
  if files and files > 0 then
    local opened = files - project:unopened().count
    out[1] = field('Map', bar({ done = opened, total = files }, 'files opened or known'))
  end
  if work.walk then
    out[#out + 1] = field(project.state.surveyed and 'Look' or 'Visit', bar(work.walk, 'files listed'))
  elseif project.state.born then
    out[#out + 1] = field('Since', { M.date(project.state.born) .. ', when fog first looked at this project' })
  end
  if work.read then
    out[#out + 1] = field('Read', bar(work.read, 'changed files'))
  end
  if work.bake then
    out[#out + 1] = field('Follow', bar(work.bake, 'acknowledged files read'))
  elseif project.followed then
    local followed = project.followed
    out[#out + 1] = field('Follow', {
      ('%s by line%s, in %s'):format(
        M.plural(followed.files, 'acknowledged file'),
        followed.whole > 0 and (', %d only as a whole'):format(followed.whole) or '',
        duration(followed.cost)
      ),
    })
  end
  if work.sweep then
    out[#out + 1] = field('Undo', bar(work.sweep, 'parts taken back'))
  end
  if work.blame then
    out[#out + 1] = field('Authors', bar(work.blame, 'files'))
  end
  if #out > 0 then
    table.insert(out, 1, {})
  end
  return out
end

---How long the window took to put together and draw, in its bottom right corner.
---@param ms number
---@return table line
function M.cost(ms)
  return { { ('it took %s to generate and render this popup'):format(duration(ms)), 'FogStatusNote', right = true } }
end

---Why a file has nothing to tell, if there is such a reason.
---@param project FogProject
---@param rel string
---@return string|nil
local function exempt(project, rel)
  if not vim.uv.fs_stat(project.root .. '/' .. rel) then
    return 'Not followed yet: this file was never saved'
  elseif not project:latest(rel) then
    return project.ready and 'Not readable, so there is nothing to follow' or 'Still surveying this project'
  end
end

---Awaits the commit behind each of the given rows.
---@param attached FogBuffer
---@param text string fingerprints of the buffer
---@param rows integer[]
---@return table<integer, FogCommit|false> commits false when not committed yet
---@return table<integer, integer> origin row on disk per row of the buffer
local function commits(attached, text, rows)
  local project, rel = attached.project, attached.rel
  local version = project:latest(rel)
  -- Blame reads the file, and unsaved edits shift every row below them.
  local origin = align.map(version and version.text or attached.text, text)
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

---When a line went from one state to the next.
---@param project FogProject
---@param mark FogMark
---@param group string|nil highlight of its batch
---@return table[] lines
local function history(project, mark, group)
  local out = {}
  if mark.w then
    out[#out + 1] = field('Written', { M.date(mark.w) .. ', here' })
  end
  if mark.n then
    local batch, step = project.timeline:locator()(mark.n)
    out[#out + 1] = field(
      'Found',
      { M.date(mark.n) },
      { batch and ('  batch %d%s'):format(batch.index, step and ', step ' .. step or '') or '', group or 'Comment' }
    )
  end
  if mark.d then
    out[#out + 1] = field('Seen', { M.date(mark.d) })
  elseif mark.k then
    out[#out + 1] = field('Seen', { 'acknowledged without being on screen' })
  elseif mark.u then
    out[#out + 1] = field('Undone', { M.date(mark.u) .. ', it was discovered before' })
  end
  if mark.k then
    out[#out + 1] = field('Acked', { M.date(mark.k) })
  end
  return out
end

---The last thing that happened to a line, in short.
---@param mark FogMark
---@return string
local function latest(mark)
  if mark.k then
    return ('acknowledged %s%s'):format(M.date(mark.k), mark.d and ', discovered ' .. M.date(mark.d) or '')
  elseif mark.w and mark.s == align.KNOWN then
    return 'written here ' .. M.date(mark.w)
  elseif mark.d then
    return 'discovered ' .. M.date(mark.d)
  end
  return mark.n and 'found ' .. M.date(mark.n) or ''
end

---The steps of a batch and where its changes are, with the one in question
---pointed out.
---@param project FogProject
---@param index integer
---@param rel string
---@param first integer rows on disk
---@param last integer
---@return table[] lines
local function batch_lines(project, index, rel, first, last)
  local shade, order = project:shades()
  local locate, places, unopened = project.timeline:locator(), project:places(index, rel)
  local list, chosen, when, steps, left, lead = {}, nil, nil, 0, 0, places[1] or {}
  for _, place in ipairs(places) do
    local here = place.path == rel and place.first <= last and first <= place.last
    local step = select(2, locate(place.n))
    if place.n ~= when then
      when, steps = place.n, steps + 1
      list[#list + 1] = { { ('        %s  %s'):format(M.date(when), step and 'step ' .. step or 'before'), 'Comment' } }
    end
    local glyph, group = paint.sign(place.a, place.s, (shade(place.n)))
    glyph, left = place.s == align.KNOWN and '✓' or glyph, left + (place.s ~= align.KNOWN and 1 or 0)
    group = here and paint.selected().sign or group
    list[#list + 1] = {
      {
        ('        %s %s %s  %s'):format(here and '▶' or ' ', glyph, place.path, span(place.first, place.last)),
        group,
      },
    }
    if here and not chosen then
      chosen, lead = #list, place
    end
  end
  local from = math.max(1, math.min((chosen or 1) - math.floor(LISTED / 2), #list - LISTED + 1))
  local to = math.min(#list, from + LISTED - 1)
  local group = select(2, paint.sign(lead.a, align.UNSEEN, (shade(lead.n))))
  local out = {
    field('Batch', { tostring(index), group }, {
      ('  %s in %s, %d not acknowledged%s'):format(
        M.plural(#places, 'change'),
        M.plural(steps, 'step'),
        left,
        order[1] == index and ', the latest' or ''
      ),
    }),
  }
  if from > 1 then
    out[#out + 1] = { { ('          %d more above'):format(from - 1), 'Comment' } }
  end
  vim.list_extend(out, vim.list_slice(list, from, to))
  if to < #list then
    out[#out + 1] = { { ('          %d more below'):format(#list - to), 'Comment' } }
  end
  if unopened > 0 then
    out[#out + 1] = { { ('          %s never opened'):format(M.plural(unopened, 'file')), 'Comment' } }
  end
  return out
end

---Awaits everything there is to say about some rows of a buffer.
---@param buf integer
---@param first integer
---@param last integer
---@return table[] lines chunks, as `popup.show` takes them
---@return table<integer, integer> rows what it is about, with the state of each
function M.describe(buf, first, last)
  local attached = view.buffers[buf]
  local project, rel = attached.project, attached.rel
  project:load(rel)
  if not project:latest(rel) and vim.uv.fs_stat(project.root .. '/' .. rel) then
    -- Newer than the last look.
    git.await(function(resume)
      project:sync({ scan = false, done = resume })
    end)
  end
  local text = view.text(buf)
  local marks = project:marks(rel, text)
  local hunks, out, shade = align.hunks(marks), {}, project:shades()
  local from, to, chosen, batches = first, last, {}, {}
  for _, hunk in ipairs(first == last and align.hunks(marks, true) or {}) do
    if hunk.first <= first and first <= hunk.last then
      from, to = hunk.first, hunk.last
    end
  end
  for row = math.max(from, first - AROUND), math.min(to, last + AROUND) do
    local batch = marks[row] and select(2, shade(marks[row].n))
    if batch then
      chosen[row], batches[batch] = marks[row].s, true
    end
  end

  local rows, counts = {}, { [0] = 0, 0, 0 }
  for row = first, last do
    local state = marks[row] and marks[row].s or align.KNOWN
    counts[state] = counts[state] + 1
    if marks[row] or first == last then
      rows[#rows + 1] = row
    end
  end
  local by, origin = commits(attached, text, rows)
  local reason = exempt(project, rel)

  local index
  if reason then
    out[1] = { { reason } }
  elseif first == last then
    local mark, commit = marks[first], by[first]
    if not mark or mark.s == align.KNOWN then
      out[1] = {
        { 'Known', 'Title' },
        { (origin[first] or mark) and ': nothing to do here' or ': typed here, not saved yet' },
      }
    else
      local glyph, group = paint.sign(mark.a, mark.s, (shade(mark.n)))
      local seen = mark.s == align.SEEN
      out[1] = {
        { glyph .. (seen and ' Discovered' or ' Undiscovered'), group },
        { seen and ': seen, not acknowledged yet' or ': new, not looked at yet' },
      }
    end
    vim.list_extend(
      out,
      mark and history(project, mark, select(2, paint.sign(mark.a, align.UNSEEN, (shade(mark.n))))) or {}
    )
    if project:is_whole(rel) then
      out[#out + 1] = field('Note', { 'binary, empty or very large, so the whole file is one place' })
    end
    if commit then
      out[#out + 1] = field(
        'By',
        { person(project, commit), mark and paint.groups(mark.a).sign },
        { ' <' .. commit.email .. '>', 'Comment' }
      )
      out[#out + 1] = field('Commit', { reference(commit) })
    elseif project.git then
      local fog = mark and mark.s ~= align.KNOWN
      out[#out + 1] = field('Commit', { fog and 'none yet, so the author is unknown' or 'none yet' })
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
    table.insert(out[1], { counts[align.KNOWN] .. ' known' })

    local place
    for _, row in ipairs(rows) do
      local mark, commit = marks[row], by[row]
      local when = latest(mark)
      if
        place
        and place.last == row - 1
        and place.s == mark.s
        and place.n == mark.n
        and place.commit == commit
        and place.when == when
      then
        place.last = row
      else
        place = { first = row, last = row, s = mark.s, a = mark.a, n = mark.n, commit = commit, when = when }
        out[#out + 1] = place
      end
    end
    for i = 2, #out do
      local commit = out[i].commit
      local glyph, group = ' ', nil
      if out[i].s ~= align.KNOWN then
        glyph, group = paint.sign(out[i].a, out[i].s, (shade(out[i].n)))
      end
      local batch = select(2, shade(out[i].n))
      out[i] = {
        { ('%s %s'):format(glyph, span(out[i].first, out[i].last)), group },
        { '  ' .. (commit and person(project, commit) or project.git and 'not committed yet' or '') },
        { commit and '  ' .. reference(commit) or '', 'Comment' },
        { out[i].when ~= '' and '  ' .. out[i].when or '' },
        { batch and '  batch ' .. batch or '', group },
      }
    end
  end

  if not reason then
    table.insert(out, 2, {})
  end

  local total = #hunks
  for _, file in ipairs(project:fog()) do
    total = total + (file.path == rel and 0 or #file.hunks)
  end
  local here = index and ('place %d of %d in this file'):format(index, #hunks)
    or M.plural(#hunks, 'place') .. ' in this file'
  local unopened = project:unopened().count
  out[#out + 1] = field('Left', {
    ('%s, %d in the project%s'):format(
      here,
      total,
      unopened > 0 and (', %s never opened'):format(M.plural(unopened, 'file')) or ''
    ),
  })

  -- What can be done next: a line of its own, then commands with what each does,
  -- the explanations lined up after the longest command.
  local steps, batch_list = {}, {}
  if counts[align.UNSEEN] > 0 then
    local kept = false
    for row = first, last do
      kept = kept or marks[row] ~= nil and view.kept(attached, marks[row])
    end
    local wait = ('%g s on screen discovers it'):format(config.options.delay / 1000)
    steps[#steps + 1] = { nil, kept and 'stays like this until you open the file again' or wait }
  end
  if #hunks > 0 and counts[align.UNSEEN] + counts[align.SEEN] > 0 then
    steps[#steps + 1] = { first == last and ':Fog ack' or (':%d,%dFog ack'):format(first, last), 'makes it known' }
  end
  local batch = next(batches)
  if batch and next(batches, batch) == nil then
    local lit = vim.tbl_keys(chosen)
    table.sort(lit)
    if counts[align.UNSEEN] + counts[align.SEEN] > 0 then
      steps[#steps + 1] = { ':Fog ack batch', 'does so for all of batch ' .. batch }
    end
    -- Where these rows are on disk, which is what the list goes by.
    local top, bottom = origin[lit[1]] or lit[1], origin[lit[#lit]] or lit[#lit]
    batch_list = batch_lines(project, batch, rel, top, bottom)
  end
  if #steps > 0 then
    local widest = 0
    for _, step in ipairs(steps) do
      widest = math.max(widest, step[1] and #step[1] or 0)
    end
    out[#out + 1] = {}
    for i, step in ipairs(steps) do
      local label = i == 1 and 'Next' or ''
      out[#out + 1] = step[1]
          and field(label, { step[1], paint.command() }, { (' '):rep(widest - #step[1] + 2) .. step[2] })
        or field(label, { step[2] })
    end
    out[#out + 1] = {}
  end
  vim.list_extend(out, batch_list)
  if project.tx then
    out[#out + 1] = field('Note', { ':Fog begin is open, so what you save here is new content' })
  elseif writers.active(project.root) then
    out[#out + 1] = field('Note', { 'something outside Neovim is writing in this project' })
  end
  return out, chosen
end

---What there is to say where there is no line to explain.
---@param project FogProject
---@return table[] lines
local function overview(project)
  local places = { 0, 0 }
  for _, file in ipairs(project:fog()) do
    for _, hunk in ipairs(file.hunks) do
      places[hunk.s] = places[hunk.s] + 1
    end
  end
  return {
    { { vim.fn.fnamemodify(project.root, ':~'), 'Title' } },
    field('Left', {
      ('%d undiscovered, %d discovered, %s never opened'):format(
        places[align.UNSEEN],
        places[align.SEEN],
        M.plural(project:unopened().count, 'file')
      ),
    }),
  }
end

---@class FogStatus
---@field project FogProject
---@field title string
---@field win integer the float
---@field from integer the window it is about
---@field buf integer the buffer it is about
---@field target? { first: integer, last: integer } the rows it is about, nil for a project
---@field key? string which chunk those rows are, see `chunk`
---@field facts table[]
---@field rows table<integer, integer>|nil what they are about
---@field ask fun(): table[], table<integer, integer>|nil awaits both
---@field asking boolean
---@field again boolean
---@field cost? number milliseconds the last answer took to put together and draw
---@field hover? boolean the mouse is over the button
---@field saved? table<string, table> what the keys it borrows were in the buffer before, as `maparg` gives them
---@field mousemove? boolean 'mousemoveevent' before it was opened

---@type FogStatus|nil
local open
local clock = assert(vim.uv.new_timer())
local settle = assert(vim.uv.new_timer())
local GROUP = api.nvim_create_augroup('fog-status', { clear = true })

local button = api.nvim_create_namespace('fog-status-button')
local glow = assert(vim.uv.new_timer())
local keys = api.nvim_create_namespace('fog-status-keys')

---Gives the source buffer back the keys it had before, or none.
---@param shown FogStatus
local function release_keys(shown)
  if not shown.saved or not api.nvim_buf_is_valid(shown.buf) then
    return
  end
  for lhs, before in pairs(shown.saved) do
    pcall(vim.keymap.del, 'n', lhs, { buffer = shown.buf })
    if before.lhs then
      pcall(vim.fn.mapset, 'n', false, before)
    end
  end
end

---Maps a key in the buffer the window is about, for as long as it is open,
---remembering what that buffer had for it.
---@param shown FogStatus
---@param lhs string
---@param fn function
---@param desc string
local function borrow(shown, lhs, fn, desc)
  if not api.nvim_buf_is_valid(shown.buf) then
    return
  end
  shown.saved = shown.saved or {}
  if shown.saved[lhs] == nil then
    local before = vim.fn.maparg(lhs, 'n', false, true)
    shown.saved[lhs] = before.buffer == 1 and before or {}
  end
  vim.keymap.set('n', lhs, fn, { buffer = shown.buf, nowait = true, desc = desc })
end

local OPPOSITE = { h = 'l', l = 'h', j = 'k', k = 'j' }

---Whether the float lies in a direction from the cursor of the window it is about.
---@param shown FogStatus
---@param direction 'h'|'j'|'k'|'l'
---@return boolean
local function lies(shown, direction)
  if not (api.nvim_win_is_valid(shown.win) and api.nvim_win_is_valid(shown.from)) then
    return false
  end
  local at = api.nvim_win_get_position(shown.win)
  local top, left = at[1] + 1, at[2] + 1
  local bottom, right = top + api.nvim_win_get_height(shown.win) + 1, left + api.nvim_win_get_width(shown.win) + 1
  local cursor = api.nvim_win_get_cursor(shown.from)
  local screen = vim.fn.screenpos(shown.from, cursor[1], cursor[2] + 1)
  if screen.row == 0 then
    return false
  end
  return ({
    j = top > screen.row,
    k = bottom < screen.row,
    l = left > screen.col,
    h = right < screen.col,
  })[direction]
end

---The keys that move between windows in a direction: Neovim's own, and every
---mapping of this user's that does nothing but that.
---@param direction 'h'|'j'|'k'|'l'
---@return string[]
local function movers(direction)
  local out = { '<C-w>' .. direction, ('<C-w><C-%s>'):format(direction) }
  local wanted = {
    ['<c-w>' .. direction] = true,
    ['<cmd>wincmd ' .. direction .. '<cr>'] = true,
    [':wincmd ' .. direction .. '<cr>'] = true,
  }
  for _, map in ipairs(api.nvim_get_keymap('n')) do
    if map.rhs and wanted[map.rhs:lower()] then
      out[#out + 1] = map.lhs
    end
  end
  return out
end

---@param snapshot? FogSnapshot the window as it was, when it is gone already
function M.close(snapshot)
  clock:stop()
  settle:stop()
  glow:stop()
  vim.on_key(nil, keys)
  api.nvim_clear_autocmds({ group = GROUP })
  if open then
    local shown = open
    open = nil
    view.select(shown.buf, nil)
    release_keys(shown)
    if shown.mousemove ~= nil then
      vim.o.mousemoveevent = shown.mousemove
    end
    local options, burn = config.options.status or {}, require('fog.burn')
    if burn.available(options.close) then
      snapshot = snapshot or burn.snapshot(shown.win)
    end
    if api.nvim_win_is_valid(shown.win) then
      pcall(api.nvim_win_close, shown.win, true)
    end
    if snapshot and burn.available(options.close) then
      burn.play(snapshot, options.close, options.duration or 500)
    end
  end
end

---The float, while there is one. For tests and for whoever wants to move into it.
---@return integer|nil
function M.window()
  return open and api.nvim_win_is_valid(open.win) and open.win or nil
end

---Whether the window it is about is the one in front, so the float can sit by its cursor.
---@return boolean
local function in_front()
  return open ~= nil and api.nvim_get_current_win() == open.from and api.nvim_get_current_buf() == open.buf
end

---What the window shows: the facts, the background work, how long it took.
---@param shown FogStatus
---@return table[]
local function contents(shown)
  local lines = vim.list_extend(vim.list_slice(shown.facts), M.progress(shown.project))
  lines[#lines + 1] = {}
  lines[#lines + 1] = M.cost(shown.cost or 0)
  return lines
end

---Colours the button in the corner, lit while the mouse is over it.
local function paint_button()
  local buf = open and api.nvim_win_is_valid(open.win) and api.nvim_win_get_buf(open.win)
  local col = buf and vim.b[buf].fog_button
  if not col then
    return
  end
  paint.command()
  api.nvim_buf_clear_namespace(buf, button, 0, -1)
  pcall(api.nvim_buf_set_extmark, buf, button, 0, col, {
    end_col = col + #popup.BUTTON,
    hl_group = open.hover and 'FogCloseHover' or 'FogClose',
    priority = 200,
  })
end

local function render()
  if not open or not api.nvim_win_is_valid(open.win) then
    return M.close()
  end
  popup.update(open.win, contents(open))
  paint_button()
  if in_front() then
    popup.place(open.win, open.title)
  end
end

---Asks again for what may have changed, if this is on screen.
---@param project FogProject
function M.refresh(project)
  local shown = open
  if not shown or shown.project ~= project or not api.nvim_win_is_valid(shown.win) then
    return
  elseif shown.asking then
    shown.again = true
    return
  end
  shown.asking, shown.again = true, false
  local started = vim.uv.hrtime()
  git.spawn(function()
    shown.facts, shown.rows = shown.ask()
  end, function(ok, err)
    shown.asking = false
    if not ok then
      git.report(err)
    elseif open == shown then
      view.select(shown.buf, shown.rows)
      render()
      shown.cost = (vim.uv.hrtime() - started) / 1e6
      if shown.again then
        M.refresh(project)
      end
    end
  end)
end

---Which chunk some rows are: a selection is itself, a single row is the run of lines
---around it that share its state, its author and when they were found, which is what
---the window describes for it.
---@param buf integer
---@param first integer
---@param last integer
---@return string
local function chunk(buf, first, last)
  local attached = view.buffers[buf]
  if first == last and attached then
    for _, hunk in ipairs(align.hunks(attached.project:marks(attached.rel, view.text(buf)), true)) do
      if hunk.first <= first and first <= hunk.last then
        return hunk.first .. ':' .. hunk.last
      end
    end
  end
  return first .. ':' .. last
end

---The rows under the cursor now: the selection in visual mode, else the cursor's line.
---@return integer first
---@return integer last
local function cursor_rows()
  local row = api.nvim_win_get_cursor(0)[1]
  if vim.fn.mode():match('^[vV\22]') then
    local other = vim.fn.line('v')
    return math.min(row, other), math.max(row, other)
  end
  return row, row
end

---Moves to what the cursor is on now: the same chunk only moves the float along, another
---one asks again.
local function follow()
  if not open or not open.target or not in_front() then
    return
  end
  local first, last = cursor_rows()
  local key = chunk(open.buf, first, last)
  if key ~= open.key then
    open.key, open.target.first, open.target.last = key, first, last
    open.title = 'fog ' .. span(first, last)
    M.refresh(open.project)
  end
end

---What closes it: insert mode, another window or buffer in front, a command line, and its
---own window going away. Moving about, in the window or the float, keeps it.
local function watch()
  api.nvim_clear_autocmds({ group = GROUP })
  local function close()
    -- Some of these fire where a window may not be closed at once.
    if not pcall(M.close) then
      vim.schedule(M.close)
    end
  end
  api.nvim_create_autocmd({ 'CursorMoved', 'ModeChanged' }, {
    group = GROUP,
    callback = function()
      if in_front() and api.nvim_win_is_valid(open.win) then
        popup.place(open.win, open.title)
        settle:start(30, 0, vim.schedule_wrap(follow))
      end
    end,
  })
  api.nvim_create_autocmd('InsertEnter', { group = GROUP, callback = close })
  -- A command line hides it at once, and closes it once it turns out not to be
  -- `:Fog status` again, which moves into it instead.
  api.nvim_create_autocmd('CmdlineEnter', {
    group = GROUP,
    pattern = ':',
    callback = function()
      -- From inside it, the command is about it, `:q` included: leave it be.
      if open and api.nvim_win_is_valid(open.win) and api.nvim_get_current_win() ~= open.win then
        pcall(api.nvim_win_set_config, open.win, { hide = true })
      end
    end,
  })
  api.nvim_create_autocmd('CmdlineLeave', {
    group = GROUP,
    pattern = ':',
    callback = function()
      if open and api.nvim_get_current_win() == open.win then
        return
      end
      local line = not vim.v.event.abort and vim.fn.getcmdline() or ''
      if line:match("^[%s%d,.$'<>%%]*Fog!?%s+status") and open and api.nvim_win_is_valid(open.win) then
        pcall(api.nvim_win_set_config, open.win, { hide = false })
      else
        close()
      end
    end,
  })
  api.nvim_create_autocmd({ 'WinEnter', 'BufEnter' }, {
    group = GROUP,
    callback = function()
      local win = api.nvim_get_current_win()
      if open and win ~= open.win and not in_front() then
        close()
      end
    end,
  })
  api.nvim_create_autocmd('WinClosed', {
    group = GROUP,
    callback = function(args)
      if open and (tonumber(args.match) == open.win or tonumber(args.match) == open.from) then
        -- Still there for this moment only: what a close effect plays over.
        local snapshot = require('fog.burn').snapshot(open.win)
        vim.schedule(function()
          M.close(snapshot)
        end)
      end
    end,
  })

  -- `q` closes it from the window it is about, as from inside it, and the keys
  -- that move between windows reach it when it lies that way. Whatever those
  -- keys were in that buffer comes back when it closes; elsewhere they are untouched.
  local shown = open
  local inside = api.nvim_win_get_buf(shown.win)
  borrow(shown, 'q', function()
    M.close()
  end, 'Close the fog status window')
  for direction in pairs(OPPOSITE) do
    for _, lhs in ipairs(movers(direction)) do
      borrow(shown, lhs, function()
        if open == shown and lies(shown, direction) then
          return api.nvim_set_current_win(shown.win)
        end
        vim.cmd(vim.v.count1 .. 'wincmd ' .. direction)
      end, 'Move to the window that way, the fog status window included')
      vim.keymap.set('n', lhs, function()
        if open == shown and api.nvim_win_is_valid(shown.from) and lies(shown, OPPOSITE[direction]) then
          return api.nvim_set_current_win(shown.from)
        end
        vim.cmd(vim.v.count1 .. 'wincmd ' .. direction)
      end, { buffer = inside, nowait = true })
    end
  end
  vim.keymap.set('n', 'q', function()
    M.close()
  end, { buffer = inside, nowait = true })
  vim.keymap.set('n', '<CR>', function()
    local cursor, col = api.nvim_win_get_cursor(0), vim.b[inside].fog_button
    if col and cursor[1] == 1 and cursor[2] >= col then
      M.close()
    end
  end, { buffer = inside, nowait = true })

  ---Whether the mouse is over the button.
  local function on_button()
    local mouse = vim.fn.getmousepos()
    local col = open and mouse.winid == open.win and mouse.line == 1 and vim.b[inside].fog_button
    if not col then
      return false
    end
    local first = api.nvim_buf_get_lines(inside, 0, 1, false)[1] or ''
    local shown_col = vim.fn.strdisplaywidth(first:sub(1, col))
    return (mouse.column > col and mouse.column <= col + #popup.BUTTON)
      or (mouse.column > shown_col and mouse.column <= shown_col + #popup.BUTTON)
  end

  local options = config.options.status or {}
  if options.hover then
    shown.mousemove = vim.o.mousemoveevent
    vim.o.mousemoveevent = true
  end
  local click, move = vim.keycode('<LeftRelease>'), vim.keycode('<MouseMove>')
  vim.on_key(function(key)
    if key == click then
      vim.schedule(function()
        if on_button() then
          M.close()
        end
      end)
    elseif key == move and options.hover then
      vim.schedule(function()
        local over = on_button()
        if open and over ~= (open.hover or false) then
          open.hover = over
          M.hover(over)
          paint_button()
        end
      end)
    end
  end, keys)
end

---Lights the button up while the mouse is over it: with iris, a glow that
---breathes between two warm colours, else a still highlight.
---@param over boolean
function M.hover(over)
  glow:stop()
  paint.command()
  local ok, color = pcall(require, 'iris.color')
  if not over or not ok then
    return
  end
  local from, to, start = color.hex_to_rgb('#ff8a3d'), color.hex_to_rgb('#ffe9a8'), vim.uv.now()
  glow:start(
    0,
    33,
    vim.schedule_wrap(function()
      local breath = 0.5 + 0.5 * math.sin((vim.uv.now() - start) / 1000 * 2 * math.pi * 1.4)
      api.nvim_set_hl(0, 'FogCloseHover', { fg = color.rgb_to_hex(color.mix(from, to, breath)), bold = true })
    end)
  )
end

---@param project FogProject
---@param title string
---@param target? { first: integer, last: integer }
---@param ask fun(): table[]
local function show(project, title, target, ask)
  local buf, from = api.nvim_get_current_buf(), api.nvim_get_current_win()
  -- Asked again about what it shows: move into it. Asked about something else: show that.
  local key = target and chunk(buf, target.first, target.last)
  if open and api.nvim_win_is_valid(open.win) and open.buf == buf and open.from == from and open.key == key then
    return api.nvim_set_current_win(open.win)
  end
  local started = vim.uv.hrtime()
  git.spawn(function()
    local facts, rows = ask()
    -- The answer took a moment; it is of no use over another file.
    if api.nvim_get_current_buf() ~= buf then
      return
    end
    M.close()
    local shown = { project = project, facts = facts }
    local win = popup.show(title, contents(shown))
    open = {
      project = project,
      title = title,
      win = win,
      from = from,
      buf = buf,
      target = target,
      key = key,
      facts = facts,
      rows = rows,
      ask = ask,
      asking = false,
      again = false,
    }
    view.select(buf, rows)
    paint_button()
    open.cost = (vim.uv.hrtime() - started) / 1e6
    watch()
    clock:start(INTERVAL, INTERVAL, vim.schedule_wrap(render))
  end)
end

---@param buf integer
---@param first integer
---@param last integer
function M.show(buf, first, last)
  local attached, target = view.buffers[buf], { first = first, last = last }
  show(attached.project, 'fog ' .. span(first, last), target, function()
    if view.buffers[buf] ~= attached then
      return open and open.facts or {}
    end
    return M.describe(buf, target.first, math.min(target.last, api.nvim_buf_line_count(buf)))
  end)
end

---For where there is no file.
---@param project FogProject
function M.show_project(project)
  show(project, 'fog', nil, function()
    return overview(project)
  end)
end

return M
