local align = require('fog-of-war.align')

local function states(marks, count)
  local out = {}
  for l = 1, count do
    out[l] = marks[l] and tostring(marks[l].s) or '.'
  end
  return table.concat(out)
end

local function text(...)
  return table.concat({ ... }, '\n') .. (select('#', ...) > 0 and '\n' or '')
end

describe('align', function()
  it('maps lines through insertions and deletions', function()
    assert.same({ nil, 1, 3, nil }, align.map(text('a', 'b', 'c'), text('x', 'a', 'c', 'd')))
    assert.same({}, align.map('', text('a')))
    assert.same({}, align.map(text('a'), ''))
    assert.same({ 2 }, align.map(text('a', 'b'), text('b')))
    assert.same({ 1, 2 }, align.map(text('a', 'b'), text('a', 'b')))
  end)

  it('gives lines nobody accounted for the foreign mark', function()
    local versions = { { text = text('a', 'b'), marks = {} } }
    assert.equal('.1.', states(align.resolve(versions, text('a', 'x', 'b'), { s = 1 }), 3))
    assert.equal('...', states(align.resolve(versions, text('a', 'x', 'b')), 3))
  end)

  it('keeps marks on lines that moved', function()
    local versions = { { text = text('a', 'b'), marks = { [2] = { s = 2, a = 'x' } } } }
    local marks = align.resolve(versions, text('new', 'a', 'b'), { s = 1 })
    assert.equal('1.2', states(marks, 3))
    assert.equal('x', marks[3].a)
  end)

  it('takes the most revealed state across versions', function()
    local lines = text('a', 'b', 'c', 'd')
    local versions = {
      { text = lines, marks = { [1] = { s = 0, k = 5 } } },
      { text = lines, marks = { [1] = { s = 1 }, [2] = { s = 2 } } },
    }
    local marks = align.resolve(versions, lines, { s = 1 })
    assert.equal('0...', states(marks, 4))
    assert.equal(5, marks[1].k)
  end)

  it('does not let a stray match in an old version reveal a line', function()
    local versions = {
      { text = text('p', 'end', 'q'), marks = {} },
      { text = text('a', 'b', 'c'), marks = {} },
    }
    assert.equal('...111', states(align.resolve(versions, text('a', 'b', 'c', 'x', 'end', 'y'), { s = 1 }), 6))
  end)

  it('trusts what was typed over what another instance concluded', function()
    local versions = { { text = text('a', 'typed'), marks = { [2] = { s = 1 } } } }
    local edit = { from = text('a'), mark = { s = 0, w = 7 } }
    assert.equal('.0', states(align.resolve(versions, text('a', 'typed'), { s = 1 }, edit), 2))
  end)

  it('round-trips marks through their encoding', function()
    local marks = { [2] = { s = 1 }, [3] = { s = 1 }, [4] = { s = 2, a = 'x', d = 9 }, [9] = { s = 0, t = 'tx' } }
    assert.same({ { 2, 2, 1 }, { 4, 1, 2, 'x', 0, 9 }, { 9, 1, 0, 0, 0, 0, 0, 0, 'tx' } }, align.encode(marks))
    assert.same(marks, align.decode(align.encode(marks)))
    assert.same({ { first = 2, last = 3, s = 1 }, { first = 4, last = 4, s = 2, a = 'x' } }, align.hunks(marks))
  end)
end)
