-- agent.lua / tests/test_webeye.lua
-- Unit tests for Webeye (scraper, client pool, api_grabber JSON sanitizer)
-- Run with: lua tests/test_webeye.lua  OR  luajit tests/test_webeye.lua
-- No external test framework required.

-- ── Path setup ────────────────────────────────────────────────────────────────
-- Ensure core/ is on the module path when run from project root
package.path = './?.lua;./?/init.lua;' .. package.path

-- ── Tiny test runner ──────────────────────────────────────────────────────────

local PASS = 0
local FAIL = 0
local ERRORS = {}

local function check(label, condition, detail)
  if condition then
    PASS = PASS + 1
    io.write('  [PASS] ' .. label .. '\n')
  else
    FAIL = FAIL + 1
    local msg = '  [FAIL] ' .. label
    if detail then msg = msg .. '\n         got: ' .. tostring(detail) end
    io.write(msg .. '\n')
    ERRORS[#ERRORS+1] = label
  end
end

local function suite(name, fn)
  io.write('\n=== ' .. name .. ' ===\n')
  local ok, err = pcall(fn)
  if not ok then
    FAIL = FAIL + 1
    io.write('  [ERROR] Suite crashed: ' .. tostring(err) .. '\n')
    ERRORS[#ERRORS+1] = name .. ' (crash)'
  end
end

-- ── Load modules ──────────────────────────────────────────────────────────────

local scraper     = require('core.webeye.scraper')
local ApiGrabber  = require('core.webeye.api_grabber')
local WebyeClient = require('core.webeye.client')
local json        = require('core.vendor.json')
local Memory      = require('core.agent.memory')
local ToolRegistry = require('core.agent.tools')
local Agent        = require('core.agent.loop')

-- Load fixture HTML
local function read_file(path)
  local f = io.open(path, 'r')
  if not f then return nil end
  local s = f:read('*a')
  f:close()
  return s
end

local FIXTURE_HTML = read_file('tests/fixtures/sample.html') or ''

-- ── Suite 1: scraper.strip_noise ──────────────────────────────────────────────

suite('scraper.strip_noise', function()
  local result = scraper.strip_noise(FIXTURE_HTML)

  check('removes <script> block content',
    not result:find('SHOULD_NOT_APPEAR'))

  check('removes <style> block content',
    not result:find('font%-family'))

  check('removes <noscript> content',
    not result:find('noscript block should be stripped'))

  check('keeps non-noise content',
    result:find('Hello, World') ~= nil)

  check('handles nil input gracefully',
    scraper.strip_noise(nil) == '')

  check('handles empty string',
    scraper.strip_noise('') == '')
end)

-- ── Suite 2: scraper.strip_tags ───────────────────────────────────────────────

suite('scraper.strip_tags', function()
  local plain = scraper.strip_tags('<p>Hello <strong>world</strong></p>')
  check('removes all tags', not plain:find('<'))
  check('keeps text content', plain:find('Hello') ~= nil)
  check('keeps nested text', plain:find('world') ~= nil)

  local entities = scraper.strip_tags('&amp; &lt; &gt; &quot;')
  check('decodes &amp;',  entities:find('&')  ~= nil)
  check('decodes &lt;',   entities:find('<')  ~= nil)
  check('decodes &gt;',   entities:find('>')  ~= nil)
  check('decodes &quot;', entities:find('"') ~= nil)
end)

-- ── Suite 3: scraper.extract_text ─────────────────────────────────────────────

suite('scraper.extract_text', function()
  local text = scraper.extract_text(FIXTURE_HTML)

  check('script content absent',  not text:find('SHOULD_NOT_APPEAR'))
  check('style content absent',   not text:find('font%-family'))
  check('no HTML tags remain',    not text:find('<[a-zA-Z]'))
  check('main text present',      text:find('Hello, World') ~= nil)
  check('paragraph text present', text:find('test paragraph') ~= nil)
  check('entity decoded',         text:find('&') ~= nil)  -- &amp; -> &
  check('no double-spaces',       not text:find('  '))
end)

-- ── Suite 4: scraper.extract_links ────────────────────────────────────────────

suite('scraper.extract_links', function()
  local links = scraper.extract_links(FIXTURE_HTML, 'https://example.com')

  check('returns a table', type(links) == 'table')
  check('finds at least 3 links', #links >= 3)

  -- Check specific links exist
  local found_page1, found_item3, found_footer = false, false, false
  for _, l in ipairs(links) do
    if l.href:find('page1')         then found_page1  = true end
    if l.href:find('item3')         then found_item3  = true end
    if l.href:find('footer%-link')  then found_footer = true end
  end
  check('finds page1 link',    found_page1)
  check('finds item3 link',    found_item3)
  check('finds footer link',   found_footer)

  -- Anchor-only links (#...) should be excluded
  local has_anchor = false
  for _, l in ipairs(links) do
    if l.href:sub(1,1) == '#' then has_anchor = true end
  end
  check('anchor-only links excluded', not has_anchor)

  -- Relative links should be resolved
  local has_relative_raw = false
  for _, l in ipairs(links) do
    if l.href:sub(1,1) == '/' then has_relative_raw = true end
  end
  check('relative links resolved to absolute', not has_relative_raw)

  check('handles nil gracefully', type(scraper.extract_links(nil)) == 'table')
end)

-- ── Suite 5: scraper.extract_meta ────────────────────────────────────────────

suite('scraper.extract_meta', function()
  local meta = scraper.extract_meta(FIXTURE_HTML)

  check('returns a table', type(meta) == 'table')
  check('og:title extracted',       meta['og:title'] == 'OG Test Title')
  check('og:description extracted', meta['og:description'] ~= nil)
  check('og:image extracted',       meta['og:image'] == 'https://example.com/img.png')
  check('description name extracted', meta['description'] ~= nil)
  check('handles nil gracefully',   type(scraper.extract_meta(nil)) == 'table')
end)

-- ── Suite 6: scraper.extract_tables ──────────────────────────────────────────

suite('scraper.extract_tables', function()
  local tables = scraper.extract_tables(FIXTURE_HTML)

  check('returns a table', type(tables) == 'table')
  check('finds one table', #tables == 1)

  if #tables >= 1 then
    local tbl = tables[1]
    check('table has 4 rows (header + 3 data)', #tbl == 4)
    check('first row has 3 cells',              #tbl[1] == 3)
    check('header cell is Name',                tbl[1][1]:find('Name') ~= nil)
    check('data cell Alpha present',            tbl[2][1]:find('Alpha') ~= nil)
  end
end)

-- ── Suite 7: scraper.extract_json_ld ─────────────────────────────────────────

suite('scraper.extract_json_ld', function()
  local blocks = scraper.extract_json_ld(FIXTURE_HTML)
  check('finds one JSON-LD block', #blocks == 1)
  if #blocks >= 1 then
    check('block contains schema.org', blocks[1]:find('schema.org') ~= nil)
    check('block is valid JSON', json.decode_safe(blocks[1]) ~= nil)
  end
end)

-- ── Suite 8: scraper.truncate ──────────────────────────────────────────────────

suite('scraper.truncate', function()
  local short = 'hello world'
  check('short string unchanged', scraper.truncate(short, 100) == short)

  local long_text = string.rep('word ', 1000)
  local cut = scraper.truncate(long_text, 50)
  check('truncates to under limit+marker', #cut <= 70)
  check('adds truncated marker', cut:find('%[truncated%]') ~= nil)
end)

-- ── Suite 9: json vendor library ────────────────────────────────────────────

suite('json vendor', function()
  -- encode
  local tbl = {name = 'Vardhan', score = 42, active = true, tags = {'lua', 'agent'}}
  local encoded = json.encode(tbl)
  check('encodes to string', type(encoded) == 'string')
  check('encoded contains key', encoded:find('"name"') ~= nil)

  -- decode
  local decoded = json.decode(encoded)
  check('decodes back to table', type(decoded) == 'table')
  check('round-trips name',     decoded and decoded.name == 'Vardhan')
  check('round-trips number',   decoded and decoded.score == 42)
  check('round-trips boolean',  decoded and decoded.active == true)
  check('round-trips array',    decoded and type(decoded.tags) == 'table')

  -- decode_safe: trailing commas
  local messy = '{"key": "value", "num": 42, }'
  local safe = json.decode_safe(messy)
  check('decode_safe handles trailing comma', type(safe) == 'table')
  check('decode_safe preserves value', safe and safe.key == 'value')

  -- decode_safe: JSON fences
  local fenced = '```json\n{"foo": "bar"}\n```'
  local unfenced = json.decode_safe(fenced)
  check('strips json code fences', type(unfenced) == 'table')
  check('fence-stripped value correct', unfenced and unfenced.foo == 'bar')

  -- encode nil
  check('nil encodes to null', json.encode(nil) == 'null')
end)

-- ── Suite 10: ApiGrabber.sanitize_json ───────────────────────────────────────

suite('ApiGrabber.sanitize_json', function()
  local t1 = ApiGrabber.sanitize_json('{"a": 1, "b": 2, }')
  check('trailing comma in object', type(t1) == 'table' and t1 and t1.a == 1)

  local t2 = ApiGrabber.sanitize_json('[1, 2, 3, ]')
  check('trailing comma in array', type(t2) == 'table' and t2 and t2[1] == 1)

  local t3 = ApiGrabber.sanitize_json('{"key": "val"}')
  check('valid JSON passthrough', type(t3) == 'table')

  local t4, err4 = ApiGrabber.sanitize_json('not json at all !!!')
  check('returns nil for unrecoverable', t4 == nil)
  check('returns error string',          type(err4) == 'string')
end)

-- ── Suite 11: WebyeClient coroutine pool ──────────────────────────────────────

suite('WebyeClient.pool_dispatch', function()
  local client = WebyeClient.new()

  -- Replace _send with a mock to avoid real network calls
  local call_count = 0
  client._send = function(self_c, method, url, headers, body)
    call_count = call_count + 1
    -- simulate different statuses
    local status = (url:find('fail')) and 500 or 200
    return {status = status, headers = {}, body = '{"ok":true}'}
  end
  -- disable retry sleep in tests by removing the retry wait
  client.max_retries = 1

  local requests = {
    {url = 'http://example.com/a', method = 'GET'},
    {url = 'http://example.com/b', method = 'GET'},
    {url = 'http://example.com/c', method = 'GET'},
  }

  local results = client:pool_dispatch(requests, 2)

  check('returns array of same length', #results == 3)
  check('each result has ok field',     type(results[1]) == 'table' and results[1].ok ~= nil)
  check('at least one success',         results[1].ok == true or results[2].ok == true)
end)

-- ── Suite 12: Memory ─────────────────────────────────────────────────────────

suite('Memory', function()
  local mem = Memory.new(200)

  mem:set_system('You are a helpful assistant.')
  mem:append('user', 'Hello!')
  mem:append('assistant', 'Hi there!')

  local ctx = mem:get_context()
  check('context has 3 entries',          #ctx == 3)
  check('first entry is system',          ctx[1].role == 'system')
  check('token count is positive',        mem:token_count() > 0)

  -- Test eviction
  local mem2 = Memory.new(20)  -- very small budget
  mem2:append('user', string.rep('word ', 20))
  mem2:append('user', string.rep('word ', 20))
  mem2:append('user', 'short')
  -- Should not crash and history should be trimmed
  check('small budget does not crash', #mem2:get_history() >= 1)

  -- clear
  mem:clear_history()
  check('clear removes history', #mem:get_history() == 0)
  check('system preserved after clear', mem:get_context()[1].role == 'system')

  -- append_tool
  local mem3 = Memory.new()
  mem3:append_tool('calculator', '42')
  local hist = mem3:get_history()
  check('tool entry appended', #hist == 1)
  check('tool entry role is tool', hist[1].role == 'tool')
  check('tool entry mentions tool name', hist[1].content:find('calculator') ~= nil)
end)

-- ── Suite 13: ToolRegistry ────────────────────────────────────────────────────

suite('ToolRegistry', function()
  local reg = ToolRegistry.new()

  reg:register('greet', 'Greet someone by name', {
    {name='name', type='string', required=true, description='The name to greet'}
  }, function(args)
    return 'Hello, ' .. (args.name or 'stranger') .. '!'
  end)

  check('has registered tool', reg:has('greet'))
  check('does not have unknown tool', not reg:has('fly'))

  local ok, result = reg:dispatch('greet', {name = 'Vardhan'})
  check('dispatch succeeds',       ok == true)
  check('dispatch returns result', result == 'Hello, Vardhan!')

  local ok2, err2 = reg:dispatch('nonexistent', {})
  check('dispatch unknown returns false', ok2 == false)
  check('dispatch unknown returns error string', type(err2) == 'string')

  -- Error-handling: tool that throws
  reg:register('broken', 'A broken tool', {}, function(_)
    error('intentional crash')
  end)
  local ok3, err3 = reg:dispatch('broken', {})
  check('pcall catches tool crash',   ok3 == false)
  check('error string returned',      type(err3) == 'string')

  local desc = reg:describe_all()
  check('describe_all returns string',      type(desc) == 'string')
  check('describe_all mentions tool name',  desc:find('greet') ~= nil)
  check('describe_all has arg info',        desc:find('name') ~= nil)
  check('describe_all has tool_call hint',  desc:find('tool_call') ~= nil)

  -- unregister
  reg:unregister('greet')
  check('unregister removes tool', not reg:has('greet'))

  -- built-in calculator
  local reg2 = ToolRegistry.new()
  ToolRegistry.register_builtins(reg2)
  check('calculate builtin registered', reg2:has('calculate'))
  local ok4, res4 = reg2:dispatch('calculate', {expression = '6 * 7'})
  check('calculate 6*7 = 42', ok4 and res4 == '42')

  local ok5, res5 = reg2:dispatch('calculate', {expression = '2 + 2'})
  check('calculate 2+2 = 4', ok5 and res5 == '4')
end)

-- ── Suite 14: Agent.parse_tool_call ──────────────────────────────────────────

suite('Agent.parse_tool_call', function()
  local agent = Agent.new({provider='openai', api_key='test'})

  -- XML format
  local xml_input = 'Let me look that up.\n<tool_call><name>calculate</name><args>{"expression": "2 + 2"}</args></tool_call>'
  local tc1 = agent:parse_tool_call(xml_input)
  check('XML: parses name',          tc1 and tc1.name == 'calculate')
  check('XML: parses args table',    tc1 and type(tc1.args) == 'table')
  check('XML: parses expression',    tc1 and tc1.args.expression == '2 + 2')

  -- JSON fence format
  local json_input = 'I will use a tool.\n```json\n{"tool": "greet", "args": {"name": "World"}}\n```'
  local tc2 = agent:parse_tool_call(json_input)
  check('JSON fence: parses name',       tc2 and tc2.name == 'greet')
  check('JSON fence: parses args',       tc2 and tc2.args and tc2.args.name == 'World')

  -- No tool call
  local plain = 'The answer is 42. No tools needed here.'
  local tc3 = agent:parse_tool_call(plain)
  check('no tool call returns nil', tc3 == nil)

  -- Nil input
  local tc4 = agent:parse_tool_call(nil)
  check('nil input returns nil', tc4 == nil)
end)

-- ── Suite 15: Agent full loop with mock LLM ───────────────────────────────────

suite('Agent run loop (mock LLM)', function()
  local mem   = Memory.new()
  local tools = ToolRegistry.new()
  ToolRegistry.register_builtins(tools)

  local agent = Agent.new(
    {provider='openai', api_key='test', model='gpt-test'},
    tools, mem
  )

  -- Mock the LLM: first call returns a tool call, second returns final answer
  local call_n = 0
  agent.call_llm = function(self_a, messages)
    call_n = call_n + 1
    if call_n == 1 then
      return '<tool_call><name>calculate</name><args>{"expression": "12 * 12"}</args></tool_call>', nil
    else
      return 'The answer is 144.', nil
    end
  end

  local answer, trace = agent:run('What is 12 times 12?')

  check('run returns a string answer',   type(answer) == 'string')
  check('final answer contains 144',     answer:find('144') ~= nil)
  check('trace is a table',              type(trace) == 'table')
  check('trace has 2+ entries',          #trace >= 2)
  check('trace[1] is llm type',          trace[1].type == 'llm')

  -- Confirm tool was dispatched
  local found_tool_trace = false
  for _, t in ipairs(trace) do
    if t.type == 'tool' and t.name == 'calculate' then
      found_tool_trace = true
    end
  end
  check('tool trace entry present',   found_tool_trace)

  -- Test max iterations guard
  local agent2 = Agent.new({provider='openai', api_key='test'}, ToolRegistry.new(), Memory.new())
  agent2.max_iterations = 3
  agent2.call_llm = function(_, _)
    -- always returns a tool call (infinite loop scenario)
    return '<tool_call><name>nonexistent</name><args>{}</args></tool_call>', nil
  end
  local answer2, trace2 = agent2:run('spin forever')
  check('max iterations stops loop', #trace2 <= 6)
  check('returns fallback message',  type(answer2) == 'string')
end)

-- ── Suite 16: Tool hardening and edge cases ────────────────────────────────────

suite('Tool hardening', function()
  local reg = ToolRegistry.new()
  ToolRegistry.register_builtins(reg)

  -- test calculate with edge cases
  local ok1, res1 = reg:dispatch('calculate', {expression = ''})
  check('calculate empty expr returns error', not ok1 or res1:find('error') ~= nil)

  local ok2, res2 = reg:dispatch('calculate', {expression = 'math.huge + 1'})
  check('calculate handles infinity', not ok2 or res2:find('error') ~= nil)

  local ok3, res3 = reg:dispatch('calculate', {expression = string.rep('1+', 600)})
  check('calculate expression length limit', not ok3 or res3:find('error') ~= nil)

  -- test json_parse with edge cases
  local ok4, res4 = reg:dispatch('json_parse', {text = ''})
  check('json_parse empty input returns error', not ok4 or res4:find('error') ~= nil)

  local ok5, res5 = reg:dispatch('json_parse', {text = 'not json'})
  check('json_parse invalid json returns error', not ok5 or res5:find('error') ~= nil)

  local ok6, res6 = reg:dispatch('json_parse', {text = '{"valid": "json"}'})
  check('json_parse valid json succeeds', ok6 and res6:find('valid') ~= nil)

  -- test search_files with validation
  local ok7, res7 = reg:dispatch('search_files', {query = ''})
  check('search_files empty query returns error', not ok7 or res7:find('error') ~= nil)

  local ok8, res8 = reg:dispatch('search_files', {query = '*.lua', path = '.'})
  check('search_files valid query succeeds', ok8 and res8:sub(1, 1) == '[')  -- Returns JSON array

  -- test read_file with safety
  local ok9, res9 = reg:dispatch('read_file', {path = ''})
  check('read_file empty path returns error', not ok9 or res9:find('error') ~= nil)

  local ok10, res10 = reg:dispatch('read_file', {path = '../../../etc/passwd'})
  check('read_file traversal blocked', not ok10 or res10:find('unsafe') ~= nil)
end)

io.write('\n' .. string.rep('─', 50) .. '\n')
io.write(string.format('Results: %d passed, %d failed\n', PASS, FAIL))
if #ERRORS > 0 then
  io.write('Failed tests:\n')
  for _, e in ipairs(ERRORS) do
    io.write('  - ' .. e .. '\n')
  end
end
io.write(string.rep('─', 50) .. '\n')

if FAIL > 0 then os.exit(1) end