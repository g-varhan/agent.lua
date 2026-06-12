#!/usr/bin/env lua
-- Test the new developer tools with an agent
-- Usage: lua test_new_tools.lua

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

-- Create tools with builtins
local tools = ToolRegistry.new()
ToolRegistry.register_builtins(tools)

-- Create memory
local memory = Memory.new(4000)
memory:append('system', 'You are a helpful assistant. When asked a question, use the available tools to help answer it.')

-- Create agent (using OpenAI format but we'll mock the LLM for testing)
print('🚀 Initializing agent with new developer tools...')
local agent = Agent.new({
  provider = 'openai',
  api_key = 'test',  -- dummy key for testing
  model = 'gpt-test',
}, tools, memory)

agent.max_iterations = 5  -- Limit iterations for testing

-- Mock the LLM to simulate tool usage
local call_n = 0
agent.call_llm = function(self_a, messages)
  call_n = call_n + 1
  print('  Mock LLM call #' .. call_n)

  if call_n == 1 then
    -- First call: ask to read the README
    return '<tool_call><name>read_file</name><args>{"path": "README.md"}</args>'
  elseif call_n == 2 then
    -- Second call: ask to list directory
    return '<tool_call><name>list_dir</name><args>{"path": "."}</args>'
  elseif call_n == 3 then
    -- Third call: ask to search for lua files
    return '<tool_call><name>search_files</name><args>{"query": "*.lua", "path": "."}</args>'
  elseif call_n == 4 then
    -- Fourth call: ask to parse JSON
    return '<tool_call><name>json_parse</name><args>{"text": "{\"test\": 123}"}</args>'
  elseif call_n == 5 then
    -- Fifth call: ask for git status
    return '<tool_call><name>git_status</name><args>{}</args>'
  else
    -- Final answer
    return 'I have successfully tested all the new developer tools: read_file, list_dir, search_files, json_parse, and git_status.'
  end
end

-- Test 1: README reading
print('\n✓ Test 1: Read README')
print('─────────────────────────')
local answer1, trace1 = agent:run('Please read the README.md file and tell me what it says about this project.')
print('Answer:', answer1:sub(1, 100) .. '...')
print('Steps:', #trace1)
print_trace(trace1)

-- Test 2: Directory listing
print('\n✓ Test 2: List directory')
print('─────────────────────────')
local memory2 = Memory.new(4000)
memory2:append('system', 'You are a helpful assistant. When asked a question, use the available tools to help answer it.')
local agent2 = Agent.new({
  provider = 'openai',
  api_key = 'test',
  model = 'gpt-test',
}, tools, memory2)
agent2.max_iterations = 5

-- Mock for agent2
local call_n2 = 0
agent2.call_llm = function(self_a, messages)
  call_n2 = call_n2 + 1
  print('  Mock LLM call #' .. call_n2)

  if call_n2 == 1 then
    return '<tool_call><name>list_dir</name><args>{"path": "."}</args>'
  elseif call_n2 == 2 then
    return 'The directory contains the following files:'
  else
    return 'I have listed the directory contents.'
  end
end

local answer2, trace2 = agent2:run('What files are in the current directory?')
print('Answer:', answer2)
print('Steps:', #trace2)
print_trace(trace2)

-- Test 3: File search
print('\n✓ Test 3: Search for Lua files')
print('──────────────────────────────')
local memory3 = Memory.new(4000)
memory3:append('system', 'You are a helpful assistant. When asked a question, use the available tools to help answer it.')
local agent3 = Agent.new({
  provider = 'openai',
  api_key = 'test',
  model = 'gpt-test',
}, tools, memory3)
agent3.max_iterations = 5

-- Mock for agent3
local call_n3 = 0
agent3.call_llm = function(self_a, messages)
  call_n3 = call_n3 + 1
  print('  Mock LLM call #' .. call_n3)

  if call_n3 == 1 then
    return '<tool_call><name>search_files</name><args>{"query": "*.lua", "path": "."}</args>'
  elseif call_n3 == 2 then
    return 'Found several Lua files in the project.'
  else
    return 'I have searched for Lua files.'
  end
end

local answer3, trace3 = agent3:run('Find all Lua files in this project.')
print('Answer:', answer3)
print('Steps:', #trace3)
print_trace(trace3)

-- Test 4: JSON parsing
print('\n✓ Test 4: Parse JSON')
print('─────────────────────')
local memory4 = Memory.new(4000)
memory4:append('system', 'You are a helpful assistant. When asked a question, use the available tools to help answer it.')
local agent4 = Agent.new({
  provider = 'openai',
  api_key = 'test',
  model = 'gpt-test',
}, tools, memory4)
agent4.max_iterations = 5

-- Mock for agent4
local call_n4 = 0
agent4.call_llm = function(self_a, messages)
  call_n4 = call_n4 + 1
  print('  Mock LLM call #' .. call_n4)

  if call_n4 == 1 then
    return '<tool_call><name>json_parse</name><args>{"text": "{\"message\": \"Hello, World!\", \"count\": 42}"}</args>'
  elseif call_n4 == 2 then
    return 'The JSON has been successfully parsed.'
  else
    return 'I have parsed the JSON data.'
  end
end

local answer4, trace4 = agent4:run('Parse this JSON string: {"message": "Hello, World!", "count": 42}')
print('Answer:', answer4)
print('Steps:', #trace4)
print_trace(trace4)

-- Test 5: Git status
print('\n✓ Test 5: Git status')
print('────────────────────')
local memory5 = Memory.new(4000)
memory5:append('system', 'You are a helpful assistant. When asked a question, use the available tools to help answer it.')
local agent5 = Agent.new({
  provider = 'openai',
  api_key = 'test',
  model = 'gpt-test',
}, tools, memory5)
agent5.max_iterations = 5

-- Mock for agent5
local call_n5 = 0
agent5.call_llm = function(self_a, messages)
  call_n5 = call_n5 + 1
  print('  Mock LLM call #' .. call_n5)

  if call_n5 == 1 then
    return '<tool_call><name>git_status</name><args>{}</args>'
  elseif call_n5 == 2 then
    return 'The git repository has some changes.'
  else
    return 'I have checked the git status.'
  end
end

local answer5, trace5 = agent5:run('What is the current git status?')
print('Answer:', answer5)
print('Steps:', #trace5)
print_trace(trace5)

print('\n✅ All new developer tools tests completed!')
