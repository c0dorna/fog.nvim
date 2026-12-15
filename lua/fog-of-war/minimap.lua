---An overlay listing every place left to explore, as a tree.
local M = {}

local align = require('fog-of-war.align')
local authors = require('fog-of-war.authors')
local config = require('fog-of-war.config')
local paint = require('fog-of-war.paint')
local writers = require('fog-of-war.writers')

local api = vim.api
local ns = api.nvim_create_namespace('fog-of-war-minimap')

-- Past this many places, files start folded.
local CROWDED = 200

---@class FogNode
---@field name string
---@field path string
---@field children? FogNode[]
---@field hunk? FogHunk
---@field counts integer[] lines per state
---@field authors table<string, integer>[] lines per author, per state

---@class FogMinimap
---@field win integer
---@field buf integer
---@field from integer window to go back to
---@field project FogProject
---@field rows FogNode[] node per line
---@field folded table<string, boolean>

---@type FogMinimap|nil
local open

---@param fog { path: string, hunks: FogHunk[] }[]
---@return FogNode root
function M.tree(fog)
  local function node(name, path)
    return { name = name, path = path, children = {}, index = {}, counts = { 0, 0 }, authors = { {}, {} } }
  end
  local root = node('', '')
  for _, file in ipairs(fog) do
    local trail, at = { root }, root
    for part in file.path:gmatch('[^/]+') do
      if not at.index[part] then
        at.index[part] = node(part, at == root and part or at.path .. '/' .. part)
        table.insert(at.children, at.index[part])
      end
      at = at.index[part]
      trail[#trail + 1] = at
    end
    at.file = true
    for _, hunk in ipairs(file.hunks) do
      local size, key = hunk.last - hunk.first + 1, authors.visible(hunk.a)
      table.insert(at.children, { name = '', path = file.path, hunk = hunk })
      for _, parent in ipairs(trail) do
        parent.counts[hunk.s] = parent.counts[hunk.s] + size
        parent.authors[hunk.s][key] = (parent.authors[hunk.s][key] or 0) + size
      end
    end
  end

  -- A chain of directories with nothing else in them reads as one.
  local function collapse(at)
    for i, child in ipairs(at.children) do
      while not child.file and child.children and #child.children == 1 and not child.children[1].file do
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

---First words of a hunk, from the buffer when there is one.
---@param root string
---@param node FogNode
---@param cache table<string, string[]>
---@return string
local function preview(root, node, cache)
  if not cache[node.path] then
    local path = root .. '/' .. node.path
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

function M.render()
  if not open then
    return
  end
  if not api.nvim_win_is_valid(open.win) then
    open = nil
    return
  end
  local root = M.tree(open.project:fog())
  local lines, rows, spans, cache = {}, {}, {}, {}
  local places = 0
  for _, file in ipairs(open.project:fog()) do
    places = places + #file.hunks
  end

  local function walk(node, depth)
    local row, indent = #lines, (' '):rep(depth * 2)
    if node.hunk then
      local hunk = node.hunk
      local glyph, group = paint.sign(hunk.a, hunk.s)
      local range = hunk.first == hunk.last and tostring(hunk.first) or hunk.first .. '-' .. hunk.last
      lines[row + 1] = ('%s%s %s  %s'):format(indent, glyph, range, preview(open.project.root, node, cache))
      local at = #indent + #glyph
      spans[#spans + 1] = { row, #indent, at, group }
      spans[#spans + 1] = { row, at + 1, at + 1 + #range, 'LineNr' }
      spans[#spans + 1] = { row, at + 1 + #range, #lines[row + 1], 'Comment' }
      if hunk.s == align.UNSEEN then
        spans[#spans + 1] = { row, line = paint.groups(hunk.a).line }
      end
      if authors.visible(hunk.a) ~= authors.LOCAL then
        spans[#spans + 1] = { row, name = authors.name(hunk.a), group = group }
      end
      rows[row + 1] = node
      return
    end

    local folded = open.folded[node.path]
    if folded == nil then
      folded = node.file and places > CROWDED
    end
    lines[row + 1] = ('%s%s %s'):format(indent, folded and '▸' or '▾', node.name)
    spans[#spans + 1] = { row, #indent, #lines[row + 1], node.file and 'Normal' or 'Directory' }
    for state = 1, 2 do
      if node.counts[state] > 0 then
        local glyph, group = paint.sign(main_author(node.authors[state]), state)
        local label = (' %s%d'):format(glyph, node.counts[state])
        spans[#spans + 1] = { row, #lines[row + 1], #lines[row + 1] + #label, group }
        lines[row + 1] = lines[row + 1] .. label
      end
    end
    rows[row + 1] = node
    if not folded then
      for _, child in ipairs(node.children) do
        walk(child, depth + 1)
      end
    end
  end
  for _, child in ipairs(root.children) do
    walk(child, 0)
  end
  if #lines == 0 then
    lines[1] = open.project.ready and 'Nothing left to explore.' or 'Surveying...'
    spans[1] = { 0, 0, #lines[1], 'Comment' }
  end

  open.rows = rows
  vim.bo[open.buf].modifiable = true
  api.nvim_buf_set_lines(open.buf, 0, -1, false, lines)
  vim.bo[open.buf].modifiable = false
  api.nvim_buf_clear_namespace(open.buf, ns, 0, -1)
  for _, span in ipairs(spans) do
    if span.line then
      api.nvim_buf_set_extmark(open.buf, ns, span[1], 0, { line_hl_group = span.line })
    elseif span.name then
      api.nvim_buf_set_extmark(open.buf, ns, span[1], 0, {
        virt_text = { { ' ' .. span.name .. ' ', span.group } },
        virt_text_pos = 'right_align',
      })
    else
      api.nvim_buf_set_extmark(open.buf, ns, span[1], span[2], { end_col = span[3], hl_group = span[4] })
    end
  end

  local writing = open.project.writing or writers.active(open.project.root)
  api.nvim_win_set_config(open.win, {
    title = (' fog %s%d %s%d%s '):format(
      config.options.signs.undiscovered,
      root.counts[1],
      config.options.signs.discovered,
      root.counts[2],
      writing and ' writing' or ''
    ),
    footer = ' <CR> go  o fold  a ack seen  A ack all  q close ',
  })
end

---@return FogNode|nil
local function current()
  return open and open.rows[api.nvim_win_get_cursor(open.win)[1]]
end

function M.close()
  if open then
    local win, from = open.win, open.from
    open = nil
    if api.nvim_win_is_valid(win) then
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

local function jump()
  local node, root = current(), open and open.project.root
  if not node then
    return
  elseif node.hunk or node.file then
    local hunk = node.hunk or node.children[1].hunk
    M.close()
    M.go(root .. '/' .. node.path, hunk.first)
  else
    M.fold()
  end
end

function M.fold()
  local node = current()
  if not node then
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

---@param unseen boolean
local function acknowledge(unseen)
  local node = current()
  if not node then
    return
  end
  local done, left
  if node.hunk then
    done, left = open.project:acknowledge_lines(node.path, node.hunk, unseen)
  else
    done, left = open.project:acknowledge(node.path, unseen)
  end
  if done == 0 and left > 0 then
    vim.notify(('fog-of-war: %d lines here were never on screen, A acknowledges them anyway'):format(left))
  end
end

---@param project FogProject
function M.open(project)
  M.close()
  local buf, from, ui = api.nvim_create_buf(false, true), api.nvim_get_current_win(), config.options.minimap
  vim.bo[buf].bufhidden, vim.bo[buf].filetype, vim.bo[buf].modifiable = 'wipe', 'fog-of-war', false
  local width = math.min(ui.width, vim.o.columns - 4)
  local win = api.nvim_open_win(buf, true, {
    relative = 'editor',
    anchor = 'NE',
    row = 1,
    col = vim.o.columns - 1,
    width = width,
    height = math.max(1, vim.o.lines - vim.o.cmdheight - 5),
    style = 'minimal',
    border = ui.border,
    title = ' fog ',
    footer = '',
  })
  vim.wo[win].cursorline, vim.wo[win].wrap, vim.wo[win].foldenable = true, false, false
  open = { win = win, buf = buf, from = from, project = project, rows = {}, folded = {} }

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
    r = function()
      project:sync()
    end,
    q = M.close,
    ['<Esc>'] = M.close,
  }) do
    vim.keymap.set('n', lhs, rhs, { buffer = buf, nowait = true })
  end
  M.render()

  local here = vim.uv.fs_realpath(api.nvim_buf_get_name(api.nvim_win_get_buf(from)))
  for i, node in ipairs(open.rows) do
    if node.file and project.root .. '/' .. node.path == here then
      api.nvim_win_set_cursor(win, { i, 0 })
    end
  end
end

---@param project FogProject
function M.toggle(project)
  if open and api.nvim_win_is_valid(open.win) then
    M.close()
  else
    M.open(project)
  end
end

return M
