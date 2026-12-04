-- sst: post-step

-- Card Receipt: Silverstack Lab post step
-- ========================================
-- Add this as a Lua Script post step on your offload (Offload Wizard > Post Steps >
-- Add Post Step > Lua Script). When the offload finishes successfully it tells the
-- Card Receipt app which roll folders were written. Card Receipt reads those rolls'
-- ASC MHL files to work out which card they came from, and if that card is still
-- mounted it runs the pre-erase check straight away.
--
-- It only sends a message to Card Receipt (via `open -g cardreceipt://...`).
-- It doesn't change, move or delete anything.

local MAX_FOLDERS = 40

-- Percent-encode everything except unreserved characters and "/".
local function urlencode(s)
  return (tostring(s):gsub("[^%w%-%._~/]", function(c)
    return string.format("%%%02X", string.byte(c))
  end))
end

local function parentFolder(p)
  return p:match("^(.*)/[^/]+/?$") or p
end

function onFinish(assets, resources, workingPath, success) -- ([Asset], [FileResource], String, Bool) -> (String, ...)
  if success == false then
    return
  end

  local seen, query = {}, {}
  local function add(folder)
    if type(folder) == "string" and folder ~= "" and not seen[folder] and #query < MAX_FOLDERS then
      seen[folder] = true
      table.insert(query, "path=" .. urlencode(folder))
    end
  end

  for _, r in ipairs(resources or {}) do
    local ok, p = pcall(function() return r:getPath() end)
    if ok and type(p) == "string" then
      add(parentFolder(p))
    end
  end
  if type(workingPath) == "string" then
    add(workingPath)
  end

  local url = "cardreceipt://offload-finished"
  if #query > 0 then
    url = url .. "?" .. table.concat(query, "&")
  end
  -- urlencode() leaves no quote characters, so single-quoting is safe.
  os.execute("/usr/bin/open -g '" .. url .. "'")
end
