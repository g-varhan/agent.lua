-- dkjson - Pure Lua JSON encoder/decoder
-- Original by David Kolf, adapted for agent.lua
-- Compatible: Lua 5.1, LuaJIT, Lua 5.4, Pluto
-- License: MIT

local json = {}
local _ENV = _ENV or getfenv and getfenv() or nil

-- ── Encode ────────────────────────────────────────────────────────────────────

local escape_map = {
  ['"']  = '\\"',
  ['\\'] = '\\\\',
  ['\b'] = '\\b',
  ['\f'] = '\\f',
  ['\n'] = '\\n',
  ['\r'] = '\\r',
  ['\t'] = '\\t',
}

local function escape_string(s)
  return s:gsub('["\\\b\f\n\r\t]', escape_map):gsub('[\0-\031]', function(c)
    return string.format('\\u%04x', c:byte())
  end)
end

local function is_array(t)
  local max, count = 0, 0
  for k, _ in pairs(t) do
    if type(k) ~= 'number' or k <= 0 or math.floor(k) ~= k then return false end
    max   = math.max(max, k)
    count = count + 1
  end
  return count == max
end

local function encode_value(val, indent, level, seen)
  local t = type(val)
  if t == 'nil'     then return 'null'
  elseif t == 'boolean' then return tostring(val)
  elseif t == 'number' then
    if val ~= val then return 'null' end  -- NaN
    if val == math.huge or val == -math.huge then return 'null' end
    if math.floor(val) == val and math.abs(val) < 1e15 then
      return string.format('%d', val)
    end
    return string.format('%.14g', val)
  elseif t == 'string' then
    return '"' .. escape_string(val) .. '"'
  elseif t == 'table' then
    if seen[val] then return 'null' end
    seen[val] = true
    local result
    local nl, sp, indent_str = '', '', ''
    if indent then
      nl         = '\n'
      sp         = ' '
      indent_str = string.rep(indent, level + 1)
    end
    if is_array(val) then
      local items = {}
      for i = 1, #val do
        items[i] = indent_str .. encode_value(val[i], indent, level + 1, seen)
      end
      local closing = indent and ('\n' .. string.rep(indent, level)) or ''
      result = '[' .. nl .. table.concat(items, ',' .. nl) .. closing .. ']'
    else
      local items = {}
      for k, v in pairs(val) do
        if type(k) == 'string' then
          local key = '"' .. escape_string(k) .. '"'
          items[#items+1] = indent_str .. key .. ':' .. sp
                            .. encode_value(v, indent, level + 1, seen)
        end
      end
      table.sort(items)
      local closing = indent and ('\n' .. string.rep(indent, level)) or ''
      result = '{' .. nl .. table.concat(items, ',' .. nl) .. closing .. '}'
    end
    seen[val] = nil
    return result
  end
  return 'null'
end

function json.encode(val, opts)
  opts = opts or {}
  return encode_value(val, opts.indent, 0, {})
end

-- ── Decode ────────────────────────────────────────────────────────────────────

local function skip_ws(s, i)
  return s:match('^%s*()', i)
end

local decode_value  -- forward declaration

local function decode_string(s, i)
  local result = {}
  i = i + 1  -- skip opening "
  while i <= #s do
    local c = s:sub(i, i)
    if c == '"' then return table.concat(result), i + 1 end
    if c == '\\' then
      local e = s:sub(i+1, i+1)
      local esc = {['"']='"', ['\\']='\\', ['/']='/', b='\b', f='\f', n='\n', r='\r', t='\t'}
      if esc[e] then
        result[#result+1] = esc[e]; i = i + 2
      elseif e == 'u' then
        local hex = s:sub(i+2, i+5)
        local cp  = tonumber(hex, 16)
        if not cp then return nil, 'invalid unicode escape at ' .. i end
        if cp < 0x80 then
          result[#result+1] = string.char(cp)
        elseif cp < 0x800 then
          result[#result+1] = string.char(
            bit32 and bit32.bor(0xC0, bit32.rshift(cp, 6)) or math.floor(cp/64)+192,
            bit32 and bit32.bor(0x80, bit32.band(cp, 0x3F)) or (cp%64)+128
          )
        else
          result[#result+1] = string.char(
            0xE0 + math.floor(cp / 4096),
            0x80 + math.floor(cp / 64) % 64,
            0x80 + cp % 64
          )
        end
        i = i + 6
      else
        return nil, 'unknown escape \\' .. e .. ' at ' .. i
      end
    else
      result[#result+1] = c; i = i + 1
    end
  end
  return nil, 'unterminated string'
end

local function decode_number(s, i)
  local num_str = s:match('^-?%d+%.?%d*[eE]?[+-]?%d*', i)
  if not num_str then return nil, 'invalid number at ' .. i end
  return tonumber(num_str), i + #num_str
end

local function decode_array(s, i)
  local arr = {}
  i = skip_ws(s, i + 1)
  if s:sub(i, i) == ']' then return arr, i + 1 end
  while true do
    local val, err; val, i, err = decode_value(s, i)
    if err then return nil, err end
    arr[#arr+1] = val
    i = skip_ws(s, i)
    local c = s:sub(i, i)
    if c == ']' then return arr, i + 1 end
    if c ~= ',' then return nil, 'expected , or ] at ' .. i end
    i = skip_ws(s, i + 1)
    -- tolerate trailing commas
    if s:sub(i, i) == ']' then return arr, i + 1 end
  end
end

local function decode_object(s, i)
  local obj = {}
  i = skip_ws(s, i + 1)
  if s:sub(i, i) == '}' then return obj, i + 1 end
  while true do
    i = skip_ws(s, i)
    local c = s:sub(i, i)
    -- tolerate trailing commas
    if c == '}' then return obj, i + 1 end
    local key, err
    if c == '"' then
      key, i, err = decode_string(s, i)
    elseif c:match('[%a_]') then
      -- unquoted keys (lenient)
      key = s:match('^[%a%d_]+', i)
      i = i + #key
    else
      return nil, 'expected key at ' .. i
    end
    if err then return nil, err end
    i = skip_ws(s, i)
    if s:sub(i, i) ~= ':' then return nil, 'expected : at ' .. i end
    i = skip_ws(s, i + 1)
    local val; val, i, err = decode_value(s, i)
    if err then return nil, err end
    obj[key] = val
    i = skip_ws(s, i)
    c = s:sub(i, i)
    if c == '}' then return obj, i + 1 end
    if c ~= ',' then return nil, 'expected , or } at ' .. i end
    i = skip_ws(s, i + 1)
  end
end

decode_value = function(s, i)
  i = skip_ws(s, i)
  local c = s:sub(i, i)
  if c == '"' then
    local v, ni, err = decode_string(s, i)
    return v, ni, err
  elseif c == '{' then
    local v, ni, err = decode_object(s, i)
    return v, ni, err
  elseif c == '[' then
    local v, ni, err = decode_array(s, i)
    return v, ni, err
  elseif s:sub(i, i+3) == 'true'  then return true,  i + 4
  elseif s:sub(i, i+4) == 'false' then return false, i + 5
  elseif s:sub(i, i+3) == 'null'  then return nil,   i + 4
  elseif c == '-' or c:match('%d') then
    local v, ni, err = decode_number(s, i)
    return v, ni, err
  else
    return nil, nil, 'unexpected character ' .. c .. ' at ' .. i
  end
end

function json.decode(s)
  if type(s) ~= 'string' then return nil, 'expected string' end
  -- strip BOM
  s = s:gsub('^%xEF%xBB%xBF', '')
  -- strip JSON code fences if present
  s = s:match('^%s*```json%s*(.-)%s*```%s*$') or
      s:match('^%s*```%s*(.-)%s*```%s*$') or s
  local val, _, err = decode_value(s, 1)
  if err then return nil, err end
  return val
end

-- Lenient decode: tries harder on malformed input
function json.decode_safe(s)
  if type(s) ~= 'string' then return nil, 'expected string' end
  -- strip fences
  s = s:match('^%s*```json%s*(.-)%s*```%s*$') or
      s:match('^%s*```%s*(.-)%s*```%s*$') or s
  -- strip trailing commas before ] or }
  s = s:gsub(',%s*([%]%}])', '%1')
  -- replace single-quoted strings with double-quoted
  s = s:gsub("'([^']*)'", function(v) return '"' .. v:gsub('"', '\\"') .. '"' end)
  -- attempt decode
  local ok, result = pcall(json.decode, s)
  if ok and result ~= nil then return result end
  return nil, 'unable to parse JSON: ' .. tostring(result)
end

return json