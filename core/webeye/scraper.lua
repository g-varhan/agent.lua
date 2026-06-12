-- agent.lua / core/webeye/scraper.lua
-- HTML parsing, DOM extraction, text cleaning for LLM context windows
-- Compatibility: Lua 5.1+, LuaJIT 2.1+, Lua 5.4, Pluto
-- No external dependencies

local scraper = {}

-- ── Internal helpers ──────────────────────────────────────────────────────────

-- Case-insensitive tag pattern builder
local function tag_pattern(tag)
  local p = ''
  for i = 1, #tag do
    local c = tag:sub(i, i)
    p = p .. '[' .. c:lower() .. c:upper() .. ']'
  end
  return p
end

-- Remove all occurrences of a paired tag and its content
local function remove_tag_block(html, tag)
  local p = tag_pattern(tag)
  -- handles multiline content
  html = html:gsub('<' .. p .. '[^>]*>.-</' .. p .. '%s*>', ' ')
  -- self-closing / remaining open tags
  html = html:gsub('<' .. p .. '[^>]*/>', ' ')
  return html
end

-- ── Core functions ────────────────────────────────────────────────────────────

---Remove all HTML tags, leaving only text content.
---@param html string
---@return string plain text
function scraper.strip_tags(html)
  if type(html) ~= 'string' then return '' end
  -- replace block tags with newlines for readability
  html = html:gsub('<[bB][rR]%s*/?>', '\n')
  html = html:gsub('</?[pP][^>]*>', '\n')
  html = html:gsub('</?[dD][iI][vV][^>]*>', '\n')
  html = html:gsub('</?[lL][iI][^>]*>', '\n- ')
  html = html:gsub('</?[hH]%d[^>]*>', '\n')
  html = html:gsub('</?[tT][rR][^>]*>', '\n')
  html = html:gsub('</?[tT][dD][^>]*>', '\t')
  html = html:gsub('</?[tT][hH][^>]*>', '\t')
  -- remove all remaining tags
  html = html:gsub('<[^>]+>', '')
  -- decode common HTML entities
  html = html:gsub('&amp;',  '&')
  html = html:gsub('&lt;',   '<')
  html = html:gsub('&gt;',   '>')
  html = html:gsub('&quot;', '"')
  html = html:gsub('&apos;', "'")
  html = html:gsub('&#(%d+);', function(n)
    local cp = tonumber(n)
    if cp and cp < 128 then return string.char(cp) end
    return ''
  end)
  html = html:gsub('&[%a%d]+;', ' ')
  return html
end

---Remove noise elements: script, style, noscript, comments, iframes.
---@param html string
---@return string cleaned html
function scraper.strip_noise(html)
  if type(html) ~= 'string' then return '' end
  -- HTML comments (including multiline)
  html = html:gsub('<!%-%-.-%-%->', ' ')
  -- noisy block tags
  for _, tag in ipairs({'script', 'style', 'noscript', 'iframe', 'svg', 'canvas', 'video', 'audio'}) do
    html = remove_tag_block(html, tag)
  end
  return html
end

---Full pipeline: strip noise → strip tags → normalize whitespace.
---Returns text optimised for LLM context window injection.
---@param html string
---@return string clean text
function scraper.extract_text(html)
  if type(html) ~= 'string' then return '' end
  local text = scraper.strip_noise(html)
  text = scraper.strip_tags(text)
  -- remove literal angle brackets that may come from decoded entities
  text = text:gsub('<', ''):gsub('>', '')
  -- collapse whitespace runs
  text = text:gsub('\t', ' ')
  text = text:gsub(' +', ' ')
  text = text:gsub('\n +', '\n')
  text = text:gsub(' +\n', '\n')
  text = text:gsub('\n\n+', '\n\n')
  text = text:match('^%s*(.-)%s*$') or text  -- trim
  return text
end

---Extract all hyperlinks from HTML.
---@param html string
---@param base_url string optional base URL for resolving relative links
---@return table array of {text=string, href=string}
function scraper.extract_links(html, base_url)
  if type(html) ~= 'string' then return {} end
  local links = {}
  local seen   = {}
  -- match <a ...> tags
  for tag_content, inner in html:gmatch('<[aA](%s[^>]*)>(.-)</%s*[aA]%s*>') do
    local href = tag_content:match('[hH][rR][eE][fF]%s*=%s*"([^"]*)"')
              or tag_content:match("[hH][rR][eE][fF]%s*=%s*'([^']*)'")
              or tag_content:match('[hH][rR][eE][fF]%s*=%s*(%S+)')
    if href and href ~= '' and href:sub(1,1) ~= '#' then
      -- basic relative → absolute resolution
      if base_url and href:sub(1,4) ~= 'http' and href:sub(1,2) ~= '//' then
        local base = base_url:match('(https?://[^/]+)')
        if base then href = base .. '/' .. href:gsub('^/', '') end
      elseif href:sub(1,2) == '//' then
        local scheme = (base_url or 'https'):match('^(https?)')
        href = (scheme or 'https') .. ':' .. href
      end
      if not seen[href] then
        seen[href] = true
        local text = scraper.extract_text(inner):match('^%s*(.-)%s*$') or ''
        links[#links+1] = {text = text, href = href}
      end
    end
  end
  return links
end

---Extract all HTML tables as 2D arrays.
---@param html string
---@return table array of tables, each table is array of row arrays
function scraper.extract_tables(html)
  if type(html) ~= 'string' then return {} end
  local tables = {}
  for table_html in html:gmatch('<[tT][aA][bB][lL][eE][^>]*>(.-)</%s*[tT][aA][bB][lL][eE]%s*>') do
    local tbl = {}
    for row_html in table_html:gmatch('<[tT][rR][^>]*>(.-)</%s*[tT][rR]%s*>') do
      local row = {}
      for cell_html in row_html:gmatch('<[tT][dDhH][^>]*>(.-)</%s*[tT][dDhH]%s*>') do
        row[#row+1] = scraper.extract_text(cell_html)
      end
      if #row > 0 then tbl[#tbl+1] = row end
    end
    if #tbl > 0 then tables[#tables+1] = tbl end
  end
  return tables
end

---Extract <meta> tags including OpenGraph and Twitter card data.
---@param html string
---@return table {name_or_property -> content}
function scraper.extract_meta(html)
  if type(html) ~= 'string' then return {} end
  local meta = {}
  for tag in html:gmatch('<[mM][eE][tT][aA]%s[^>]+>') do
    local name     = tag:match('[nN][aA][mM][eE]%s*=%s*"([^"]*)"')
                  or tag:match("[nN][aA][mM][eE]%s*=%s*'([^']*)'")
    local property = tag:match('[pP][rR][oO][pP][eE][rR][tT][yY]%s*=%s*"([^"]*)"')
                  or tag:match("[pP][rR][oO][pP][eE][rR][tT][yY]%s*=%s*'([^']*)'")
    local content  = tag:match('[cC][oO][nN][tT][eE][nN][tT]%s*=%s*"([^"]*)"')
                  or tag:match("[cC][oO][nN][tT][eE][nN][tT]%s*=%s*'([^']*)'")
    local key = property or name
    if key and content then
      meta[key] = content
    end
  end
  return meta
end

---Extract JSON-LD script blocks.
---@param html string
---@return table array of raw JSON-LD strings
function scraper.extract_json_ld(html)
  if type(html) ~= 'string' then return {} end
  local blocks = {}
  for block in html:gmatch('<[sS][cC][rR][iI][pP][tT]%s[^>]*[tT][yY][pP][eE]%s*=%s*"application/ld%+json"[^>]*>(.-)</%s*[sS][cC][rR][iI][pP][tT]%s*>') do
    blocks[#blocks+1] = block:match('^%s*(.-)%s*$')
  end
  return blocks
end

---Extract the page title.
---@param html string
---@return string title or empty string
function scraper.extract_title(html)
  if type(html) ~= 'string' then return '' end
  local title = html:match('<[tT][iI][tT][lL][eE][^>]*>(.-)</%s*[tT][iI][tT][lL][eE]%s*>')
  if title then return scraper.extract_text(title) end
  -- fallback: og:title
  local meta = scraper.extract_meta(html)
  return meta['og:title'] or meta['twitter:title'] or ''
end

---Extract all image src attributes.
---@param html string
---@return table array of {src=string, alt=string}
function scraper.extract_images(html)
  if type(html) ~= 'string' then return {} end
  local images = {}
  for tag in html:gmatch('<[iI][mM][gG]%s[^>]+>') do
    local src = tag:match('[sS][rR][cC]%s*=%s*"([^"]*)"')
             or tag:match("[sS][rR][cC]%s*=%s*'([^']*)'")
    local alt = tag:match('[aA][lL][tT]%s*=%s*"([^"]*)"')
             or tag:match("[aA][lL][tT]%s*=%s*'([^']*)'") or ''
    if src and src ~= '' then
      images[#images+1] = {src = src, alt = alt}
    end
  end
  return images
end

---Truncate text to approximately max_chars, breaking on word boundary.
---Useful for fitting scraped content into LLM context budgets.
---@param text string
---@param max_chars number
---@return string truncated text
function scraper.truncate(text, max_chars)
  if type(text) ~= 'string' then return '' end
  max_chars = max_chars or 4000
  if #text <= max_chars then return text end
  local cut = text:sub(1, max_chars)
  -- back up to last word boundary
  local last_space = cut:match('.*()%s')
  if last_space and last_space > max_chars * 0.8 then
    cut = cut:sub(1, last_space - 1)
  end
  return cut .. '...[truncated]'
end

return scraper