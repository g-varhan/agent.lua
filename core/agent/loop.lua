-- agent.lua / core/agent/loop.lua
-- ReAct (Reason + Act) agent loop with multi-provider LLM support
-- Providers: OpenAI, Anthropic Claude, Ollama (local)
-- Compatibility: Lua 5.1+, LuaJIT 2.1+, Lua 5.4, Pluto

local WebyeClient = require('core.webeye.client')
local json        = require('core.vendor.json')
local Memory      = require('core.agent.memory')
local ToolRegistry = require('core.agent.tools')

local Agent = {}
Agent.__index = Agent

-- ── Constructor ───────────────────────────────────────────────────────────────

---Create a new Agent.
---@param llm_config table {provider, api_key, model, base_url, temperature, max_tokens}
---@param tools ToolRegistry optional tool registry
---@param memory Memory optional memory instance
function Agent.new(llm_config, tools, memory)
  local self         = setmetatable({}, Agent)
  self.llm           = llm_config or {}
  self.tools         = tools  or ToolRegistry.new()
  self.memory        = memory or Memory.new()
  self.max_iterations = self.llm.max_iterations or 10
  self.verbose       = self.llm.verbose or false
  self._client       = WebyeClient.new({timeout = self.llm.timeout or 60, max_retries = 2})
  -- Set defaults
  self.llm.provider  = self.llm.provider    or 'openai'
  self.llm.model     = self.llm.model       or 'gpt-4o-mini'
  self.llm.temperature = self.llm.temperature or 0.2
  self.llm.max_tokens  = self.llm.max_tokens  or 1024
  return self
end

-- ── Logging ───────────────────────────────────────────────────────────────────

function Agent:_log(msg)
  if self.verbose then
    io.write('[agent.lua] ' .. tostring(msg) .. '\n')
    io.flush()
  end
end

-- ── LLM call ──────────────────────────────────────────────────────────────────

-- Build the request body per provider
function Agent:_build_request(messages)
  local p = self.llm.provider
  if p == 'anthropic' then
    -- Anthropic: system message is separate, messages array has no system role
    local sys_content = nil
    local filtered    = {}
    for _, m in ipairs(messages) do
      if m.role == 'system' then
        sys_content = m.content
      else
        filtered[#filtered+1] = {role = m.role == 'tool' and 'user' or m.role, content = m.content}
      end
    end
    local body = {
      model      = self.llm.model,
      max_tokens = self.llm.max_tokens,
      temperature = self.llm.temperature,
      messages   = filtered,
    }
    if sys_content then body.system = sys_content end
    return body
  elseif p == 'ollama' then
    -- Ollama: OpenAI-compatible endpoint
    local clean = {}
    for _, m in ipairs(messages) do
      clean[#clean+1] = {role = m.role == 'tool' and 'user' or m.role, content = m.content}
    end
    return {
      model       = self.llm.model,
      messages    = clean,
      temperature = self.llm.temperature,
      stream      = false,
    }
  else
    -- OpenAI (default)
    local clean = {}
    for _, m in ipairs(messages) do
      clean[#clean+1] = {role = m.role == 'tool' and 'user' or m.role, content = m.content}
    end
    return {
      model       = self.llm.model,
      messages    = clean,
      temperature = self.llm.temperature,
      max_tokens  = self.llm.max_tokens,
    }
  end
end

-- Get endpoint URL per provider
function Agent:_endpoint()
  local p = self.llm.provider
  if self.llm.base_url then
    return self.llm.base_url
  end
  if p == 'anthropic' then
    return 'https://api.anthropic.com/v1/messages'
  elseif p == 'ollama' then
    return 'http://localhost:11434/v1/chat/completions'
  else
    return 'https://api.openai.com/v1/chat/completions'
  end
end

-- Build auth headers per provider
function Agent:_llm_headers()
  local p = self.llm.provider
  local h = {['Content-Type'] = 'application/json'}
  if p == 'anthropic' then
    h['x-api-key']         = self.llm.api_key or os.getenv('ANTHROPIC_API_KEY') or ''
    h['anthropic-version'] = '2023-06-01'
  elseif p == 'ollama' then
    -- no auth for local Ollama
  else
    local key = self.llm.api_key or os.getenv('OPENAI_API_KEY') or ''
    h['Authorization'] = 'Bearer ' .. key
  end
  return h
end

-- Extract text content from provider response
local function extract_text_from_response(data, provider)
  if not data then return nil end
  if provider == 'anthropic' then
    local content = data.content
    if type(content) == 'table' and content[1] then
      return content[1].text or content[1].content
    end
  elseif provider == 'ollama' then
    -- Ollama native format: {message: {content: "...", role: "assistant"}}
    local message = data.message
    if type(message) == 'table' then
      return message.content
    end
    -- Fallback: check for OpenAI-compatible format (some Ollama endpoints)
    local choices = data.choices
    if type(choices) == 'table' and choices[1] then
      local msg = choices[1].message or choices[1].delta or {}
      return msg.content
    end
  else
    -- OpenAI-compatible (default)
    local choices = data.choices
    if type(choices) == 'table' and choices[1] then
      local msg = choices[1].message or choices[1].delta or {}
      return msg.content
    end
  end
  return nil
end

---Call the LLM with a messages array. Returns response text or nil + error.
---@param messages table array of {role, content}
---@return string|nil text, string|nil error
function Agent:call_llm(messages)
  local body_table = self:_build_request(messages)
  local body_str   = json.encode(body_table)
  local endpoint   = self:_endpoint()
  local headers    = self:_llm_headers()

  self:_log('calling ' .. self.llm.provider .. '/' .. self.llm.model)

  local ok, res = self._client:post(endpoint, body_str, headers)
  if not ok then
    -- retry once after 2s
    self:_log('LLM error, retrying: ' .. tostring(res))
    os.execute('sleep 2')
    ok, res = self._client:post(endpoint, body_str, headers)
    if not ok then return nil, tostring(res) end
  end

  if res.status and res.status >= 400 then
    return nil, 'LLM HTTP ' .. tostring(res.status) .. ': ' .. (res.body or ''):sub(1, 200)
  end

  local data, err = json.decode_safe(res.body or '')
  if not data then return nil, 'LLM response parse error: ' .. tostring(err) end

  local text = extract_text_from_response(data, self.llm.provider)
  if not text then
    return nil, 'could not extract text from response: ' .. json.encode(data):sub(1, 300)
  end
  return text, nil
end

-- ── Tool call parsing ──────────────────────────────────────────────────────────

-- Supported formats:
--   XML:  <tool_call><name>foo</name><args>{"key":"val"}</args></tool_call>
--   XML self-closing: <get_time/>, <get_time />, <calculate arg="5+3"/>
--   JSON: ```json\n{"tool":"foo","args":{...}}\n```
--   JSON: ```json\n{"tool_name":"foo",...}\n```
--   Bare: {"tool":"foo","args":{...}} or {"tool_name":"foo",...}

function Agent:parse_tool_call(text)
  if type(text) ~= 'string' then return nil end

  -- 0. Self-closing XML tags (e.g., <get_time/> or <get_time /> or <tool name="foo"/>)
  local self_close_name = text:match('<(%w+)%s*/%s*>')
  if self_close_name then
    return {name = self_close_name, args = {}}
  end
  
  -- Also try <tool name="foo" arg="val"/>
  local tool_tag_name = text:match('<tool%s+name%s*=%s*"([^"]+)"')
  if tool_tag_name then
    -- Try to parse attributes as args
    local args = {}
    local arg_pattern = '(%w+)%s*=%s*"([^"]*)"'
    for key, val in text:gmatch(arg_pattern) do
      if key ~= 'name' then
        args[key] = val
      end
    end
    return {name = tool_tag_name, args = args}
  end

  -- 1. XML style with name/args tags
  local name_xml = text:match('<name>%s*(.-)%s*</name>')
  local args_xml = text:match('<args>%s*(.-)</args>')
  if name_xml then
    local args = {}
    if args_xml and args_xml ~= '' then
      local decoded = json.decode_safe(args_xml)
      if type(decoded) == 'table' then args = decoded end
    end
    return {name = name_xml, args = args}
  end

  -- 2. JSON block (with or without fences)
  local json_block = text:match('```json%s*(.-)%s*```')
                  or text:match('```%s*(.-)%s*```')
  if json_block then
    local decoded = json.decode_safe(json_block)
    if type(decoded) == 'table' then
      if decoded.tool then
        return {name = decoded.tool, args = decoded.args or {}}
      elseif decoded.tool_name then
        return {name = decoded.tool_name, args = decoded.args or decoded.parameters or {}}
      elseif decoded.name then
        return {name = decoded.name, args = decoded.args or decoded.arguments or {}}
      end
    end
  end

  -- 3. Bare JSON object in response (try multiple key variations)
  -- Try to extract any JSON-like object from response
  local json_match = text:match('{[^{}]*}')
  if json_match then
    local decoded = json.decode_safe(json_match)
    if type(decoded) == 'table' then
      if decoded.tool then
        return {name = decoded.tool, args = decoded.args or {}}
      elseif decoded.tool_name then
        return {name = decoded.tool_name, args = decoded.args or decoded.parameters or {}}
      elseif decoded.name then
        return {name = decoded.name, args = decoded.args or decoded.arguments or {}}
      end
    end
  end

  return nil
end

-- ── Main run loop ──────────────────────────────────────────────────────────────

---Run the ReAct loop for a given task.
---@param task string the task or question for the agent
---@return string answer, table trace (array of iteration logs)
function Agent:run(task)
  -- Set up system prompt with tool descriptions
  local sys = table.concat({
    'You are a capable AI assistant with access to tools.',
    'Think step by step. When you need information or to perform an action, use a tool.',
    'When you have enough information, provide a final answer WITHOUT a tool call.',
    '',
    self.tools:describe_all(),
    '',
    'Important: only output ONE tool call per response, or a final answer (no tool call).',
    'Do not explain what you are about to do — just do it.',
  }, '\n')
  self.memory:set_system(sys)
  self.memory:append('user', task)

  local trace     = {}
  local iteration = 0

  while iteration < self.max_iterations do
    iteration = iteration + 1
    self:_log('iteration ' .. iteration)

    local messages = self.memory:get_context()
    local response, err = self:call_llm(messages)

    if not response then
      local msg = 'LLM call failed: ' .. tostring(err)
      self:_log(msg)
      trace[#trace+1] = {iteration = iteration, type = 'error', content = msg}
      return 'Agent encountered an LLM error: ' .. tostring(err), trace
    end

    trace[#trace+1] = {iteration = iteration, type = 'llm', content = response}
    self:_log('LLM: ' .. response:sub(1, 120))

    -- Check for tool call
    local tool_call = self:parse_tool_call(response)

    if tool_call then
      self:_log('tool call: ' .. tool_call.name)
      self.memory:append('assistant', response)

      local ok, result = self.tools:dispatch(tool_call.name, tool_call.args)
      local tool_msg = ok and result or ('Tool error: ' .. result)
      self:_log('tool result: ' .. tostring(tool_msg):sub(1, 120))

      self.memory:append_tool(tool_call.name, tool_msg)
      trace[#trace+1] = {
        iteration = iteration,
        type      = 'tool',
        name      = tool_call.name,
        args      = tool_call.args,
        result    = tool_msg,
      }
    else
      -- No tool call = final answer
      self.memory:append('assistant', response)
      self:_log('final answer reached')
      return response, trace
    end
  end

  local fallback = 'Agent reached maximum iterations (' .. self.max_iterations .. ') without a final answer.'
  self:_log(fallback)
  return fallback, trace
end

---Run a simple one-shot query (no tool loop, just LLM call).
---@param prompt string
---@return string|nil response, string|nil error
function Agent:query(prompt)
  local messages = {{role='user', content=prompt}}
  return self:call_llm(messages)
end

return Agent