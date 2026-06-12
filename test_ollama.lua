-- Test script for agent.lua with Ollama
package.path = '../?.lua;../?/init.lua;' .. package.path

local agent_lua = require('core')

-- Create an agent with Ollama
local agent = agent_lua.new({
  provider = 'ollama',
  model    = 'qwen2.5:1.5b',
  verbose  = true,
})

-- Run a simple task
local answer, trace = agent:run('What is the capital of France? Answer in one word.')
print('Answer:', answer)
print('Number of iterations:', #trace)