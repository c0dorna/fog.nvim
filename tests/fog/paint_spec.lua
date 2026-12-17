local authors = require('fog-of-war.authors')
local config = require('fog-of-war.config')
local git = require('fog-of-war.git')
local paint = require('fog-of-war.paint')

describe('paint', function()
  before_each(function()
    config.setup({ data = vim.fn.tempname(), background = '#202020' })
    vim.fn.mkdir(config.options.data, 'p')
    paint.reset()
  end)

  it('shifts the background slightly, toward the contributor', function()
    local line = vim.api.nvim_get_hl(0, { name = paint.groups('local').line }).bg
    assert.is_true(line ~= 0x202020)
    for shift = 0, 16, 8 do
      assert.is_true(math.abs(bit.band(bit.rshift(line, shift), 255) - 0x20) < 50)
    end
  end)

  it('fades older batches, and keeps contributors and the selection apart', function()
    local function sum(group)
      local bg = vim.api.nvim_get_hl(0, { name = group }).bg
      return bit.rshift(bg, 16) + bit.band(bit.rshift(bg, 8), 255) + bit.band(bg, 255)
    end
    local last = math.huge
    for age = 0, 1, 0.25 do
      local line = sum(paint.groups('local', age).line)
      assert.is_true(line < last, 'age ' .. age)
      last = line
    end
    assert.is_true(last > 0x20 * 3)
    assert.are_not.equal(paint.groups('jane@example.com', 0.5).sign, paint.groups('local', 0.5).sign)
    assert.are_not.equal(paint.selected().line, paint.groups('local').line)
  end)

  it('reads a terminal background reply', function()
    assert.equal('#1a1b26', paint.parse_osc11('\027]11;rgb:1a1a/1b1b/2626'))
    assert.equal('#ff0080', paint.parse_osc11('\027]11;rgb:ff/00/80\027\\'))
    assert.is_nil(paint.parse_osc11('\027[?62c'))
  end)

  it('hands out distinct colours that survive a restart', function()
    local seen = {}
    for i = 1, 30 do
      local hex = authors.color(authors.key(('dev%d@example.com'):format(i), 'Dev'))
      assert.is_nil(seen[hex])
      seen[hex] = true
    end
    assert.equal('local', authors.key('Me@example.com', 'Me', { ['me@example.com'] = true }))
  end)

  it('lets a contributor be pinned to a colour', function()
    config.options.contributors.colors['Jane@example.com'] = '#123456'
    assert.equal('#123456', authors.color('jane@example.com'))
  end)

  it('parses blame, uncommitted lines included', function()
    local sha, none = ('a'):rep(40), ('0'):rep(40)
    local raw = table.concat({
      sha .. ' 1 1 2',
      'author Jane',
      'author-mail <jane@x>',
      '\tfirst',
      sha .. ' 2 2',
      '\tauthor-mail <fake@x>',
      none .. ' 3 3 1',
      'author Not Committed Yet',
      'author-mail <not.committed.yet>',
      '\tthird',
    }, '\n')
    local lines = git.parse_blame(raw)
    assert.equal('jane@x', lines[1].email)
    assert.equal('jane@x', lines[2].email)
    assert.is_false(lines[3])
  end)
end)
