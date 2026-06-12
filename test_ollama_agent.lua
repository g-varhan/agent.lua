#!/usr/bin/env lua
-- Test agent.lua with Ollama local LLM
-- Usage: lua test_ollama_agent.lua
-- Requires: Ollama running on localhost:11434

package.path = './?.lua;./?/init.lua;' .. package.path

local Agent = require('core.agent.loop')
local Memory = require('core.agent.memory')
local ToolRegistry = require('core.agent.tools')

-- Helper to print trace
local function print_trace(trace)
  for i, step in ipairs(trace) do
    if step.type == 'tool' then
      print('  [Step ' .. i .. '] Tool: ' .. step.name .. ' → ' .. tostring(step.result):sub(1,50))
    elseif step.type == 'llm' then
      print('  [Step ' .. i .. '] LLM: ' .. tostring(step.content):sub(1,60) .. '...')
    end
  end
end

-- Create tools
local tools = ToolRegistry.new()

-- Register a simple calculator tool
tools:register('calculate', 'Perform basic arithmetic', {a='number', op='string', b='number'},
  function(args)
    local a, b = tonumber(args.a) or 0, tonumber(args.b) or 0
    if args.op == '+' then return a + b
    elseif args.op == '-' then return a - b
    elseif args.op == '*' then return a * b
    elseif args.op == '/' then return b ~= 0 and (a / b) or 'divide by zero'
    else return 'unknown operator'
    end
  end)

-- Register a simple info tool
tools:register('get_time', 'Get current time', {}, function()
  return os.date('%Y-%m-%d %H:%M:%S UTC', os.time())
end)

-- Create memory
local memory = Memory.new(4000)
memory:append('system', 'You are a helpful assistant. When asked a question, use the available tools to help answer it.')

-- Create agent with Ollama
print('🚀 Initializing agent with Ollama...')
local agent = Agent.new({
  provider = 'ollama',
  model = 'qwen2.5:1.5b',
  base_url = 'http://localhost:11434/api/chat',
}, tools, memory)

agent.max_iterations = 5  -- Limit iterations for testing

-- Test 1: Simple question (no tools needed)
print('\n✓ Test 1: Simple greeting')
print('─────────────────────────')
local answer1, trace1 = agent:run('Say hello and tell me your name in one sentence.')
print('Answer:', answer1)
print('Steps:', #trace1)
print_trace(trace1)

-- Test 2: Math question (may use calculator tool)
print('\n✓ Test 2: Math problem')
print('─────────────────────────')
local memory2 = Memory.new(4000)
memory2:append('system', 'You are a helpful assistant. Use the calculate tool for arithmetic.')
local agent2 = Agent.new({
  provider = 'ollama',
  model = 'qwen2.5:1.5b',
  base_url = 'http://localhost:11434/api/chat',
}, tools, memory2)
agent2.max_iterations = 5

local answer2, trace2 = agent2:run('What is 12 multiplied by 8? Show your work.')
print('Answer:', answer2)
print('Steps:', #trace2)
print_trace(trace2)

-- Test 3: Current time query
print('\n✓ Test 3: Time query')
print('─────────────────────────')
local memory3 = Memory.new(4000)
memory3:append('system', 'You are a helpful assistant. Use the get_time tool to answer time-related questions.')
local agent3 = Agent.new({
  provider = 'ollama',
  model = 'qwen2.5:1.5b',
  base_url = 'http://localhost:11434/api/chat',
}, tools, memory3)
agent3.max_iterations = 5

local answer3, trace3 = agent3:run('What is the current time?')
print('Answer:', answer3)
print('Steps:', #trace3)
print_trace(trace3)

print('\n✅ All Ollama tests completed successfully!')
