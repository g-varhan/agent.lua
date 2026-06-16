-- agent.lua / core/webeye/client.lua
-- Resilient HTTP client with retry, cookie jar, UA rotation, coroutine pool
-- Compatibility: Lua 5.1+, LuaJIT 2.1+, Lua 5.4, Pluto
-- Requires: luasocket (socket.http, socket.url, ltn12)

local socket_ok, http   = pcall(require, 'socket.http')
local ltn12_ok,  ltn12  = pcall(require, 'ltn12')
local url_ok,    url_mod = pcall(require, 'socket.url')
local https_ok,  https  = pcall(require, 'ssl.https')

if not socket_ok then
  -- Stub for environments without luasocket (tests can replace send_request)
  http = nil
end

local WebyeClient = {}
WebyeClient.__index = WebyeClient

-- Default user-agent pool
local DEFAULT_UA = {
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/124.0 Safari/537.36',
  'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Safari/605.1.15',
  'Mozilla/5.0 (X11; Linux x86_64; rv:125.0) Gecko/20100101 Firefox/125.0',
  'Mozilla/5.0 (iPhone; CPU iPhone OS 17_4 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148',
}

-- ── Constructor ───────────────────────────────────────────────────────────────

---Create a new WebyeClient instance.
---@param opts table options: timeout, max_retries, user_agents, proxy_list
function WebyeClient.new(opts)
  opts = opts or {}
  local self = setmetatable({}, WebyeClient)
  self.timeout     = opts.timeout     or 15
  self.max_retries = opts.max_retries or 3
  self.user_agents = opts.user_agents or DEFAULT_UA
  self.proxy_list  = opts.proxy_list  or {}
  self._ua_index   = 1
  self._proxy_index = 1
  self._cookies    = {}  -- domain -> {name=value}
  return self
end

-- ── Internal helpers ──────────────────────────────────────────────────────────

function WebyeClient:_next_ua()
  local ua = self.user_agents[self._ua_index]
  self._ua_index = (self._ua_index % #self.user_agents) + 1
  return ua
end

function WebyeClient:_next_proxy()
  if #self.proxy_list == 0 then return nil end
  local p = self.proxy_list[self._proxy_index]
  self._proxy_index = (self._proxy_index % #self.proxy_list) + 1
  return p
end

-- Extract host from url string
local function host_from_url(u)
  if url_ok then
    local parsed = url_mod.parse(u)
    return parsed and parsed.host or u
  end
  return u:match('https?://([^/]+)') or u
end

function WebyeClient:_load_cookies(host, headers)
  local jar = self._cookies[host]
  if not jar then return end
  local parts = {}
  for name, value in pairs(jar) do
    parts[#parts+1] = name .. '=' .. value
  end
  if #parts > 0 then
    headers['Cookie'] = table.concat(parts, '; ')
  end
end

function WebyeClient:_save_cookies(host, response_headers)
  if not response_headers then return end
  -- luasocket gives set-cookie as lowercase
  local sc = response_headers['set-cookie']
  if not sc then return end
  if not self._cookies[host] then self._cookies[host] = {} end
  -- handle multiple cookies (may be table or string)
  local cookies = type(sc) == 'table' and sc or {sc}
  for _, cookie_str in ipairs(cookies) do
    local name, value = cookie_str:match('^([^=]+)=([^;]*)')
    if name then
      self._cookies[host][name:match('^%s*(.-)%s*$')] = value
    end
  end
end

-- ── Core send ─────────────────────────────────────────────────────────────────

-- Replaceable for testing
function WebyeClient:_send(method, target_url, headers, body)
  if not http then
    return nil, 'luasocket not available'
  end
  local sink_table = {}
  local req = {
    url     = target_url,
    method  = method,
    headers = headers,
    sink    = ltn12_ok and ltn12.sink.table(sink_table) or nil,
    source  = body and (ltn12_ok and ltn12.source.string(body) or nil) or nil,
  }
  if body then
    headers['content-length'] = tostring(#body)
  end

  -- choose http vs https
  local driver = (target_url:sub(1,5) == 'https' and https_ok) and https or http
  if not driver then return nil, 'https requested but luasec not available' end

  driver.TIMEOUT = self.timeout
  local code, status, resp_headers
  local ok, err = pcall(function()
    _, code, resp_headers, status = driver.request(req)
  end)
  if not ok then return nil, tostring(err) end
  return {
    status  = code,
    headers = resp_headers or {},
    body    = table.concat(sink_table),
  }
end

-- ── Retry logic ───────────────────────────────────────────────────────────────

local RETRY_STATUSES = {[429]=true, [500]=true, [502]=true, [503]=true, [504]=true}

function WebyeClient:_request(method, target_url, extra_headers, body)
  extra_headers = extra_headers or {}
  local host    = host_from_url(target_url)
  local attempt = 0
  local last_err

  while attempt < self.max_retries do
    attempt = attempt + 1

    local headers = {
      ['User-Agent'] = self:_next_ua(),
      ['Accept']     = '*/*',
    }
    -- merge caller headers
    for k, v in pairs(extra_headers) do headers[k] = v end
    self:_load_cookies(host, headers)

    local res, err = self:_send(method, target_url, headers, body)
    if not res then
      last_err = err or 'request failed'
    elseif RETRY_STATUSES[res.status] then
      last_err = 'HTTP ' .. tostring(res.status)
      -- exponential backoff: 1s, 2s, 4s
      local wait = 2 ^ (attempt - 1)
      os.execute('sleep ' .. wait)  -- blocking; acceptable for retry path
    else
      self:_save_cookies(host, res.headers)
      return true, res
    end
  end
  return false, last_err or 'max retries exceeded'
end

-- ── Public API ────────────────────────────────────────────────────────────────

---HTTP GET
---@param target_url string
---@param headers table optional extra headers
---@return boolean ok, table|string result_or_error
function WebyeClient:get(target_url, headers)
  return self:_request('GET', target_url, headers)
end

---HTTP POST
---@param target_url string
---@param body string request body
---@param headers table optional extra headers
---@return boolean ok, table|string result_or_error
function WebyeClient:post(target_url, body, headers)
  headers = headers or {}
  if not headers['Content-Type'] then
    headers['Content-Type'] = 'application/json'
  end
  return self:_request('POST', target_url, headers, body)
end

---HTTP PUT
function WebyeClient:put(target_url, body, headers)
  headers = headers or {}
  if not headers['Content-Type'] then
    headers['Content-Type'] = 'application/json'
  end
  return self:_request('PUT', target_url, headers, body)
end

---HTTP DELETE
function WebyeClient:delete(target_url, headers)
  return self:_request('DELETE', target_url, headers)
end

-- ── Coroutine pool dispatcher ─────────────────────────────────────────────────

---Execute multiple HTTP requests concurrently using coroutines.
---@param requests table array of {url, method, body, headers}
---@param concurrency number max simultaneous in-flight (default 10)
---@return table results array of {ok, result} in same order as input
function WebyeClient:pool_dispatch(requests, concurrency)
  concurrency = concurrency or 10
  local results = {}
  local total   = #requests
  if total == 0 then return results end

  -- Pending queue of indices
  local pending = {}
  for i = 1, total do
    pending[i] = i
  end

  -- Create all coroutines upfront
  local coros = {}
  for i, req in ipairs(requests) do
    coros[i] = coroutine.create(function()
      local method  = (req.method or 'GET'):upper()
      local ok, res = self:_request(method, req.url, req.headers, req.body)
      coroutine.yield(i, ok, res)
    end)
  end

  -- Maintain an active queue capped at concurrency
  local active = {}
  local function fill_active()
    while #active < concurrency and #pending > 0 do
      local idx = table.remove(pending, 1)
      active[#active+1] = { idx = idx, co = coros[idx] }
    end
  end

  fill_active()

  -- Resume each active coroutine once per outer loop tick
  while #active > 0 do
    local next_active = {}
    for _, item in ipairs(active) do
      local co = item.co
      local idx = item.idx
      
      local ok_co, yielded_idx, req_ok, res = coroutine.resume(co)
      if not ok_co then
        -- Coroutine crashed
        results[idx] = {ok = false, result = tostring(yielded_idx or "coroutine crashed")}
        fill_active() -- try to pull next to fill space
      else
        if yielded_idx then
          results[yielded_idx] = {ok = req_ok, result = res}
          -- done, do not reschedule this coroutine
        else
          -- If it did not yield results but is dead, finalize the results index
          if coroutine.status(co) == 'dead' then
            if not results[idx] then
              results[idx] = {ok = false, result = "coroutine exited without yielding results"}
            end
          else
            -- Still active (yielded intermediate state), keep it
            next_active[#next_active+1] = item
          end
        end
      end
    end
    
    -- Re-populate active with new coroutines up to concurrency limit
    active = next_active
    fill_active()
  end

  -- Guarantee: #results == #requests always
  for i = 1, total do
    if not results[i] then
      results[i] = {ok = false, result = "request was not completed"}
    end
  end

  return results
end

return WebyeClient