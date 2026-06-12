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

-- ── Helper Functions ─────────────────────────────────────────────────────────────
-- Path validation to prevent directory traversal
local function is_safe_path(path)
  if not path or type(path) ~= 'string' then return false end
  -- Block obvious traversal attempts
  if path:match('%.%.') or path:match('^%/') then
    return false
  end
  return true
end

-- Safely read file contents with size limit
local MAX_FILE_READ = 1000000  -- 1 MB limit
local function safe_read_file(path, max_bytes)
  if not is_safe_path(path) then
    return nil, 'error: unsafe path (traversal not allowed)'
  end
  max_bytes = max_bytes or MAX_FILE_READ
  
  local f = io.open(path, 'r')
  if not f then return nil, 'error: cannot open file' end
  
  -- Check file size before reading
  f:seek('end')
  local size = f:seek()
  f:seek('set')
  
  if size > max_bytes then
    f:close()
    return nil, 'error: file too large (>' .. max_bytes .. ' bytes)'
  end
  
  local content = f:read('*a')
  f:close()
  
  if not content then
    return nil, 'error: unable to read file'
  end
  
  return content
end

-- Validate tool arguments against schema
local function validate_args(args, schema)
  args = args or {}
  local validated = {}
  local errors = {}
  
  for _, arg_spec in ipairs(schema or {}) do
    local name = arg_spec.name
    local value = args[name] or args[1]  -- support positional args
    
    -- Handle required arguments
    if arg_spec.required and not value then
      table.insert(errors, 'missing required argument: ' .. name)
      goto continue
    end
    
    -- Type check if provided
    if value and arg_spec.type then
      if arg_spec.type == 'string' and type(value) ~= 'string' then
        value = tostring(value)
      elseif arg_spec.type == 'number' and type(value) ~= 'number' then
        value = tonumber(value)
        if not value then
          table.insert(errors, 'invalid number for argument: ' .. name)
          goto continue
        end
      end
    end
    
    if value then
      validated[name] = value
    end
    ::continue::
  end
  
  if #errors > 0 then
    return nil, table.concat(errors, '; ')
  end
  
  return validated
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
      if expr == '' then
        return 'error: no expression provided'
      end
      -- safe eval: only allow numbers and math operators
      if expr:match('[^%d%s%+%-%*/%%%(%)%.%^]') then
        return 'error: expression contains disallowed characters'
      end
      -- Limit expression length to prevent stack exhaustion
      if #expr > 1000 then
        return 'error: expression too long'
      end
      local fn, err = load('return ' .. expr)
      if not fn then return 'error: ' .. tostring(err) end
      local ok, result = pcall(fn)
      if not ok then return 'error: ' .. tostring(result) end
      -- Handle special number cases
      if result ~= result then  -- NaN
        return 'error: undefined result (NaN)'
      elseif result == math.huge or result == -math.huge then
        return 'error: result is infinity'
      end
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

  -- read file
  registry:register(
    'read_file',
    'Read the contents of a file. Returns file contents as string.',
    {{name='path', type='string', required=true, description='File path to read (relative, no traversal)'}},
    function(args)
      local path = tostring(args.path or args[1] or '')
      if path == '' then return 'error: no path provided' end
      local content, err = safe_read_file(path)
      if not content then return err end
      return content
    end
  )

  -- list directory
  registry:register(
    'list_dir',
    'List contents of a directory. Returns JSON array of filenames.',
    {{name='path', type='string', required=false, description='Directory path (default: current)'}},
    function(args)
      local path = tostring(args.path or args[1] or '.')
      if path == '' then path = '.' end
      if not is_safe_path(path) then return 'error: unsafe path' end

      local function ends_with(str, ending)
        return ending == '' or str:sub(-#ending) == ending
      end

      local files = {}
      local max_files = 500  -- limit to prevent overwhelming output
      local pcall_result, popen = pcall(io.popen, 'ls -pa '..string.format('%q', path)..' 2>/dev/null | head -'..max_files)
      if not pcall_result or not popen then
        return 'error: unable to list directory'
      end

      for filename in popen:lines() do
        if filename ~= '' and not ends_with(filename, '/') then  -- Filter out directories and empty lines
          files[#files+1] = filename
        end
      end
      popen:close()

      if #files == 0 then
        return 'error: directory not found or empty'
      end

      local json = require('core.vendor.json')
      return json.encode(files)
    end
  )

  -- search files
  registry:register(
    'search_files',
    'Search for files by name pattern (shell glob, e.g. \"*.lua\"). Returns JSON array of matching paths.',
    {
      {name='query', type='string', required=true, description='Search pattern (shell glob, e.g. \"*.lua\")'},
      {name='path', type='string', required=false, description='Directory to search (default: current)'}
    },
    function(args)
      local query = tostring(args.query or args[1] or '')
      local path = tostring(args.path or args[2] or '.')
      if query == '' then return 'error: no search query provided' end
      if path == '' then path = '.' end
      if not is_safe_path(path) then return 'error: unsafe path' end
      -- Prevent glob injection with excessive wildcards
      if query:gsub('[*?]', ''):len() == 0 or query:len() > 500 then
        return 'error: invalid search pattern'
      end

      local matches = {}
      local max_results = 100  -- limit results to prevent overwhelming output
      local pcall_result, popen = pcall(io.popen, 'find '..string.format('%q', path)..' -type f -name '..string.format('%q', '*'..query..'*')..' 2>/dev/null | head -'..max_results)
      if not pcall_result or not popen then
        return 'error: unable to search files'
      end

      for line in popen:lines() do
        if line ~= '' then
          matches[#matches+1] = line
        end
      end
      popen:close()

      local json = require('core.vendor.json')
      local result = json.encode(matches)
      -- Truncate result if it gets too large
      if #result > 50000 then
        matches = {warning = 'results truncated (too many files)', count = #matches}
        result = json.encode(matches)
      end
      return #matches > 0 and result or '[]'
    end
  )

  -- json parse
  registry:register(
    'json_parse',
    'Parse a JSON string and return the result as JSON-encoded string.',
    {{name='text', type='string', required=true, description='JSON string to parse'}},
    function(args)
      local text = tostring(args.text or args[1] or '')
      if text == '' then return 'error: no JSON text provided' end
      -- Limit input size
      if #text > 1000000 then
        return 'error: JSON input too large (>1MB)'
      end
      local json = require('core.vendor.json')
      local result, err = json.decode_safe(text)
      if not result then return 'error: invalid JSON - '..tostring(err) end
      local encoded = json.encode(result)
      -- Truncate output if needed
      if #encoded > 50000 then
        return 'error: JSON output too large (>50KB)'
      end
      return encoded
    end
  )

  -- git status
  registry:register(
    'git_status',
    'Get git repository status. Returns JSON-encoded status information.',
    {},
    function(args)
      local pcall_result, popen = pcall(io.popen, 'git status --porcelain 2>/dev/null')
      if not pcall_result or not popen then
        return 'error: not a git repository or git not available'
      end

      local status = {}
      for line in popen:lines() do
        if line ~= '' then
          status[#status+1] = line
        end
      end
      popen:close()

      if #status == 0 then
        local json = require('core.vendor.json')
        return json.encode({status = 'clean', files = {}})
      end

      local files = {}
      for _, line in ipairs(status) do
        local x, y, filepath = line:sub(1,1), line:sub(2,2), line:sub(4)
        files[#files+1] = {index=x, worktree=y, path=filepath}
      end

      local json = require('core.vendor.json')
      return json.encode({status = 'has_changes', files = files})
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