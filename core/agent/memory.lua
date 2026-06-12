-- agent.lua / core/agent/memory.lua
-- Flat-table conversation memory with context-window budget management
-- Compatibility: Lua 5.1+, LuaJIT 2.1+, Lua 5.4, Pluto

local Memory = {}
Memory.__index = Memory

-- ── Constructor ───────────────────────────────────────────────────────────────

---Create a new Memory instance.
---@param max_tokens number approximate token budget (default 6000)
function Memory.new(max_tokens)
  local self      = setmetatable({}, Memory)
  self.max_tokens = max_tokens or 6000
  self._history   = {}        -- array of {role, content}
  self._system    = nil       -- pinned system message
  self._token_est = 0
  return self
end

-- ── Token estimation ──────────────────────────────────────────────────────────

-- Simple heuristic: 1 token ≈ 4 characters (GPT-style average)
local function est_tokens(content)
  return math.ceil(#tostring(content) / 4)
end

-- ── Core operations ───────────────────────────────────────────────────────────

---Set (or replace) the pinned system prompt.
---The system message is never evicted during trimming.
---@param content string
function Memory:set_system(content)
  self._system = {role = 'system', content = tostring(content)}
end

---Append a message to history.
---@param role string "user" | "assistant" | "tool"
---@param content string
function Memory:append(role, content)
  content = tostring(content)
  self._history[#self._history+1] = {role = role, content = content}
  self._token_est = self._token_est + est_tokens(content) + 4  -- 4 for role overhead
  self:_trim()
end

---Append a tool result entry (structured).
---@param tool_name string
---@param result string
function Memory:append_tool(tool_name, result)
  local content = '[tool:' .. tool_name .. ']\n' .. tostring(result)
  self:append('tool', content)
end

---Get the full context as an array of {role, content} tables.
---System message is always first if set.
---@return table messages array
function Memory:get_context()
  local out = {}
  if self._system then
    out[1] = self._system
  end
  for _, msg in ipairs(self._history) do
    out[#out+1] = msg
  end
  return out
end

---Get only the raw history (no system message).
function Memory:get_history()
  local out = {}
  for _, msg in ipairs(self._history) do
    out[#out+1] = msg
  end
  return out
end

---Return estimated token count for current context.
function Memory:token_count()
  local sys_tokens = self._system and est_tokens(self._system.content) or 0
  return self._token_est + sys_tokens
end

---Clear all history (system message is retained).
function Memory:clear_history()
  self._history   = {}
  self._token_est = 0
end

---Reset everything including system message.
function Memory:reset()
  self:clear_history()
  self._system = nil
end

-- ── Trimming ──────────────────────────────────────────────────────────────────

-- Evict oldest messages (not system) until under budget.
function Memory:_trim()
  while self._token_est > self.max_tokens and #self._history > 1 do
    local evicted = table.remove(self._history, 1)
    self._token_est = self._token_est - est_tokens(evicted.content) - 4
    if self._token_est < 0 then self._token_est = 0 end
  end
end

---Force evict oldest N messages.
---@param n number
function Memory:evict(n)
  n = n or 1
  for _ = 1, n do
    if #self._history == 0 then break end
    local evicted = table.remove(self._history, 1)
    self._token_est = self._token_est - est_tokens(evicted.content) - 4
    if self._token_est < 0 then self._token_est = 0 end
  end
end

---Summarise the entire history into a single compressed entry.
---Useful before starting a new task to preserve long-term context.
---@param summary string the compressed summary text
function Memory:compress(summary)
  self:clear_history()
  self:append('assistant', '[MEMORY SUMMARY]\n' .. tostring(summary))
end

return Memory