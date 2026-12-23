-- Controller request shapes verified against NVIDIA/NOCA v0.0.1 (9f8e546).
-- Never use a path, method, or mutating flag supplied by a caller.
local M = {}

-- A controller response is untrusted. Keep output bounded, drop private key
-- material as a unit and mask common credential assignments in text/URLs.
function M.redact(value, limit)
    if type(value) ~= "string" then return nil end
    local clipped = #value > (limit or 32768)
    if clipped then
        local n = limit or 32768
        while n > 0 and value:byte(n+1) >= 128 and value:byte(n+1) < 192 do n -= 1 end
        value = value:sub(1,n)
    end
    local low = value:lower()
    if low:find("private key",1,true) or low:find("-----begin",1,true) then return "[key material redacted]" end
    local result = value:gsub("([Hh][Tt][Tt][Pp][Ss]?://)[^/@%s]+@", "%1[redacted]@")
    result = result:gsub("[Bb][Ee][Aa][Rr][Ee][Rr]%s+[^%s,;]+", "Bearer [redacted]")
    result = result:gsub("([^\r\n]+)", function(line)
        local lower = line:lower()
        for _, name in ipairs({"authorization","cookie","token","password","passwd","secret","api[_%-]?key","private[_%-]?key"}) do
            if lower:find(name .. "[\"']?%s*[:=]") then return "[credential redacted]" end
        end
        return line
    end)
    return if clipped then result .. "\n[truncated]" else result
end

local function stringOf(v, maxLength, allowEmpty)
    return type(v) == "string" and (#v > 0 or allowEmpty == true)
        and #v <= maxLength and not string.find(v, "%z") and utf8.len(v) ~= nil
end

function M.valid_target(v)
    return stringOf(v, 128) and v:match("^[%w][%w%._%-]*$") ~= nil
end

function M.valid_name(v)
    return stringOf(v, 19) and not v:find("[^a-z0-9%-]") and v:sub(1,1) ~= "-" and v:sub(-1) ~= "-"
end

function M.valid_id(v)
    return stringOf(v, 128) and v:match("^[%w][%w%._:%-]*$") ~= nil
end

local function checkUrl(url)
    if not stringOf(url, 2048) or url:find("[%s%c\\]") then return false end
    local host = url:match("^https?://([^/%?#]+)")
    return host ~= nil and not host:find("[@%%]") and not host:match("^:")
end

local function checkPath(path)
    if not stringOf(path, 2048) or path:find("%c") then return false end
    local normalized = path:lower():gsub("\\", "/")
    if normalized:match("^//") or normalized:match("^/proc/") or normalized:match("^/dev/") then return false end
    for part in normalized:gmatch("[^/]+") do
        if part:match("^%.%.[%. ]*$") or part == ".noca" or part == ".ssh" or part == ".gnupg"
            or part == ".aws" or part == ".netrc" or part == ".env" or part:match("%.pem$") or part:match("%.key$") then
            return false
        end
    end
    return true
end

local function numberIn(x, low, high)
    return type(x) == "number" and x >= low and x <= high and x % 1 == 0
end

local function key(s)
    -- Hotkey entries are nested, so check each string before review.
    return stringOf(s, 64) and not s:find("%c") and M.redact(s) == s
        and not s:find("[\226][\128][\170-\174]") and not s:find("[\226][\129][\166-\169]")
end

local function keys(v)
    if type(v) ~= "table" or #v == 0 or #v > 8 then return false end
    for k,item in pairs(v) do
        if not numberIn(k,1,#v) or not key(item) then return false end
    end
    for i=1,#v do if v[i] == nil then return false end end
    return true
end

local function pixel(n) return numberIn(n, 0, 65535) end
local function words(s) return stringOf(s, 4096) end

function M.valid_state(v: any)
    return stringOf(v,128) and #v >= 10 and v:match("^state_[%w_%-]+$") ~= nil
end

local fields = {
    x = pixel, y = pixel, text = words, key = key, keys = keys,
    state_id = M.valid_state,
    direction = function(v) return v == "up" or v == "down" or v == "left" or v == "right" end,
    button = function(v) return v == "left" or v == "right" or v == "middle" end,
    amount = function(v) return numberIn(v, 1, 10000) end,
    browser_session_id = M.valid_id, target_id = M.valid_id, url = checkUrl,
    index = function(v) return numberIn(v,0,2147483647) end,
    operation_id = M.valid_id, path = checkPath, content = function(v) return stringOf(v, 16384, true) end,
    command = function(v) return words(v) and v:find("%S") ~= nil end,
}

local function route(method,path,mutating,required,optional)
    local args = {}
    for arg in required:gmatch("%S+") do args[arg] = "required" end
    if optional then args[optional] = "optional" end
    return {method=method, path=path, mutating=mutating, args=args}
end

local allow = {
    computer = {
        capture = route("GET","/screenshot/",false,""),
        click = route("POST","/mouse/click",true,"state_id x y","button"),
        move = route("POST","/mouse/moveTo",true,"state_id x y"),
        scroll = route("POST","/mouse/scroll",true,"state_id x y direction amount"),
        type = route("POST","/keyboard/type",true,"state_id text"),
        key = route("POST","/keyboard/keyPress",true,"state_id key"),
        hotkey = route("POST","/keyboard/hotkey",true,"state_id keys"),
    },
    browser = {
        list = route("GET","/session/list",false,""),
        initiate = route("POST","/session/initiate",true,""),
        cleanup = route("POST","/session/cleanup",true,"browser_session_id"),
        state = route("POST","/state/get_current_state",false,"browser_session_id"),
        navigate = route("POST","/navigation/go_to_url",true,"browser_session_id url"),
        refresh = route("POST","/navigation/refresh",true,"browser_session_id"),
        back = route("POST","/navigation/go_back",true,"browser_session_id"),
        open_tab = route("POST","/navigation/create_new_tab",true,"browser_session_id","url"),
        switch_tab = route("POST","/navigation/switch_tab",true,"browser_session_id target_id"),
        close_tab = route("POST","/navigation/close_tab",true,"browser_session_id target_id"),
        click = route("POST","/interaction/click_element",true,"browser_session_id index"),
        input = route("POST","/interaction/input_text",true,"browser_session_id index text"),
    },
    terminal = {
        cwd = route("GET","/command/working-directory",false,""),
        read = route("POST","/file/read",false,"path"),
        exists = route("POST","/file/exists",false,"path"),
        write = route("POST","/file/write",true,"path content"),
        execute = route("POST","/command/execute",true,"command"),
        execute_async = route("POST","/command/execute-async",true,"command"),
        operation = route("GET","/operation/{operation_id}",false,"operation_id"),
        cancel = route("DELETE","/operation/{operation_id}",true,"operation_id"),
    },
}

local function lookup(a)
    if type(a) ~= "table" then return nil end
    local controller = allow[a.controller]
    return controller and controller[a.action]
end

function M.validate(a)
    local spec = lookup(a)
    if not spec then return false, "Unsupported controller or action." end
    for k in pairs(a) do
        if k ~= "controller" and k ~= "action" and not spec.args[k] then
            return false, "Unexpected action field. Consult the tool schema."
        end
    end
    for k,required in pairs(spec.args) do
        if (required == "required" or a[k] ~= nil) and not fields[k](a[k]) then
            if k == "url" then return false, "Use a full HTTP or HTTPS URL without embedded credentials." end
            if k == "path" then return false, "Use a file path without parent traversal or credential files." end
            return false, "Missing or invalid " .. k .. "."
        end
    end
    return true
end

function M.mutating(a)
    local spec = lookup(a)
    -- Unrecognized operations must never travel down the read-only path.
    return spec == nil or spec.mutating
end

function M.catalog(catalog)
    local result = {}
    if type(catalog) ~= "table" or type(catalog.tools) ~= "table" then return result end
    for _,v in ipairs(catalog.tools) do
        if type(v) == "table" and allow[v.service] and v.available == true then
            for key, spec in pairs(allow[v.service]) do
                if spec.method == v.method and spec.path == v.path and spec.mutating == v.mutating then
                    result[v.service .. "." .. key] = true
                end
            end
        end
    end
    return result
end

function M.available(catalog, a)
    return lookup(a) ~= nil and M.catalog(catalog)[a.controller .. "." .. a.action] == true
end

-- Returns only fixed route metadata plus a new typed body. Each accepted field
-- is copied explicitly, so no user input can select a route or add flags.
function M.build(a, timeout)
    local ok, err = M.validate(a)
    if not ok then return nil,err end
    local spec, body = lookup(a), nil
    local path = spec.path
    if a.operation_id then path = path:gsub("{operation_id}",a.operation_id) end
    if spec.method == "POST" then
        if a.controller == "computer" then
            local target = if a.x ~= nil then {point={space="capture_px",x=a.x,y=a.y}} else {focused=true}
            body = {state_id=a.state_id,target=target,button=a.button,amount=a.amount,direction=a.direction,
                text=a.text,key=a.key,keys=a.keys}
        elseif a.controller == "browser" then
            body = {session_id=a.browser_session_id,url=a.url,target_id=a.target_id,index=a.index,text=a.text}
        elseif a.command then
            body = {command=a.command,timeout=if a.action == "execute_async" then 300 else math.max(1,timeout-2)}
        else
            body = {path=a.path,content=a.content,encoding=if a.action == "exists" then nil else "utf-8"}
        end
    end
    return {method=spec.method,path=path,body=body,mutating=spec.mutating}
end

return M
