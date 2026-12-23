-- Native NOCA Lite CLI boundary. The caller owns selection, observation
-- freshness, approvals and the lock. No command in this module is retried.
local Routes = require("./routes")
local M = {valid_target = Routes.valid_target, redact = Routes.redact}
local clean = Routes.redact

local function fail(code, message)
    return {ok=false,code=code,error=message}
end

local function unknown(what)
    return fail("outcome_unknown", what .. " Inspect the target and session before retrying.")
end

local function seconds(n)
    return if type(n) == "number" and n == n then math.clamp(math.floor(n),5,120) else 30
end

local function number(n: any)
    if type(n) == "number" and n == n and math.abs(n) < math.huge then return n end
    return nil
end

local function id(v)
    return if Routes.valid_id(v) then v else nil
end

local function invalid()
    return fail("invalid_input","Enter a valid sandbox and session identifier.")
end

local function malformed(mutating)
    if mutating then return unknown("NOCA returned an incomplete or invalid response.") end
    return fail("invalid_response","NOCA returned an unexpected response. Check the CLI and sandbox versions.")
end

local reasons = {
    session_not_found = "No Lite session has been recorded.",
    no_running_session = "The Lite session ended. Refresh the session.",
    session_exists = "That session ID already exists. Choose a new ID.",
    session_running = "A Lite session is already running. Inspect the active session.",
    state_expired = "The observation expired. Capture a fresh screenshot.",
    state_not_found = "The observation is no longer available. Capture a fresh screenshot.",
    state_stale = "The desktop changed. Capture a fresh screenshot.",
    invalid_state = "The observation is invalid. Capture a fresh screenshot.",
    invalid_path = "NOCA rejected the controller path.",
    unknown_route = "This version of NOCA does not provide that route.",
    invalid_json = "NOCA rejected the request body.",
    invalid_request = "NOCA rejected the controller arguments.",
    missing_service_url = "The controller is not configured in this sandbox.",
    storage_busy = "The NOCA session store is busy.",
    service_timeout = "The controller timed out.",
    service_transport_error = "The controller connection failed. Check the target link and TLS configuration.",
    screenshot_unavailable = "The target did not return a screenshot. Check screen recording permissions.",
}

local function errorCode(e)
    local s = if type(e) == "table" then e.code else e
    if type(s) == "string" and reasons[s] then return s end
    return nil
end

local function rejected(code, mutating)
    if code and reasons[code] then
        if mutating and (code == "service_timeout" or code == "service_transport_error") then
            return unknown(reasons[code])
        end
        return fail(code,reasons[code])
    end
    if mutating then return unknown("NOCA did not confirm execution.") end
    return fail("cli_error","NOCA could not complete the request. Check the local gateway and sandbox.")
end

local function cliError(stderr, mutating)
    local raw = if type(stderr) == "string" then stderr:sub(1,2048) else ""
    local lower = raw:lower()
    if lower:find("unknown flag",1,true) or lower:find("unknown command",1,true)
        or lower:find("does not support lite",1,true) or lower:find("recreate required",1,true) then
        return fail("unsupported_version","Upgrade NOCA and check that the sandbox supports native Lite mode.")
    end
    if lower:find("not linked",1,true) then return fail("unlinked","Link this sandbox to a target in NOCA.") end
    if lower:find("requires a lite sandbox",1,true) then return fail("wrong_type","Select a Lite sandbox.") end
    return rejected(lower:match("noca%-agent:%s*([%w_]+)"),mutating)
end

local function sandboxRecord(s)
    if type(s) ~= "table" or not Routes.valid_target(s.id) then return nil end
    if s.interface ~= "lite" or s.agent == "noca (recreate required)"
        or (s.agent_runtime and s.agent_runtime ~= "native") then return nil end
    local linked = s.linked_vm
    if linked == "" then linked=nil end
    if linked ~= nil and (type(linked) ~= "string" or #linked > 200 or linked:find("%c")) then return nil end
    return {id=s.id,name=clean(s.name,128) or s.id,state=clean(s.state,64) or "unknown",
        interface="lite",linked_vm=linked,object_id=id(s.openshell_object_id)}
end

local function sessionData(d)
    if not Routes.valid_target(d.session_id) or not table.find({"running","interrupted","succeeded","failed"},d.status) then
        return nil
    end
    return {id=d.session_id,status=d.status,started_at=clean(d.started_at,64),ended_at=clean(d.ended_at,64),
        request_count=number(d.request_count),error_count=number(d.error_count)}
end

local function history(rows)
    local items = {}
    if type(rows) == "table" then
        for _, r in ipairs(rows) do
            if type(r) == "table" then
                local code = number(r.status_code)
                local failed = (type(r.error) == "string" and r.error ~= "") or (code ~= nil and (code < 200 or code >= 300))
                table.insert(items, {seq=number(r.seq),started_at=clean(r.started_at,64),duration_ms=number(r.duration_ms),
                    service=clean(r.service,32),method=clean(r.method,12),path=clean(r.path,200),
                    status_code=code,failed=failed,error=errorCode(r.error)})
                if #items == 50 then break end
            end
        end
    end
    return items
end

-- Decode only the PNG header to verify dimensions and cap allocation before
-- handing the base64 data over to ui.decode_image's native decoder.
local b64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function png(d)
    local s = d.screenshot
    if type(s) ~= "string" or #s < 44 or #s > 12000000 or #s%4 ~= 0 or s:sub(1,22) ~= "iVBORw0KGgoAAAANSUhEUg"
        or d.media_type ~= "image/png" then return false end
    local buf, rem, bits = {},0,0
    for i=1,32 do
        local n = b64:find(s:sub(i,i),1,true)
        if not n then return false end
        rem = 64*rem+n-1
        bits += 6
        if bits >= 8 then
            bits -= 8
            table.insert(buf,math.floor(rem/2^bits))
            rem %= 2^bits
        end
    end
    local function int(i) return ((buf[i]*256+buf[i+1])*256+buf[i+2])*256+buf[i+3] end
    local w,h = int(17),int(21)
    return w == d.width and h == d.height and w > 0 and h > 0 and w*h <= 33554432 and w <= 16384 and h <= 16384
end

local function browser(a,b,decode)
    if a.action == "initiate" then
        if not id(b.session_id) then return nil end
        return {session_id=b.session_id}
    end
    if a.action == "list" then
        if type(b.sessions) ~= "table" then return nil end
        local sessions = {}
        for _,session in ipairs(b.sessions) do
            if type(session) == "table" and id(session.session_id) then table.insert(sessions,session.session_id) end
            if #sessions >= 128 then break end
        end
        return {sessions=sessions}
    end
    local p = b.result
    if a.action ~= "state" then
        -- NOCA echoes the supplied input verbatim in its confirmation.
        if a.action == "input" and type(p) == "string" then return {result="Text entered."} end
        if type(p) == "string" then return {result=clean(p,2048)} end
        if type(p) ~= "table" then return nil end
        return {result=clean(p.message,2048),target_id=id(p.target_id) or id(p.switched_to_target_id)}
    end
    if type(p) == "string" then
        local ok,parsed = pcall(decode,p)
        if not ok then return nil end
        p = parsed
    end
    if type(p) ~= "table" or type(p.interactive_elements) ~= "string" then return nil end
    local text = clean(p.interactive_elements)
    local indices, tabs, seen = {},{},{}
    for line in text:gmatch("[^\n]+") do
        -- Browser-use 0.11.11 (Linux) and 0.9.1 (other platforms)
        -- distinguish new, scrollable and shadow-root elements by prefix.
        local element = line:gsub("^%s+", ""):gsub("^|SHADOW%(open%)|", ""):gsub("^|SHADOW%(closed%)|", "")
        element = element:gsub("^%*", ""):gsub("^|scroll element", ""):gsub("^|SCROLL", "")
        local match = element:match("^%[(%d+)%]%s*<")
        local index = if match then tonumber(match) else nil
        if index and index <= 2147483647 and not seen[index] then
            table.insert(indices,index)
            seen[index] = true
            if #indices == 1024 then break end
        end
    end
    if type(p.tabs) == "table" then
        for _,tab in ipairs(p.tabs) do
            if type(tab) == "table" and id(tab.target_id) then table.insert(tabs,tab.target_id) end
            if #tabs >= 128 then break end
        end
    end
    return {result=text,url=clean(p.url,2048),title=clean(p.title,512),indices=indices,tabs=tabs,current_target_id=id(p.current_target_id)}
end

local function computer(a,b)
    local data = b.data
    if b.ok ~= true or type(data) ~= "table" or type(data.results) ~= "table" or #data.results ~= 1
        or data.base_state_id ~= a.state_id then return nil, malformed(true) end
    local r = data.results[1]
    if type(r) ~= "table" or type(r.execution) ~= "table" then return nil,malformed(true) end
    local outcome = r.execution.status
    local cleanup = if type(r.cleanup) == "table" then r.cleanup.status else nil
    local code = errorCode(r.error)
    if outcome == "unknown" or (cleanup and cleanup ~= "completed" and cleanup ~= "not_needed") then
        return nil,unknown("The controller reported uncertain dispatch or cleanup.")
    end
    if code then return nil,rejected(code,true) end
    if outcome == "not_run" or outcome == "refused" or outcome == "not_dispatched" then
        return nil,fail("refused","The controller refused input. Capture the desktop again before another action.")
    end
    if outcome == "failed" or r.execution.provider_accepted == false or r.dispatched == false or r.error ~= nil
        or (type(r.verification) == "table" and r.verification.status == "failed") then
        return nil,fail("execution_failed","The controller reported failure. Check the desktop for partial effects.")
    end
    if outcome ~= "dispatched" or r.dispatched ~= true or r.admitted ~= true or r.grounded ~= true
        or not cleanup then return nil,malformed(true) end
    return {execution=outcome,cleanup=clean(cleanup,32),successor_state_id=id(r.successor_state_id)}
end

local function terminal(a,b)
    local t = if type(b.result) == "table" then b.result else b
    local data = {working_directory=clean(b.working_directory,2048) or clean(t.working_directory,2048),
        operation_id=id(b.operation_id),status=clean(b.status,64),output=clean(t.output),stdout=clean(t.stdout),stderr=clean(t.stderr),
        return_code=number(t.return_code),error=clean(t.error,512)}
    if a.operation_id and data.operation_id ~= nil and a.operation_id ~= data.operation_id then return nil end
    if a.action == "cancel" then
        if type(b.message) ~= "string" then return nil end
        data.status,data.operation_id = "cancelled",a.operation_id
    elseif a.action == "operation" or a.action == "execute_async" then
        if not data.operation_id or not data.status then return nil end
    elseif a.action == "cwd" then
        if not data.working_directory then return nil end
    elseif a.action == "exists" and t.success == true then
        if data.output ~= "True" and data.output ~= "False" then return nil end
        data.exists = data.output == "True"
    elseif type(t.success) ~= "boolean" and data.return_code == nil then return nil end
    return data
end

local function failed(b)
    return b.ok == false or b.success == false or type(b.error) == "table" or
        (type(b.error) == "string" and b.error ~= "") or (number(b.return_code) ~= nil and b.return_code ~= 0)
        or b.status == "failed" or b.status == "error" or b.status == "timeout"
end

local function controllerReply(a,sandbox,sid,d,spec,decode)
    local write = spec.mutating
    if d.session_id ~= sid then
        if write then return unknown("The running Lite session changed during execution.") end
        return fail("session_changed","The active Lite session changed. Refresh the session.")
    end
    if (d.service ~= nil and d.service ~= a.controller) or (d.method ~= nil and d.method ~= spec.method)
        or (d.path ~= nil and d.path ~= spec.path) or (d.mutating ~= nil and d.mutating ~= write) then return malformed(write) end
    local http, b = number(d.status_code),d.body
    if not http then return malformed(write) end
    local why = nil
    if type(b) == "table" then why = errorCode(b.error) or errorCode(b.detail) end
    local err, body
    if http < 200 or http >= 300 then
        if write and (http == 408 or http >= 500) then err = unknown("The controller returned HTTP " .. http .. ".")
        elseif why then err = rejected(why,write)
        elseif http == 404 and a.controller == "browser" and a.browser_session_id then
            err = fail("browser_not_found","Browser session or element unavailable. List sessions and refresh the page state.")
        else err = fail("http_error","Controller request failed with HTTP " .. http .. ".") end
    elseif type(b) ~= "table" then
        err = malformed(write)
    elseif failed(b) or (type(b.result) == "table" and failed(b.result)) then
        if a.controller == "terminal" then body = terminal(a,b) end
        if body and body.error and body.error:match("^Command timed out after ") then
            err = unknown("The terminal timed out. The command may have had partial effects.")
        elseif body and body.error and body.return_code and body.error:match("^Command exited with status ") then
            err = fail("execution_failed","The command exited with status " .. body.return_code .. ".")
        else
            err = if why then rejected(why,write) else fail("refused","The controller reported failure. Inspect the target before retrying.")
        end
    elseif a.controller == "browser" then body = browser(a,b,decode)
    elseif a.controller == "computer" then body,err = computer(a,b)
    else body = terminal(a,b) end
    if not body and not err then err = malformed(write) end
    local out = err or {ok=true}
    out.session_id,out.sandbox,out.seq,out.status_code,out.body = sid,sandbox,number(d.seq),http,body
    out.untrusted = true
    if a.controller == "browser" then out.browser_session_id = a.browser_session_id or (body and body.session_id) end
    if a.controller == "terminal" then out.operation_id = a.operation_id or (body and body.operation_id) end
    return out
end

function M.new(run,decode,encode)
    -- Accept only explicit NOCA invocations built below. CLI output and
    -- diagnostic streams may contain secrets, so only project known fields.
    local function invoke(args,timeout,mutating,plain)
        local ok,r = pcall(run,args,seconds(timeout))
        if not ok or type(r) ~= "table" then
            if mutating then return unknown("The NOCA process did not return.") end
            return fail("not_installed","Cannot run noca. Check that the CLI is installed on this device and on PATH.")
        end
        if r.status == -1 then
            if mutating then return unknown("NOCA timed out.") end
            return fail("timeout","NOCA timed out. Check the target or increase the request timeout.")
        end
        if r.status ~= 0 then return cliError(r.stderr,mutating) end
        if plain then
            if type(r.stdout) ~= "string" then return malformed(false) end
            return {ok=true,value=r.stdout}
        end
        local parsed,d = pcall(decode,r.stdout or "")
        if not parsed or type(d) ~= "table" then
            if mutating then return malformed(true) end
            return fail("invalid_json","NOCA returned invalid JSON. Check CLI compatibility and output size.")
        end
        -- The released CLI unwraps the native agent's ok/data/error envelope.
        if d.ok == false then return rejected(errorCode(d.error),mutating) end
        if d.ok == true and type(d.data) == "table" then d=d.data end
        return {ok=true,value=d}
    end
    local function request(args,timeout,mutating)
        local full = {"--output","json"}
        for _,value in ipairs(args) do table.insert(full,value) end
        return invoke(full,timeout,mutating)
    end
    local function discover(timeout)
        local v = invoke({"version"},timeout,false,true)
        if not v.ok then
            v.installed = false
            return v
        end
        local version = v.value:match("^%s*noca%s+v?(%d+%.%d+%.%d+[%w%.%-+]*)")
        if not version or version == "0.0.0" then
            return {ok=false,installed=true,error="Unsupported NOCA CLI. Install a release with Lite session support.",code="unsupported_version"}
        end
        local r = request({"sandbox","list"},timeout)
        if not r.ok then
            r.installed,r.version = true,version
            return r
        end
        if type(r.value.sandboxes) ~= "table" then
            return {ok=false,installed=true,version=version,code="unsupported_version",error="NOCA returned an unsupported sandbox list."}
        end
        local items = {}
        for _,s in ipairs(r.value.sandboxes) do
            local item = sandboxRecord(s)
            if item then table.insert(items,item) end
        end
        return {ok=true,installed=true,version=version,sandboxes=items}
    end
    local function inspect(sandbox,timeout,verb)
        if not Routes.valid_target(sandbox) then return invalid() end
        local r = request({"sandbox",verb,sandbox},timeout)
        if not r.ok then return r end
        local s = r.value.sandbox
        if type(s) ~= "table" or s.id ~= sandbox then return malformed(false) end
        local item = sandboxRecord(s)
        if not item then return fail("wrong_type","Choose a native Lite sandbox. Older Lite images may require recreation.") end
        return {ok=true,sandbox=item}
    end
    local function info(sandbox,timeout) return inspect(sandbox,timeout,"info") end
    local function sandboxStatus(sandbox,timeout) return inspect(sandbox,timeout,"status") end

    local function capabilities(sandbox,timeout)
        if not Routes.valid_target(sandbox) then return invalid() end
        local r = request({"sandbox","tools",sandbox},timeout)
        if not r.ok then return r end
        if type(r.value.tools) ~= "table" or (r.value.version ~= nil and r.value.version ~= 2) then
            return fail("unsupported_version","This sandbox did not report a Lite v2 route catalog. Check the agent image.")
        end
        local items = {}
        for _,v in ipairs(r.value.tools) do
            if type(v) == "table" and table.find({"computer","terminal","browser"},v.service)
                and type(v.mutating) == "boolean" and type(v.available) == "boolean"
                and type(v.path) == "string" and #v.path < 256 and type(v.method) == "string" then
                table.insert(items,{name=clean(v.name,96),service=v.service,method=clean(v.method,12),path=v.path,
                    available=v.available,mutating=v.mutating})
                if #items == 512 then break end
            end
        end
        return {ok=true,sandbox=sandbox,tools=items}
    end
    local function status(sandbox,timeout,session)
        if not Routes.valid_target(sandbox) or (session ~= nil and not Routes.valid_target(session)) then return invalid() end
        local args = {"task","session","status",sandbox,"--limit","50"}
        if session then
            table.insert(args,"--session-id")
            table.insert(args,session)
        end
        local r = request(args,timeout)
        if not r.ok then return r end
        local current = sessionData(r.value)
        if not current or (session and current.id ~= session) then return malformed(false) end
        return {ok=true,sandbox=sandbox,session=current,session_id=current.id,requests=history(r.value.requests)}
    end

    local function create(sandbox,timeout)
        if not Routes.valid_name(sandbox) then return fail("invalid_input","Use 1–19 lowercase letters, digits or internal hyphens.") end
        local r = request({"sandbox","create","--name",sandbox,"--lite"},timeout,true)
        if not r.ok then return r end
        local item = sandboxRecord(r.value.sandbox)
        if not item or item.id ~= sandbox then return malformed(true) end
        return {ok=true,sandbox=sandbox,info=item}
    end
    local function start(sandbox,timeout,session)
        if not Routes.valid_target(sandbox) or (session ~= nil and not Routes.valid_target(session)) then return invalid() end
        local args = {"task","session","start",sandbox}
        if session then
            table.insert(args,"--session-id")
            table.insert(args,session)
        end
        -- NOCA rejects an existing active session. Never send --force.
        local r = request(args,timeout,true)
        if not r.ok then return r end
        local started = sessionData(r.value)
        if not started or started.status ~= "running" or (session and started.id ~= session) then return malformed(true) end
        return {ok=true,sandbox=sandbox,session_id=started.id,session=started,requests={}}
    end
    local function finish(sandbox,sid,timeout)
        if not Routes.valid_target(sandbox) or not Routes.valid_target(sid) then return invalid() end
        -- NOCA only accepts --status. The caller preflights the session before
        -- entering this function. A mismatch in the reply is never a success.
        local r = request({"task","session","terminate",sandbox,"--status","interrupted"},timeout,true)
        if not r.ok then return r end
        local ended = sessionData(r.value)
        if not ended or ended.status ~= "interrupted" or ended.id ~= sid then return malformed(true) end
        return {ok=true,sandbox=sandbox,session_id=sid,session=ended,requests={}}
    end

    local function capture(sandbox,sid,timeout)
        if not Routes.valid_target(sandbox) or not Routes.valid_target(sid) then return invalid() end
        local r = request({"task","view",sandbox},timeout)
        if not r.ok then return r end
        local d = r.value
        if d.session_id ~= sid then return fail("session_changed","The active Lite session changed. Refresh the session.") end
        if not png(d) or not Routes.valid_state(d.state_id) then
            return fail("invalid_image","NOCA returned invalid or oversized PNG data or an invalid state ID.")
        end
        return {ok=true,sandbox=sandbox,session_id=sid,seq=number(d.seq),state_id=d.state_id,width=d.width,height=d.height,
            media_type="image/png",screenshot=d.screenshot}
    end
    local function send(sandbox,sid,a,timeout)
        if not Routes.valid_target(sandbox) or not Routes.valid_target(sid) then return invalid() end
        local wait = seconds(timeout)
        local spec,reason = Routes.build(a,wait)
        if not spec then return fail("invalid_input",reason) end
        if a.action == "capture" then return capture(sandbox,sid,wait) end
        local args = {"task","send",sandbox,"--service",a.controller,"--method",spec.method,"--path",spec.path,
            "--timeout",tostring(wait)}
        if spec.body ~= nil then
            local ok,encoded = pcall(encode,spec.body)
            if not ok or type(encoded) ~= "string" or #encoded > 98304 then
                return fail("invalid_input","The request could not be encoded or was too large.")
            end
            table.insert(args,"--json")
            -- Empty Luau tables encode differently in UI and service VMs.
            table.insert(args,if a.action == "initiate" then "{}" else encoded)
        end
        local r = request(args,wait,spec.mutating)
        if not r.ok then return r end
        return controllerReply(a,sandbox,sid,r.value,spec,decode)
    end

    return {discover=discover,info=info,sandbox_status=sandboxStatus,status=status,capabilities=capabilities,
        create=create,start=start,finish=finish,capture=capture,send=send}
end
return M
