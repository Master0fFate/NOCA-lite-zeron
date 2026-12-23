-- Shared between the headless service and the local window. The service only
-- issues one-use claims. The button callback is the sole writer to NOCA.
local routes = require("./routes")
local M = {}

function M.same(a, b)
    if a == b then return true end
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    for k,v in pairs(a) do if not M.same(v,b[k]) then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
end

function M.copy(a)
    if type(a) ~= "table" then return a end
    local out = {}
    for k,v in pairs(a) do out[k] = M.copy(v) end
    return out
end

local function only(a, allowed)
    for k in pairs(a) do if not allowed[k] then return false end end
    return true
end
M.only = only

function M.parse(input, write)
    if type(input) ~= "table" or not routes.valid_target(input.sandbox) then
        return nil,"Select a Lite sandbox on this device."
    end
    local a = table.clone(input)
    a.sandbox, a.session_id = nil, nil
    if a.controller == "session" then
        local start, create = a.action == "start", a.action == "create"
        if not write or not (start or create or a.action == "end")
            or not only(a,{controller=true,action=true,new_session_id=start})
            or (a.new_session_id ~= nil and not routes.valid_target(a.new_session_id))
            or ((start or create) and input.session_id ~= nil) then
            return nil,"Invalid session operation."
        end
        if create and not routes.valid_name(input.sandbox) then
            return nil,"Use up to 19 lowercase letters, digits or internal hyphens."
        end
        if start or create then return a end
    else
        local valid, why = routes.validate(a)
        if not valid then return nil,why end
        if routes.mutating(a) ~= write then return nil,"Use the correct read or review operation." end
        for _,value in pairs(a) do
            if type(value) == "string" and write then
                if routes.redact(value) ~= value then
                    return nil,"Remove credentials from the request. NOCA may record request arguments."
                end
                -- Reject hidden controls that could obscure the reviewed command.
                if value:find("[%z\1-\8\11-\31\127]") or value:find("[\226][\128][\170-\174]")
                    or value:find("[\226][\129][\166-\169]") then
                    return nil,"The request contains hidden control characters."
                end
            end
        end
    end
    if not routes.valid_target(input.session_id) then return nil,"A valid Lite session ID is required." end
    return a
end

function M.check(s,a,now)
    if a.controller == "session" and a.action == "create" then
        if not s.installed then return "Check NOCA before creating a sandbox." end
        return nil
    end
    if not s.ready or not s.target then return "Refresh and select a linked Lite sandbox." end
    if a.controller ~= "session" and not s.capabilities[a.controller.."."..a.action] then
        return "This action is unavailable on the selected sandbox."
    end
    if a.controller == "computer" and a.action ~= "capture" then
        local o=s.observation
        if not o or a.state_id ~= o.state_id or now >= o.expires then
            return "The desktop observation expired or changed. Capture again."
        end
        if a.x and (a.x >= o.width or a.y >= o.height) then return "Outside the captured desktop." end
    elseif a.controller == "browser" and (a.index or a.target_id) then
        local b=s.browser
        if not b or s.browser_session_id ~= a.browser_session_id or now >= b.expires
            or (a.index and not table.find(b.indices or {},a.index))
            or (a.target_id and not table.find(b.tabs or {},a.target_id)) then
            return "Inspect the browser again and use an observed tab or element."
        end
    end
    return nil
end

-- Construct a new request solely from the typed, frozen-at-review payload.
function M.execute(client,p,now)
    local args = M.copy(p.args)
    args.sandbox, args.session_id = p.sandbox, p.session_id
    local a,err=M.parse(args,true)
    if not a or a.action~=p.action or a.controller~=p.controller or now>=p.expires then
        return {ok=false,code="expired",error=err or "Review expired. Make a new request."}
    end
    if a.controller=="session" then
        if a.action=="start" then return client.start(p.sandbox,p.timeout,a.new_session_id) end
        if a.action=="create" then return client.create(p.sandbox,p.timeout) end
        return client.finish(p.sandbox,p.session_id,p.timeout)
    end
    return client.send(p.sandbox,p.session_id,a,p.timeout)
end
return M
