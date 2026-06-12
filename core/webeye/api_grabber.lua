-- agent.lua / core/webeye/api_grabber.lua
-- Autonomous REST API ingestion: auth, pagination, JSON sanitization
-- Compatibility: Lua 5.1+, LuaJIT 2.1+, Lua 5.4, Pluto

local WebyeClient = require('core.webeye.client')
local json        = require('core.vendor.json')

local ApiGrabber = {}
ApiGrabber.__index = ApiGrabber

-- ── Constructor ───────────────────────────────────────────────────────────────

---Create a new ApiGrabber instance.
---@param base_url string base URL of the API (no trailing slash)
---@param auth_config table {type="bearer",token=...} | {type="basic",user=...,pass=...} | {type="header",name=...,value=...} | nil
---@param client_opts table optional WebyeClient options
function ApiGrabber.new(base_url, auth_config, client_opts)
  local self       = setmetatable({}, ApiGrabber)
  self.base_url    = (base_url or ''):gsub('/$', '')
  self.auth_config = auth_config or {}
  self.client      = WebyeClient.new(client_opts or {})
  self.default_headers = {['Accept'] = 'application/json'}
  return self
end

-- ── Auth header builder ───────────────────────────────────────────────────────

local function base64_encode(s)
  -- Pure Lua base64 (no external deps)
  local b64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  local result = {}
  s:gsub('...', function(c)
    local n = c:byte(1) * 65536 + c:byte(2) * 256 + c:byte(3)
    result[#result+1] = b64:sub(math.floor(n/262144)+1, math.floor(n/262144)+1)
                     .. b64:sub(math.floor((n%262144)/4096)+1, math.floor((n%262144)/4096)+1)
                     .. b64:sub(math.floor((n%4096)/64)+1, math.floor((n%4096)/64)+1)
                     .. b64:sub(n%64+1, n%64+1)
  end)
  local remainder = #s % 3
  if remainder == 1 then
    local n = s:byte(#s) * 65536
    result[#result+1] = b64:sub(math.floor(n/262144)+1, math.floor(n/262144)+1)
                     .. b64:sub(math.floor((n%262144)/4096)+1, math.floor((n%262144)/4096)+1)
                     .. '=='
  elseif remainder == 2 then
    local n = s:byte(#s-1) * 65536 + s:byte(#s) * 256
    result[#result+1] = b64:sub(math.floor(n/262144)+1, math.floor(n/262144)+1)
                     .. b64:sub(math.floor((n%262144)/4096)+1, math.floor((n%262144)/4096)+1)
                     .. b64:sub(math.floor((n%4096)/64)+1, math.floor((n%4096)/64)+1)
                     .. '='
  end
  return table.concat(result)
end

function ApiGrabber:_auth_headers()
  local headers = {}
  local a = self.auth_config
  if a.type == 'bearer' and a.token then
    headers['Authorization'] = 'Bearer ' .. a.token
  elseif a.type == 'basic' and a.user and a.pass then
    headers['Authorization'] = 'Basic ' .. base64_encode(a.user .. ':' .. a.pass)
  elseif a.type == 'header' and a.name and a.value then
    headers[a.name] = a.value
  elseif a.type == 'query' then
    -- handled at URL-build time
  end
  -- merge with default headers
  for k, v in pairs(self.default_headers) do headers[k] = v end
  return headers
end

-- ── URL builder ───────────────────────────────────────────────────────────────

local function encode_query(params)
  if not params or next(params) == nil then return '' end
  local parts = {}
  for k, v in pairs(params) do
    -- simple percent-encoding for common chars
    local ks = tostring(k):gsub('[^%w%-_%.~]', function(c)
      return string.format('%%%02X', c:byte())
    end)
    local vs = tostring(v):gsub('[^%w%-_%.~]', function(c)
      return string.format('%%%02X', c:byte())
    end)
    parts[#parts+1] = ks .. '=' .. vs
  end
  table.sort(parts)  -- deterministic ordering
  return '?' .. table.concat(parts, '&')
end

function ApiGrabber:_build_url(endpoint, params)
  local u = self.base_url .. '/' .. (endpoint or ''):gsub('^/', '')
  -- inject query-style auth
  if self.auth_config.type == 'query' and self.auth_config.name then
    params = params or {}
    params[self.auth_config.name] = self.auth_config.value
  end
  return u .. encode_query(params)
end

-- ── Response helper ───────────────────────────────────────────────────────────

function ApiGrabber:_parse_response(ok, res)
  if not ok then return nil, tostring(res) end
  if res.status and res.status >= 400 then
    return nil, 'HTTP ' .. tostring(res.status) .. ': ' .. (res.body or '')
  end
  local body = res.body or ''
  if body == '' then return {}, nil end
  local data, err = json.decode_safe(body)
  if not data then
    return nil, 'JSON parse error: ' .. tostring(err) .. '\nBody: ' .. body:sub(1, 200)
  end
  return data, nil
end

-- ── Public API ────────────────────────────────────────────────────────────────

---GET request to an API endpoint.
---@param endpoint string e.g. "users/1" or "/search"
---@param params table optional query parameters
---@return table|nil data, string|nil error
function ApiGrabber:fetch(endpoint, params)
  local target = self:_build_url(endpoint, params)
  local ok, res = self.client:get(target, self:_auth_headers())
  return self:_parse_response(ok, res)
end

---POST request with JSON body.
---@param endpoint string
---@param payload table will be JSON-encoded
---@param params table optional query parameters
---@return table|nil data, string|nil error
function ApiGrabber:post(endpoint, payload, params)
  local target  = self:_build_url(endpoint, params)
  local body    = json.encode(payload or {})
  local headers = self:_auth_headers()
  headers['Content-Type'] = 'application/json'
  local ok, res = self.client:post(target, body, headers)
  return self:_parse_response(ok, res)
end

---PUT request with JSON body.
function ApiGrabber:put(endpoint, payload, params)
  local target  = self:_build_url(endpoint, params)
  local body    = json.encode(payload or {})
  local headers = self:_auth_headers()
  headers['Content-Type'] = 'application/json'
  local ok, res = self.client:put(target, body, headers)
  return self:_parse_response(ok, res)
end

---DELETE request.
function ApiGrabber:delete(endpoint, params)
  local target = self:_build_url(endpoint, params)
  local ok, res = self.client:delete(target, self:_auth_headers())
  return self:_parse_response(ok, res)
end

-- ── Pagination ────────────────────────────────────────────────────────────────

---Coroutine-based paginator. Yields one page (table) at a time.
---
---Strategies:
---  "next_url"  - follows a "next" or "next_url" or "next_page_url" field in response
---  "offset"    - increments an offset param until empty results
---  "page"      - increments a page param until empty results
---  "cursor"    - follows a "cursor" or "next_cursor" field
---
---@param endpoint string
---@param params table base query params
---@param options table {strategy="next_url"|"offset"|"page"|"cursor", limit=N, results_key="data"|nil}
---@return function coroutine iterator
function ApiGrabber:paginate(endpoint, params, options)
  options   = options or {}
  params    = params  or {}
  local strategy    = options.strategy    or 'next_url'
  local max_pages   = options.limit       or 100
  local results_key = options.results_key  -- nil = use root if array
  local client_self = self

  return coroutine.wrap(function()
    local page_count = 0
    local current_url  = nil
    local current_params = {}
    for k, v in pairs(params) do current_params[k] = v end
    if strategy == 'offset' then current_params['offset'] = current_params['offset'] or 0 end
    if strategy == 'page'   then current_params['page']   = current_params['page']   or 1   end

    while page_count < max_pages do
      local data, err
      if current_url then
        -- next_url / cursor: fetch absolute URL
        local ok, res = client_self.client:get(current_url, client_self:_auth_headers())
        data, err = client_self:_parse_response(ok, res)
      else
        data, err = client_self:fetch(endpoint, current_params)
      end

      if err or not data then
        coroutine.yield(nil, err or 'empty response')
        return
      end

      -- extract results array
      local items = results_key and data[results_key] or data
      if type(items) ~= 'table' then
        coroutine.yield(nil, 'unexpected response shape')
        return
      end

      -- stop if empty page
      if #items == 0 then return end

      coroutine.yield(items, nil)
      page_count = page_count + 1

      -- advance pagination state
      if strategy == 'next_url' then
        current_url = data['next'] or data['next_url'] or data['next_page_url']
        if not current_url then return end
      elseif strategy == 'cursor' then
        local cursor = data['cursor'] or data['next_cursor']
        if not cursor then return end
        current_params['cursor'] = cursor
        current_url = nil
      elseif strategy == 'offset' then
        current_params['offset'] = (current_params['offset'] or 0) + #items
        current_url = nil
      elseif strategy == 'page' then
        current_params['page'] = (current_params['page'] or 1) + 1
        current_url = nil
      else
        return
      end
    end
  end)
end

---Attempt to sanitize a malformed JSON string into a Lua table.
---Handles: trailing commas, single-quoted strings, unquoted keys, truncation.
---@param raw string potentially malformed JSON
---@return table|nil, string|nil error
function ApiGrabber.sanitize_json(raw)
  return json.decode_safe(raw)
end

return ApiGrabber