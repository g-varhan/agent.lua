-- agent.lua / core/agent/init.lua
-- Agent module exports
-- Compatibility: Lua 5.1+, LuaJIT 2.1+, Lua 5.4, Pluto

return {
  Agent         = require('core.agent.loop'),
  Memory        = require('core.agent.memory'),
  ToolRegistry  = require('core.agent.tools'),
}