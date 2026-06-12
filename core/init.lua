-- agent.lua / core/init.lua
-- Main entry point for the agent.lua framework
-- Compatibility: Lua 5.1+, LuaJIT 2.1+, Lua 5.4, Pluto
--
-- Usage (LuaJIT / plain Lua):
--   local agent_lua = require('core')
--   local agent = agent_lua.Agent.new({provider='anthropic', api_key='...'})
--   local answer = agent:run('What is 123 * 456?')
--
-- Usage (with Pluto sugar):
--   local AgentSuite = require('extensions.pluto_sugar')

local agent_lua = {
  _VERSION     = '0.1.0',
  _DESCRIPTION = 'agent.lua - Lightweight LLM agent framework for Lua 5.1 / LuaJIT / Pluto',
  _URL         = 'https://github.com/your-org/agent.lua',
  _LICENSE     = 'MIT',
}

-- Core modules
local webeye_mod  = require('core.webeye.init')
local agent_mod   = require('core.agent.init')

-- Top-level exports
agent_lua.Agent         = agent_mod.Agent
agent_lua.Memory        = agent_mod.Memory
agent_lua.ToolRegistry  = agent_mod.ToolRegistry
agent_lua.Webeye        = webeye_mod

-- Convenience constructors
---Create a new Agent with optional webeye builtins pre-registered.
---@param llm_config table
---@param opts table {include_web_tools=bool, max_memory_tokens=number, verbose=bool}
function agent_lua.new(llm_config, opts)
  opts       = opts or {}
  llm_config = llm_config or {}
  if opts.verbose ~= nil then llm_config.verbose = opts.verbose end

  local memory  = agent_mod.Memory.new(opts.max_memory_tokens)
  local tools   = agent_mod.ToolRegistry.new()

  -- Register built-in tools (calculator, timestamp, optionally web)
  local web = opts.include_web_tools ~= false and webeye_mod or nil
  agent_mod.ToolRegistry.register_builtins(tools, web)

  return agent_mod.Agent.new(llm_config, tools, memory)
end

---Create a standalone Webeye HTTP client.
function agent_lua.new_client(opts)
  return webeye_mod.new_client(opts)
end

---Create a standalone API grabber.
function agent_lua.new_api(base_url, auth, opts)
  return webeye_mod.new_api(base_url, auth, opts)
end

return agent_lua