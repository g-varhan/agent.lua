-- agent.lua / core/agent/tools.lua
-- Tool registry: register callable tools, generate LLM-ready descriptions,
-- dispatch tool calls safely via pcall
-- Compatibility: Lua 5.1+, LuaJIT 2.1+, Lua 5.4, Pluto

local ToolRegistry = {}
ToolRegistry.__index = ToolRegistry

-- ── Constructor ───────────────────────────────────────────────────────────────

function ToolRegistry.new()
  local self   = setmetatable({}, ToolRegistry)
  self._tools  = {}   -- name -> {description, arg_schema, fn}
  self._order  = {}   -- insertion-ordered name list
  return self
end

-- ── Registration ──────────────────────────────────────────────────────────────

---Register a tool.
---@param name string unique tool identifier (snake_case recommended)
---@param description string human-readable purpose for the LLM prompt
---@param arg_schema table array of {name, type, required, description} or plain table
---@param fn function the callable (receives args table, returns result_string)
function ToolRegistry:register(name, description, arg_schema, fn)
  if type(name)        ~= 'string'   then error('tool name must be a string')       end
  if type(description) ~= 'string'   then error('tool description must be a string') end
  if type(fn)          ~= 'function' then error('tool fn must be a function')        end
  if self._tools[name] then
    -- replace silently
    for i, n in ipairs(self._order) do
      if n == name then table.remove(self._order, i) break end
    end
  end
  self._tools[name] = {
    description = description,
    arg_schema  = arg_schema or {},
    fn          = fn,
  }
  self._order[#self._order+1] = name
end

---Remove a registered tool.
---@param name string
function ToolRegistry:unregister(name)
  self._tools[name] = nil
  for i, n in ipairs(self._order) do
    if n == name then table.remove(self._order, i) break end
  end
end

---Check if a tool is registered.
function ToolRegistry:has(name)
  return self._tools[name] ~= nil
end

-- ── Dispatch ──────────────────────────────────────────────────────────────────

---Dispatch a tool call safely.
---@param name string
---@param args table arguments to pass to the function
---@return boolean ok, string result_or_error
function ToolRegistry:dispatch(name, args)
  local tool = self._tools[name]
  if not tool then
    return false, 'unknown tool: ' .. tostring(name)
  end
  local ok, result = pcall(tool.fn, args or {})
  if not ok then
    return false, 'tool error [' .. name .. ']: ' .. tostring(result)
  end
  return true, tostring(result)
end

-- ── Prompt generation ──────────────────────────────────────────────────────────

---Generate a plain-text description of all tools for LLM prompt injection.
---@return string
function ToolRegistry:describe_all()
  if #self._order == 0 then return '(no tools available)' end
  local lines = {'Available tools:', ''}
  for _, name in ipairs(self._order) do
    local tool = self._tools[name]
    lines[#lines+1] = 'Tool: ' .. name
    lines[#lines+1] = 'Description: ' .. tool.description
    if tool.arg_schema and next(tool.arg_schema) then
      lines[#lines+1] = 'Arguments:'
      -- handle both array-style and hash-style schemas
      if tool.arg_schema[1] then
        for _, arg in ipairs(tool.arg_schema) do
          local req = arg.required and ' (required)' or ' (optional)'
          lines[#lines+1] = '  - ' .. (arg.name or '?') .. ' [' .. (arg.type or 'string') .. ']' .. req .. ': ' .. (arg.description or '')
        end
      else
        for k, v in pairs(tool.arg_schema) do
          lines[#lines+1] = '  - ' .. k .. ': ' .. tostring(v)
        end
      end
    else
      lines[#lines+1] = 'Arguments: none'
    end
    lines[#lines+1] = ''
  end
  lines[#lines+1] = 'To call a tool, include in your response:'
  lines[#lines+1] = '<tool_call><name>tool_name</name><args>{"key": "value"}</args></tool_call>'
  return table.concat(lines, '\n')
end

---Generate a compact JSON-schema-style list for providers that support it natively.
---@return table array of tool descriptors
function ToolRegistry:describe_openai()
  local tools = {}
  for _, name in ipairs(self._order) do
    local tool = self._tools[name]
    local props, required = {}, {}
    if tool.arg_schema and tool.arg_schema[1] then
      for _, arg in ipairs(tool.arg_schema) do
        props[arg.name] = {
          type        = arg.type        or 'string',
          description = arg.description or '',
        }
        if arg.required then required[#required+1] = arg.name end
      end
    end
    tools[#tools+1] = {
      type     = 'function',
      ['function'] = {
        name        = name,
        description = tool.description,
        parameters  = {
          type       = 'object',
          properties = props,
          required   = required,
        },
      },
    }
  end
  return tools
end

-- ── Built-in utility tools ────────────────────────────────────────────────────

---Register the standard built-in tools onto a registry.
---Call this after creating your registry if you want defaults.
---@param registry ToolRegistry
---@param webeye_module table optional webeye module for web tools
function ToolRegistry.register_builtins(registry, webeye_module)
  -- calculator
  registry:register(
    'calculate',
    'Evaluate a mathematical expression. Returns the numeric result.',
    {{name='expression', type='string', required=true, description='Math expression, e.g. "2 + 2 * 10"'}},
    function(args)
      local expr = tostring(args.expression or args[1] or '')
      -- safe eval: only allow numbers and math operators
      if expr:match('[^%d%s%+%-%*/%%%(%)%.%^]') then
        return 'error: expression contains disallowed characters'
      end
      local fn, err = load('return ' .. expr)
      if not fn then return 'error: ' .. tostring(err) end
      local ok, result = pcall(fn)
      if not ok then return 'error: ' .. tostring(result) end
      return tostring(result)
    end
  )

  -- timestamp
  registry:register(
    'get_time',
    'Return the current UTC timestamp.',
    {},
    function(_)
      return os.date('!%Y-%m-%dT%H:%M:%SZ')
    end
  )

  -- web fetch (only if webeye provided)
  if webeye_module then
    local client = webeye_module.new_client()
    registry:register(
      'web_fetch',
      'Fetch the text content of a web page. Returns cleaned plain text.',
      {{name='url', type='string', required=true, description='Full URL to fetch'}},
      function(args)
        local target = tostring(args.url or args[1] or '')
        if target == '' then return 'error: no URL provided' end
        local ok, res = client:get(target)
        if not ok then return 'error fetching page: ' .. tostring(res) end
        return webeye_module.truncate(webeye_module.extract_text(res.body or ''), 3000)
      end
    )

    registry:register(
      'web_search_scrape',
      'Fetch a search-result page and extract all links.',
      {{name='url', type='string', required=true, description='Search result URL'}},
      function(args)
        local target = tostring(args.url or args[1] or '')
        if target == '' then return 'error: no URL provided' end
        local ok, res = client:get(target)
        if not ok then return 'error: ' .. tostring(res) end
        local links = webeye_module.extract_links(res.body or '', target)
        local out = {}
        for i, l in ipairs(links) do
          if i > 10 then break end
          out[#out+1] = (l.text ~= '' and l.text or '[no text]') .. ' -> ' .. l.href
        end
        return #out > 0 and table.concat(out, '\n') or 'no links found'
      end
    )
  end
end

return ToolRegistry