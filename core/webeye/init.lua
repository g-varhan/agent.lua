-- agent.lua / core/webeye/init.lua
-- Webeye: the agent's primary window to the external world
-- Compatibility: Lua 5.1+, LuaJIT 2.1+, Lua 5.4, Pluto

local webeye = {
  _VERSION     = '0.1.0',
  _DESCRIPTION = 'Webeye - HTTP, scraping, and API ingestion for agent.lua',
}

webeye.Client     = require('core.webeye.client')
webeye.Scraper    = require('core.webeye.scraper')
webeye.ApiGrabber = require('core.webeye.api_grabber')

-- Convenience: expose scraper functions directly on webeye table
local s = webeye.Scraper
webeye.strip_tags    = s.strip_tags
webeye.strip_noise   = s.strip_noise
webeye.extract_text  = s.extract_text
webeye.extract_links = s.extract_links
webeye.extract_meta  = s.extract_meta
webeye.extract_tables = s.extract_tables
webeye.extract_images = s.extract_images
webeye.truncate      = s.truncate

---Convenience: create a new HTTP client.
function webeye.new_client(opts)
  return webeye.Client.new(opts)
end

---Convenience: create a new API grabber.
function webeye.new_api(base_url, auth, opts)
  return webeye.ApiGrabber.new(base_url, auth, opts)
end

return webeye