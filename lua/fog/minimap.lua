---A side window listing every place left to explore, as a tree. It can also show
---how that looked at any step of the timeline, and list those steps.
local M = {}

local align = require('fog.align')
local authors = require('fog.authors')
local config = require('fog.config')
local paint = require('fog.paint')
local writers = require('fog.writers')

local api = vim.api
local ns = api.nvim_create_namespace('fog-minimap')

-- Past this many places, files start folded.
local CROWDED = 200

---@class FogNode
---@field name string
---@field path string
---@field children? FogNode[]
---@field hunk? FogHunk
---@field counts integer[] lines per state
---@field authors table<string, integer>[] lines per author, per state
---@field latest number[] when the last of it was found, per state
---@field unopened? integer files nobody opened
---@field never? boolean a file nobody opened
---@field new? boolean the step on display brought something to it
---@field range_width? integer how wide the widest range of its file is

---@class FogMinimap
---@field win integer
---@field buf integer
---@field from integer window to go back to
---@field project FogProject
---@field rows FogNode[] node per line
---@field folded table<string, boolean>
---@field mode 'now'|'past'|'timeline'
---@field stop? integer which stop of the timeline is on display
---@field stops table[] see `FogTimeline:stops`
---@field footer? string the keys of the view on display
---@field legend? integer the window listing them

---@type FogMinimap|nil
local open

---@param fog { path: string, hunks: FogHunk[] }[]
---@param unopened? table<string, integer> files nobody opened, by directory with a trailing slash
---@param new? table<string, any> paths to point out
---@return FogNode root
function M.tree(fog, unopened, new)
  local function node(name, path)
    return {
      name = name,
      path = path,
      children = {},
      index = {},
      counts = { 0, 0 },
      authors = { {}, {} },
      latest = { 0, 0 },
      unopened = 0,
    }
  end
  local root = node('', '')
  ---@return FogNode[] trail every node down to a path
  local function reach(path)
    local trail, at = { root }, root
    for part in path:gmatch('[^/]+') do
      if not at.index[part] then
        at.index[part] = node(part, at == root and part or at.path .. '/' .. part)
        table.insert(at.children, at.index[part])
      end
      at = at.index[part]
      trail[#trail + 1] = at
    end
    return trail
  end
  for dir, files in pairs(unopened or {}) do
    local trail = reach(dir)
    for _, parent in ipairs(trail) do
      parent.unopened = parent.unopened + files
    end
    trail[#trail].own = files
  end
  for _, file in ipairs(fog) do
    local trail = reach(file.path)
    local at = trail[#trail]
    at.file, at.new = true, new and new[file.path] ~= nil
    for _, hunk in ipairs(file.hunks) do
      local size, key = hunk.last - hunk.first + 1, authors.visible(hunk.a)
      table.insert(at.children, { name = '', path = file.path, hunk = hunk })
      for _, parent in ipairs(trail) do
        parent.counts[hunk.s] = parent.counts[hunk.s] + size
        parent.latest[hunk.s] = math.max(parent.latest[hunk.s], hunk.n or 0)
        parent.authors[hunk.s][key] = (parent.authors[hunk.s][key] or 0) + size
      end
    end
  end

  -- A chain of directories with nothing else in them reads as one.
  local function collapse(at)
    for i, child in ipairs(at.children) do
      while
        not child.file
        and child.children
        and not child.own
        and #child.children == 1
        and not child.children[1].file
      do
        local only = child.children[1]
        only.name = child.name .. '/' .. only.name
        child = only
      end
      at.children[i] = child
      if child.children and not child.file then
        collapse(child)
      end
    end
    if not at.file then
      table.sort(at.children, function(a, b)
        if (a.file or false) ~= (b.file or false) then
          return not a.file
        end
        return a.name < b.name
      end)
    end
  end
  collapse(root)
  return root
end

---@param counts table<string, integer>
---@return string|nil key whoever wrote most of it
local function main_author(counts)
  local best
  for key, count in vim.spairs(counts) do
    if not best or count > counts[best] then
      best = key
    end
  end
  return best
end

-- Nerd Font glyphs for when no icon plugin is around: folders shut and open, a file.
local FOLDER, OPEN, FILE = '\u{e5ff}', '\u{e5fe}', '\u{f15b}'

---The icon of a file or folder and its highlight. Goes by mini.icons when it is set
---up, then nvim-web-devicons, the order oil.nvim asks them in; neither is needed.
---@param name string
---@param folder boolean
---@param opened? boolean
---@return string icon
---@return string group
function M.icon(name, folder, opened)
  if not config.options.minimap.icons then
    return '', 'Normal'
  end
  ---@diagnostic disable-next-line: undefined-field
  if _G.MiniIcons then
    local icon, group = require('mini.icons').get(folder and 'directory' or 'file', name)
    return icon, group or 'Normal'
  end
  if folder then
    return opened and OPEN or FOLDER, 'Directory'
  end
  local ok, devicons = pcall(require, 'nvim-web-devicons')
  local icon, group
  if ok then
    icon, group = devicons.get_icon(name, vim.fn.fnamemodify(name, ':e'), { default = false })
  end
  return icon or FILE, group or 'Normal'
end

---@param count integer
---@param noun string
---@return string
function M.plural(count, noun)
  return ('%d %s%s'):format(count, noun, count == 1 and '' or 's')
end

---First words of a hunk, from the buffer when there is one.
---@param project FogProject
---@param node FogNode
---@param cache table<string, string[]>
---@return string
local function preview(project, node, cache)
  if project:is_whole(node.path) then
    return 'the whole file'
  end
  if not cache[node.path] then
    local path = project.root .. '/' .. node.path
    local buf = vim.fn.bufnr(path)
    local ok, lines = pcall(vim.fn.readfile, path)
    cache[node.path] = buf > 0 and api.nvim_buf_is_loaded(buf) and api.nvim_buf_get_lines(buf, 0, -1, false)
      or ok and lines
      or {}
  end
  for l = node.hunk.first, node.hunk.last do
    local line = vim.trim(cache[node.path][l] or '')
    if line ~= '' then
      return (line:gsub('[%c]', ' '))
    end
  end
  return ''
end

---One line per batch and step, the latest first.
local function render_timeline()
  local lines, rows, spans = {}, {}, {}
  open.stops = open.project.timeline:stops()
  local events, left = open.project.timeline:events(), {}
  local shade = open.project:shades()
  for _, file in ipairs(open.project:fog()) do
    for _, hunk in ipairs(file.hunks) do
      local age, index = shade(hunk.n)
      if index then
        left[index] = left[index] or { 0, 0, age = age }
        left[index][hunk.s] = left[index][hunk.s] + hunk.last - hunk.first + 1
      end
    end
  end
  local function add(node, ...)
    local text = ''
    for _, chunk in ipairs({ ... }) do
      spans[#spans + 1] = { #lines, #text, #text + #chunk[1], chunk[2] or 'Normal' }
      text = text .. chunk[1]
    end
    lines[#lines + 1], rows[#lines + 1] = text, node
  end
  ---The name of a batch in its colour, and how many lines of it are left.
  local function name(batch)
    local rest = left[batch.index]
    local chunks = { { ('batch %d'):format(batch.index), rest and paint.groups(nil, rest.age).sign or 'Title' } }
    for state = 1, rest and 2 or 0 do
      if rest[state] > 0 then
        local glyph, group = paint.sign(nil, state, rest.age)
        chunks[#chunks + 1] = { (' %s%d'):format(glyph, rest[state]), group }
      end
    end
    return unpack(chunks)
  end
  local last
  local batches = open.project.timeline:batches()
  if #batches > 1 and #batches[#batches].steps == 0 then
    add(
      { stop = #open.stops + 1, batch = batches[#batches].index },
      { ('batch %d'):format(batches[#batches].index), 'Title' },
      { '  nothing new yet', 'Comment' }
    )
  end
  for i = #open.stops, 1, -1 do
    local stop = open.stops[i]
    local batch, event = stop.batch, events[stop.at]
    if batch ~= last then
      last = batch
      local chunks = { name(batch) }
      chunks[#chunks + 1] =
        { os.date('  %Y-%m-%d', math.floor(event.t)) .. (batch.ack and '' or ', still open'), 'Comment' }
      add({ stop = i, batch = batch.index }, unpack(chunks))
    end
    -- A step that stands for a burst counts everything in it.
    local members = stop.step and stop.batch.members[stop.step] or { stop.at }
    if #members > 1 then
      local sum = { k = event.k, t = event.t, l = 0, c = 0 }
      for _, member in ipairs(members) do
        sum.l, sum.c = sum.l + (events[member].l or 0), sum.c + (events[member].c or 0)
      end
      event = sum
    end
    local what = {
      visit = ('first visit, %d files'):format(event.c or 0),
      cover = ('%d files covered again'):format(event.c or 0),
      found = ('%s in %s new%s'):format(
        M.plural(event.l or 0, 'place'),
        M.plural(event.c or 0, 'file'),
        #members > 1 and (', %d finds in a row'):format(#members) or ''
      ),
      ack = 'acknowledged '
        .. ((event.l or 0) > 0 and M.plural(event.l, 'line') .. ' in ' or '')
        .. M.plural(event.c or 0, 'file'),
    }
    add(
      { stop = i, batch = batch.index },
      { '  ' .. os.date('%m-%d %H:%M', math.floor(event.t)), 'LineNr' },
      { stop.step and ('  %d  '):format(stop.step) or '  ✓  ', stop.step and 'Number' or 'Comment' },
      { what[event.k] or event.k }
    )
  end
  if #lines == 0 then
    add(nil, { 'Nothing has happened yet.', 'Comment' })
  end
  return lines,
    rows,
    spans,
    ' fog timeline ',
    ' <CR> show  a ack batch  A ack all of it  u undo  b bursts  t now  :q close '
end

---@param node FogNode
---@return string path with a trailing slash
local function directory(node)
  return node.path == '' and '' or node.path .. '/'
end

---The map itself, as it is or as it was.
local function render_map()
  local project, past = open.project, open.mode == 'past'
  local stop = past and open.stops[open.stop]
  local fog, unopened, event
  local shade = project:shades()
  if stop then
    local map = project.timeline:map(stop.at)
    event, fog = project.timeline:events()[stop.at], {}
    local times = {}
    for path, hunks in vim.spairs(map.foggy) do
      for _, h in ipairs(hunks) do
        times[h[5] or 0] = (h[5] or 0) ~= 0 or nil
      end
      fog[#fog + 1] = {
        path = path,
        hunks = vim.tbl_map(function(h)
          return {
            first = h[1],
            last = h[2],
            s = h[3],
            a = h[4] ~= 0 and h[4] or nil,
            n = (h[5] or 0) ~= 0 and h[5] or nil,
          }
        end, hunks),
      }
    end
    shade = project.timeline:shades(times)
    unopened = { count = map.unopened }
  else
    fog, unopened = project:fog(), project:unopened()
  end
  -- What a step brought, all of its burst included.
  local new
  if event and event.k == 'found' then
    new = {}
    for _, member in ipairs(stop.step and stop.batch.members[stop.step] or { stop.at }) do
      for path in pairs(project.timeline:events()[member].f or {}) do
        new[path] = true
      end
    end
  end
  local root = M.tree(fog, unopened.dirs, new)
  local lines, rows, spans, cache = {}, {}, {}, {}
  local places = 0
  for _, file in ipairs(fog) do
    places = places + #file.hunks
  end

  local function walk(node, depth)
    local row, indent = #lines, (' '):rep(depth * 2)
    if node.hunk then
      local hunk = node.hunk
      local glyph, group = paint.sign(hunk.a, hunk.s, (shade(hunk.n)))
      local range = hunk.first == hunk.last and tostring(hunk.first) or hunk.first .. '-' .. hunk.last
      -- Ranges of one file share a width, so what each place says starts in one column.
      range = range .. (' '):rep(math.max(0, (node.range_width or #range) - #range))
      -- The text of back then is not kept, and the lines have moved since.
      lines[row + 1] = ('%s%s %s  %s'):format(indent, glyph, range, past and '' or preview(project, node, cache))
      local at = #indent + #glyph
      spans[#spans + 1] = { row, #indent, at, group }
      spans[#spans + 1] = { row, at + 1, at + 1 + #range, 'LineNr' }
      spans[#spans + 1] = { row, at + 1 + #range, #lines[row + 1], 'Comment' }
      if hunk.s == align.UNSEEN then
        spans[#spans + 1] = { row, line = paint.groups(hunk.a, (shade(hunk.n))).line }
      end
      if authors.visible(hunk.a) ~= authors.LOCAL then
        spans[#spans + 1] = { row, right = { { ' ' .. authors.name(hunk.a) .. ' ', group } } }
      end
      rows[row + 1] = node
      return
    elseif node.never then
      local glyph, group = paint.sign(nil, align.UNSEEN, (shade(project:rule(node.path).n)))
      local icon, icon_group = M.icon(node.name, false)
      icon = icon ~= '' and icon .. ' ' or ''
      lines[row + 1] = ('%s%s %s%s'):format(indent, glyph, icon, node.name)
      spans[#spans + 1] = { row, #indent, #indent + #glyph, group }
      spans[#spans + 1] = { row, #indent + #glyph + 1, #indent + #glyph + 1 + #icon, icon_group }
      spans[#spans + 1] = { row, #indent + #glyph + 1 + #icon, #lines[row + 1], 'Comment' }
      spans[#spans + 1] = { row, right = { { ' never opened ', 'Comment' } } }
      rows[row + 1] = node
      return
    end

    local folded = open.folded[node.path]
    if folded == nil then
      -- Without anything new inside, a directory is only worth its count.
      folded = node.file and places > CROWDED or not node.file and node.counts[1] + node.counts[2] == 0
    end
    local icon, icon_group = M.icon(node.name, not node.file, not folded)
    icon = icon ~= '' and icon .. ' ' or ''
    local head = ('%s%s %s'):format(indent, folded and '▸' or '▾', icon)
    lines[row + 1] = head .. (node.new and '+ ' or '') .. node.name .. (node.file and '' or '/')
    spans[#spans + 1] = { row, #indent, #head - #icon, 'Comment' }
    spans[#spans + 1] = { row, #head - #icon, #head, icon_group }
    spans[#spans + 1] = { row, #head, #lines[row + 1], node.file and 'Normal' or 'Directory' }
    -- What is inside, on the right: places per state, then files nobody opened.
    local right = {}
    for state = 1, 2 do
      if node.counts[state] > 0 then
        local glyph, group = paint.sign(main_author(node.authors[state]), state, (shade(node.latest[state])))
        right[#right + 1] = { (' %s %d'):format(glyph, node.counts[state]), group }
      end
    end
    if node.unopened > 0 then
      right[#right + 1] = { ('  %d unopened'):format(node.unopened), 'Comment' }
    end
    if #right > 0 then
      right[#right + 1] = { ' ' }
      spans[#spans + 1] = { row, right = right }
    end
    if node.file then
      local widest = 0
      for _, child in ipairs(node.children) do
        local h = child.hunk
        widest = h and math.max(widest, #(h.first == h.last and tostring(h.first) or h.first .. '-' .. h.last))
          or widest
      end
      for _, child in ipairs(node.children) do
        child.range_width = widest
      end
    end
    rows[row + 1] = node
    if not folded then
      for _, child in ipairs(node.children) do
        walk(child, depth + 1)
      end
      for _, path in ipairs(node.own and project:unopened_in(directory(node)) or {}) do
        walk({ name = vim.fs.basename(path), path = path, never = true }, depth + 1)
      end
    end
  end
  for _, child in ipairs(root.children) do
    walk(child, 0)
  end
  for _, path in ipairs(root.own and project:unopened_in('') or {}) do
    walk({ name = path, path = path, never = true }, 0)
  end
  if past and unopened.count > 0 then
    lines[#lines + 1] = ('%s never opened by then'):format(M.plural(unopened.count, 'file'))
    spans[#spans + 1] = { #lines - 1, 0, #lines[#lines], 'Comment' }
  end
  if #lines == 0 then
    lines[1] = (past or project.ready) and 'Nothing left to explore.' or 'Surveying...'
    spans[1] = { 0, 0, #lines[1], 'Comment' }
  end

  if stop then
    return lines,
      rows,
      spans,
      (' batch %d, %s, %s '):format(
        stop.batch.index,
        stop.step and ('step %d of %d'):format(stop.step, #stop.batch.steps) or 'acknowledged',
        os.date('%Y-%m-%d %H:%M', event.t)
      ),
      ' </> step  [/] batch  t timeline  :q close '
  end
  local writing = project.tx or writers.active(project.root)
  local title = (' fog %s%d %s%d%s%s '):format(
    config.options.signs.undiscovered,
    root.counts[1],
    config.options.signs.discovered,
    root.counts[2],
    unopened.count > 0 and (' %d unopened'):format(unopened.count) or '',
    writing and ' writing' or ''
  )
  return lines,
    rows,
    spans,
    title,
    ' <CR> go  o fold  a ack  A ack all  u undo  U undiscover  r sync  < earlier  t timeline  :q close '
end

---Every key of the view and what it does, pinned along the bottom of the window:
---a split has no footer, and a status line belongs to the statusline plugin.
function M.legend()
  if not (open and open.footer and api.nvim_win_is_valid(open.win)) then
    return
  end
  local width = api.nvim_win_get_width(open.win)
  local key_group = paint.command()
  local lines, spans = { ('─'):rep(width) }, { { 0, 0, #('─'):rep(width), 'WinSeparator' } }
  local line = ''
  for _, hint in ipairs(vim.split(vim.trim(open.footer), '%s%s+')) do
    local key, what = hint:match('^(%S+)%s*(.*)$')
    local piece = ' ' .. key .. ' ' .. what
    if line ~= '' and vim.fn.strdisplaywidth(line .. ' ' .. piece) > width then
      lines[#lines + 1], line = line, ''
    end
    local at = #line + (line ~= '' and 1 or 0)
    line = line .. (line ~= '' and ' ' or '') .. piece
    spans[#spans + 1] = { #lines, at + 1, at + 1 + #key, key_group }
    spans[#spans + 1] = { #lines, at + 2 + #key, #line, 'Comment' }
  end
  lines[#lines + 1] = line
  if not (open.legend and api.nvim_win_is_valid(open.legend)) then
    local buf = api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = 'wipe'
    open.legend = api.nvim_open_win(buf, false, {
      relative = 'win',
      win = open.win,
      anchor = 'SW',
      row = 0,
      col = 0,
      width = width,
      height = #lines,
      style = 'minimal',
      focusable = false,
      noautocmd = true,
      zindex = 40,
    })
    vim.wo[open.legend].winhighlight = 'NormalFloat:Normal'
  end
  local buf = api.nvim_win_get_buf(open.legend)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, span in ipairs(spans) do
    api.nvim_buf_set_extmark(buf, ns, span[1], span[2], { end_col = span[3], hl_group = span[4] })
  end
  api.nvim_win_set_config(open.legend, {
    relative = 'win',
    win = open.win,
    anchor = 'SW',
    row = api.nvim_win_get_height(open.win),
    col = 0,
    width = width,
    height = #lines,
  })
  -- Room under the last line, so scrolling to the end shows it above the legend.
  local last = api.nvim_buf_line_count(open.buf) - 1
  local blank = {}
  for i = 1, #lines do
    blank[i] = { { '' } }
  end
  api.nvim_buf_set_extmark(open.buf, ns, last, 0, { virt_lines = blank })
end

function M.render()
  if not open then
    return
  end
  if not api.nvim_win_is_valid(open.win) then
    open = nil
    return
  end
  local lines, rows, spans, title, footer = (open.mode == 'timeline' and render_timeline or render_map)()
  open.rows = rows
  vim.bo[open.buf].modifiable = true
  api.nvim_buf_set_lines(
    open.buf,
    0,
    -1,
    false,
    vim.tbl_map(function(line)
      return (line:gsub('%c', ' '))
    end, lines)
  )
  vim.bo[open.buf].modifiable = false
  api.nvim_buf_clear_namespace(open.buf, ns, 0, -1)
  for _, span in ipairs(spans) do
    if span.line then
      api.nvim_buf_set_extmark(open.buf, ns, span[1], 0, { line_hl_group = span.line })
    elseif span.right then
      api.nvim_buf_set_extmark(open.buf, ns, span[1], 0, { virt_text = span.right, virt_text_pos = 'right_align' })
    else
      api.nvim_buf_set_extmark(open.buf, ns, span[1], span[2], { end_col = span[3], hl_group = span[4] })
    end
  end
  -- A split has no title of its own: it goes in the top line.
  api.nvim_set_option_value('winbar', '%#Title#' .. title:gsub('%%', '%%%%'), { scope = 'local', win = open.win })
  open.footer = footer
  M.legend()
end

---@return FogNode|nil
local function current()
  return open and open.rows[api.nvim_win_get_cursor(open.win)[1]]
end

---@param state FogMinimap
local function drop_legend(state)
  if state.legend and api.nvim_win_is_valid(state.legend) then
    pcall(api.nvim_win_close, state.legend, true)
  end
end

function M.close()
  if open then
    drop_legend(open)
    local win, from = open.win, open.from
    open = nil
    -- Not when it is the last window: Neovim would refuse, and so does `:q`.
    if api.nvim_win_is_valid(win) and #api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(win)) > 1 then
      api.nvim_win_close(win, true)
    end
    if api.nvim_win_is_valid(from) then
      api.nvim_set_current_win(from)
    end
  end
end

---@param path string
---@param line integer
function M.go(path, line)
  vim.cmd("normal! m'")
  if vim.uv.fs_realpath(api.nvim_buf_get_name(0)) ~= vim.uv.fs_realpath(path) then
    vim.cmd.edit(vim.fn.fnameescape(vim.fn.fnamemodify(path, ':~:.')))
  end
  api.nvim_win_set_cursor(0, { math.min(line, api.nvim_buf_line_count(0)), 0 })
  vim.cmd('normal! zvzz')
end

---Back to the window the map was opened from, which stays open beside it, or to any
---other window that is not a float or the map.
local function away()
  if api.nvim_win_is_valid(open.from) and open.from ~= open.win then
    return api.nvim_set_current_win(open.from)
  end
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if win ~= open.win and api.nvim_win_get_config(win).relative == '' then
      return api.nvim_set_current_win(win)
    end
  end
end

local function jump()
  local node, root = current(), open and open.project.root
  if not node then
    return
  elseif node.stop then
    M.travel(node.stop)
  elseif node.never then
    away()
    M.go(root .. '/' .. node.path, 1)
  elseif node.hunk or node.file then
    local hunk = node.hunk or node.children[1].hunk
    away()
    M.go(root .. '/' .. node.path, hunk.first)
  else
    M.fold()
  end
end

function M.fold()
  local node = current()
  if not node or node.stop or node.never then
    return
  end
  local path = node.path
  -- What is on screen is the truth: `folded` may still be following CROWDED.
  local row = api.nvim_win_get_cursor(open.win)[1]
  local below = open.rows[row + 1]
  local expanded = node.hunk ~= nil
    or (below ~= nil and (below.path == path or vim.startswith(below.path, path .. '/')))
  open.folded[path] = expanded
  M.render()
  for i, candidate in ipairs(open.rows) do
    if candidate.path == path and not candidate.hunk then
      api.nvim_win_set_cursor(open.win, { i, 0 })
      break
    end
  end
end

---Shows the map at a stop of the timeline, past the last one the present.
---@param stop integer
function M.travel(stop)
  open.stop = math.max(1, stop)
  open.mode = stop > #open.stops and 'now' or 'past'
  M.render()
end

---@param direction 1|-1
---@param batches boolean whether to skip to the end of another batch
local function step(direction, batches)
  if open.mode == 'timeline' then
    return
  elseif open.mode == 'now' then
    open.stops = open.project.timeline:stops()
    open.stop = #open.stops + 1
  end
  local at = open.stop + direction
  local from = open.stops[open.stop]
  while batches and open.stops[at] do
    local after = open.stops[at + 1]
    if (not from or open.stops[at].batch ~= from.batch) and (not after or after.batch ~= open.stops[at].batch) then
      break
    end
    at = at + direction
  end
  if at >= 1 then
    M.travel(at)
  end
end

local function toggle_timeline()
  open.mode = open.mode == 'timeline' and 'now' or 'timeline'
  open.stops = open.project.timeline:stops()
  M.render()
  if open.mode == 'timeline' then
    for row, node in pairs(open.rows) do
      -- The first row of a batch carries the stop of the row below it.
      if node.stop == open.stop and (open.rows[row - 1] or {}).stop == node.stop then
        api.nvim_win_set_cursor(open.win, { row, 0 })
      end
    end
  end
end

---@param unseen boolean
local function acknowledge(unseen)
  local node = current()
  if node and node.batch and open.mode == 'timeline' then
    return require('fog').ack('batch', { unseen = unseen, batches = { [node.batch] = true } })
  elseif not node or open.mode ~= 'now' then
    return
  end
  local left
  if node.hunk then
    left = select(2, open.project:acknowledge_lines(node.path, node.hunk, unseen))
  else
    local result = open.project:acknowledge(node.path, unseen)
    left = result.lines + result.files == 0 and result.left_lines + result.left_files or 0
  end
  if left > 0 then
    vim.notify('fog: nobody has seen what is here yet, A acknowledges it anyway')
  end
end

local function undiscover()
  local node = current()
  if not node or open.mode ~= 'now' or node.never then
    return
  elseif node.hunk then
    open.project:undiscover_lines(node.path, node.hunk)
  else
    open.project:undiscover(node.path)
  end
end

---@param project FogProject
---@param mode? 'now'|'timeline'
---@param layout? 'vertical'|'horizontal' defaults to the configured one
function M.open(project, mode, layout)
  M.close()
  local buf, from, ui = api.nvim_create_buf(false, true), api.nvim_get_current_win(), config.options.minimap
  vim.bo[buf].bufhidden, vim.bo[buf].filetype, vim.bo[buf].modifiable = 'wipe', 'fog', false
  -- A split beside everything else, like a file explorer: the keys that move
  -- between windows reach it, which they never do for a float.
  local vertical = (layout or ui.layout) ~= 'horizontal'
  local win = api.nvim_open_win(buf, true, {
    split = vertical and 'right' or 'below',
    win = -1,
    width = vertical and math.min(ui.width, math.max(20, vim.o.columns - 20)) or nil,
    height = not vertical and math.min(ui.height, math.max(3, vim.o.lines - 10)) or nil,
  })
  -- Local, so a window split off from this one does not inherit them.
  for name, value in pairs({
    number = false,
    relativenumber = false,
    signcolumn = 'no',
    foldcolumn = '0',
    statuscolumn = '',
    cursorline = true,
    wrap = false,
    foldenable = false,
    list = false,
    spell = false,
    winfixwidth = vertical,
    winfixheight = not vertical,
  }) do
    api.nvim_set_option_value(name, value, { scope = 'local', win = win })
  end
  open = { win = win, buf = buf, from = from, project = project, rows = {}, folded = {}, mode = 'now', stops = {} }
  -- It stays until it is closed on purpose; `:q` in it is one way, so forget it then.
  api.nvim_create_autocmd('WinClosed', {
    pattern = tostring(win),
    once = true,
    callback = function()
      if open and open.win == win then
        drop_legend(open)
        open = nil
      end
    end,
  })
  api.nvim_create_autocmd('WinResized', {
    callback = function()
      if not (open and open.win == win) then
        return true
      end
      M.legend()
    end,
  })

  for lhs, rhs in pairs({
    ['<CR>'] = jump,
    o = M.fold,
    ['<Tab>'] = M.fold,
    a = function()
      acknowledge(false)
    end,
    A = function()
      acknowledge(true)
    end,
    u = function()
      require('fog').undo()
    end,
    U = undiscover,
    r = function()
      project:sync()
    end,
    t = toggle_timeline,
    b = function()
      if open.mode == 'timeline' then
        local merged = require('fog.timeline').toggle_bursts()
        vim.notify(merged and 'fog: bursts of finds are one step' or 'fog: every find is a step of its own')
        M.render()
      end
    end,
    ['<'] = function()
      step(-1, false)
    end,
    ['>'] = function()
      step(1, false)
    end,
    ['['] = function()
      step(-1, true)
    end,
    [']'] = function()
      step(1, true)
    end,
  }) do
    vim.keymap.set('n', lhs, rhs, { buffer = buf, nowait = true })
  end
  -- Not a way to close it any more, and here it would only start recording a macro.
  vim.keymap.set('n', 'q', '<Nop>', { buffer = buf, nowait = true })
  if mode == 'timeline' then
    return toggle_timeline()
  end
  M.render()

  local here = vim.uv.fs_realpath(api.nvim_buf_get_name(api.nvim_win_get_buf(from)))
  for i, node in ipairs(open.rows) do
    if node.file and project.root .. '/' .. node.path == here then
      api.nvim_win_set_cursor(win, { i, 0 })
    end
  end
end

---@return FogProject|nil project the one on display
function M.project()
  return open and api.nvim_win_is_valid(open.win) and open.project or nil
end

---Opens the map, or the timeline with `mode`. Asked again for what is on display, it
---closes; asked for the other one, it switches to it.
---@param project FogProject
---@param mode? 'now'|'timeline'
---@param layout? 'vertical'|'horizontal'
function M.toggle(project, mode, layout)
  if not (open and api.nvim_win_is_valid(open.win)) then
    return M.open(project, mode, layout)
  elseif (open.mode == 'timeline') == (mode == 'timeline') then
    return M.close()
  end
  toggle_timeline()
end

return M
