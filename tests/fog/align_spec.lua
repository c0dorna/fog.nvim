local align = require('fog-of-war.align')

local function states(marks, count)
  local out = {}
  for l = 1, count do
    out[l] = marks[l] and tostring(marks[l].s) or '.'
  end
  return table.concat(out)
end

describe('align', function()
  it('maps lines through insertions and deletions', function()
    assert.same({ nil, 1, 3, nil }, align.map({ 'a', 'b', 'c' }, { 'x', 'a', 'c', 'd' }))
    assert.same({}, align.map({}, { 'a' }))
    assert.same({}, align.map({ 'a' }, {}))
    assert.same({ 2 }, align.map({ 'a', 'b' }, { 'b' }))
  end)

  it('fogs only foreign lines', function()
    local versions = { { lines = { 'a', 'b' }, marks = {} } }
    assert.equal('.1.', states(align.resolve(versions, { 'a', 'x', 'b' }, { external = true }), 3))
    assert.equal('...', states(align.resolve(versions, { 'a', 'x', 'b' }, { external = false }), 3))
  end)

  it('keeps marks on lines that moved', function()
    local versions = { { lines = { 'a', 'b' }, marks = { [2] = { s = 2, a = 'x' } } } }
    local marks = align.resolve(versions, { 'new', 'a', 'b' }, { external = true })
    assert.equal('1.2', states(marks, 3))
    assert.equal('x', marks[3].a)
  end)

  it('takes the most revealed state across versions', function()
    local lines = { 'a', 'b', 'c', 'd' }
    local versions = {
      { lines = lines, marks = {} },
      { lines = lines, marks = { [1] = { s = 1 }, [2] = { s = 2 } } },
    }
    assert.equal('....', states(align.resolve(versions, lines, { external = true }), 4))
  end)

  it('does not let a stray match in an old version reveal a line', function()
    local versions = {
      { lines = { 'p', 'end', 'q' }, marks = {} },
      { lines = { 'a', 'b', 'c' }, marks = {} },
    }
    assert.equal('...111', states(align.resolve(versions, { 'a', 'b', 'c', 'x', 'end', 'y' }, { external = true }), 6))
  end)

  it('trusts what was typed over what another instance concluded', function()
    local versions = { { lines = { 'a', 'typed' }, marks = { [2] = { s = 1 } } } }
    assert.equal('..', states(align.resolve(versions, { 'a', 'typed' }, { external = false, prev = { 'a' } }), 2))
  end)

  it('round-trips marks through their encoding', function()
    local marks = { [2] = { s = 1 }, [3] = { s = 1 }, [4] = { s = 2, a = 'x' }, [9] = { s = 1, a = 'x' } }
    assert.same({ { 2, 2, 1, 0 }, { 4, 1, 2, 'x' }, { 9, 1, 1, 'x' } }, align.encode(marks))
    assert.same(marks, align.decode(align.encode(marks)))
  end)
end)
