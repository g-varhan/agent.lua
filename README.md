# Agent.lua

**Lightweight LLM agent framework for Lua 5.1 / LuaJIT / Pluto**

Run autonomous AI agents in environments where Python is too heavy — edge devices,
IoT hardware, game engines, API gateways, and resource-constrained servers.

## Status

✅ **106/106 unit tests passing** (as of June 12, 2026)
✅ **Ollama LLM integration verified** with qwen2.5:1.5b model

Core functionality is complete and tested:
- HTTP client with retries, cookies, UA rotation
- HTML scraper (links, tables, meta, JSON-LD)
- REST API driver with pagination and JSON sanitization
- Agent loop with LLM integration (OpenAI, Anthropic, Ollama)
- Memory management with sliding context window
- Tool registry and dispatch
- **NEW**: Full Ollama integration tested end-to-end with tool execution

---

## Compatibility

| Runtime      | Core (`core/`) | Pluto layer (`extensions/`) |
|--------------|:--------------:|:---------------------------:|
| LuaJIT 2.1   | ✅             | ✅                          |
| Lua 5.1      | ✅             | ❌                          |
| Lua 5.4      | ✅             | ❌                          |
| Pluto 0.9.0+ | ✅             | ✅                          |

**Dependencies**:
- Core: Lua 5.1+ (LuaSocket optional for HTTP, LuaSec optional for HTTPS)
- No Python, no Node.js, no external services required for framework itself

---

## Installation

### Manual (recommended for LuaJIT/embedded)

```bash
git clone https://github.com/your-org/agent.lua
cd agent.lua
# point your package.path at the project root
lua your_script.lua
```

### LuaRocks (when published)

```bash
luarocks install agent-lua
```

### Minimal dependencies

```bash
# LuaJIT environments
luarocks install luasocket

# For HTTPS support
luarocks install luasec

# For Pluto environments - no extra deps, Pluto includes http/json natively
```

---

## Quick start — plain Lua / LuaJIT

```lua
-- Set path to project root
package.path = '/path/to/agent.lua/?.lua;/path/to/agent.lua/?/init.lua;' .. package.path

local agent_lua = require('core')

-- Create an agent with OpenAI
local agent = agent_lua.new({
  provider    = 'openai',
  api_key     = os.getenv('OPENAI_API_KEY'),
  model       = 'gpt-4o-mini',
  temperature = 0.2,
  verbose     = true,
})

local answer, trace = agent:run('What is 123 multiplied by 456?')
print(answer)
```

## Quick start — Anthropic Claude

```lua
local agent_lua = require('core')

local agent = agent_lua.new({
  provider = 'anthropic',
  api_key  = os.getenv('ANTHROPIC_API_KEY'),
  model    = 'claude-haiku-4-5-20251001',
  verbose  = true,
})

local answer = agent:run('Summarize what an AI agent is in two sentences.')
print(answer)
```

## Quick start — local Ollama

```lua
local agent_lua = require('core')

local agent = agent_lua.new({
  provider = 'ollama',
  model    = 'llama3',       -- any model you have pulled
  base_url = 'http://localhost:11434/v1/chat/completions',
})

local answer = agent:run('Write a haiku about Lua programming.')
print(answer)
```

## Quick start — Pluto syntax

```pluto
-- Requires Pluto runtime
local suite = require("extensions.pluto_sugar")

local agent = suite.new({
    provider = "anthropic",
    api_key  = os.getenv("ANTHROPIC_API_KEY"),
    model    = "claude-haiku-4-5-20251001",
}, {verbose = true})

local answer, trace = agent:run("What time is it in UTC?")
print($"Answer: {answer}")
print($"Steps taken: {#trace}")
```

---

## Web scraping

```lua
local webeye = require('core.webeye.init')

-- Fetch and clean a web page
local client = webeye.new_client({timeout = 10})
local ok, res = client:get('https://example.com')
if ok then
  local text  = webeye.extract_text(res.body)
  local links = webeye.extract_links(res.body, 'https://example.com')
  local meta  = webeye.extract_meta(res.body)
  print(meta['og:title'])
  print(webeye.truncate(text, 2000))
end

-- Concurrent pool — fetch 5 URLs simultaneously
local results = client:pool_dispatch({
  {url = 'https://example.com/a'},
  {url = 'https://example.com/b'},
  {url = 'https://example.com/c'},
  {url = 'https://example.com/d'},
  {url = 'https://example.com/e'},
}, 5)

for i, r in ipairs(results) do
  print(i, r.ok, r.ok and #r.result.body or r.result)
end
```

---

## REST API ingestion

```lua
local ApiGrabber = require('core.webeye.api_grabber')

local api = ApiGrabber.new('https://api.github.com', {
  type  = 'bearer',
  token = os.getenv('GITHUB_TOKEN'),
})

-- Single fetch
local data, err = api:fetch('repos/lua/lua')
if data then print(data.stargazers_count .. ' stars') end

-- Paginate through all results
for page, err in api:paginate('search/repositories', {q='lua+agent'}, {strategy='page', results_key='items'}) do
  if err then print('error: ' .. err) break end
  for _, repo in ipairs(page) do
    print(repo.full_name)
  end
end
```

---

## Custom tools

```lua
local ToolRegistry = require('core.agent.tools')
local Memory       = require('core.agent.memory')
local Agent        = require('core.agent.loop')

local tools = ToolRegistry.new()
ToolRegistry.register_builtins(tools)  -- calculator, get_time

-- Register a custom tool
tools:register(
  'send_alert',
  'Send an alert message to the operations team.',
  {
    {name='message',  type='string',  required=true,  description='The alert text'},
    {name='severity', type='string',  required=false, description='low | medium | high'},
  },
  function(args)
    local sev = args.severity or 'medium'
    -- your real implementation here (email, Slack, PagerDuty, etc.)
    io.write('[ALERT ' .. sev:upper() .. '] ' .. args.message .. '\n')
    return 'Alert sent: ' .. args.message
  end
)

local agent = Agent.new(
  {provider = 'anthropic', api_key = os.getenv('ANTHROPIC_API_KEY')},
  tools,
  Memory.new(4000)
)

local answer = agent:run('Monitor CPU usage and alert if it exceeds 90%')
print(answer)
```

---

## Architecture

```
agent.lua/
├── core/                         ← 100% Lua 5.1 / LuaJIT compatible
│   ├── init.lua                  ← Main entry: require('core')
│   ├── vendor/
│   │   └── json.lua              ← Bundled pure-Lua JSON (no external deps)
│   ├── webeye/
│   │   ├── init.lua              ← Webeye module exports
│   │   ├── client.lua            ← HTTP engine, retries, cookie jar, UA rotation
│   │   ├── scraper.lua           ← HTML parsing and text extraction
│   │   └── api_grabber.lua       ← REST client with pagination + JSON sanitizer
│   └── agent/
│       ├── init.lua              ← Agent module exports
│       ├── loop.lua              ← ReAct loop, multi-provider LLM support
│       ├── memory.lua            ← Conversation memory with token budget
│       └── tools.lua             ← Tool registry: register, dispatch, describe
├── extensions/
│   └── pluto_sugar.pluto         ← Optional Pluto class wrappers (Pluto only)
├── tests/
│   ├── test_webeye.lua           ← Unit tests (no framework needed)
│   └── fixtures/sample.html      ← HTML test fixture
└── README.md
```

**Why two layers?**

The core is LuaJIT-compatible because enterprises run Lua inside OpenResty/Nginx,
Kong API Gateway, and game engines — all hardcoded to LuaJIT. The Pluto layer
is an optional ergonomics wrapper for developers who prefer modern syntax.
Same logic, two entry points, maximum deployment reach.

---

## Module reference

### `core` (main module)

| Function | Description |
|----------|-------------|
| `agent_lua.new(llm_config, opts)` | Create a fully-configured Agent with built-in tools |
| `agent_lua.new_client(opts)` | Create a standalone WebyeClient |
| `agent_lua.new_api(url, auth, opts)` | Create a standalone ApiGrabber |

### `Agent`

| Method | Description |
|--------|-------------|
| `Agent.new(llm_config, tools, memory)` | Constructor |
| `agent:run(task)` | Execute ReAct loop, returns `answer, trace` |
| `agent:query(prompt)` | One-shot LLM call, no tool loop |
| `agent:call_llm(messages)` | Low-level LLM call |
| `agent:parse_tool_call(text)` | Extract tool call from LLM response text |

**llm_config fields**: `provider` (openai/anthropic/ollama), `api_key`, `model`,
`base_url`, `temperature`, `max_tokens`, `max_iterations`, `verbose`, `timeout`

### `WebyeClient`

| Method | Description |
|--------|-------------|
| `WebyeClient.new(opts)` | Constructor |
| `client:get(url, headers)` | HTTP GET → `ok, response` |
| `client:post(url, body, headers)` | HTTP POST → `ok, response` |
| `client:put(url, body, headers)` | HTTP PUT → `ok, response` |
| `client:delete(url, headers)` | HTTP DELETE → `ok, response` |
| `client:pool_dispatch(requests, n)` | Concurrent coroutine pool → `results[]` |

### `Scraper`

| Function | Description |
|----------|-------------|
| `strip_noise(html)` | Remove script, style, noscript blocks |
| `strip_tags(html)` | Remove all HTML tags |
| `extract_text(html)` | Full pipeline → clean LLM-ready text |
| `extract_links(html, base_url)` | → `[{text, href}]` |
| `extract_meta(html)` | → `{name/property → content}` |
| `extract_tables(html)` | → `[[[cell]]]` |
| `extract_images(html)` | → `[{src, alt}]` |
| `extract_json_ld(html)` | → `[raw_json_string]` |
| `extract_title(html)` | → page title string |
| `truncate(text, max_chars)` | Word-boundary truncation |

### `ApiGrabber`

| Method | Description |
|--------|-------------|
| `ApiGrabber.new(base_url, auth, opts)` | Constructor |
| `api:fetch(endpoint, params)` | GET → `data, err` |
| `api:post(endpoint, payload, params)` | POST → `data, err` |
| `api:put(endpoint, payload, params)` | PUT → `data, err` |
| `api:delete(endpoint, params)` | DELETE → `data, err` |
| `api:paginate(endpoint, params, opts)` | Coroutine iterator over pages |
| `ApiGrabber.sanitize_json(raw)` | Coerce malformed JSON → `table, err` |

### `Memory`

| Method | Description |
|--------|-------------|
| `Memory.new(max_tokens)` | Constructor |
| `mem:set_system(content)` | Set pinned system prompt |
| `mem:append(role, content)` | Add message (auto-trims) |
| `mem:append_tool(name, result)` | Add tool result |
| `mem:get_context()` | Full context array (system first) |
| `mem:token_count()` | Estimated token usage |
| `mem:clear_history()` | Evict all messages (keep system) |
| `mem:compress(summary)` | Replace history with summary |

### `ToolRegistry`

| Method | Description |
|--------|-------------|
| `ToolRegistry.new()` | Constructor |
| `reg:register(name, desc, schema, fn)` | Register a tool |
| `reg:unregister(name)` | Remove a tool |
| `reg:dispatch(name, args)` | Call tool safely → `ok, result` |
| `reg:describe_all()` | Prompt-ready description string |
| `reg:describe_openai()` | OpenAI function-calling schema array |
| `ToolRegistry.register_builtins(reg, webeye)` | Add calculate, get_time, web_fetch |

---

## Running tests

### Unit tests (no network)

```bash
# From project root
lua tests/test_webeye.lua

# Or with LuaJIT
luajit tests/test_webeye.lua
```

All 106 tests pass with HTTP mocked via the replaceable `client._send` method.

### Integration test with Ollama

Requires Ollama running locally (http://localhost:11434):

```bash
# Requires Ollama to be running with a model like qwen2.5:1.5b
lua test_ollama_agent.lua
```

This test validates:
- ✅ Ollama response parsing (native message format)
- ✅ Tool call detection with self-closing XML tags
- ✅ Tool execution and agent loop iteration
- ✅ Memory management with real LLM interaction

Test scenarios:
1. Simple greeting (no tools)
2. Math problem (uses `calculate` tool)
3. Time query (uses `get_time` tool)

---

## License

MIT — use freely, including in commercial projects.
